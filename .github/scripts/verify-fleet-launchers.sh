#!/usr/bin/env bash
set -euo pipefail

[[ "$GITHUB_SHA" =~ ^[a-f0-9]{40}$ && "$TEST_SHA" =~ ^[a-f0-9]{40}$ ]] || exit 1
if [[ "$TEST_SHA" == "$GITHUB_SHA" ]]; then exit 0; fi

# Compare tree entries without checking out or running code from the PR.
git fetch --quiet --no-tags --no-recurse-submodules --depth=1 origin "$GITHUB_SHA" "$TEST_SHA"
if ! git diff --quiet --no-ext-diff --no-textconv --no-renames "$GITHUB_SHA" "$TEST_SHA" -- \
    .github/scripts/fleet-console/check.sh .github/scripts/fleet-backfill/{check.sh,run-case.py}; then
  echo "::error::This revision changes a fleet runtime launcher or adapter. Merge the reviewed launcher change into gha-CIfleet before running it with lease credentials."
  exit 1
fi
