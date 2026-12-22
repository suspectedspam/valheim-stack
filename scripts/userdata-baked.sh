#!/bin/bash
set -euo pipefail
exec > >(tee /var/log/valheim-setup.log) 2>&1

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

# 2. Quick Valheim patch check (fast when already up to date)
su - steam -c "/usr/games/steamcmd +force_install_dir /home/steam/valheim +login anonymous +app_update 896660 +quit" || true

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

cat <<'IDLE_SCRIPT' > /usr/local/bin/valheim-idle-check.py
#!/usr/bin/env python3
import os, socket, subprocess, urllib.request

IDLE_LIMIT_MIN = __IDLE_MINUTES__
GRACE_PERIOD_SEC = __GRACE_MINUTES__ * 60
STATE_FILE = "/tmp/valheim_idle_mins"
REGION = "__REGION__"

with open("/proc/uptime") as f:
    uptime = float(f.read().split()[0])
if uptime < GRACE_PERIOD_SEC:
    raise SystemExit(0)

def get_player_count():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(3.0)
    req = b"\xff\xff\xff\xffTSource Engine Query\x00"
    try:
        sock.sendto(req, ("127.0.0.1", 2457))
        data, _ = sock.recvfrom(4096)
        if len(data) >= 9 and data[4] == 0x41:
            sock.sendto(req + data[5:9], ("127.0.0.1", 2457))
            data, _ = sock.recvfrom(4096)
        if len(data) > 5 and data[4] == 0x49:
            idx = 6
            for _ in range(4):
                idx = data.index(b"\x00", idx) + 1
            idx += 2
            return data[idx]
    except Exception:
        return None
    finally:
        sock.close()
    return None

players = get_player_count()
if players is None or players > 0:
    if os.path.exists(STATE_FILE):
        os.remove(STATE_FILE)
    raise SystemExit(0)

mins = 1
if os.path.exists(STATE_FILE):
    with open(STATE_FILE) as f:
        mins = int(f.read().strip() or "0") + 1
with open(STATE_FILE, "w") as f:
    f.write(str(mins))

if mins >= IDLE_LIMIT_MIN:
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
    subprocess.run(["/usr/local/bin/aws", "ec2", "terminate-instances", "--region", REGION, "--instance-ids", instance_id], check=False)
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
