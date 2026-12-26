#!/bin/bash
# Deployer. Deploys Gamma and starts a server.
#   default     waits until the server reports Online (about 5 min), then destroys Gamma
#   --hold      waits for Enter before destroying, for tests where you join with a character
#   --max N     server stops at N min, stack expires at N+10 (N up to 240)
#   --ttl N     sets an N-minute expires-at, then watches until the monitor deletes the stack
#   --no-start  skips starting a server
set -uo pipefail
R=us-west-2; K=ValheimGammaStack; B=valheim-saves-034362040529-us-west-2
TTL=""; MAX=""; START=1; HOLD=0
while [ $# -gt 0 ]; do case "$1" in
  --ttl) TTL=${2:-}; shift 2 || shift;;
  --max) MAX=${2:-}; shift 2 || shift;;
  --hold) HOLD=1; shift;;
  --no-start) START=0; shift;;
  *) echo "usage: gamma-test.sh [--hold] [--max N] [--ttl N] [--no-start]"; exit 1;;
esac; done
for v in "$TTL" "$MAX"; do [ -z "$v" ] || [[ $v =~ ^[0-9]+$ ]] || { echo "--max and --ttl need whole minutes"; exit 1; }; done
if [ -n "$MAX" ] && [ "$MAX" -gt 240 ]; then echo "--max is capped at 240"; exit 1; fi
TTL_SET=$TTL; if [ -n "$MAX" ] && [ -z "$TTL" ]; then TTL_SET=$((MAX + 10)); fi
cd "$(dirname "$0")/.."
if aws cloudformation describe-stacks --region $R --stack-name $K >/dev/null 2>&1; then echo "GAMMA EXISTS, stopped"; exit 1; fi
stop_server() {
  local IDS n URL T
  IDS=$(aws ec2 describe-instances --region $R --filters Name=tag:Stage,Values=gamma Name=instance-state-name,Values=pending,running,stopping,shutting-down --query 'Reservations[].Instances[].InstanceId' --output text)
  [ -n "$IDS" ] || return 0
  echo "Stopping server $IDS..."
  URL=$(aws cloudformation describe-stacks --region $R --stack-name $K --query "Stacks[0].Outputs[?OutputKey=='LauncherFunctionUrl'].OutputValue" --output text)
  T=$(aws ssm get-parameter --region $R --name /valheim/gamma/launch_token --with-decryption --query Parameter.Value --output text)
  curl -s -X POST "${URL}?token=${T}&action=stop" >/dev/null || true
  for n in $(seq 1 20); do
    IDS=$(aws ec2 describe-instances --region $R --filters Name=tag:Stage,Values=gamma Name=instance-state-name,Values=pending,running,stopping,shutting-down --query 'Reservations[].Instances[].InstanceId' --output text)
    [ -z "$IDS" ] && { echo "Server ended"; return 0; }
    echo "  $(date -u +%H:%M) waiting for server to end"
    sleep 15
  done
  echo "SERVER STILL UP after 5 min: $IDS"; return 1
}
cleanup() {
  stop_server || { echo "Not destroying while a server is up. The monitor deletes Gamma at expiry."; return; }
  echo "Destroying..."
  npx cdk destroy $K --force 2>&1 | grep --line-buffered -E "destroyed|_FAILED|Error"
  IPS=$(aws ec2 describe-addresses --region $R --filters "Name=tag:Stage,Values=gamma" --query "Addresses[].PublicIp" --output text)
  if [ -z "$IPS" ]; then echo CLEAN; else echo "LEFTOVER EIP: $IPS"; fi
}
wait_online() {
  local ID="" n
  for n in $(seq 1 30); do
    ID=$(aws ec2 describe-instances --region $R --filters Name=tag:Stage,Values=gamma Name=instance-state-name,Values=pending,running --query 'Reservations[0].Instances[0].InstanceId' --output text)
    [ -n "$ID" ] && [ "$ID" != None ] && break
    sleep 10
  done
  [ -n "$ID" ] && [ "$ID" != None ] || { echo "NO SERVER STARTED"; return 1; }
  echo "SERVER $ID, waiting for Online..."
  for n in $(seq 1 30); do
    local M; M=$(aws s3 cp "s3://$B/logs/gamma/$ID.online" - 2>/dev/null) && {
      echo "$M"; echo "ONLINE after about $((n / 2)) min"
      case "$M" in *update_ok=1*) return 0;; *) echo "UPDATE FAILED on boot"; return 1;; esac; }
    echo "  $(date -u +%H:%M) not online yet"
    sleep 30
  done
  echo "NOT ONLINE after 15 min"; return 1
}
[ -n "$TTL" ] || trap cleanup EXIT
cp config/gamma.json /tmp/gamma.json.bak
python3 -c "
import json, sys
f = 'config/gamma.json'; d = json.load(open(f)); m, t = sys.argv[1], sys.argv[2]
if m: d['maxRuntimeMinutes'] = int(m)
if t: d['stackTtlMinutes'] = int(t)
open(f, 'w').write(json.dumps(d, indent=2) + '\n')" "$MAX" "$TTL_SET"
echo "Deploying $K..."
npx cdk deploy $K --require-approval never 2>&1 | grep --line-buffered -E "✅|❌|Error|_FAILED"; rc=${PIPESTATUS[0]}
cp /tmp/gamma.json.bak config/gamma.json
[ $rc -eq 0 ] || exit 1
[ $START -eq 1 ] && scripts/start-server.sh gamma
if [ -n "$MAX" ] && [ $START -eq 1 ]; then
  TAG=""
  for n in $(seq 1 12); do
    TAG=$(aws ec2 describe-instances --region $R --filters Name=tag:Stage,Values=gamma Name=instance-state-name,Values=pending,running --query "Reservations[0].Instances[0].Tags[?Key=='max-runtime'].Value|[0]" --output text)
    [ -n "$TAG" ] && [ "$TAG" != None ] && break
    sleep 10
  done
  if [ "$TAG" = "$MAX" ]; then echo "TAG OK max-runtime=$TAG"; else echo "TAG WRONG max-runtime=$TAG, expected $MAX"; fi
fi
OK=0
if [ -n "$TTL" ]; then scripts/gamma-watch.sh
elif [ $HOLD -eq 1 ]; then read -rp "Press Enter to destroy Gamma " _
elif [ $START -eq 1 ]; then wait_online || OK=1
fi
exit $OK
