#!/usr/bin/env bash
set -euo pipefail

if [[ ! -s "${KUBECONFIG:?Expected the test job kubeconfig}" ]]; then
  echo "Cluster setup did not produce a kubeconfig. Pod logs are unavailable."
  exit 0
fi

containers=$(kubectl get pods --namespace ma --request-timeout=30s -o json | jq -r '
  .items[] |
  .metadata.name as $pod |
  ([(.status.initContainerStatuses[]?, .status.containerStatuses[]?, .status.ephemeralContainerStatuses[]?) |
    {key: .name, value: .restartCount}] | from_entries) as $restarts |
  (.spec.initContainers[]?, .spec.containers[]?, .spec.ephemeralContainers[]?) |
  [$pod, .name, ($restarts[.name] // 0)] | @tsv')
if [[ -z "$containers" ]]; then
  echo "No pods remain in the ma namespace."
  exit 0
fi

# Treat container output as log text even if it contains GitHub workflow commands.
marker=$(uuidgen)
while IFS=$'\t' read -r pod container restarts; do
  echo "::group::ma/$pod · $container"
  echo "::stop-commands::$marker"
  args=(--namespace ma "$pod" --container "$container" --timestamps --prefix --request-timeout=30s)
  if ! kubectl logs "${args[@]}"; then
    echo "Current log unavailable for $pod/$container." >&2
  fi
  if (( restarts > 0 )); then
    echo "Previous container log ($restarts restarts):"
    if ! kubectl logs "${args[@]}" --previous; then
      echo "Previous log unavailable for $pod/$container." >&2
    fi
  fi
  echo "::$marker::"
  echo "::endgroup::"
done <<< "$containers"
