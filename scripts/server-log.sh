#!/bin/bash
# Deployer. Prints the last N lines (default 40) of an uploaded game log.
# Usage: server-log.sh [gamma|prod] [instance-id] [lines]   (defaults: gamma, newest log, 40)
set -uo pipefail
B=valheim-saves-034362040529-us-west-2; STAGE=gamma; ID=""; N=40
for a in "$@"; do case "$a" in
  gamma|prod) STAGE=$a;;
  i-*) ID=$a;;
  ''|*[!0-9]*) echo "usage: server-log.sh [gamma|prod] [instance-id] [lines]"; exit 1;;
  *) N=$a;;
esac; done
if [ -z "$ID" ]; then
  KEY=$(aws s3api list-objects-v2 --bucket $B --prefix "logs/$STAGE/" --query 'sort_by(Contents,&LastModified)[-1].Key' --output text 2>/dev/null)
else
  KEY="logs/$STAGE/$ID.log.gz"
fi
[ -n "$KEY" ] && [ "$KEY" != None ] || { echo "NO LOG for $STAGE"; exit 1; }
echo "== $KEY"
aws s3 cp "s3://$B/$KEY" - | zcat | cut -c1-200 | tail -n "$N"
