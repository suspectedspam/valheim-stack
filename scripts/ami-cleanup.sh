#!/bin/bash
# Root only. Finds AMIs you own that nothing uses, with their snapshots and Image Builder records.
# Keeps: amiId in config/*.json on origin/main and in this folder, the latest version of every
# launch template, AMIs of servers that still exist, and AMIs that are not available yet.
# Dry run by default. Usage: ami-cleanup.sh [--apply]
set -uo pipefail
main() {
  local R="--region us-west-2" APPLY=0 P=arn:aws:imagebuilder:us-west-2:034362040529:image-pipeline/valheim-ami-pipeline
  [ "${1:-}" = --apply ] && APPLY=1
  [[ $(aws sts get-caller-identity --query Arn --output text) == *:root ]] || { echo "NOT ROOT, stopped"; exit 1; }
  cd "$(dirname "$0")/.." && git fetch -q || { echo "git fetch failed, stopped"; exit 1; }
  local KEEP="" f id
  for f in config/prod.json config/gamma.json; do
    KEEP="$KEEP $(git show origin/main:$f | python3 -c 'import json,sys;print(json.load(sys.stdin)["amiId"])')"
    KEEP="$KEEP $(python3 -c "import json;print(json.load(open('$f'))['amiId'])")"
  done
  for id in $(aws ec2 describe-launch-templates $R --query 'LaunchTemplates[].LaunchTemplateId' --output text); do
    KEEP="$KEEP $(aws ec2 describe-launch-template-versions $R --launch-template-id $id --versions '$Latest' --query 'LaunchTemplateVersions[0].LaunchTemplateData.ImageId' --output text)"
  done
  KEEP="$KEEP $(aws ec2 describe-instances $R --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].ImageId' --output text)"
  KEEP=$(echo $KEEP | tr ' ' '\n' | grep '^ami-' | sort -u | paste -sd' ')
  [ -n "$KEEP" ] || { echo "KEEP list is empty, stopped"; exit 1; }
  echo "KEEP $KEEP"
  local ROWS N=0 row AMI STATE SNAPS IB s
  mapfile -t ROWS < <(aws ec2 describe-images $R --owners self --query 'Images[].[ImageId,State,join(`,`,BlockDeviceMappings[?Ebs].Ebs.SnapshotId)]' --output text)
  for row in "${ROWS[@]}"; do
    read -r AMI STATE SNAPS <<< "$row"
    [ -n "${AMI:-}" ] || continue
    if echo " $KEEP " | grep -q " $AMI "; then continue; fi
    if [ "$STATE" != available ]; then echo "SKIP $AMI ($STATE)"; continue; fi
    N=$((N+1))
    IB=$(aws imagebuilder list-image-pipeline-images $R --image-pipeline-arn $P --query "imageSummaryList[?outputResources.amis[0].image=='$AMI'].arn|[0]" --output text 2>/dev/null)
    echo "DELETE $AMI snapshots=${SNAPS:-none} imagebuilder=${IB:-None}"
    if [ $APPLY = 1 ]; then
      aws ec2 deregister-image $R --image-id $AMI >/dev/null && echo "  deregistered $AMI"
      for s in ${SNAPS//,/ }; do aws ec2 delete-snapshot $R --snapshot-id $s && echo "  deleted $s"; done
      if [ -n "$IB" ] && [ "$IB" != None ]; then aws imagebuilder delete-image $R --image-build-version-arn "$IB" >/dev/null && echo "  deleted Image Builder record"; fi
    fi
  done
  if [ $N = 0 ]; then echo "NOTHING TO DELETE"; elif [ $APPLY = 0 ]; then echo "DRY RUN. Run with --apply to delete these $N AMIs."; fi
}
main "$@"; exit
