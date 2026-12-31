#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
slot=$(bash "$scripts/../helpers/get-lease-resource-name.sh" slot)
[[ "$FLEET_TEST_ID" == cdc && "$slot" == 3 && "$ACCOUNT_ID" =~ ^[0-9]{12}$ ]]
registry="$ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com"
repository="$registry/migration-ecr$slot-${LEASE_ID#L}-$AWS_REGION"
tmp=$(mktemp -d)
builder=''
cleanup() {
  if [[ -n "$builder" ]]; then docker buildx rm "$builder" >/dev/null || true; fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
export DOCKER_CONFIG="$tmp/docker"
mkdir -m 700 "$DOCKER_CONFIG"
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$registry" >/dev/null
builder=$(docker buildx create --driver docker-container)
images=()
for bank in basic sequence context; do
  echo "Building the $bank transform image for case 0042."
  metadata="$tmp/$bank.json"
  docker buildx build --builder "$builder" --platform linux/amd64,linux/arm64 --provenance=false --push \
    -f deployment/k8s/Dockerfile.transforms -t "$repository:transforms-$bank" --metadata-file "$metadata" \
    "migrationConsole/lib/integ_test/integ_test/transform_assets/mountable/$bank"
  digest=$(jq -er '.["containerimage.digest"] | select(test("^sha256:[0-9a-f]{64}$"))' "$metadata")
  images+=(--from-literal="$bank=$repository@$digest")
  echo "Published $bank at $repository@$digest."
done
kubectl create configmap "fleet-$FLEET_TEST_ID-transform-images" -n ma "${images[@]}" --dry-run=client -o yaml | kubectl apply -f -
