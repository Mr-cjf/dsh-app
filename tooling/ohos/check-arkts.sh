#!/usr/bin/env bash
# Compile an isolated copy, preserving the official Flutter plugin registrant.
set -euo pipefail
set +x
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${PYTHON:-python3}" -I -B "$HERE/toolchain.py" check "$@"
