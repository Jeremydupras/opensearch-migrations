#!/usr/bin/env bash
set -euo pipefail
if [[ ! "$ACCOUNT_ID" =~ ^[0-9]{12}$ || ! "$LEASE_ID" =~ ^L[0-9]{16}$ || "$AWS_REGION" != us-east-1 ]]; then
  echo "::error::Invalid Create-VPC lease or region"
  exit 1
fi
caller=$(aws sts get-caller-identity --query Arn --output text)
[[ "$caller" == "arn:aws:sts::${ACCOUNT_ID}:assumed-role/ci-GHA-CFN-provision/${LEASE_ID}-provision-"* ]] || { echo "::error::Unexpected provision session for this lease"; exit 1; }

scripts=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
stage=${LEASE_ID#L}
stack=$(bash "$(dirname "$0")/../helpers/get-lease-resource-name.sh" stack)

url=https://github.com/opensearch-project/opensearch-migrations/releases/download/3.4.2
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  --retry 2 "$url/Migration-Assistant-Infra-Create-VPC-eks.template.json" --output "$tmp/create-vpc.json"
echo "c86e9921534c8b3950a2180b5d6d18a775abca31893968604b3d0826fc7d8dc4  $tmp/create-vpc.json" | sha256sum -c -
if [[ "$CONSOLE" == true ]]; then
  node "$scripts/configure-create-vpc-template.cjs" "$tmp/create-vpc.json" "${LEASE_STORAGE:-false}" "$(bash "$scripts/../helpers/get-lease-resource-name.sh" slot)"
fi
deploy_args=(
  --region "$AWS_REGION"
  --template-file "$tmp/create-vpc.json"
  --parameter-overrides "Stage=$stage" AvailabilityZoneCount=3
  --tags "fleet-lease-id=${LEASE_ID}" "fleet-stage=${LEASE_ID#L}"
  --capabilities CAPABILITY_IAM CAPABILITY_NAMED_IAM
)
if [[ "$EXECUTE_CHANGE_SET" == true ]]; then
  python3 "$scripts/../helpers/run_cloudformation_with_progress.py" deploy "$stack" "${deploy_args[@]}"
else
  aws cloudformation deploy --stack-name "$stack" "${deploy_args[@]}" --no-execute-changeset
  echo "Created the change set for $stack (plan only)."
fi

if [[ "$EXECUTE_CHANGE_SET" != true ]]; then exit 0; fi
if [[ "${LEASE_STORAGE:-false}" == true ]]; then bash "$scripts/../../fleet-storage/create-bucket.sh"; fi
