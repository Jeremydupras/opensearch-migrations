#!/usr/bin/env bash
set -euo pipefail

# Admission permits only the trusted adapter and the selected test ID.
adapter=$(cat "$(dirname "$0")/run-jenkins-migration-test.py")
kubectl exec -n ma migration-console-0 -c console -- /.venv/bin/python -c "$adapter" "$FLEET_TEST_ID"
