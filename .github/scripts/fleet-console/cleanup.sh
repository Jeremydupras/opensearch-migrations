#!/usr/bin/env bash
set -euo pipefail
[[ "$LEASE_ID" =~ ^L[0-9]{16}$ && "$AWS_REGION" == us-east-1 ]]
stack="MA-ekscvpc-${LEASE_ID}-$AWS_REGION"
cluster="migration-eks-cluster-${LEASE_ID#L}-$AWS_REGION"
status=$(aws cloudformation describe-stacks --stack-name "$stack" --query 'Stacks[0].StackStatus' --output text)
# Helm runs only after the stack reaches CREATE_COMPLETE.
case "$status" in
  CREATE_COMPLETE) ;;
  ROLLBACK_COMPLETE|ROLLBACK_FAILED|CREATE_FAILED|REVIEW_IN_PROGRESS) exit 0 ;;
  *) echo "::error::Unexpected state for $stack: $status"; exit 1 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export KUBECONFIG="$tmp/kubeconfig"
aws eks update-kubeconfig --name "$cluster"
touch "$tmp/volumes"
# A missing namespace is fine on retry. An authorization or API error fails the step.
namespace=$(kubectl get namespace ma --ignore-not-found -o name)
if [[ -n "$namespace" ]]; then
  kubectl get pvc -n ma -o json | jq -r '.items[].spec.volumeName // empty' > "$tmp/pvs"
  while IFS= read -r pv; do
    kubectl get pv "$pv" -o json | jq -er '
      select(.spec.claimRef.namespace == "ma")
      | .spec.csi | select(.driver == "ebs.csi.eks.amazonaws.com" or .driver == "ebs.csi.aws.com")
      | .volumeHandle | select(test("^vol-([a-f0-9]{8}|[a-f0-9]{17})$"))'
  done < "$tmp/pvs" >> "$tmp/volumes"
  kubectl delete namespace ma --wait=false --ignore-not-found
  for ((i=0; i<120; i++)); do
    namespace=$(kubectl get namespace ma --ignore-not-found -o name)
    [[ -n "$namespace" ]] || break
    sleep 5
  done
  [[ -z "$namespace" ]] || { echo "::error::Namespace ma still exists"; exit 1; }
fi
# A claim may bind while the namespace is terminating, or disappear before a retry.
aws ec2 describe-volumes --include-managed-resources --filters \
  "Name=tag:eks:eks-cluster-name,Values=$cluster" "Name=tag:kubernetes.io/created-for/pvc/namespace,Values=ma" \
  --output json | jq -r '.Volumes[].VolumeId' >> "$tmp/volumes"
sort -u "$tmp/volumes" > "$tmp/unique"
while IFS= read -r volume; do
  echo "Waiting for EBS deletion of $volume"
  aws ec2 wait volume-deleted --include-managed-resources --volume-ids "$volume" || { echo "::error::Could not verify deletion of $volume"; exit 1; }
done < "$tmp/unique"
