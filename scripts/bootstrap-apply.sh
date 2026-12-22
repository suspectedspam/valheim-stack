#!/bin/bash
# Root only. Shows a change set, asks y, applies it, lists the exec role policies.
set -euo pipefail
R=us-west-2; S=CDKToolkit; N=${1:?usage: bootstrap-apply.sh CHANGE_SET_NAME}
[[ $(aws sts get-caller-identity --query Arn --output text) == *:root ]] || { echo "NOT ROOT, stopped"; exit 1; }
aws cloudformation describe-change-set --region $R --stack-name $S --change-set-name "$N" --query "[Status,Changes[].ResourceChange.[Action,LogicalResourceId,Replacement]]" --output text
read -rp "Apply this? (y/N) " a; [ "$a" = y ] || { echo "cancelled"; exit 1; }
aws cloudformation execute-change-set --region $R --stack-name $S --change-set-name "$N"
aws cloudformation wait stack-update-complete --region $R --stack-name $S && echo DONE
aws iam list-attached-role-policies --role-name cdk-hnb659fds-cfn-exec-role-034362040529-$R --query "AttachedPolicies[].PolicyName" --output text
