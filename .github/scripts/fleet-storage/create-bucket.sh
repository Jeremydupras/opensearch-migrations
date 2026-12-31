#!/usr/bin/env bash
set -euo pipefail
bucket=$(bash "$(dirname "$0")/get-lease-bucket-name.sh")
echo "Preparing S3 bucket $bucket for the lease."
# us-east-1 takes no LocationConstraint. Avoid re-creating an existing owned bucket on a retry.
if ! result=$(aws s3api list-objects-v2 --bucket "$bucket" --expected-bucket-owner "$ACCOUNT_ID" --max-keys 1 --no-paginate 2>&1); then
  if [[ "$result" != *"(NoSuchBucket)"* ]]; then echo "$result" >&2; exit 1; fi
  aws s3api create-bucket --bucket "$bucket" >/dev/null
fi
aws s3api put-bucket-tagging --bucket "$bucket" --expected-bucket-owner "$ACCOUNT_ID" \
  --tagging "TagSet=[{Key=fleet-lease-id,Value=$LEASE_ID}]"
