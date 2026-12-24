#!/bin/bash
# Deployer. Deploys Gamma and starts a server.
#   default     waits for Enter, then always destroys Gamma and checks for a leftover EIP
#   --ttl N     sets an N-minute expires-at, then watches until the monitor deletes the stack
#   --no-start  skips starting a server
set -uo pipefail
R=us-west-2; K=ValheimGammaStack; TTL=""; START=1
while [ $# -gt 0 ]; do case "$1" in
  --ttl) TTL=${2:-}; shift 2 || shift;;
  --no-start) START=0; shift;;
  *) echo "usage: gamma-test.sh [--ttl N] [--no-start]"; exit 1;;
esac; done
[ -z "$TTL" ] || [[ $TTL =~ ^[0-9]+$ ]] || { echo "--ttl needs whole minutes"; exit 1; }
cd "$(dirname "$0")/.."
if aws cloudformation describe-stacks --region $R --stack-name $K >/dev/null 2>&1; then echo "GAMMA EXISTS, stopped"; exit 1; fi
if [ -z "$TTL" ]; then
  cleanup() {
    echo "Destroying..."
    npx cdk destroy $K --force
    IPS=$(aws ec2 describe-addresses --region $R --filters "Name=tag:Stage,Values=gamma" --query "Addresses[].PublicIp" --output text)
    if [ -z "$IPS" ]; then echo CLEAN; else echo "LEFTOVER EIP: $IPS"; fi
  }
  trap cleanup EXIT
  npx cdk deploy $K --require-approval never || exit 1
else
  cp config/gamma.json /tmp/gamma.json.bak
  python3 -c "import json,sys;f='config/gamma.json';d=json.load(open(f));d['stackTtlMinutes']=int(sys.argv[1]);open(f,'w').write(json.dumps(d,indent=2)+'\n')" "$TTL"
  npx cdk deploy $K --require-approval never; rc=$?
  cp /tmp/gamma.json.bak config/gamma.json
  [ $rc -eq 0 ] || exit 1
fi
[ $START -eq 1 ] && scripts/start-server.sh gamma
if [ -z "$TTL" ]; then read -rp "Press Enter to destroy Gamma " _; else scripts/gamma-watch.sh; fi
