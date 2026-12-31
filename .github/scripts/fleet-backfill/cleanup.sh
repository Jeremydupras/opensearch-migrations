#!/usr/bin/env bash
set -euo pipefail

helm uninstall "${FLEET_TEST_ID:?Missing test ID}" -n ma --ignore-not-found --wait --timeout 10m
kubectl delete configmap -n ma --ignore-not-found \
  "source-elasticsearch-7-10-$FLEET_TEST_ID-migration-config" \
  "target-opensearch-2-19-$FLEET_TEST_ID-migration-config" "fleet-$FLEET_TEST_ID-storage"
