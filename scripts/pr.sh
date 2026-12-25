#!/bin/bash
# Deployer. Opens a PR for this branch, squash-merges it, then runs after-merge.sh.
# Usage: pr.sh "Title" body.md   (the body is also the squash commit message)
set -euo pipefail
main() {
  local T=${1:?usage: pr.sh "Title" body.md} F=${2:?usage: pr.sh "Title" body.md}
  [ -s "$F" ] || { echo "BODY FILE $F missing or empty"; exit 1; }
  F=$(realpath "$F")
  cd "$(dirname "$0")/.."
  local B; B=$(git branch --show-current)
  [ "$B" != main ] || { echo "ON main, stopped"; exit 1; }
  [ -z "$(git status --porcelain)" ] || { echo "UNCOMMITTED CHANGES"; git status -s; exit 1; }
  git fetch -q
  [ "$(git rev-parse HEAD)" = "$(git rev-parse "origin/$B" 2>/dev/null || echo none)" ] || { echo "NOT PUSHED: git push -u origin $B"; exit 1; }
  gh pr view "$B" --json number -q .number >/dev/null 2>&1 || gh pr create --base main --head "$B" --title "$T" --body-file "$F"
  gh pr merge "$B" --squash --subject "$T" --body-file "$F"
  scripts/after-merge.sh
}
main "$@"; exit
