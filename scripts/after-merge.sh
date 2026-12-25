#!/bin/bash
# Deployer. After a squash merge: checks the PR is MERGED, goes to main, pulls,
# deletes the branch here and on GitHub. Optional arg: new branch name.
set -euo pipefail
main() {
  cd "$(dirname "$0")/.."
  local B; B=$(git branch --show-current)
  [ -z "$(git status --porcelain)" ] || { echo "UNCOMMITTED CHANGES, stopped"; exit 1; }
  if [ "$B" != main ]; then
    local S; S=$(gh pr view "$B" --json state -q .state 2>/dev/null || echo NONE)
    [ "$S" = MERGED ] || { echo "PR for $B is $S, not MERGED. Stopped."; exit 1; }
  fi
  git switch -q main && git pull -q && git log --oneline -1
  if [ "$B" != main ]; then
    git branch -D "$B"
    if git ls-remote --exit-code origin "$B" >/dev/null 2>&1; then git push -q origin --delete "$B"; fi
  fi
  git fetch -q --prune
  if [ -n "${1:-}" ]; then git switch -c "$1"; fi
  git branch --show-current
}
main "$@"; exit
