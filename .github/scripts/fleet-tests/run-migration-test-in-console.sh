#!/usr/bin/env bash
set -euo pipefail

# Admission permits only the trusted adapter and this cluster's configured suite and cases.
scripts=$(dirname "$0")
loader=$(cat "$scripts/load-suite-runner.py")
digest=$(sha256sum "$scripts/run-jenkins-migration-test.py")
digest=${digest%% *}
kubectl exec -n ma migration-console-0 -c console -- /.venv/bin/python -c "$loader" "$FLEET_TEST_ID" "$CASE_IDS" "$digest"
