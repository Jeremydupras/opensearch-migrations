#!/usr/bin/env bash
set -euo pipefail
# The 3.4.2 Prometheus StatefulSet can retain its claim after Helm uninstall.
claim=prometheus-kube-prometheus-stack-prometheus-db-prometheus-kube-prometheus-stack-prometheus-0
bound_volume() {
  kubectl get pvc "$claim" -n ma --ignore-not-found -o jsonpath='{.spec.volumeName}'
}
pv=$(bound_volume)
echo "Uninstalling Helm release ma and waiting for its cleanup hooks."
helm uninstall ma --namespace ma --ignore-not-found --wait --timeout 15m
echo "Helm uninstall completed."
# The StatefulSet can disappear while Kubernetes is still terminating its console pod.
echo "Waiting for the console pod to finish terminating."
kubectl wait --namespace ma --for=delete pod/migration-console-0 --timeout=3m

# A partial installation may have bound its claim while the uninstall hooks ran.
if [[ -z "$pv" ]]; then pv=$(bound_volume); fi
echo "Removing the Prometheus claim from namespace ma."
kubectl delete pvc "$claim" -n ma --ignore-not-found --wait=true --timeout=5m
if [[ -n "$pv" ]]; then
  echo "Waiting for persistent volume $pv to be reclaimed before deleting the EKS cluster."
  kubectl wait --for=delete "pv/$pv" --timeout=5m
fi

# These 3.4.2 install hooks persist after Helm removes the release. The lease's
# infrastructure setup does not create them. Remove them after volume reclamation.
kubectl delete -n ma --ignore-not-found --timeout=2m \
  serviceaccount/migrations-service-account configmap/aws-metadata \
  configmap/log-aggregation-config configmap/fluentbit-lua-scripts
kubectl delete --ignore-not-found --timeout=2m \
  clusterrolebinding/ma-helm-installer clusterrole/ma-helm-installer storageclass/auto-ebs-sc
