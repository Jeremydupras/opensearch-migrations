#!/usr/bin/env bash
set -euo pipefail

# Run Jenkins case 0001 in the installed release. The admission policy permits this exact argv.
console=(kubectl exec -n ma migration-console-0 -c console --)
adapter=$(cat "$(dirname "$0")/run-case.py")
"${console[@]}" /.venv/bin/python -c "$adapter" "$FLEET_TEST_ID" /root/lib/integ_test/integ_test/ma_workflow_test.py \
  --test_ids=0001 --source_version=ES_7.10 --target_version=OS_2.19 --reuse_clusters \
  --unique_id=fleet-0001 -s
# pytest can exit successfully when its version filter skips a case.
"${console[@]}" cat /root/lib/integ_test/results/fleet-0001/test_report.json | jq -e '
  .summary.expected == 1 and .summary.passed == 1 and .summary.failed == 0 and
  [.tests[] | [.name, .result]] == [["Test0001SingleDocumentBackfill", "passed"]]
' >/dev/null
echo "Jenkins 0001 passed. Migration Assistant backfilled the source document into OpenSearch."
