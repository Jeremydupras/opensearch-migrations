#!/usr/bin/env bash
set -euo pipefail
# Print the verified installer role. Cleanup may have no cluster after partial setup.
phase=${1:?Expected setup or cleanup}
[[ "$phase" == setup || "$phase" == cleanup ]] || exit 2
: "${KUBECONFIG:?Expected a lease-specific kubeconfig}"
stack=$(bash "$(dirname "$0")/get-lease-resource-name.sh" stack)
cluster=$(bash "$(dirname "$0")/get-lease-resource-name.sh" cluster)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
if ! aws cloudformation describe-stacks --stack-name "$stack" --output json > "$tmp/stack" 2>"$tmp/error"; then
  if [[ "$phase" == cleanup ]] && grep -Fxq "An error occurred (ValidationError) when calling the DescribeStacks operation: Stack with id $stack does not exist" "$tmp/error"; then
    echo "No lease stack exists." >&2
    exit 0
  fi
  cat "$tmp/error" >&2
  exit 1
fi
status=$(jq -er '.Stacks | select(length == 1) | .[0].StackStatus' "$tmp/stack")
case "$phase/$status" in
  */CREATE_COMPLETE) ;;
  cleanup/CREATE_FAILED|cleanup/ROLLBACK_COMPLETE|cleanup/ROLLBACK_FAILED|cleanup/REVIEW_IN_PROGRESS|cleanup/DELETE_COMPLETE)
    echo "Skipping cluster connection in stack state $status." >&2
    exit 0 ;;
  *) echo "::error::Unexpected state for $stack during $phase: $status" >&2; exit 1 ;;
esac
installer=$(jq -er --arg lease "$LEASE_ID" --arg stack "$stack" '
  .Stacks[0] | select(.StackName == $stack and any(.Tags[]; .Key == "fleet-lease-id" and .Value == $lease))
  | .Outputs[] | select(.OutputKey == "FleetConsoleInstallerArn") | .OutputValue' "$tmp/stack")
[[ "$installer" == "arn:aws:iam::${ACCOUNT_ID}:role/${stack:0:25}-EKSInfraMigrationsEKSClus-"???????????? ]] || {
  echo "::error::Unexpected installer role for $stack" >&2
  exit 1
}
aws eks update-kubeconfig --name "$cluster" --alias "$cluster" --role-arn "$installer" --kubeconfig "$KUBECONFIG" >&2
printf '%s\n' "$installer"
