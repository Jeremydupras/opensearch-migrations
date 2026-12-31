#!/usr/bin/env bash
set -euo pipefail
exec bash "$(dirname "$0")/../fleet-console/helpers/get-lease-resource-name.sh" bucket
