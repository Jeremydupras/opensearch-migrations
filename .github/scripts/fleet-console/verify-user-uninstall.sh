#!/usr/bin/env bash
set -euo pipefail
# The chart installs child releases across namespaces. It marks each one with
# global.managedBy=ma. The infrastructure-owned search fixtures stay up here.
releases=$(kubectl get secrets -A -l owner=helm --field-selector=type=helm.sh/release.v1 --no-headers \
  -o custom-columns='NS:.metadata.namespace,RELEASE:.metadata.labels.name' | sort -u)
fixture_releases=''
while read -r namespace release; do
  [[ -n "$release" ]] || continue
  owner=$(helm get values "$release" -n "$namespace" -o json | jq -r '.global.managedBy // empty')
  if [[ "$owner" == ma || "$namespace/$release" == ma/ma ]]; then
    echo "::error::User Helm release $namespace/$release remains."
    exit 1
  fi
  if [[ "$namespace" == ma && "$owner" == fleet-test-infrastructure ]]; then
    fixture_releases="${fixture_releases:+$fixture_releases,}$release"
  fi
done <<<"$releases"

# If a CRD still exists, check for surviving user objects before the test namespace is removed.
migration_types=$(kubectl api-resources --api-group=migrations.opensearch.org --namespaced --verbs=list -o name)
workflow_crd=$(kubectl get crd workflows.argoproj.io --ignore-not-found -o name)
if [[ -n "$workflow_crd" ]]; then migration_types+=$'\nworkflows.argoproj.io'; fi
while read -r kind; do
  [[ -n "$kind" ]] || continue
  leftovers=$(kubectl get "$kind" -n ma -o name)
  if [[ -n "$leftovers" ]]; then
    printf '::error::Migration resources remain in ma.\n%s\n' "$leftovers"
    exit 1
  fi
done <<<"$migration_types"

# The pilot search fixtures use ephemeral storage. Persistent storage in ma
# belongs to the user installation, including volumes whose claim has disappeared.
# Exempt only installed infrastructure releases. Charts use either Helm label convention.
selector=''
if [[ -n "$fixture_releases" ]]; then
  selector="release notin ($fixture_releases),app.kubernetes.io/instance notin ($fixture_releases)"
fi
workloads=$(kubectl get deployments,statefulsets,daemonsets,replicasets,jobs,cronjobs,pods,services -n ma \
  --selector="$selector" -o name)
claims=$(kubectl get pvc -n ma -o name)
volumes=$(kubectl get pv -o json | jq -r '.items[] | select(.spec.claimRef.namespace == "ma") | .metadata.name')
if [[ -n "$workloads$claims$volumes" ]]; then
  printf '::error::User resources remain in the leased cluster.\n%s\n%s\n%s\n' "$workloads" "$claims" "$volumes"
  exit 1
fi
echo "Verified removal of Migration Assistant releases, workloads and persistent storage."
