#!/usr/bin/env bash
set -euo pipefail
echo "Preparing the private search clusters for Jenkins 0001."
chart=deployment/k8s/charts/aggregates/testClusters
helm dependency build "$chart"
helm upgrade --install backfill-0001 "$chart" -n ma --wait --timeout 15m \
  -f "$chart/valuesEks.yaml" -f "$chart/valuesEksNoAuth.yaml" \
  -f .github/scripts/fleet-backfill/fixtures.yaml
kubectl create configmap source-elasticsearch-7-10-backfill-0001-migration-config -n ma --dry-run=client -o yaml \
  --from-literal='cluster-config={"endpoint":"http://backfill-0001-source-master-headless:9200","no_auth":null,"allow_insecure":true,"version":"ES_7.10"}' | kubectl apply -f -
kubectl create configmap target-opensearch-2-19-backfill-0001-migration-config -n ma --dry-run=client -o yaml \
  --from-literal='cluster-config={"endpoint":"http://backfill-0001-target-master-headless:9200","no_auth":null,"allow_insecure":true,"version":"OS_2.19"}' | kubectl apply -f -
prefix=$(FLEET_TEST_ID=backfill-0001 bash .github/scripts/fleet-storage/test-path.sh)
kubectl create configmap fleet-backfill-0001-storage -n ma --dry-run=client -o yaml \
  --from-literal=BUCKET_URI="${prefix%/}" --from-literal=ENDPOINT="" --from-literal=AWS_REGION="$AWS_REGION" \
  --from-literal=SNAPSHOT_ROLE_ARN="" | kubectl apply -f -
echo "Backfill snapshots use $prefix"
echo "Elasticsearch 7.10.2 and OpenSearch 2.19.1 are ready."
