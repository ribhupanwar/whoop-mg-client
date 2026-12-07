#!/usr/bin/env bash
set -euo pipefail
audit_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
exec python3 "$audit_dir/run.py" "$@"
