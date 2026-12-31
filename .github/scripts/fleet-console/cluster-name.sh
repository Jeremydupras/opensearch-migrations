#!/usr/bin/env bash
set -euo pipefail
[[ "$LEASE_ID" =~ ^L[0-9]{16}$ && "$AWS_REGION" == us-east-1 ]] || exit 1
cluster="migration-eks-cluster-${LEASE_ID#L}-$AWS_REGION"
if [[ "${FLEET_LAYOUT:-single}" == single ]]; then echo "$cluster"; exit 0; fi
[[ "$FLEET_LAYOUT" == parallel ]] || exit 1
case "${FLEET_TEST_ID:-create-vpc}" in
  create-vpc) echo "$cluster" ;;
  backfill-0001) echo "$cluster-2" ;;
  cdc-0040) echo "$cluster-3" ;;
  *) echo "Unknown fleet test: $FLEET_TEST_ID" >&2; exit 1 ;;
esac
