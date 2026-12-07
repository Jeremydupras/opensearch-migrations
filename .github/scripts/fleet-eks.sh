#!/usr/bin/env bash
set -euo pipefail

stage="f${GITHUB_RUN_ID}a${GITHUB_RUN_ATTEMPT}"
# CloudFormation uses the stack name as a prefix for generated IAM role names.
stack="osm-eks-${stage}"
region=us-east-1
cluster="migration-eks-cluster-${stage}-${region}"
release=3.4.2
base="https://github.com/opensearch-project/opensearch-migrations/releases/download/$release"
work="$RUNNER_TEMP/fleet-eks"
mkdir -p "$work"
logs=$(dirname "$0")/fleet-eks-log.py

stack_events() {
  # Print only fields from this stack. Resource properties and stack parameters can contain secrets.
  aws cloudformation describe-stack-events --stack-name "$stack" --no-paginate --output json 2>/dev/null |
    jq -r '.StackEvents[:35][] | [.Timestamp,.LogicalResourceId,.ResourceType,.ResourceStatus] | @tsv' || true
  aws cloudformation describe-stack-events --stack-name "$stack" --no-paginate --output json 2>/dev/null |
    jq -r '.StackEvents[] | select(.ResourceStatus | endswith("FAILED")) | .ResourceStatusReason' | python3 "$logs" || true
}

diagnostics() {
  local status=$?
  trap - EXIT
  if ((status != 0)); then
    set +e
    echo "::group::EKS ${1} failure diagnostics (exit $status)"
    if [[ $1 != runtime ]]; then stack_events; fi
    if [[ -s $work/command.log ]]; then
      if [[ $1 == runtime ]]; then python3 "$logs" --test-output < "$work/command.log"; else python3 "$logs" < "$work/command.log"; fi
    fi
    if [[ -s ${KUBECONFIG:-/dev/null} ]]; then
      kubectl --request-timeout=10s get pod -n ma migration-console-0 -o json 2>/dev/null |
        jq -r '[.status.phase, (.status.containerStatuses[]? | [.name, (.state|keys[0]), (.state.waiting.reason // .state.terminated.reason // ""), .restartCount] | @tsv)] | .[]'
      for previous in '' --previous; do
        kubectl --request-timeout=10s logs -n ma migration-console-0 --all-containers --tail=100 $previous 2>/dev/null | python3 "$logs"
      done
    fi
    echo '::endgroup::'
  fi
  exit "$status"
}

wait_provision() {
  local until=$((SECONDS + 65*60)) state
  while ((SECONDS < until)); do
    state=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/attempts/$GITHUB_RUN_ATTEMPT/jobs?per_page=100" --jq '.jobs[] | select(.name == "provision / provision") | (.conclusion // .status)' || true)
    case "$state" in
      success) return 0;;
      failure|cancelled|skipped|timed_out|action_required) echo "Provision ended with $state. See the EKS provision job diagnostics."; return 1;;
    esac
    sleep 15
  done
  echo 'Timed out waiting for the provision job'; return 1
}

provision() {
  local account endpoint_ip until=$((SECONDS+300))
  account=$(aws sts get-caller-identity --query Account --output text)
  until gh run download "$GITHUB_RUN_ID" --repo "$GITHUB_REPOSITORY" --name "eks-runtime-ip-$GITHUB_RUN_ATTEMPT" --dir "$work" >/dev/null 2>&1; do
    if ((SECONDS >= until)); then echo 'Timed out waiting for the runtime runner address'; return 1; fi
    sleep 5
  done
  endpoint_ip=$(curl -4fsS --retry 3 https://checkip.amazonaws.com)
  curl -fsSL --retry 3 "$base/Migration-Assistant-Infra-Create-VPC-eks.template.json" -o "$work/upstream.json"
  curl -fsSL --retry 3 "$base/aws-bootstrap.sh" -o "$work/bootstrap.sh"
  (cd "$work" && sha256sum --check <<'CHECKSUMS'
c86e9921534c8b3950a2180b5d6d18a775abca31893968604b3d0826fc7d8dc4  upstream.json
14bc3a942661e8ebf9832527c50a89aa147923cb865c4aaebe55455cc8cc12dd  bootstrap.sh
CHECKSUMS
  )
  python3 - "$work" "$endpoint_ip" "$stage" "$LEASE_ID" <<'PY'
import ipaddress, json, pathlib, sys
root = pathlib.Path(sys.argv[1])
addresses = [ipaddress.IPv4Address(ip.strip()) for ip in [sys.argv[2], (root / 'runtime-ip').read_text()]]
if not all(ip.is_global for ip in addresses):
    raise SystemExit('Expected two public runner IPv4 addresses')
template = json.loads((root / 'upstream.json').read_text())
cluster, = [r['Properties'] for r in template['Resources'].values() if r['Type'] == 'AWS::EKS::Cluster']
network = cluster['ResourcesVpcConfig']
assert network['EndpointPrivateAccess'] and network['EndpointPublicAccess']
network['PublicAccessCidrs'] = sorted({f'{ip}/32' for ip in addresses})
# EKS pod credentials get the same runtime ceiling as GitHub test code.
tiers = {'pods.eks.amazonaws.com': 'runtime', 'eks.amazonaws.com': 'service', 'ec2.amazonaws.com': 'service', 'es.amazonaws.com': 'service'}
for resource in template['Resources'].values():
    if resource['Type'] == 'AWS::IAM::Role':
        properties = resource['Properties']
        trust, = properties['AssumeRolePolicyDocument']['Statement']
        service = trust['Principal']['Service']
        properties.setdefault('Tags', []).extend([
            {'Key': 'ci-tier', 'Value': tiers[service]},
            {'Key': 'fleet-lease-id', 'Value': sys.argv[4]},
        ])
        generated = {'eks.amazonaws.com': 'control', 'ec2.amazonaws.com': 'node'}
        if service in generated:
            assert 'RoleName' not in properties
            properties['RoleName'] = f'osm-eks-{sys.argv[3]}-{generated[service]}'
(root / 'test.json').write_text(json.dumps(template, separators=(',', ':')))
PY
  echo 'Deploying the pinned Create-VPC solution template'
  aws cloudformation deploy --template-file "$work/test.json" --stack-name "$stack" --capabilities CAPABILITY_NAMED_IAM \
    --parameter-overrides "Stage=$stage" --tags "fleet-lease-id=$LEASE_ID" > "$work/command.log" 2>&1
  echo 'Installing Migration Assistant from the release'
  bash "$work/bootstrap.sh" --skip-cfn-deploy --stage "$stage" --region "$region" --skip-console-exec --use-general-node-pool \
    --version "$release" --eks-access-principal-arn "arn:aws:iam::$account:role/ci-GHA-CFN-provision" > "$work/command.log" 2>&1
  kubectl apply -f "$(dirname "$0")/fleet-eks-access.yml"
  # Probe the admission rule before giving the runtime role an access entry.
  kubectl auth can-i --as=fleet-pilot --as-group=fleet-console-version create pods/migration-console-0 --subresource=exec -n ma | grep -qx yes
  if kubectl --as=fleet-pilot --as-group=fleet-console-version exec -n ma migration-console-0 -c console -- /bin/true > "$work/admission.log" 2>&1; then
    echo 'Unexpectedly accepted a command outside the Jenkins check'; return 1
  fi
  grep -Fq 'Only the Migration Assistant version check is permitted' "$work/admission.log" || { echo 'Admission denial could not be verified'; return 1; }
  aws eks create-access-entry --cluster-name "$cluster" --principal-arn "arn:aws:iam::$account:role/ci-runtime" --kubernetes-groups fleet-console-version --output json > /dev/null
}

runtime() {
  aws eks update-kubeconfig --name "$cluster" --alias "$cluster" >/dev/null
  echo 'Waiting for Migration Assistant console readiness'
  kubectl wait --namespace ma --for=condition=ready pod/migration-console-0 --timeout=600s > "$work/command.log" 2>&1
  echo 'Executing the Jenkins console version assertion'
  kubectl exec -n ma migration-console-0 -c console -- /bin/bash -lc 'console --version' >> "$work/command.log" 2>&1
  python3 "$logs" --test-output < "$work/command.log"
}

case "$1" in
  wait-provision) wait_provision;;
  provision|runtime)
    phase=$1
    export KUBECONFIG="$work/kubeconfig"
    trap 'diagnostics "$phase"' EXIT
    "$phase";;
  cleanup) echo 'Final stack events before release to the ISB account cleaner'; stack_events;;
  *) exit 2;;
esac
