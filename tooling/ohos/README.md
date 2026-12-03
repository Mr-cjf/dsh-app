# tooling/ohos

Unsigned OHOS preparation, HAP build entry and strict ArkTS checking for
`app/ohos`. Every tool is explicit; nothing is installed, downloaded or signed
by these scripts, and no device is involved.

```bash
tooling/ohos/build-hap.sh --sdk <HarmonyOS SDK version dir> \
  --native-sdk <OpenHarmony native root> --private-flutter-sdk <SDK root> \
  --flutter <SDK root>/bin/flutter --ohpm <ohpm> --hvigor <hvigor> \
  --java-home <JDK 17+ root> [--release|--debug] [--prepare-only] [--offline]

tooling/ohos/check-arkts.sh <same tool flags> \
  --prepared <prepare output> --work <scratch parent> [--hms-stubs] [--werror]
```

## Two SDK roots are not interchangeable

| flag | shape | consumer |
| --- | --- | --- |
| `--sdk` | version dir with `ets/ js/ native/ toolchains/`, `apiVersion` 26 | hvigor (`OHOS_BASE_SDK_HOME`, `local.properties` `sdk.dir`) |
| `--native-sdk` | root with `llvm/bin/clang`, `llvm/bin/llvm-ar`, non-empty `sysroot/` | Cargokit through `OHOS_SDK_HOME` |

Cargokit's `cargokit.cmake` reads exactly `OHOS_SDK_HOME` and `builder.dart`
requires `<that root>/llvm/bin/clang` plus `<that root>/sysroot`, so the native
root — not the version dir — must travel in `OHOS_SDK_HOME`. The version dir
reaches hvigor through `OHOS_BASE_SDK_HOME` and `local.properties`. `--native-sdk`
may fall back to `OHOS_NATIVE_SDK_HOME`, but it is never derived from `--sdk`:
omit both and the preflight fails instead of guessing a path.

Known limit: if the pinned private Flutter OHOS SDK insists on reading
`OHOS_SDK_HOME` as the *version* directory during `flutter build hap`, that
conflicts with Cargokit's requirement and cannot be satisfied by one variable.
This script satisfies Cargokit. The failure would surface as `flutter build hap`
reporting a missing HarmonyOS SDK; the fix belongs upstream in a variable split,
not in a fake value here.

## Preflight (read-only)

Checked before any build and reported without dumping the environment:

- `--private-flutter-sdk` is the SDK that owns `--flutter`;
  `packages/flutter_tools/lib/src/commands/build_hap.dart` must exist
  (a standard Flutter is refused). The SDK must be the pinned OHOS git checkout
  of official tag `3.50.0+ohos-1.3.3` (commit
  `6e0a8da6a027845897a18c6683440a2836afdeed`, engine
  `371f77202a73e8dff57a8b3bff75bca55c090aee`): the preflight checks the exact
  git `HEAD`, `bin/internal/engine.version` and the presence of `build_hap.dart`.
  It does **not** require `<root>/version` to equal the tag text, because a real
  `--version` display string need not match the git tag; the tag names the
  release, the commit is the asserted identity. A missing SDK/cache fails; nothing
  is downloaded, installed or downgraded, and a missing `.git` cannot be
  commit-checked so it fails rather than guessing.
- Dart is read from `<root>/bin/cache/dart-sdk/version` (falling back to the
  bundled `dart --version`) and must equal the official OHOS `3.14.0` (this is
  also `>= 3.13.4`, the floor in `app/pubspec.yaml`); the failure quotes the
  actual version.
- `--sdk` has all four components and `ets/oh-uni-package.json` reports API 26.
- `--native-sdk` has the clang, llvm-ar and non-empty sysroot Cargokit needs.
- JDK is 17+, and `ohpm`/`hvigor` answer `--version`.
- `rustup` has toolchain `1.95.0` installed, `rustup run 1.95.0 rustc|cargo`
  work, and `rustup target list --installed` contains
  `aarch64-unknown-linux-ohos`. Missing pieces fail with the exact
  `rustup toolchain install` / `rustup target add` command; **this script never
  installs a toolchain or target**, and never falls back to `stable`.
- Cached engine directory for the selected ABI/mode exists and contains
  `flutter_embedding_<mode>.har`; no other artifact name is guessed.
- `CARGOKIT_RUST_TOOLCHAIN=1.95.0` and `CARGOKIT_CARGO_LOCKED=1` are exported so
  Cargokit builds `--locked`; Cargokit's own `prepare()` would otherwise install
  toolchains silently, which is exactly why the checks above run first.

Only `ohos-arm64` -> `aarch64-unknown-linux-ohos` (`arm64-v8a`,
`aarch64-linux-ohos`) is accepted; `ohos-arm` and `ohos-x64` are refused with an
explicit "unsupported" message. The HAR `abiFilters` entry is a declaration, not
evidence that an engine, linker and sysroot exist for that ABI, so
`app/rust_builder/ohos/build-profile.json5` now lists only `arm64-v8a` and the
Cargokit `CMakeLists.txt` checks `OHOS_ARCH` unconditionally, before creating
`libs/<abi>` or invoking Cargokit, and fails with `FATAL_ERROR` for any other
`OHOS_ARCH` instead of mapping it to an unverified target or reusing an Android
`.so`.

The pin source is the official oh-flutter release
`3.50.0+ohos-1.3.3` (Dart `3.14.0` OHOS fork). That release *pins* the tag,
commit and engine above; a green preflight with a matching checkout does **not**
prove this Windows/Linux host can produce AOT (kernel 141), that the API 26 HMS
CoreSpeechKit SDK is present, or that the ABI is validated on device. A matching
tag never stands in for a validated AOT artifact or HMS SDK.

## Scratch copies keep Cargokit's relative reference

`app/rust_builder/ohos/src/main/cpp/CMakeLists.txt` calls
`apply_cargokit(${PROJECT_NAME} ../../../../../rust ...)`, which resolves to the
sibling `app/rust`. A builder-only copy breaks that path, so every scratch tree
places `rust_builder/` and `rust/` side by side and re-checks the resolution
inside the copy.

Sources come from an explicit list (`rust_builder` plus the crate that CMake
names), never from a parent checkout or another temporary directory. `target`,
`build`, `.dart_tool`, `.git`, `oh_modules`, `node_modules`, `.cxx`, `.hvigor`,
`.vendor`, `.idea` and signing containers (`*.p12 *.pfx *.jks *.keystore *.p7b
*.p8`, `signing/`-like dirs) are excluded. `*.pem` is deliberately **not**
excluded: dependency trees ship real test fixtures such as
`app/rust/vendor/puressh-0.2.9/tests/fixtures/pkcs11/p384-cert.pem`, and
dropping one breaks that crate.

`stage()` freezes a SHA-256 manifest of the inputs, copies, re-freezes and
refuses to build if the source changed mid-copy or the copied tree disagrees
with the manifest. The copy writes its own `manifest.json`; `prepare` also
writes `source-manifest.json`, `resolution-manifest.json` and `prepared.json`
under its output directory as evidence of what was actually resolved and built.
The checker compares the registrant bytes and the ArkTS sources against those
frozen hashes instead of trusting names.

## Locked is not offline

`--offline` is the only thing that makes `pub get` run with `--offline`, where a
missing cache fails instead of resolving over the network. Omitting it means the
network is allowed; `CARGOKIT_CARGO_LOCKED=1` only pins `Cargo.lock` and says
nothing about reachability. `prepare` prints which phase it is in and records it
in `prepared.json` as `pubGet`.

External stages this script cannot make offline, and does not pretend to:
Cargokit's `run_build_tool.sh` runs `dart pub get` without `--offline`, and
`hvigor assembleHap` resolves its own OHPM closure. `check-arkts.sh` refuses to
start without an installed OHPM closure (`app/ohos/oh_modules` and
`entry/oh_modules`) rather than synthesising one.

## Generated registrant

`entry/src/main/ets/plugins/GeneratedPluginRegistrant.ets` must be the one the
pinned Flutter OHOS toolchain generates. The scripts require it and never write
it themselves; the checker only rewrites the scratch `hvigorfile.ts` and
`hvigorconfig.ts` so `FlutterTask` cannot regenerate it during the check.

## What a green run does not prove

`check-arkts.sh` compiles an isolated copy and inspects `ets/modules.abc` record
names, but it is not a HAP release: it is unsigned, `--hms-stubs` is an
uncompiled declaration of `CoreSpeechKit` that only keeps callers compiling, and
neither proves on-device behaviour. No HAP, FFI or runtime success is implied by
these scripts returning 0.
