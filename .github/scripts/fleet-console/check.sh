#!/usr/bin/env bash
set -euo pipefail
kubectl exec -n ma migration-console-0 -c console -- /bin/bash -lc 'console --version'
