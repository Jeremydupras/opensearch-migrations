#!/usr/bin/env bash
set -euo pipefail
[[ "$ACCOUNT_ID" =~ ^[0-9]{12}$ && "$LEASE_ID" =~ ^L[0-9]{16}$ && "$AWS_REGION" == us-east-1 ]]
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export KUBECONFIG="$tmp/kubeconfig" AWS_CONFIG_FILE="$tmp/config"
cluster="migration-eks-cluster-${LEASE_ID#L}-$AWS_REGION"
aws eks update-kubeconfig --name "$cluster" --alias "$cluster"

# STS requires this session name to match ci-runtime's broker-issued lease tag.
cat > "$AWS_CONFIG_FILE" <<EOF
[profile fleet-console]
role_arn = arn:aws:iam::${ACCOUNT_ID}:role/ci-console-check
role_session_name = $LEASE_ID
credential_source = Environment
duration_seconds = 900
region = $AWS_REGION
EOF
kubectl config set-credentials fleet-console --exec-api-version=client.authentication.k8s.io/v1beta1 \
  --exec-interactive-mode=Never --exec-command=aws --exec-arg=--profile --exec-arg=fleet-console --exec-arg=eks --exec-arg=get-token \
  --exec-arg=--cluster-name --exec-arg="$cluster" --exec-arg=--output --exec-arg=json
kubectl config set-context --current --user=fleet-console
expected="arn:aws:sts::${ACCOUNT_ID}:assumed-role/ci-console-check/$LEASE_ID"
kubectl auth whoami -o json | jq -e --arg user "$expected" '.status.userInfo.username == $user' >/dev/null
kubectl wait --namespace ma --for=condition=ready pod/migration-console-0 --timeout=600s
kubectl exec -n ma migration-console-0 -c console -- /bin/bash -lc 'console --version'
