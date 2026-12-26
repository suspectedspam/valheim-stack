#!/bin/bash
# Deployer or CI. Runs every local check, then counts cdk diff changes per stack.
# Usage: check.sh [--no-diff]
set -uo pipefail
main() {
  cd "$(dirname "$0")/.."
  local F=0 f s
  if npx tsc --noEmit; then echo "OK tsc"; else echo "FAIL tsc"; F=1; fi
  if npx jest --silent; then echo "OK jest"; else echo "FAIL jest"; F=1; fi
  for f in scripts/*.sh; do bash -n "$f" || { echo "FAIL bash -n $f"; F=1; }; done
  if python3 -c 'import ast,sys; [ast.parse(open(p).read(), p) for p in sys.argv[1:]]' lambda/lambda_function.py lambda-monitor/monitor.py; then echo "OK python syntax"; else echo "FAIL python syntax"; F=1; fi
  if [ "${1:-}" != --no-diff ]; then
    for s in ValheimStack ValheimMonitorStack ValheimDataStack ValheimAmiStack; do echo "DIFF $s $(npx cdk diff $s 2>&1 | grep -cE '^\[[-+~]\]')"; done
  fi
  if [ $F = 0 ]; then echo CHECK_OK; else echo CHECK_FAILED; exit 1; fi
}
main "$@"; exit
