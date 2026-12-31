#!/usr/bin/env bash
set -euo pipefail

: "${DEPLOYMENT_VALUES:?Setup did not supply Helm deployment values}"
scripts=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
url=https://github.com/opensearch-project/opensearch-migrations/releases/download/3.4.2
chart="$tmp/migration-assistant-3.4.2.tgz"
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 2 \
  "$url/migration-assistant-3.4.2.tgz" --output "$chart"
echo "c3143555bd050a1ff30b9846f0a9de045d66c196a827cae682644ec56723cced  $chart" | sha256sum -c -
tar -xzf "$chart" -C "$tmp"
chart_dir="$tmp/migration-assistant"
# In 3.4.2 the collector emits QUALIFIER as bare YAML. Preserve all 16 lease digits as a Kubernetes string.
collector="$chart_dir/templates/resources/otel/simpleCollectorAsIndependentDaemonset.yaml"
sed 's/value: {{ [.]Values[.]stageName }}/value: {{ .Values.stageName | quote }}/' "$collector" > "$tmp/collector.yaml"
mv "$tmp/collector.yaml" "$collector"

values="$chart_dir/valuesEks.yaml"
if jq -e '.metrics.cloudWatch.enabled' <<< "$DEPLOYMENT_VALUES" >/dev/null; then
  sed '/^      awsemf\/[^:]*:$/a\
        log_group_name: /ci-fleet/migration-metrics\
        log_stream_name: workloads
' "$chart_dir/valuesEks.yaml" > "$tmp/valuesEks.yaml"
  values="$tmp/valuesEks.yaml"
fi
printf '%s\n' "$DEPLOYMENT_VALUES" > "$tmp/deployment-values.json"
bash "$scripts/install-migration-assistant-chart.sh" "$chart_dir" -f "$values" -f "$scripts/values.yaml" -f "$tmp/deployment-values.json"
