#!/usr/bin/env bash
set -euo pipefail
[[ "$LEASE_ID" =~ ^L[0-9]{16}$ && "$ACCOUNT_ID" =~ ^[0-9]{12}$ && "$AWS_REGION" == us-east-1 ]]
stack="MA-ekscvpc-${LEASE_ID}-$AWS_REGION"
cluster="migration-eks-cluster-${LEASE_ID#L}-$AWS_REGION"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export KUBECONFIG="$tmp/kubeconfig"
# Provisioning may have failed before it created a stack or reached the Helm install.
if ! aws cloudformation describe-stacks --stack-name "$stack" --output json > "$tmp/stack" 2>"$tmp/error"; then
  if grep -Fq "An error occurred (ValidationError) when calling the DescribeStacks operation: Stack with id $stack does not exist" "$tmp/error"; then exit 0; fi
  cat "$tmp/error" >&2
  exit 1
fi
status=$(jq -er '.Stacks | select(length == 1) | .[0].StackStatus' "$tmp/stack")
case "$status" in
  CREATE_COMPLETE) ;;
  CREATE_FAILED|ROLLBACK_COMPLETE|ROLLBACK_FAILED|REVIEW_IN_PROGRESS|DELETE_COMPLETE) exit 0 ;;
  *) echo "::error::Unexpected state for $stack: $status"; exit 1 ;;
esac
installer=$(jq -er --arg lease "$LEASE_ID" --arg stack "$stack" '
  .Stacks[0] | select(.StackName == $stack and any(.Tags[]; .Key == "fleet-lease-id" and .Value == $lease))
  | .Outputs[] | select(.OutputKey == "FleetConsoleInstallerArn") | .OutputValue' "$tmp/stack")
[[ "$installer" == "arn:aws:iam::${ACCOUNT_ID}:role/${stack:0:25}-EKSInfraMigrationsEKSClus-"???????????? ]]
aws eks update-kubeconfig --name "$cluster" --role-arn "$installer"
echo "Uninstalling Helm release ma and waiting for its cleanup hooks."
helm uninstall ma --namespace ma --ignore-not-found --wait --timeout 15m
echo "Helm uninstall completed."
