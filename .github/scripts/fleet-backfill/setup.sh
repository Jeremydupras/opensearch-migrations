#!/usr/bin/env bash
set -euo pipefail
bucket="migrations-default-${ACCOUNT_ID}-${LEASE_ID#L}-$AWS_REGION"
echo "Preparing the lease snapshot bucket and private search clusters for Jenkins 0001."
# us-east-1 takes no LocationConstraint. Avoid re-creating an existing owned bucket on a retry.
if ! result=$(aws s3api list-objects-v2 --bucket "$bucket" --expected-bucket-owner "$ACCOUNT_ID" --max-keys 1 --no-paginate 2>&1); then
  if [[ "$result" != *"(NoSuchBucket)"* ]]; then echo "$result" >&2; exit 1; fi
  aws s3api create-bucket --bucket "$bucket" >/dev/null
fi
aws s3api put-bucket-tagging --bucket "$bucket" --expected-bucket-owner "$ACCOUNT_ID" \
  --tagging "TagSet=[{Key=fleet-lease-id,Value=$LEASE_ID}]"

kubectl create serviceaccount fleet-backfill-source -n ma --dry-run=client -o yaml | kubectl apply -f -
chart=deployment/k8s/charts/aggregates/testClusters
helm dependency build "$chart"
helm upgrade --install fleet-backfill "$chart" -n ma --wait --timeout 15m \
  -f "$chart/valuesEks.yaml" -f "$chart/valuesEksNoAuth.yaml" \
  -f .github/scripts/fleet-backfill/fixtures.yaml
kubectl create configmap source-elasticsearch-7-10-migration-config -n ma --dry-run=client -o yaml \
  --from-literal='cluster-config={"endpoint":"http://elasticsearch-master-headless:9200","no_auth":null,"allow_insecure":true,"version":"ES_7.10"}' | kubectl apply -f -
kubectl create configmap target-opensearch-2-19-migration-config -n ma --dry-run=client -o yaml \
  --from-literal='cluster-config={"endpoint":"http://opensearch-cluster-master-headless:9200","no_auth":null,"allow_insecure":true,"version":"OS_2.19"}' | kubectl apply -f -
echo "Elasticsearch 7.10.2, OpenSearch 2.19.1 and the real S3 snapshot bucket are ready."
