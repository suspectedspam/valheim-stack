#!/bin/bash
# Root only. Builds a change set from the repo template and shows it. Applies nothing.
# Usage: stack-preview.sh bootstrap|identity|ci [--import LOGICAL_ID 'IDENTIFIER_JSON']
set -euo pipefail
main() {
  local R=us-west-2 S F L="" J=""
  case "${1:-}" in
    bootstrap) S=CDKToolkit;      F=bootstrap/template.yaml;;
    identity)  S=ValheimIdentity; F=identity/deployer-permission-set.yaml;;
    ci)        S=ValheimCi;       F=ci/github-oidc.yaml;;
    *) echo "usage: stack-preview.sh bootstrap|identity|ci [--import LOGICAL_ID 'IDENTIFIER_JSON']"; exit 1;;
  esac
  if [ "${2:-}" = --import ]; then L=${3:?--import needs LOGICAL_ID}; J=${4:?--import needs IDENTIFIER_JSON}; fi
  [[ $(aws sts get-caller-identity --query Arn --output text) == *:root ]] || { echo "NOT ROOT, stopped"; exit 1; }
  cd "$(dirname "$0")/.." && git pull -q
  [ -f "$F" ] || { echo "$F not on this branch, stopped"; exit 1; }
  local N="$1-$(date -u +%Y%m%d-%H%M%S)" X=()
  if [ -n "$L" ]; then
    local T; T=$(aws cloudformation get-template-summary --region $R --template-body "file://$F" --query "ResourceIdentifierSummaries[?contains(LogicalResourceIds,'$L')].ResourceType|[0]" --output text)
    [ -n "$T" ] && [ "$T" != None ] || { echo "$L is not importable in $F"; exit 1; }
    X=(--change-set-type IMPORT --resources-to-import "$(python3 -c 'import json,sys;print(json.dumps([{"ResourceType":sys.argv[1],"LogicalResourceId":sys.argv[2],"ResourceIdentifier":json.loads(sys.argv[3])}]))' "$T" "$L" "$J")")
    N="$1-import-$(date -u +%Y%m%d-%H%M%S)"
  fi
  local K="" A=()
  if aws cloudformation describe-stacks --region $R --stack-name $S >/dev/null 2>&1; then
    K=$(aws cloudformation describe-stacks --region $R --stack-name $S --query "Stacks[0].Parameters[].ParameterKey" --output text)
  elif [ -z "$L" ]; then
    X=(--change-set-type CREATE); echo "NEW STACK $S"
  fi
  if [ -n "$K" ] && [ "$K" != None ]; then A=(--parameters); for k in $K; do A+=("ParameterKey=$k,UsePreviousValue=true"); done; fi
  aws cloudformation create-change-set --region $R --stack-name $S --change-set-name "$N" --template-body "file://$F" --capabilities CAPABILITY_NAMED_IAM "${A[@]}" "${X[@]}" --query Id --output text >/dev/null
  if ! aws cloudformation wait change-set-create-complete --region $R --stack-name $S --change-set-name "$N" 2>/dev/null; then
    echo "NO CHANGE SET: $(aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query StatusReason --output text)"
    aws cloudformation delete-change-set --region $R --stack-name $S --change-set-name "$N"; exit 1
  fi
  aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query "Changes[].ResourceChange.[Action,LogicalResourceId,Replacement]" --output text
  local D
  for D in $(aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query "Changes[?ResourceChange.Replacement=='Conditional'||ResourceChange.Replacement=='True'].ResourceChange.LogicalResourceId" --output text); do
    echo "DETAIL $D (Dynamic from an unchanged GetAtt is safe; Static is a real change)"
    aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query "Changes[?ResourceChange.LogicalResourceId=='$D'].ResourceChange.Details[].[Target.Name,Target.RequiresRecreation,Evaluation,ChangeSource,CausingEntity]" --output text | sed 's/^/  /'
  done
  echo "Apply with: scripts/stack-apply.sh $1 $N"
}
main "$@"; exit
