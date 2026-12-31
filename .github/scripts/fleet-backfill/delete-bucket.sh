#!/usr/bin/env bash
set -euo pipefail
bucket="migrations-default-${ACCOUNT_ID}-${LEASE_ID#L}-$AWS_REGION"
args=(--bucket "$bucket" --expected-bucket-owner "$ACCOUNT_ID")
echo "Emptying and deleting the snapshot bucket $bucket."
if ! objects=$(aws s3api list-objects-v2 "${args[@]}" --no-paginate --output json 2>&1); then
  if [[ "$objects" == *"(NoSuchBucket)"* ]]; then exit 0; fi
  echo "$objects" >&2
  exit 1
fi
while [[ $(jq '.Contents | length' <<<"$objects") -gt 0 ]]; do
  keys=$(jq -c '{Objects: [.Contents[] | {Key}], Quiet: true}' <<<"$objects")
  aws s3api delete-objects "${args[@]}" --delete "$keys" | jq -e '(.Errors | length) == 0' >/dev/null
  objects=$(aws s3api list-objects-v2 "${args[@]}" --no-paginate --output json)
done
while true; do
  uploads=$(aws s3api list-multipart-uploads "${args[@]}" --no-paginate --output json)
  if [[ $(jq '.Uploads | length' <<<"$uploads") == 0 ]]; then break; fi
  while IFS= read -r upload; do
    aws s3api abort-multipart-upload "${args[@]}" --key "$(jq -r .Key <<<"$upload")" --upload-id "$(jq -r .UploadId <<<"$upload")"
  done < <(jq -c '.Uploads[]' <<<"$uploads")
done
aws s3api delete-bucket "${args[@]}"
