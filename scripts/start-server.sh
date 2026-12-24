#!/bin/bash
# Deployer. Starts the server for a stage. Prod asks first. Usage: start-server.sh gamma|prod
set -euo pipefail
R=us-west-2
case "${1:-}" in
  gamma) K=ValheimGammaStack;;
  prod)  K=ValheimStack; read -rp "Start the PROD server? (y/N) " a; [ "$a" = y ] || { echo cancelled; exit 1; };;
  *) echo "usage: start-server.sh gamma|prod"; exit 1;;
esac
URL=$(aws cloudformation describe-stacks --region $R --stack-name $K --query "Stacks[0].Outputs[?OutputKey=='LauncherFunctionUrl'].OutputValue" --output text)
T=$(aws ssm get-parameter --region $R --name "/valheim/$1/launch_token" --with-decryption --query Parameter.Value --output text)
curl -s -X POST "${URL}?token=${T}"; echo
