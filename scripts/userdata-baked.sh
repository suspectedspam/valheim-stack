#!/bin/bash
set -euo pipefail
exec > >(tee /var/log/valheim-setup.log) 2>&1

# Hard stop: OS shutdown terminates the instance (shutdown behavior = terminate)
shutdown -h +__MAX_RUNTIME_MIN__ "valheim max runtime" || true

REGION="__REGION__"
BUCKET="__BUCKET__"
SAVES_PATH="__SAVES_PATH__"
SSM_PREFIX="__SSM_PREFIX__"
SERVER_NAME="__SERVER_NAME__"
WORLD_NAME="__WORLD_NAME__"
DUCK_SUBDOMAIN="__DUCK_SUBDOMAIN__"
EIP_ALLOC_ID="__EIP_ALLOC_ID__"
GRACE_MINUTES="__GRACE_MINUTES__"
IDLE_MINUTES="__IDLE_MINUTES__"
TOTAL_IDLE=$((GRACE_MINUTES + IDLE_MINUTES))

# 0. Associate static Elastic IP immediately on boot (if configured)
if [ -n "$EIP_ALLOC_ID" ]; then
  IMDS_TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
  INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/instance-id)
  aws ec2 associate-address --region "$REGION" --instance-id "$INSTANCE_ID" --allocation-id "$EIP_ALLOC_ID"
  sleep 2
fi

# 1. Fetch secrets from SSM
PASSWORD=$(aws ssm get-parameter --region "$REGION" --name "${SSM_PREFIX}/password" --with-decryption --query "Parameter.Value" --output text)
WEBHOOK=$(aws ssm get-parameter --region "$REGION" --name "${SSM_PREFIX}/discord_webhook" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)
START_URL=$(aws ssm get-parameter --region "$REGION" --name "${SSM_PREFIX}/start_url" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)

# 2. Valheim update check: 3 tries, success only when steamcmd prints Success. Warns in Discord if all fail.
UPDATE_OK=0
for TRY in 1 2 3; do
  su - steam -c "/usr/games/steamcmd +force_install_dir /home/steam/valheim +login anonymous +app_update 896660 +quit" > /var/log/valheim-update.log 2>&1 || true
  if grep -q "Success! App '896660'" /var/log/valheim-update.log; then UPDATE_OK=1; break; fi
  sleep 20
done
echo "VALHEIM_UPDATE ok=${UPDATE_OK} tries=${TRY}"
if [ "$UPDATE_OK" = 0 ] && [ -n "$WEBHOOK" ]; then
  curl -s -H "Content-Type: application/json" \
    -d "{\"flags\": 4, \"content\": \"WARNING **${SERVER_NAME}**: Valheim update failed 3 times. Starting on the installed version. Players on a newer game version may not connect.\"}" \
    "$WEBHOOK" || true
fi

# 3. Pull latest world saves from S3
mkdir -p /home/steam/.config/unity3d/IronGate/Valheim/worlds_local
aws s3 sync "s3://${BUCKET}/${SAVES_PATH}/" /home/steam/.config/unity3d/IronGate/Valheim/worlds_local/ --only-show-errors || true
chown -R steam:steam /home/steam/.config

# 4. Write S3 backup script & idle-check script (managed by CDK, not baked in AMI)
cat <<'BACKUP_SCRIPT' > /usr/local/bin/valheim-s3-backup.sh
#!/bin/bash
set -euo pipefail
aws s3 sync /home/steam/.config/unity3d/IronGate/Valheim/worlds_local/ "s3://__BUCKET__/__SAVES_PATH__/" --only-show-errors
BACKUP_SCRIPT
chmod +x /usr/local/bin/valheim-s3-backup.sh

cat <<'LOG_SCRIPT' > /usr/local/bin/valheim-log-upload.sh
#!/bin/bash
# Copy this boot's game log to S3 so it survives termination.
ID=$(cat /var/lib/cloud/data/instance-id 2>/dev/null || echo unknown)
journalctl -u valheim -b --no-pager -o short-iso | gzip | aws s3 cp - "s3://__BUCKET__/logs/__STAGE__/${ID}.log.gz" --region __REGION__ --only-show-errors || true
LOG_SCRIPT
chmod +x /usr/local/bin/valheim-log-upload.sh

cat <<'IDLE_SCRIPT' > /usr/local/bin/valheim-idle-check.py
#!/usr/bin/env python3
import os, subprocess, time, urllib.request

IDLE_LIMIT_MIN = __IDLE_MINUTES__
GRACE_PERIOD_SEC = __GRACE_MINUTES__ * 60
MAX_RUNTIME_SEC = 12 * 3600
ACTIVE_PKTS_PER_MIN = 500
STATE_FILE = "/tmp/valheim_idle_state"
REGION = "us-west-2"

def log(msg):
    subprocess.run(["logger", "-t", "valheim-idle", msg], check=False)
    try:
        with open("/dev/console", "w") as c:
            c.write("valheim-idle: " + msg + "\n")
    except Exception:
        pass

def udp_in():
    with open("/proc/net/snmp") as f:
        lines = f.read().splitlines()
    for i, l in enumerate(lines):
        if l.startswith("Udp:") and "InDatagrams" in l:
            keys = l.split()[1:]
            vals = lines[i + 1].split()[1:]
            return int(vals[keys.index("InDatagrams")])
    return None

def load_state():
    try:
        with open(STATE_FILE) as f:
            a, b, c = f.read().split()
        return int(a), int(b), float(c)
    except Exception:
        return 0, None, None

def save_state(mins, count, ts):
    with open(STATE_FILE, "w") as f:
        f.write(f"{mins} {count if count is not None else -1} {ts}")

def shutdown(reason):
    log("shutting down: " + reason)
    subprocess.run(["systemctl", "stop", "valheim.service"], check=False)
    subprocess.run(["/usr/local/bin/valheim-s3-backup.sh"], check=False)
    token = urllib.request.urlopen(urllib.request.Request(
        "http://169.254.169.254/latest/api/token", method="PUT",
        headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"}
    )).read().decode()
    instance_id = urllib.request.urlopen(urllib.request.Request(
        "http://169.254.169.254/latest/meta-data/instance-id",
        headers={"X-aws-ec2-metadata-token": token}
    )).read().decode()
    subprocess.run(["/usr/local/bin/aws", "ec2", "terminate-instances",
                    "--region", REGION, "--instance-ids", instance_id], check=False)

with open("/proc/uptime") as f:
    uptime = float(f.read().split()[0])

if uptime > MAX_RUNTIME_SEC:
    shutdown("max runtime reached")
    raise SystemExit(0)
if uptime < GRACE_PERIOD_SEC:
    raise SystemExit(0)

now = time.time()
count = udp_in()
mins, last_count, last_ts = load_state()

if count is None:
    log("cannot read UDP counter, idle counter unchanged")
    raise SystemExit(0)
if last_count is None or last_count < 0 or count < last_count or now - last_ts > 180:
    save_state(mins, count, now)
    log("baseline saved, no rate this run")
    raise SystemExit(0)

rate = (count - last_count) * 60.0 / (now - last_ts)
mins = 0 if rate >= ACTIVE_PKTS_PER_MIN else mins + 1
save_state(mins, count, now)
log(f"udp_in_per_min={rate:.0f} idle_mins={mins}")

if mins >= IDLE_LIMIT_MIN:
    shutdown("idle")
IDLE_SCRIPT
chmod +x /usr/local/bin/valheim-idle-check.py

# 5. Write & start Valheim service
cat <<SERVICE > /etc/systemd/system/valheim.service
[Unit]
Description=Valheim Dedicated Server
After=network.target

[Service]
Type=simple
User=steam
WorkingDirectory=/home/steam/valheim
Environment="LD_LIBRARY_PATH=/home/steam/valheim/linux64"
Environment="SteamAppId=892970"
ExecStart=/home/steam/valheim/valheim_server.x86_64 -name "${SERVER_NAME}" -port 2456 -world "${WORLD_NAME}" -password "${PASSWORD}" -public 0 -saveinterval 600
ExecStopPost=/usr/local/bin/valheim-s3-backup.sh
ExecStopPost=+/usr/local/bin/valheim-log-upload.sh
Restart=on-failure
RestartSec=15

[Install]
WantedBy=multi-user.target
SERVICE

systemctl daemon-reload
systemctl start valheim.service

# 6. Enable 10-minute S3 sync + 1-minute idle check
cat <<CRON > /etc/cron.d/valheim
*/10 * * * * root /usr/local/bin/valheim-s3-backup.sh
* * * * * root /usr/local/bin/valheim-idle-check.py
CRON
chmod 644 /etc/cron.d/valheim

# 7. Register Discord offline notification on shutdown/termination
cat <<SHUTDOWN > /usr/local/bin/valheim-shutdown-notify.sh
#!/bin/bash
WEBHOOK=\$(aws ssm get-parameter --region "${REGION}" --name "${SSM_PREFIX}/discord_webhook" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)
START_URL=\$(aws ssm get-parameter --region "${REGION}" --name "${SSM_PREFIX}/start_url" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)
if [ -n "\$WEBHOOK" ]; then
  START_LINE=""
  if [ -n "\$START_URL" ]; then
    START_LINE="\n▶️ [Start Server](\${START_URL})"
  fi
  curl -s -H "Content-Type: application/json" \
    -d "{\"flags\": 4, \"content\": \"⛔ **${SERVER_NAME} Offline**\nWorld saved to S3.\${START_LINE}\"}" \
    "\$WEBHOOK"
fi
SHUTDOWN
chmod +x /usr/local/bin/valheim-shutdown-notify.sh

cat <<'SERVICE' > /etc/systemd/system/valheim-shutdown-notify.service
[Unit]
Description=Notify Discord on Valheim Server Shutdown
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=true
ExecStart=/bin/true
ExecStop=/usr/local/bin/valheim-shutdown-notify.sh

[Install]
WantedBy=multi-user.target
SERVICE

systemctl daemon-reload
systemctl enable --now valheim-shutdown-notify.service

# 8. Wait until Valheim finishes loading the world (max 5 min)
for i in $(seq 1 60); do
  if journalctl -u valheim --no-pager | grep -iq "Opened Steam server\|Game server connected"; then
    break
  fi
  sleep 5
done

# 9. Update DuckDNS & Post Static Link + Stop Link to Discord
DUCK_TOKEN=$(aws ssm get-parameter --region "$REGION" --name "${SSM_PREFIX}/duckdns_token" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)

TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
PUBLIC_IP=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4)

if [ -n "$DUCK_SUBDOMAIN" ] && [ -n "$DUCK_TOKEN" ]; then
  curl -s "https://www.duckdns.org/update?domains=${DUCK_SUBDOMAIN}&token=${DUCK_TOKEN}&ip=${PUBLIC_IP}"
  CONNECT_LINE="\`${DUCK_SUBDOMAIN}.duckdns.org:2456\`\n\n*(Direct IP: \`${PUBLIC_IP}:2456\`"
else
  CONNECT_LINE="\`${PUBLIC_IP}:2456\`\n\n*("
fi

STOP_LINE=""
if [ -n "$START_URL" ]; then
  STOP_LINE="\n🛑 [Stop Server](${START_URL}&action=stop)"
fi

if [ -n "$WEBHOOK" ]; then
  curl -s -H "Content-Type: application/json" \
    -d "{\"flags\": 4, \"content\": \"⚔️ **${SERVER_NAME} Online!**\nConnect via Valheim:\n\n${CONNECT_LINE} • Auto-shuts down after ${TOTAL_IDLE} min idle)*${STOP_LINE}\"}" \
    "$WEBHOOK"
fi

# 10. gamma-test.sh online marker: this boot reached Online. Content is the update result.
ONLINE_TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
ONLINE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $ONLINE_TOKEN" http://169.254.169.254/latest/meta-data/instance-id)
echo "update_ok=${UPDATE_OK} tries=${TRY}" | aws s3 cp - "s3://${BUCKET}/logs/__STAGE__/${ONLINE_ID}.online" --region "$REGION" --only-show-errors || true
