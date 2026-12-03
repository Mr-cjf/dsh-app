#!/usr/bin/env bash
# Compile an isolated copy, preserving the official Flutter plugin registrant.
# Requires --sdk (hvigor SDK version dir) and --native-sdk (Cargokit native root).
# The scratch tree keeps rust_builder/ and rust/ adjacent, as Cargokit's CMake
# entry resolves its crate by relative path.
set -euo pipefail
set +x
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${PYTHON:-python3}" -I -B "$HERE/toolchain.py" check "$@"
