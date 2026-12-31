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
export KUBECONFIG="${KUBECONFIG:-$tmp/kubeconfig}" DOCKER_CONFIG="$tmp/docker"
stage=${LEASE_ID#L}
cluster=$(bash "$scripts/../helpers/get-lease-resource-name.sh" cluster)

installer=$(bash "$scripts/../helpers/connect-lease-cluster.sh" setup)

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
python3 - "$scripts" "$runtime_user" "$FLEET_TEST_ID" "$CASE_IDS" > "$tmp/access.yaml" <<'PYTHON'
import hashlib
import json
import re
import sys
from pathlib import Path

scripts, user, suite, case_ids = sys.argv[1:]
root = Path(scripts)
policy = (root / "access.yaml").read_text()
tests = root.parents[1] / "fleet-tests"
approved = "false"
if case_ids:
    ids = case_ids.split(",")
    if not all(re.fullmatch(r"[0-9]{4}", value) for value in ids) or len(set(ids)) != len(ids):
        raise ValueError(f"Expected distinct four-digit Jenkins case IDs, got {case_ids!r}")
    loader = (tests / "load-suite-runner.py").read_text().rstrip("\n")
    digest = hashlib.sha256((tests / "run-jenkins-migration-test.py").read_bytes()).hexdigest()
    command = ["/.venv/bin/python", "-c", loader, suite, case_ids, digest]
    approved = "object.command == " + json.dumps(command)
elif suite != "create-vpc":
    raise ValueError(f"No Jenkins cases configured for {suite}")
print(policy.replace("RUNTIME_USER", user).replace("APPROVED_MIGRATION_COMMAND", approved))
PYTHON
if [[ -n "$CASE_IDS" ]]; then
  kubectl create configmap fleet-suite-runner -n ma --dry-run=client -o json \
    --from-file="runner.py=$scripts/../../fleet-tests/run-jenkins-migration-test.py" |
    jq '.immutable = true' | kubectl apply -f -
fi
kubectl apply -f "$tmp/access.yaml"
policy=validatingadmissionpolicy/fleet-console-version
if [[ "${LEASE_STORAGE:-false}" == true ]]; then
  kubectl create serviceaccount fleet-test-storage -n ma --dry-run=client -o yaml | kubectl apply -f -
  prefix=$(bash "$scripts/../../fleet-storage/get-test-s3-uri.sh")
  bucket=$(bash "$scripts/../../fleet-storage/get-lease-bucket-name.sh")
  key_prefix=${prefix#"s3://$bucket/"}
  kubectl create configmap "fleet-$FLEET_TEST_ID-storage" -n ma --dry-run=client -o yaml \
    --from-literal=BUCKET_URI="${prefix%/}" --from-literal=BUCKET_NAME="$bucket" \
    --from-literal=USE_LOCAL_STACK=false --from-literal=ENDPOINT="" --from-literal=ENDPOINT_HTTP="" \
    --from-literal=AWS_REGION="$AWS_REGION" --from-literal=SNAPSHOT_ROLE_ARN="" |
    kubectl label --local -f - workflows.argoproj.io/configmap-type=Parameter -o yaml | kubectl apply -f -
  # Argo looks up the workflow namespace's default repository before the controller default.
  kubectl apply -f - <<YAML
apiVersion: v1
kind: ConfigMap
metadata:
  name: artifact-repositories
  namespace: ma
  annotations:
    workflows.argoproj.io/default-artifact-repository: lease
data:
  lease: |
    archiveLogs: false
    s3:
      bucket: $bucket
      region: $AWS_REGION
      endpoint: s3.$AWS_REGION.amazonaws.com
      useSDKCreds: true
      keyFormat: "${key_prefix}argo-artifacts/{{workflow.name}}/{{pod.name}}"
YAML
  echo "Test storage is ready at $prefix. Argo workflow outputs will use ${prefix}argo-artifacts/."
fi
if [[ "$SEARCH_FIXTURES" == true ]]; then
  helm dependency build deployment/k8s/charts/aggregates/testClusters
  bash "$scripts/../../fleet-backfill/install-search-fixtures.sh"
fi
if [[ ",$CASE_IDS," == *,0042,* ]]; then
  bash "$scripts/publish-transform-fixtures.sh"
fi
generation=$(kubectl get "$policy" -o jsonpath='{.metadata.generation}')
kubectl wait "--for=jsonpath={.status.observedGeneration}=$generation" "$policy" --timeout=60s
kubectl get "$policy" -o json |
  jq -e '.status.observedGeneration == .metadata.generation and ((.status.typeChecking.expressionWarnings // []) | length == 0)' >/dev/null
# Grant access only after the admission policy and its binding are present.
kubectl create rolebinding fleet-console-version -n ma --role=fleet-console-version --user="$runtime_user" \
  --dry-run=client -o yaml | kubectl apply -f -

metrics=false
if [[ -n "$CASE_IDS" ]]; then
  metrics=true
  stage="${stage}-$FLEET_TEST_ID"
fi
deployment_values=$(jq -cn --arg stage "$stage" --arg region "$AWS_REGION" --arg account "$ACCOUNT_ID" --arg cluster "$cluster" \
  --argjson metrics "$metrics" \
  --arg repository "$repo" --arg tag "3.4.2@$digest" '
  {repository: $repository, tag: $tag} as $image |
  {stageName: $stage, metrics: {cloudWatch: {enabled: $metrics}}, aws: {region: $region, account: $account, eksClusterName: $cluster},
   images: {migrationConsole: $image, installer: $image}}')

# The next runner requests a fresh session for this lease.
{
  echo "cluster=$cluster"
  echo "installer=$installer"
  echo "deployment_values=$deployment_values"
} >> "$GITHUB_OUTPUT"
echo "Test infrastructure is ready. The user installation can begin."
