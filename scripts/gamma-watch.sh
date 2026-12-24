#!/bin/bash
# Deployer. Shows Gamma stack, servers and EIP every N seconds (default 60). Stops when the stack is gone.
set -uo pipefail
R=us-west-2; K=ValheimGammaStack; N=${1:-60}
while :; do
  read -r S X <<< "$(aws cloudformation describe-stacks --region $R --stack-name $K --query "Stacks[0].[StackStatus,Tags[?Key=='expires-at'].Value|[0]]" --output text 2>/dev/null || echo GONE -)"
  I=$(aws ec2 describe-instances --region $R --filters Name=tag:Stage,Values=gamma Name=instance-state-name,Values=pending,running,shutting-down,stopping --query 'Reservations[].Instances[].State.Name' --output text)
  E=$(aws ec2 describe-addresses --region $R --filters Name=tag:Stage,Values=gamma --query 'Addresses[].PublicIp' --output text)
  echo "$(date -u +%H:%M) UTC stack=$S expires=${X:--} servers=${I:-none} eip=${E:-none}"
  [ "$S" = GONE ] && break
  sleep "$N"
done
