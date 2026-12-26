#!/bin/bash
# Root only. Shows a change set, asks y/N, applies it, waits for update or import to finish.
# Usage: stack-apply.sh bootstrap|identity|ci CHANGE_SET_NAME
set -euo pipefail
main() {
  local R=us-west-2 S
  case "${1:-}" in
    bootstrap) S=CDKToolkit;;
    identity)  S=ValheimIdentity;;
    ci)        S=ValheimCi;;
    *) echo "usage: stack-apply.sh bootstrap|identity|ci CHANGE_SET_NAME"; exit 1;;
  esac
  local N=${2:?usage: stack-apply.sh bootstrap|identity|ci CHANGE_SET_NAME}
  [[ $(aws sts get-caller-identity --query Arn --output text) == *:root ]] || { echo "NOT ROOT, stopped"; exit 1; }
  aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query "Changes[].ResourceChange.[Action,LogicalResourceId,Replacement]" --output text
  read -rp "Apply this to $S? (y/N) " a; [ "$a" = y ] || { echo cancelled; exit 1; }
  aws cloudformation execute-change-set --region $R --stack-name $S --change-set-name "$N"
  local ST
  while :; do
    ST=$(aws cloudformation describe-stacks --region $R --stack-name $S --query 'Stacks[0].StackStatus' --output text)
    case $ST in *_IN_PROGRESS) sleep 5;; *) break;; esac
  done
  echo "DONE $ST"
  case $ST in *ROLLBACK*|*FAILED*) exit 1;; esac
}
main "$@"; exit
