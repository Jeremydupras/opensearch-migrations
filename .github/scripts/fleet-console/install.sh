#!/usr/bin/env bash
set -euo pipefail
if [[ ! "$ACCOUNT_ID" =~ ^[0-9]{12}$ || ! "$LEASE_ID" =~ ^L[0-9]{16}$ || "$AWS_REGION" != us-east-1 ]]; then
  echo "::error::Invalid Create-VPC lease or region"
  exit 1
fi
[[ "$CACHE_REGISTRY" =~ ^[0-9]{12}\.dkr\.ecr\.us-east-1\.amazonaws\.com$ ]] || { echo "::error::Unexpected fleet account, role or registry"; exit 1; }
caller=$(aws sts get-caller-identity --query Arn --output text)
[[ "$caller" == "arn:aws:sts::${ACCOUNT_ID}:assumed-role/ci-GHA-CFN-provision/${LEASE_ID}-provision-"* ]] || { echo "::error::Unexpected fleet account, role or registry"; exit 1; }

scripts=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export KUBECONFIG="$tmp/kubeconfig" DOCKER_CONFIG="$tmp/docker"
mkdir -m 700 "$DOCKER_CONFIG"
stage=${LEASE_ID#L}
cluster="migration-eks-cluster-$stage-$AWS_REGION"
stack="MA-ekscvpc-${LEASE_ID}-$AWS_REGION"
installer=$(aws cloudformation describe-stacks --stack-name "$stack" --output json |
  jq -er --arg stack "$stack" --arg lease "$LEASE_ID" '
    .Stacks | select(length == 1) | .[0] | select(.StackName == $stack and .StackStatus == "CREATE_COMPLETE"
      and any(.Tags[]; .Key == "fleet-lease-id" and .Value == $lease)) |
    .Outputs[] | select(.OutputKey == "FleetConsoleInstallerArn") | .OutputValue')
[[ "$installer" == "arn:aws:iam::${ACCOUNT_ID}:role/${stack:0:25}-EKSInfraMigrationsEKSClus-"???????????? ]] || { echo "::error::Unexpected fleet account, role or registry"; exit 1; }
aws eks update-kubeconfig --name "$cluster" --alias "$cluster" --role-arn "$installer"
# Establish cleanup access before Helm can create workloads or persistent claims.
cleanup_user="arn:aws:sts::${ACCOUNT_ID}:assumed-role/ci-GHA-CFN-cleanup/${LEASE_ID}-cleanup-test"
kubectl create namespace ma --dry-run=client -o yaml | kubectl apply -f -
sed "s|CLEANUP_USER|$cleanup_user|g" "$scripts/cleanup-access.yaml" | kubectl apply -f -
chart="$tmp/migration-assistant-3.4.2.tgz"
url=https://github.com/opensearch-project/opensearch-migrations/releases/download/3.4.2
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 2 \
  "$url/migration-assistant-3.4.2.tgz" --output "$chart"
echo "c3143555bd050a1ff30b9846f0a9de045d66c196a827cae682644ec56723cced  $chart" | sha256sum --check
tar -xzf "$chart" -C "$tmp"
chart_dir="$tmp/migration-assistant"
# In 3.4.2 the collector emits QUALIFIER as bare YAML. Preserve all 16 lease digits as a Kubernetes string.
collector="$chart_dir/templates/resources/otel/simpleCollectorAsIndependentDaemonset.yaml"
sed 's/value: {{ [.]Values[.]stageName }}/value: {{ .Values.stageName | quote }}/' "$collector" > "$tmp/collector.yaml"
mv "$tmp/collector.yaml" "$collector"

repo="$CACHE_REGISTRY/ecr-public/opensearchproject/opensearch-migrations-console"
digest=sha256:ff0892bcbf357cec21e9b862842e1dd8c92fb51f9565a2fd6e19ed6811357605
aws ecr get-login-password | docker login --username AWS --password-stdin "$CACHE_REGISTRY" >/dev/null
# Pull by tag to populate the cache, then give Kubernetes the immutable multi-architecture image.
aws_auth="$DOCKER_CONFIG/config.json"
skopeo inspect --authfile "$aws_auth" --retry-times 3 --raw "docker://$repo:3.4.2" > "$tmp/manifest"
echo "${digest#sha256:}  $tmp/manifest" | sha256sum --check
helm upgrade --install ma "$chart_dir" --namespace ma --create-namespace --timeout 25m \
  -f "$chart_dir/valuesEks.yaml" -f "$scripts/values.yaml" \
  --set-string "stageName=$stage,aws.region=$AWS_REGION,aws.account=$ACCOUNT_ID,aws.eksClusterName=$cluster" \
  --set-string "images.migrationConsole.repository=$repo,images.installer.repository=$repo" \
  --set-string "images.migrationConsole.tag=3.4.2@$digest,images.installer.tag=3.4.2@$digest"

runtime_user="arn:aws:sts::${ACCOUNT_ID}:assumed-role/ci-runtime/${LEASE_ID}-runtime-test"
sed "s|RUNTIME_USER|$runtime_user|g" "$scripts/access.yaml" > "$tmp/access.yaml"
kubectl apply -f "$tmp/access.yaml"
policy=validatingadmissionpolicy/fleet-console-version
generation=$(kubectl get "$policy" -o jsonpath='{.metadata.generation}')
kubectl wait "--for=jsonpath={.status.observedGeneration}=$generation" "$policy" --timeout=60s
kubectl get "$policy" -o json |
  jq -e '.status.observedGeneration == .metadata.generation and ((.status.typeChecking.expressionWarnings // []) | length == 0)' >/dev/null
# Grant access only after the admission policy and its binding are present.
kubectl create rolebinding fleet-console-version -n ma --role=fleet-console-version --user="$runtime_user" \
  --dry-run=client -o yaml | kubectl apply -f -

# Provisioning hands runtime a ready console pod.
kubectl wait --namespace ma --for=condition=ready pod/migration-console-0 --timeout=600s
