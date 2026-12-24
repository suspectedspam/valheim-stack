#!/bin/bash
# Deployer. Deploys Gamma and starts a server.
#   default     waits for Enter, then always destroys Gamma and checks for a leftover EIP
#   --max N     server stops at N min, stack expires at N+10 (N up to 240); still destroys on Enter
#   --ttl N     sets an N-minute expires-at, then watches until the monitor deletes the stack
#   --no-start  skips starting a server
set -uo pipefail
R=us-west-2; K=ValheimGammaStack; TTL=""; MAX=""; START=1
while [ $# -gt 0 ]; do case "$1" in
  --ttl) TTL=${2:-}; shift 2 || shift;;
  --max) MAX=${2:-}; shift 2 || shift;;
  --no-start) START=0; shift;;
  *) echo "usage: gamma-test.sh [--max N] [--ttl N] [--no-start]"; exit 1;;
esac; done
for v in "$TTL" "$MAX"; do [ -z "$v" ] || [[ $v =~ ^[0-9]+$ ]] || { echo "--max and --ttl need whole minutes"; exit 1; }; done
if [ -n "$MAX" ] && [ "$MAX" -gt 240 ]; then echo "--max is capped at 240"; exit 1; fi
TTL_SET=$TTL; if [ -n "$MAX" ] && [ -z "$TTL" ]; then TTL_SET=$((MAX + 10)); fi
cd "$(dirname "$0")/.."
if aws cloudformation describe-stacks --region $R --stack-name $K >/dev/null 2>&1; then echo "GAMMA EXISTS, stopped"; exit 1; fi
cleanup() {
  echo "Destroying..."
  npx cdk destroy $K --force
  IPS=$(aws ec2 describe-addresses --region $R --filters "Name=tag:Stage,Values=gamma" --query "Addresses[].PublicIp" --output text)
  if [ -z "$IPS" ]; then echo CLEAN; else echo "LEFTOVER EIP: $IPS"; fi
}
[ -n "$TTL" ] || trap cleanup EXIT
cp config/gamma.json /tmp/gamma.json.bak
python3 -c "
import json, sys
f = 'config/gamma.json'; d = json.load(open(f)); m, t = sys.argv[1], sys.argv[2]
if m: d['maxRuntimeMinutes'] = int(m)
if t: d['stackTtlMinutes'] = int(t)
open(f, 'w').write(json.dumps(d, indent=2) + '\n')" "$MAX" "$TTL_SET"
npx cdk deploy $K --require-approval never; rc=$?
cp /tmp/gamma.json.bak config/gamma.json
[ $rc -eq 0 ] || exit 1
[ $START -eq 1 ] && scripts/start-server.sh gamma
if [ -z "$TTL" ]; then read -rp "Press Enter to destroy Gamma " _; else scripts/gamma-watch.sh; fi
