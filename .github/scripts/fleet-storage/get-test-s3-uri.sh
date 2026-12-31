#!/usr/bin/env bash
set -euo pipefail
# IDs are used in Kubernetes names, S3 keys and run logs.
if ! [[ "$FLEET_TEST_ID" =~ ^[a-z0-9][a-z0-9-]{0,30}$ && "$FLEET_TEST_ID" != *- ]]; then
  echo "Invalid fleet test ID" >&2
  exit 1
fi
bucket=$(bash "$(dirname "$0")/get-lease-bucket-name.sh")
printf 's3://%s/tests/%s/\n' "$bucket" "$FLEET_TEST_ID"
