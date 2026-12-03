#!/usr/bin/env bash
# DSH App: explicit private Flutter OHOS SDK, unsigned HAP, remote client.
# Two SDK roots are distinct: --sdk (HarmonyOS SDK version dir for hvigor) and
# --native-sdk (OpenHarmony native root with llvm/ and sysroot/ for Cargokit).
# --locked Cargo does not make the run offline; pass --offline to force pub get
# to fail instead of resolving over the network.
set -euo pipefail
set +x
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${PYTHON:-python3}" -I -B "$HERE/toolchain.py" build "$@"
