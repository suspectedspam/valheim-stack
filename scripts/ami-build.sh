#!/bin/bash
# Deployer. Builds a new AMI with valheim-ami-pipeline, waits, then sets amiId in
# config/prod.json and config/gamma.json (left uncommitted). Takes about 30 min.
# Usage: ami-build.sh
set -uo pipefail
main() {
  local R=us-west-2 P=arn:aws:imagebuilder:us-west-2:034362040529:image-pipeline/valheim-ami-pipeline
  cd "$(dirname "$0")/.."
  [ -z "$(git status --porcelain config/)" ] || { echo "config/ has uncommitted changes, stopped"; exit 1; }
  local IMG S AMI OLD
  IMG=$(aws imagebuilder start-image-pipeline-execution --region $R --image-pipeline-arn $P --query imageBuildVersionArn --output text) || exit 1
  echo "BUILD $IMG"
  while :; do
    S=$(aws imagebuilder get-image --region $R --image-build-version-arn "$IMG" --query image.state.status --output text)
    echo "$(date -u +%H:%M) UTC $S"
    case "$S" in
      AVAILABLE) break;;
      FAILED|CANCELLED|DELETED) echo "REASON $(aws imagebuilder get-image --region $R --image-build-version-arn "$IMG" --query image.state.reason --output text)"; exit 1;;
    esac
    sleep 60
  done
  AMI=$(aws imagebuilder get-image --region $R --image-build-version-arn "$IMG" --query 'image.outputResources.amis[0].image' --output text)
  OLD=$(python3 -c "import json;print(json.load(open('config/prod.json'))['amiId'])")
  python3 - "$AMI" <<'PY'
import json, sys
for f in ("config/prod.json", "config/gamma.json"):
    d = json.load(open(f)); d["amiId"] = sys.argv[1]
    open(f, "w").write(json.dumps(d, indent=2) + "\n")
PY
  echo "NEW $AMI OLD $OLD"
  git diff --stat config/
  echo "Next: Gamma test, commit config/, deploy.sh prod. Delete $OLD only after Prod runs on $AMI."
}
main "$@"; exit
