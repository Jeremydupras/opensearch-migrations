#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
prefix=$(bash "$scripts/../fleet-storage/test-path.sh")
bucket=$(bash "$scripts/../fleet-storage/bucket-name.sh")
chart=deployment/k8s/charts/aggregates/testClusters
echo "Preparing the source and target search clusters for $FLEET_TEST_ID."
helm upgrade --install "$FLEET_TEST_ID" "$chart" -n ma --wait --timeout 15m \
  -f "$chart/valuesEks.yaml" -f "$chart/valuesEksNoAuth.yaml" \
  -f <(sed "s/FLEET_TEST_ID/$FLEET_TEST_ID/g" "$scripts/fixtures.yaml")

create_cluster_config() {
  local prefix=$1 service=$2 version=$3 config
  config=$(jq -cn --arg url "http://$FLEET_TEST_ID-$service-master-headless:9200" --arg version "$version" \
    '{endpoint:$url, no_auth:null, allow_insecure:true, version:$version}')
  kubectl create configmap "$prefix-$FLEET_TEST_ID-migration-config" -n ma --dry-run=client -o yaml \
    --from-literal=cluster-config="$config" | kubectl apply -f -
}
create_cluster_config source-elasticsearch-7-10 source ES_7.10
create_cluster_config target-opensearch-2-19 target OS_2.19
kubectl create configmap "fleet-$FLEET_TEST_ID-storage" -n ma --dry-run=client -o yaml \
  --from-literal=BUCKET_URI="${prefix%/}" --from-literal=BUCKET_NAME="$bucket" \
  --from-literal=ENDPOINT="" --from-literal=AWS_REGION="$AWS_REGION" --from-literal=SNAPSHOT_ROLE_ARN="" |
  kubectl label --local -f - workflows.argoproj.io/configmap-type=Parameter -o yaml | kubectl apply -f -
echo "$FLEET_TEST_ID fixtures are ready. Migration data uses $prefix."
