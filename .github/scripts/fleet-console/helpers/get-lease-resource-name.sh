#!/usr/bin/env bash
set -euo pipefail
[[ "$LEASE_ID" =~ ^L[0-9]{16}$ && "$AWS_REGION" == us-east-1 ]] || exit 1
slot=1
case "${FLEET_LAYOUT:-single}/${FLEET_TEST_ID:-create-vpc}" in
  single/*|parallel/create-vpc) ;;
  parallel/backfill-0001) slot=2 ;;
  parallel/cdc-0040) slot=3 ;;
  *) echo "Unknown fleet deployment layout or test ID" >&2; exit 1 ;;
esac
cluster=cluster
bucket=default
suffix=''
if [[ $slot != 1 ]]; then
  cluster=slot00$slot
  bucket=$cluster
  suffix=-$slot
fi
case "${1:?Expected a resource name}" in
  slot) echo "$slot" ;;
  stack) echo "MA-ekscvpc-${LEASE_ID}-$AWS_REGION$suffix" ;;
  cluster) echo "migration-eks-$cluster-${LEASE_ID#L}-$AWS_REGION" ;;
  bucket)
    [[ "$ACCOUNT_ID" =~ ^[0-9]{12}$ ]] || exit 1
    echo "migrations-$bucket-$ACCOUNT_ID-${LEASE_ID#L}-$AWS_REGION" ;;
  *) exit 1 ;;
esac
