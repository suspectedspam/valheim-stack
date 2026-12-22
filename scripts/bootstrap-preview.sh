#!/bin/bash
# Root only. Makes a change set for CDKToolkit and shows it. Applies nothing.
set -euo pipefail
R=us-west-2; S=CDKToolkit
[[ $(aws sts get-caller-identity --query Arn --output text) == *:root ]] || { echo "NOT ROOT, stopped"; exit 1; }
cd "$(dirname "$0")/.." && git pull -q
N=${1:-cs-$(date +%s)}
P=$(aws cloudformation describe-stacks --region $R --stack-name $S --query "Stacks[0].Parameters[].ParameterKey" --output text | tr '\t' '\n' | sed 's/.*/ParameterKey=&,UsePreviousValue=true/' | tr '\n' ' ')
aws cloudformation create-change-set --region $R --stack-name $S --change-set-name "$N" --template-body file://bootstrap/template.yaml --capabilities CAPABILITY_NAMED_IAM --parameters $P --query Id --output text >/dev/null
aws cloudformation wait change-set-create-complete --region $R --stack-name $S --change-set-name "$N"
aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query "Changes[].ResourceChange.[Action,LogicalResourceId,Replacement]" --output text
echo "Apply with: scripts/bootstrap-apply.sh $N"
