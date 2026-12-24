#!/bin/bash
# Root only. Builds a change set from the repo template and shows it. Applies nothing.
# Usage: stack-preview.sh bootstrap|identity
set -euo pipefail
R=us-west-2
case "${1:-}" in
  bootstrap) S=CDKToolkit;      F=bootstrap/template.yaml;;
  identity)  S=ValheimIdentity; F=identity/deployer-permission-set.yaml;;
  *) echo "usage: stack-preview.sh bootstrap|identity"; exit 1;;
esac
[[ $(aws sts get-caller-identity --query Arn --output text) == *:root ]] || { echo "NOT ROOT, stopped"; exit 1; }
cd "$(dirname "$0")/.." && git pull -q
[ -f "$F" ] || { echo "$F not on this branch, stopped"; exit 1; }
N="$1-$(date -u +%Y%m%d-%H%M%S)"
K=$(aws cloudformation describe-stacks --region $R --stack-name $S --query "Stacks[0].Parameters[].ParameterKey" --output text)
A=(); if [ -n "$K" ] && [ "$K" != None ]; then A=(--parameters); for k in $K; do A+=("ParameterKey=$k,UsePreviousValue=true"); done; fi
aws cloudformation create-change-set --region $R --stack-name $S --change-set-name "$N" --template-body "file://$F" --capabilities CAPABILITY_NAMED_IAM "${A[@]}" --query Id --output text >/dev/null
if ! aws cloudformation wait change-set-create-complete --region $R --stack-name $S --change-set-name "$N" 2>/dev/null; then
  echo "NO CHANGE SET: $(aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query StatusReason --output text)"
  aws cloudformation delete-change-set --region $R --stack-name $S --change-set-name "$N"; exit 1
fi
aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query "Changes[].ResourceChange.[Action,LogicalResourceId,Replacement]" --output text
echo "Apply with: scripts/stack-apply.sh $1 $N"
