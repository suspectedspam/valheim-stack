#!/bin/bash
# After a squash merge: back to main, pull, delete the old branch. Optional arg: new branch name.
set -euo pipefail
cd "$(dirname "$0")/.."
B=$(git branch --show-current)
[ -z "$(git status --porcelain)" ] || { echo "UNCOMMITTED CHANGES, stopped"; exit 1; }
git switch -q main && git pull -q && git log --oneline -1
if [ "$B" != main ]; then git branch -D "$B"; fi
if [ -n "${1:-}" ]; then git switch -c "$1"; fi
git branch --show-current
