#!/usr/bin/env bash
# DSH App: explicit private Flutter OHOS SDK; offline, unsigned, remote client.
set -euo pipefail
set +x
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${PYTHON:-python3}" -I -B "$HERE/toolchain.py" build "$@"
