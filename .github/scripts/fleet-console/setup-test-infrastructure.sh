#!/usr/bin/env bash
set -euo pipefail
if [[ ! "$ACCOUNT_ID" =~ ^[0-9]{12}$ || ! "$LEASE_ID" =~ ^L[0-9]{16}$ || "$AWS_REGION" != us-east-1 ]]; then
  echo "::error::Invalid Create-VPC lease or region"
  exit 1
fi
caller=$(aws sts get-caller-identity --query Arn --output text)
[[ "$caller" == "arn:aws:sts::${ACCOUNT_ID}:assumed-role/ci-GHA-CFN-provision/${LEASE_ID}-provision-"* ]] || { echo "::error::Unexpected provision session for this lease"; exit 1; }

scripts=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export KUBECONFIG="$tmp/kubeconfig" DOCKER_CONFIG="$tmp/docker"
stage=${LEASE_ID#L}
cluster="migration-eks-cluster-$stage-$AWS_REGION"
stack="MA-ekscvpc-${LEASE_ID}-$AWS_REGION"

url=https://github.com/opensearch-project/opensearch-migrations/releases/download/3.4.2
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  --retry 2 "$url/Migration-Assistant-Infra-Create-VPC-eks.template.json" --output "$tmp/create-vpc.json"
echo "c86e9921534c8b3950a2180b5d6d18a775abca31893968604b3d0826fc7d8dc4  $tmp/create-vpc.json" | sha256sum -c -
if [[ "$CONSOLE" == true ]]; then
  node "$scripts/prepare-template.cjs" "$tmp/create-vpc.json" "${LEASE_STORAGE:-false}"
fi
deploy_args=(
  --region "$AWS_REGION"
  --template-file "$tmp/create-vpc.json"
  --parameter-overrides "Stage=$stage" AvailabilityZoneCount=3
  --tags "fleet-lease-id=${LEASE_ID}" "fleet-stage=${LEASE_ID#L}"
  --capabilities CAPABILITY_IAM CAPABILITY_NAMED_IAM
)
if [[ "$EXECUTE_CHANGE_SET" == true ]]; then
  python3 "$scripts/stack_progress.py" deploy "$stack" "${deploy_args[@]}"
else
  aws cloudformation deploy --stack-name "$stack" "${deploy_args[@]}" --no-execute-changeset
  echo "Created the change set for $stack (plan only)."
fi

if [[ "$EXECUTE_CHANGE_SET" != true ]]; then exit 0; fi
if [[ "${LEASE_STORAGE:-false}" == true ]]; then bash "$scripts/../fleet-storage/create-bucket.sh"; fi
if [[ "$CONSOLE" != true ]]; then exit 0; fi

installer=$(bash "$scripts/connect-lease-cluster.sh" setup)

[[ "$CACHE_REGISTRY" =~ ^[0-9]{12}\.dkr\.ecr\.us-east-1\.amazonaws\.com$ ]] || { echo "::error::Unexpected ECR cache registry"; exit 1; }
mkdir -m 700 "$DOCKER_CONFIG"
repo="$CACHE_REGISTRY/ecr-public/opensearchproject/opensearch-migrations-console"
digest=sha256:ff0892bcbf357cec21e9b862842e1dd8c92fb51f9565a2fd6e19ed6811357605
aws ecr get-login-password | docker login --username AWS --password-stdin "$CACHE_REGISTRY" >/dev/null
# Pull by tag to populate the cache, then give Kubernetes the immutable multi-architecture image.
aws_auth="$DOCKER_CONFIG/config.json"
skopeo inspect --authfile "$aws_auth" --retry-times 3 --raw "docker://$repo:3.4.2" > "$tmp/manifest"
echo "${digest#sha256:}  $tmp/manifest" | sha256sum -c -

# Configure the lease's test identity before any Migration Assistant workloads exist.
kubectl create namespace ma --dry-run=client -o yaml | kubectl apply -f -
runtime_user="arn:aws:sts::${ACCOUNT_ID}:assumed-role/ci-runtime/${LEASE_ID}-runtime-test"
# Only the exact adapter from the trusted provision checkout may run inside the console.
python3 - "$scripts" "$runtime_user" "${BACKFILL:-false}" "${CDC:-false}" > "$tmp/access.yaml" <<'PYTHON'
import json
import sys
from pathlib import Path

scripts, user, backfill, cdc = sys.argv[1:]
root = Path(scripts)
policy = (root / "access.yaml").read_text()
adapter = (root.parent / "fleet-backfill/run-case.py").read_text().rstrip("\n")
print(policy.replace("RUNTIME_USER", user).replace("BACKFILL_ENABLED", backfill).replace("CDC_ENABLED", cdc)
      .replace("FLEET_TEST_ADAPTER", json.dumps(adapter)))
PYTHON
kubectl apply -f "$tmp/access.yaml"
policy=validatingadmissionpolicy/fleet-console-version
if [[ "${LEASE_STORAGE:-false}" == true ]]; then
  kubectl create serviceaccount fleet-test-storage -n ma --dry-run=client -o yaml | kubectl apply -f -
fi
fixture_ids=()
if [[ "${BACKFILL:-false}" == true ]]; then fixture_ids+=(backfill-0001); fi
if [[ "${CDC:-false}" == true ]]; then fixture_ids+=(cdc-0040); fi
if (( ${#fixture_ids[@]} )); then
  helm dependency build deployment/k8s/charts/aggregates/testClusters
  for id in "${fixture_ids[@]}"; do
    FLEET_TEST_ID="$id" bash "$scripts/../fleet-backfill/setup.sh"
  done
fi
generation=$(kubectl get "$policy" -o jsonpath='{.metadata.generation}')
kubectl wait "--for=jsonpath={.status.observedGeneration}=$generation" "$policy" --timeout=60s
kubectl get "$policy" -o json |
  jq -e '.status.observedGeneration == .metadata.generation and ((.status.typeChecking.expressionWarnings // []) | length == 0)' >/dev/null
# Grant access only after the admission policy and its binding are present.
kubectl create rolebinding fleet-console-version -n ma --role=fleet-console-version --user="$runtime_user" \
  --dry-run=client -o yaml | kubectl apply -f -

# Hand the installation test the chart and values it will use on the prepared cluster.
install_files="$RUNNER_TEMP/ma-install"
mkdir "$install_files"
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

helm package "$chart_dir" --destination "$install_files"
# The fleet owns the metrics destination. Each app metric carries the lease's stage as its qualifier.
metrics=false
if (( ${#fixture_ids[@]} )); then
  metrics=true
  sed '/^      awsemf\/[^:]*:$/a\
        log_group_name: /ci-fleet/migration-metrics\
        log_stream_name: workloads
' "$chart_dir/valuesEks.yaml" > "$install_files/valuesEks.yaml"
else
  cp "$chart_dir/valuesEks.yaml" "$install_files/valuesEks.yaml"
fi
jq -n --arg stage "$stage" --arg region "$AWS_REGION" --arg account "$ACCOUNT_ID" --arg cluster "$cluster" \
  --argjson metrics "$metrics" \
  --arg repository "$repo" --arg tag "3.4.2@$digest" '
  {repository: $repository, tag: $tag} as $image |
  {stageName: $stage, metrics: {cloudWatch: {enabled: $metrics}}, aws: {region: $region, account: $account, eksClusterName: $cluster},
   images: {migrationConsole: $image, installer: $image}}' > "$install_files/deployment-values.json"

# The next runner requests a fresh session for this lease.
{
  echo "cluster=$cluster"
  echo "installer=$installer"
} >> "$GITHUB_OUTPUT"
echo "Test infrastructure is ready. The user installation can begin."
