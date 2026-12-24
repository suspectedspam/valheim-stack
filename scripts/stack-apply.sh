#!/bin/bash
# Root only. Shows a change set, asks y/N, applies it. Usage: stack-apply.sh bootstrap|identity CHANGE_SET_NAME
set -euo pipefail
R=us-west-2
case "${1:-}" in
  bootstrap) S=CDKToolkit;;
  identity)  S=ValheimIdentity;;
  *) echo "usage: stack-apply.sh bootstrap|identity CHANGE_SET_NAME"; exit 1;;
esac
N=${2:?usage: stack-apply.sh bootstrap|identity CHANGE_SET_NAME}
[[ $(aws sts get-caller-identity --query Arn --output text) == *:root ]] || { echo "NOT ROOT, stopped"; exit 1; }
aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query "Changes[].ResourceChange.[Action,LogicalResourceId,Replacement]" --output text
read -rp "Apply this to $S? (y/N) " a; [ "$a" = y ] || { echo cancelled; exit 1; }
aws cloudformation execute-change-set --region $R --stack-name $S --change-set-name "$N"
aws cloudformation wait stack-update-complete --region $R --stack-name $S && echo "DONE $(aws cloudformation describe-stacks --region $R --stack-name $S --query 'Stacks[0].StackStatus' --output text)"
