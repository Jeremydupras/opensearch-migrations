#!/usr/bin/env bash
set -euo pipefail
helm uninstall backfill-0001 -n ma --ignore-not-found --wait --timeout 10m
kubectl delete configmap -n ma --ignore-not-found \
  source-elasticsearch-7-10-backfill-0001-migration-config \
  target-opensearch-2-19-backfill-0001-migration-config fleet-backfill-0001-storage
