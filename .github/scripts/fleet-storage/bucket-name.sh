#!/usr/bin/env bash
set -euo pipefail
if ! [[ "$ACCOUNT_ID" =~ ^[0-9]{12}$ && "$LEASE_ID" =~ ^L[0-9]{16}$ && "$AWS_REGION" == us-east-1 ]]; then
  echo "Invalid fleet account, lease ID or region" >&2
  exit 1
fi
printf 'migrations-default-%s-%s-%s\n' "$ACCOUNT_ID" "${LEASE_ID#L}" "$AWS_REGION"
