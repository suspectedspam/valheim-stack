#!/bin/bash
# Deployer. Diffs a stack, stops on any replacement or removed resource, then deploys and prints the result.
# Prod and data ask y/N and refuse uncommitted code. Usage: deploy.sh gamma|prod|monitor|data|ami
set -uo pipefail
R=us-west-2
case "${1:-}" in
  gamma)   K=ValheimGammaStack;   SAFE=0;;
  prod)    K=ValheimStack;        SAFE=1;;
  monitor) K=ValheimMonitorStack; SAFE=0;;
  data)    K=ValheimDataStack;    SAFE=1;;
  ami)     K=ValheimAmiStack;     SAFE=1;;
  *) echo "usage: deploy.sh gamma|prod|monitor|data|ami"; exit 1;;
esac
cd "$(dirname "$0")/.."
if [ -n "$(git status --porcelain)" ]; then
  [ $SAFE = 1 ] && { echo "UNCOMMITTED CHANGES, $1 deploys committed code only"; git status -s; exit 1; }
  echo "NOTE: uncommitted changes are included in this $1 deploy"
fi
D=$(npx cdk diff $K 2>&1) || { echo "$D" | tail -5; echo "DIFF FAILED, stopped"; exit 1; }
if echo "$D" | grep -q "There were no differences"; then echo "NO CHANGES for $K"; exit 0; fi
echo "$D" | grep -E "^\[[-+~]\]" | cut -c1-140
if echo "$D" | grep -qE "^\[-\]|requires replacement|may be replaced"; then
  echo "REPLACE OR REMOVE in diff, stopped:"; echo "$D" | grep -E "^\[-\]|requires replacement|may be replaced" | cut -c1-160; exit 1
fi
if [ $SAFE = 1 ]; then read -rp "Deploy these changes to $K? (y/N) " a; [ "$a" = y ] || { echo cancelled; exit 1; }; fi
npx cdk deploy $K --require-approval never 2>&1 | grep -E "✅|❌|Error|_FAILED" | cut -c1-200
echo "STATUS $(aws cloudformation describe-stacks --region $R --stack-name $K --query 'Stacks[0].StackStatus' --output text 2>&1)"
