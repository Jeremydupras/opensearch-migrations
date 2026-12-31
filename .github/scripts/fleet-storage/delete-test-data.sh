#!/usr/bin/env bash
set -euo pipefail
bucket=$(bash "$(dirname "$0")/bucket-name.sh")
args=(--bucket "$bucket" --expected-bucket-owner "$ACCOUNT_ID")
uri=$(bash "$(dirname "$0")/test-path.sh")
prefix=${uri#"s3://$bucket/"}
scope=("${args[@]}" --prefix "$prefix")
echo "Removing test data and unfinished uploads from $uri."
if ! objects=$(aws s3api list-objects-v2 "${scope[@]}" --max-keys 100 --no-paginate --output json 2>&1); then
  if [[ "$objects" == *"(NoSuchBucket)"* ]]; then exit 0; fi
  echo "$objects" >&2
  exit 1
fi
while [[ $(jq '.Contents | length' <<<"$objects") -gt 0 ]]; do
  keys=$(jq -c '{Objects: [.Contents[] | {Key}], Quiet: true}' <<<"$objects")
  aws s3api delete-objects "${args[@]}" --delete "$keys" | jq -e '(.Errors | length) == 0' >/dev/null
  objects=$(aws s3api list-objects-v2 "${scope[@]}" --max-keys 100 --no-paginate --output json)
done
while true; do
  uploads=$(aws s3api list-multipart-uploads "${scope[@]}" --no-paginate --output json)
  if [[ $(jq '.Uploads | length' <<<"$uploads") == 0 ]]; then break; fi
  while IFS= read -r upload; do
    aws s3api abort-multipart-upload "${args[@]}" --key "$(jq -r .Key <<<"$upload")" --upload-id "$(jq -r .UploadId <<<"$upload")"
  done < <(jq -c '.Uploads[]' <<<"$uploads")
done
# Confirm both inventories after deletion. A late writer must fail this stage.
objects=$(aws s3api list-objects-v2 "${scope[@]}" --max-keys 1 --no-paginate --output json)
uploads=$(aws s3api list-multipart-uploads "${scope[@]}" --max-uploads 1 --no-paginate --output json)
if ! jq -e '.KeyCount == 0' <<<"$objects" >/dev/null || ! jq -e '(.Uploads | length) == 0' <<<"$uploads" >/dev/null; then
  echo "::error::Objects or uploads remain under $uri"
  exit 1
fi
echo "Verified the empty test prefix $uri."
