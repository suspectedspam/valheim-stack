#!/bin/bash
# Deployer. Deploys Gamma, starts a server, waits for Enter, then always destroys and checks for a leftover EIP.
# Use --no-start to skip the server.
set -uo pipefail
R=us-west-2; K=ValheimGammaStack
cd "$(dirname "$0")/.."
if aws cloudformation describe-stacks --region $R --stack-name $K >/dev/null 2>&1; then echo "GAMMA EXISTS, stopped"; exit 1; fi
cleanup() {
  echo "Destroying..."
  npx cdk destroy $K --force
  IPS=$(aws ec2 describe-addresses --region $R --filters "Name=tag:Stage,Values=gamma" --query "Addresses[].PublicIp" --output text)
  if [ -z "$IPS" ]; then echo CLEAN; else echo "LEFTOVER EIP: $IPS"; fi
}
trap cleanup EXIT
npx cdk deploy $K --require-approval never || exit 1
if [ "${1:-}" != "--no-start" ]; then
  URL=$(aws cloudformation describe-stacks --region $R --stack-name $K --query "Stacks[0].Outputs[?OutputKey=='LauncherFunctionUrl'].OutputValue" --output text)
  T=$(aws ssm get-parameter --region $R --name /valheim/gamma/launch_token --with-decryption --query Parameter.Value --output text)
  curl -s -X POST "${URL}?token=${T}"; echo
  sleep 30
  aws ec2 describe-instances --region $R --filters "Name=tag:Stage,Values=gamma" "Name=instance-state-name,Values=pending,running" --query "Reservations[].Instances[].[InstanceId,State.Name,LaunchTime]" --output text
fi
read -rp "Press Enter to destroy Gamma " _
