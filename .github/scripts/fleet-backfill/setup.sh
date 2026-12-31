#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
chart=deployment/k8s/charts/aggregates/testClusters
echo "Preparing the source and target search clusters for $FLEET_TEST_ID."
helm upgrade --install "$FLEET_TEST_ID" "$chart" -n ma --wait --timeout 15m \
  -f "$chart/valuesEks.yaml" -f "$chart/valuesEksNoAuth.yaml" \
  -f <(sed "s/FLEET_TEST_ID/$FLEET_TEST_ID/g" "$scripts/fixtures.yaml") \
  -f "$RUNNER_TEMP/search-cluster-values.json"
kubectl apply -f "$RUNNER_TEMP/search-cluster-configmaps.json"
echo "$FLEET_TEST_ID search fixtures are ready."
