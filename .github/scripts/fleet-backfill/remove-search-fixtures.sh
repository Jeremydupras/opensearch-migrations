#!/usr/bin/env bash
set -euo pipefail

helm uninstall "${FLEET_TEST_ID:?Missing test ID}" -n ma --ignore-not-found --wait --timeout 10m
kubectl delete configmap -n ma --ignore-not-found \
  "source-$FLEET_TEST_ID-migration-config" \
  "target-$FLEET_TEST_ID-migration-config" \
  "fleet-$FLEET_TEST_ID-transform-images" fleet-suite-runner
