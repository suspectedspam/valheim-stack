#!/bin/bash
set -euo pipefail
exec > >(tee /var/log/valheim-setup.log) 2>&1

REGION="__REGION__"
BUCKET="__BUCKET__"
SERVER_NAME="__SERVER_NAME__"
WORLD_NAME="__WORLD_NAME__"
DUCK_SUBDOMAIN="__DUCK_SUBDOMAIN__"

# 1. Fetch secrets from SSM
PASSWORD=$(aws ssm get-parameter --region "$REGION" --name "/valheim/password" --with-decryption --query "Parameter.Value" --output text)
WEBHOOK=$(aws ssm get-parameter --region "$REGION" --name "/valheim/discord_webhook" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)
START_URL=$(aws ssm get-parameter --region "$REGION" --name "/valheim/start_url" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)

# 2. Quick Valheim patch check (fast when already up to date)
su - steam -c "/usr/games/steamcmd +force_install_dir /home/steam/valheim +login anonymous +app_update 896660 +quit" || true

# 3. Pull latest world saves from S3
mkdir -p /home/steam/.config/unity3d/IronGate/Valheim/worlds_local
aws s3 sync "s3://${BUCKET}/valheim-saves/" /home/steam/.config/unity3d/IronGate/Valheim/worlds_local/ --only-show-errors || true
chown -R steam:steam /home/steam/.config

# 4. Write & start Valheim service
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

# 5. Re-enable 10-minute S3 sync + 1-minute idle check
cat <<CRON > /etc/cron.d/valheim
*/10 * * * * root /usr/local/bin/valheim-s3-backup.sh
* * * * * root /usr/local/bin/valheim-idle-check.py
CRON
chmod 644 /etc/cron.d/valheim

# 5b. Register Discord offline notification on shutdown/termination
cat <<SHUTDOWN > /usr/local/bin/valheim-shutdown-notify.sh
#!/bin/bash
WEBHOOK=\$(aws ssm get-parameter --region "${REGION}" --name "/valheim/discord_webhook" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)
START_URL=\$(aws ssm get-parameter --region "${REGION}" --name "/valheim/start_url" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)
if [ -n "\$WEBHOOK" ]; then
  curl -s -H "Content-Type: application/json" \
    -d "{\"flags\": 4, \"content\": \"🔴 **Valheim Server Offline**\nWorld saved to S3.\n⚡ [Start Server](\${START_URL})\"}" \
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

# 5c. Wait until Valheim finishes loading the world (max 5 min)
for i in $(seq 1 60); do
  if journalctl -u valheim --no-pager | grep -iq "Opened Steam server\|Game server connected"; then
    break
  fi
  sleep 5
done

# 6. Update DuckDNS & Post Static Link + Stop Link to Discord
DUCK_TOKEN=$(aws ssm get-parameter --region "$REGION" --name "/valheim/duckdns_token" --with-decryption --query "Parameter.Value" --output text 2>/dev/null || true)
STOP_URL="${START_URL}&action=stop"

TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
PUBLIC_IP=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4)

if [ -n "$DUCK_SUBDOMAIN" ] && [ -n "$DUCK_TOKEN" ]; then
  curl -s "https://www.duckdns.org/update?domains=${DUCK_SUBDOMAIN}&token=${DUCK_TOKEN}&ip=${PUBLIC_IP}"
  CONNECT_LINE="\`${DUCK_SUBDOMAIN}.duckdns.org:2456\`\n\n*(Direct IP: \`${PUBLIC_IP}:2456\`"
else
  CONNECT_LINE="\`${PUBLIC_IP}:2456\`\n\n*("
fi

if [ -n "$WEBHOOK" ]; then
  curl -s -H "Content-Type: application/json" \
    -d "{\"flags\": 4, \"content\": \"🟢 **Valheim Server Online!**\nConnect via Valheim:\n\n${CONNECT_LINE} • Auto-shuts down after 10 min idle)*\n🛑 [Stop Server](${STOP_URL})\"}" \
    "$WEBHOOK"
fi
