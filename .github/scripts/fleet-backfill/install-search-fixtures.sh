#!/usr/bin/env bash
set -euo pipefail

cluster_version() {
  local image=$1
  local pattern='^[a-z0-9][a-z0-9._:/-]*:([0-9]+)\.([0-9]+)(\.[0-9]+)?(-[[:alnum:]_.-]+)?$'
  if [[ "$image" =~ $pattern ]]; then
    printf '%s.%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  else
    echo "The $2 image must include a repository and numeric version tag." >&2
    return 1
  fi
}

[[ "${SEARCH_FIXTURES:-false}" == true ]] || { echo "Set search_fixtures to use cluster images." >&2; exit 1; }
[[ "$FLEET_TEST_ID" =~ ^[a-z0-9][a-z0-9-]{0,30}$ && "$FLEET_TEST_ID" != *- ]] || { echo "Invalid fixture test ID." >&2; exit 1; }
source_version=$(cluster_version "${SOURCE_IMAGE:-}" source)
target_version=$(cluster_version "${TARGET_IMAGE:-}" target)
if [[ "${1:-}" == --validate ]]; then exit 0; fi

scripts=$(cd "$(dirname "$0")" && pwd)
chart=deployment/k8s/charts/aggregates/testClusters
values=$(mktemp)
trap 'rm -f "$values"' EXIT
# Run the chart's Elasticsearch plugin and keystore helpers with the selected source image.
# shellcheck disable=SC2016 # $base is a yq variable.
yq '(.source.image + ":" + .source.imageTag) as $base |
    ((.source.extraInitContainers[], .source.extraContainers[]) | select(.image == $base) | .image) = strenv(SOURCE_IMAGE)' \
  "$chart/valuesEks.yaml" > "$values"

echo "Preparing $FLEET_TEST_ID with $SOURCE_IMAGE and $TARGET_IMAGE."
helm upgrade --install "$FLEET_TEST_ID" "$chart" -n ma --wait --timeout 15m \
  -f "$values" -f "$chart/valuesEksNoAuth.yaml" \
  -f <(sed "s/FLEET_TEST_ID/$FLEET_TEST_ID/g" "$scripts/fixtures.yaml") \
  --set-string "source.image=${SOURCE_IMAGE%:*},source.imageTag=${SOURCE_IMAGE##*:},source.esMajorVersion=${source_version%%.*}" \
  --set-string "target.image.repository=${TARGET_IMAGE%:*},target.image.tag=${TARGET_IMAGE##*:}"

create_cluster_config() {
  local role=$1 version=$2 config
  config=$(jq -cn --arg url "http://$FLEET_TEST_ID-$role-master-headless:9200" --arg version "$version" \
    '{endpoint:$url, no_auth:null, allow_insecure:true, version:$version}')
  kubectl create configmap "$role-$FLEET_TEST_ID-migration-config" -n ma --dry-run=client -o yaml \
    --from-literal=cluster-config="$config" | kubectl apply -n ma -f -
}
create_cluster_config source "ES_$source_version"
create_cluster_config target "OS_$target_version"
echo "$FLEET_TEST_ID search fixtures are ready."
