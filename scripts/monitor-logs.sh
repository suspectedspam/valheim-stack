#!/bin/bash
# Deployer. Monitor ALERT and ERROR lines, one line each, times in UTC.
# Usage: monitor-logs.sh [-f] [minutes back, default 60]   (-f keeps following)
set -euo pipefail
R=us-west-2; G=/aws/lambda/valheim-monitor; F=0
[ "${1:-}" = -f ] && { F=1; shift; }
M=${1:-60}
if [ $F -eq 1 ]; then
  aws logs tail $G --region $R --since "${M}m" --follow --format short --filter-pattern '?ALERT ?ERROR' | grep --line-buffered -E 'ALERT|ERROR' | cut -c1-160
else
  aws logs filter-log-events --region $R --log-group-name $G --start-time "$(date -u -d "-$M min" +%s000)" --filter-pattern '?ALERT ?ERROR' --query "events[].[timestamp,message]" --output text \
    | awk -F'\t' '$1 ~ /^[0-9]+$/ {print strftime("%m-%d %H:%M", $1/1000, 1), substr($2, 1, 140)}'
fi
