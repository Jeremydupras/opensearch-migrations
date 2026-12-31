#!/usr/bin/env bash
set -euo pipefail
mode=${1:?Expected delete or verify}
[[ "$mode" == delete || "$mode" == verify ]] || exit 2
bucket=$(bash "$(dirname "$0")/get-lease-bucket-name.sh")
args=(--bucket "$bucket" --expected-bucket-owner "$ACCOUNT_ID")
uri=$(bash "$(dirname "$0")/get-test-s3-uri.sh")
prefix=${uri#"s3://$bucket/"}
scope=("${args[@]}" --prefix "$prefix")
echo "Checking test data and unfinished uploads under $uri."
if ! objects=$(aws s3api list-objects-v2 "${scope[@]}" --max-keys 100 --no-paginate --output json 2>&1); then
  if [[ "$objects" == *"(NoSuchBucket)"* ]]; then exit 0; fi
  echo "$objects" >&2
  exit 1
fi
if [[ "$mode" == verify ]]; then
  uploads=$(aws s3api list-multipart-uploads "${scope[@]}" --max-uploads 1 --no-paginate --output json)
  if ! jq -e '.KeyCount == 0' <<<"$objects" >/dev/null || ! jq -e '(.Uploads | length) == 0' <<<"$uploads" >/dev/null; then
    echo "::error::Objects or uploads remain under $uri"
    exit 1
  fi
  echo "Verified the empty test prefix $uri."
  exit 0
fi
while [[ $(jq '.Contents | length' <<<"$objects") -gt 0 ]]; do
  keys=$(jq -c '{Objects: [.Contents[] | {Key}], Quiet: true}' <<<"$objects")
  # Querying Errors gives JSON null when a successful quiet delete has no entries.
  errors=$(aws s3api delete-objects "${args[@]}" --delete "$keys" --query Errors --output json)
  if ! jq -e '. == null or . == []' <<<"$errors" >/dev/null; then
    echo "::error::S3 could not delete all objects under $uri. Errors: $errors" >&2
    exit 1
  fi
  objects=$(aws s3api list-objects-v2 "${scope[@]}" --max-keys 100 --no-paginate --output json)
done
while true; do
  uploads=$(aws s3api list-multipart-uploads "${scope[@]}" --no-paginate --output json)
  if [[ $(jq '.Uploads | length' <<<"$uploads") == 0 ]]; then break; fi
  while IFS= read -r upload; do
    aws s3api abort-multipart-upload "${args[@]}" --key "$(jq -r .Key <<<"$upload")" --upload-id "$(jq -r .UploadId <<<"$upload")"
  done < <(jq -c '.Uploads[]' <<<"$uploads")
done
