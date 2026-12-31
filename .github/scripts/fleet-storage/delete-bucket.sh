#!/usr/bin/env bash
set -euo pipefail
bucket=$(bash "$(dirname "$0")/get-lease-bucket-name.sh")
args=(--bucket "$bucket" --expected-bucket-owner "$ACCOUNT_ID")
echo "Deleting the empty infrastructure bucket $bucket."
if ! uploads=$(aws s3api list-multipart-uploads "${args[@]}" --max-uploads 1 --no-paginate --output json 2>&1); then
  if [[ "$uploads" == *"(NoSuchBucket)"* ]]; then exit 0; fi
  echo "$uploads" >&2
  exit 1
fi
if ! jq -e '(.Uploads | length) == 0' <<<"$uploads" >/dev/null; then
  echo "::error::An unfinished upload remains in $bucket"
  exit 1
fi
# S3 rejects DeleteBucket if any objects remain. Preserve that result for the reaper.
aws s3api delete-bucket "${args[@]}"
