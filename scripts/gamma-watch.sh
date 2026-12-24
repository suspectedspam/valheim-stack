#!/bin/bash
# Deployer. Watches a stage every N seconds (default 60). Times are UTC.
#   default  Gamma: stack, expiry, servers, EIP. Stops when the stack is gone.
#   --prod   Prod: servers and newest log. Stops after a running server is gone.
# Usage: gamma-watch.sh [--prod] [seconds]
set -uo pipefail
R=us-west-2; B=valheim-saves-034362040529-us-west-2; STAGE=gamma; N=60
for a in "$@"; do case "$a" in
  --prod) STAGE=prod;;
  ''|*[!0-9]*) echo "usage: gamma-watch.sh [--prod] [seconds]"; exit 1;;
  *) N=$a;;
esac; done
servers() { aws ec2 describe-instances --region $R --filters Name=tag:Stage,Values=$STAGE Name=instance-state-name,Values=pending,running,shutting-down,stopping --query 'Reservations[].Instances[].State.Name' --output text; }
lastlog() { aws s3api list-objects-v2 --bucket $B --prefix "logs/$STAGE/" --query 'sort_by(Contents,&LastModified)[-1].[LastModified,Key]' --output text 2>/dev/null || echo none; }
SEEN=0
while :; do
  I=$(servers)
  if [ $STAGE = gamma ]; then
    read -r S X <<< "$(aws cloudformation describe-stacks --region $R --stack-name ValheimGammaStack --query "Stacks[0].[StackStatus,Tags[?Key=='expires-at'].Value|[0]]" --output text 2>/dev/null || echo GONE -)"
    E=$(aws ec2 describe-addresses --region $R --filters Name=tag:Stage,Values=gamma --query 'Addresses[].PublicIp' --output text)
    echo "$(date -u +%H:%M) stack=$S expires=${X:--} servers=${I:-none} eip=${E:-none}"
    [ "$S" = GONE ] && break
  else
    [ -n "$I" ] && SEEN=1
    echo "$(date -u +%H:%M) servers=${I:-none}"
    [ $SEEN = 1 ] && [ -z "$I" ] && break
  fi
  sleep "$N"
done
echo "LAST LOG $(lastlog)"
