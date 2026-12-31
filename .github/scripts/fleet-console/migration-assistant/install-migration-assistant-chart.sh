#!/usr/bin/env bash
set -euo pipefail

# Use the configured Kubernetes context. Additional arguments are Helm install options.
chart=${1:?Expected the Migration Assistant chart followed by Helm values options}
shift
echo "Installing Migration Assistant into namespace ma."
helm upgrade --install ma "$chart" --namespace ma --create-namespace --timeout 25m "$@"

echo "Waiting for ma/migration-console-0 to become Ready."
kubectl wait --namespace ma --for=condition=ready pod/migration-console-0 --timeout=600s
echo "User installation complete. The console pod is Ready."
