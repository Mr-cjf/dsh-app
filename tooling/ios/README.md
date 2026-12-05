# iOS Rust acceptance

Two entry points and three helpers around one question: **does the iOS Runner
really export the Flutter Rust Bridge symbols the generated Dart looks up, in the
final `.app`?**

* `accept-rust.sh` — one entry point for a local Mac and for CI. Builds the app
  on a simulator, runs `RunnerTests`, runs the Rust link probe on the device,
  links an unsigned arm64 release, then calls the checkers.
* `check-rust-linkage.py` — evidence-only linker. Reads the symbols from the
  generated code, then proves they are exported by an image that dyld loads
  inside each final `.app`.
* `check-evidence.py` — evidence-only parser (standard library). Subcommands turn
  raw tool output into one pass/fail verdict: `cargo-invocations` (the real
  `rustup run ... cargo build` lines), `probe` (`flutter test --machine` events),
  `xcresult` (`xcresulttool get test-results` JSON), `content-hash` (Dart/Rust
  FRB hash agreement), `flutter-archive-url` (base+archive join). Unknown output
  is a failure, never a pass.
* `test_check_evidence.py` — behaviour tests that drive those subcommands on
  fixtures shaped like the public tool formats (standard library, `python3
  tooling/ios/test_check_evidence.py`).
* `Gemfile` — pins Ruby/CocoaPods for the run.

Nothing here signs, uploads, releases or pushes. Nothing here proves all five
domains.

## Why CocoaPods at all

`app/ios/Runner` is an SPM host, but `rust_lib_dsh_core` ships as a podspec
(`app/rust_builder/ios/rust_lib_dsh_core.podspec`) with no `Package.swift`.
Flutter's podhelper (`packages/flutter_tools/bin/podhelper.rb:329-336`) keeps
such plugins on the CocoaPods path, so `app/ios/Podfile` drops the SPM
integration and `pod install` wires the Rust static library in with
`-force_load "$(BUILT_PRODUCTS_DIR)/libdsh_core.a"`.

The static library is produced by Cargokit during the Xcode build. Three
environment variables make that deterministic, observable and are exported by
the script:

| Variable | Value | Enforced by |
| --- | --- | --- |
| `CARGOKIT_RUST_TOOLCHAIN` | `1.95.0` | `app/rust_builder/cargokit/build_tool/lib/src/builder.dart:150-167` |
| `CARGOKIT_CARGO_LOCKED` | `1` | `app/rust_builder/cargokit/build_tool/lib/src/builder.dart:173-196` |
| `CARGOKIT_VERBOSE` | `1` | makes Cargokit log the real command (`build_tool.dart:32-35`) |

`--locked` is not decoration: `Cargo.lock` is committed, so a build that would
need to resolve new crates is a failure, not an upgrade. `CARGOKIT_VERBOSE=1`
raises the Cargokit logger from `Level.INFO` (`logging.dart:35`) to `Level.ALL`,
so the otherwise-invisible `FINE: Running command rustup run 1.95.0 cargo build
--locked ...` line (`util.dart:109`) lands in the xcodebuild log and can be
parsed as evidence instead of grepping sources.

## Pinned versions

| Component | Version | Checked by |
| --- | --- | --- |
| Xcode | 16.4 (build 16F6) | `xcodebuild -version`, exact string |
| iOS SDK | 18.5 (device and simulator) | `xcodebuild -showsdks` |
| iOS simulator runtime | `com.apple.CoreSimulator.SimRuntime.iOS-18-5` | `simctl list runtimes --json` |
| Flutter | 3.50.1 | `flutter --version --machine` |
| Dart | 3.14.0 | same |
| flutter_rust_bridge | 2.13.0 | `app/pubspec.yaml`, `app/rust/Cargo.toml` |
| Rust | 1.95.0 + `aarch64-apple-ios`, `aarch64-apple-ios-sim` | `rustup run 1.95.0 rustc --version`, `rustup target list --installed` |
| Ruby | 3.3.8 | `ruby -v` |
| Bundler | 2.6.9 | `bundle -v` |
| CocoaPods | 1.16.2 | `bundle exec pod --version` |

Every check fails with the observed value next to the expected one. There is
no "latest SDK" or "whatever Xcode is installed" fallback: a runner without
Xcode 16.4 / iOS 18.5 fails as such.

`app/pubspec.lock` requires Dart `>=3.13.4`, so Flutter 3.50.1 (Dart 3.14.0)
satisfies it; `flutter pub get --enforce-lockfile` still refuses to rewrite the
lock, which is what we want.

## Locks: what exists and what is generated

These files are **not** in the repository yet and must not be hand-written:

| File | Status | Produced by |
| --- | --- | --- |
| `app/ios/Podfile.lock` | not committed | `pod install` (saved as `Podfile.lock.generated`) |
| `tooling/ios/Gemfile.lock` | not committed | `bundle install` (saved as `Gemfile.lock.generated`) |

So a run today is *lock-generating*: it installs, records the resolved versions,
and stores the generated lock in the evidence directory for review. Once a lock
is committed the same script switches automatically — `BUNDLE_FROZEN=true bundle
install` for gems, `pod install --deployment` for pods — and will fail instead
of silently resolving something newer.

Do not hand-edit a generated lock. Review it, commit it deliberately, then
re-run: the frozen path is the one that proves reproducibility.

`pod install` rewrites `app/ios/Runner.xcworkspace` (tracked) and creates
`app/ios/Pods/` (ignored). That is build input, not a source edit. The script
never runs `git add`; it records the worktree fingerprint before and after plus
`git status --porcelain` in `generated-changes.txt`, so the diff is auditable
and nothing is smuggled into a commit.

## Running it

```sh
# full acceptance on a clean checkout at the pinned commit
tooling/ios/accept-rust.sh --commit "$(git rev-parse HEAD)"

# reuse a simulator you already have (it is never deleted)
tooling/ios/accept-rust.sh --commit "$(git rev-parse HEAD)" --sim-udid <UDID>

# evidence somewhere specific, local debugging with a dirty tree
tooling/ios/accept-rust.sh --commit <sha> --log-dir /tmp/dsh-ios --allow-dirty
```

Requirements on the machine:

1. macOS with Xcode 16.4 (16F6) selected and the iOS 18.5 SDK; install the
   iOS 18.5 simulator runtime in Xcode (Settings → Components).
2. Flutter 3.50.1 first on `PATH` (`flutter --version --machine` must report
   `3.50.1` / Dart `3.14.0`). An older Flutter elsewhere on `PATH` is fine as
   long as this one wins; the script checks the resolved binary, not the disk.
3. `rustup toolchain install 1.95.0` and
   `rustup target add --toolchain 1.95.0 aarch64-apple-ios aarch64-apple-ios-sim`.
4. Ruby 3.3.8 and Bundler 2.6.9. CocoaPods is installed by the script into
   `--log-dir`, never into the system gems.

The script is safe to re-run: it creates its own simulator only when no iPhone
simulator for iOS 18.5 exists, boots it, and deletes **only** that one on exit
(`trap` on `EXIT INT TERM`). A `--sim-udid` device is never shut down or
deleted, and no one else's simulator is touched.

## Steps and evidence

`--log-dir` (default `~/dsh-ios-acceptance/<UTC>`, forced outside the checkout)
receives:

| Artifact | Content |
| --- | --- |
| `steps.tsv` | every step, its real exit code, duration |
| `logs/<step>.log` | full output of that step |
| `xcresult/debug-build.xcresult` | Debug simulator build |
| `xcresult/RunnerTests-debug.xcresult` | XCTest run of `RunnerTests` |
| `xcresult/release-build.xcresult` | unsigned arm64 release build |
| `logs/probe.machine.log` | raw `flutter test --machine` event stream |
| `probe-verdict.json` | parsed probe verdict (tests, stages, framework done) |
| `logs/probe.log` | human-readable copy of the probe `print` messages |
| `logs/xcresult-summary.json`, `logs/xcresult-tests.json` | raw `xcresulttool get test-results` output |
| `xcresult-verdict.json` | parsed XCTest counts + `IOSVoicePlaybackTests` results |
| `logs/xcresult-summary.stderr.log`, `xcresulttool-summary-help.txt` | tool errors/help kept when the schema is unknown |
| `linkage-debug.json`, `linkage-release.json` | checker manifest per app |
| `tools.txt` | versions of Xcode/Flutter/Dart/Rust/Ruby/Pod/binutils actually used |
| `manifest.txt`, `verdict.txt` | one-page summary; `accepted=0/1` and why |
| `repo-identity.txt`, `generated-changes.txt` | commit/tree/origin, worktree fingerprint, generated diffs |
| `cargo-invocations.txt`, `cargo-verdict.json` | every parsed build command; the parsed verdict |

Step order:

1. `check_host` — macOS, exact Xcode build, exact SDKs, exact Flutter/Dart,
   FRB pinned in both manifests, Rust toolchain + both iOS targets, Ruby and
   Bundler.
2. `check_repo` — root is the git top level, `HEAD == --commit`, `origin` is
   the expected remote, no submodules, clean tree (unless `--allow-dirty`).
3. `setup_ruby` / `pub_get` / `pod_install` — pinned gems, `--enforce-lockfile`,
   then `pod install` (generating or deployment, see above).
4. `build_debug_sim` — `xcodebuild -workspace Runner.xcworkspace -scheme Runner
   -configuration Debug -sdk iphonesimulator -destination id=<UDID>
   -derivedDataPath <log>/derived/debug -resultBundlePath ... build`.
5. `run_runner_tests` — same scheme, `-only-testing:RunnerTests`, separate
   `derivedDataPath` and result bundle so the Debug product is not overwritten.
   `RunnerTests` (including `IOSVoicePlaybackTests.swift`) is an XCTest bundle
   that needs real AVFoundation and `@testable import Runner`; it cannot run
   under host `flutter test`. A produced `.xcresult` is not proof a test ran:
   `xcrun xcresulttool get test-results summary --path <bundle>` and
   `... tests --path <bundle>` are captured, and `check-evidence.py xcresult`
   requires `totalTestCount > 0`, `passedTests > 0`, `failedTests == 0`,
   `skippedTests == 0`, `result == "Passed"`, and a passed `Test Case` leaf under
   a `Test Suite` named `IOSVoicePlaybackTests`. Missing suite, zero executed
   tests, any failure/skip or an unrecognised schema fails the step; the raw JSON
   and the tool help stay in the evidence directory.
6. `run_probe` — the Dart integration probe on the same simulator, run as
   `flutter test --machine` so each `testStart`/`testDone`/`print`/`done` event
   is one JSON line. `check-evidence.py probe` requires all three tests
   (`bootstrap ...`, `backup store ...`, `noise initiator ...`) to report a
   successful `testDone`, all three stage prints, no skip, one framework `done`
   with `success=true`, and exit 0. A single `IOS_RUST_PROBE PASS`, a missing
   `done`, a zero-match or a truncated stream fails; a human line alone is never
   evidence. The probe prints `FAIL ... code=...` on any mismatched handle.
7. `build_release_arm64` — `-configuration Release -sdk iphoneos -destination
   generic/platform=iOS CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
   CODE_SIGN_IDENTITY=""`, separate derived data.
8. `assert_cargo_flags` — `check-evidence.py cargo-invocations` on the xcodebuild
   logs (with `CARGOKIT_VERBOSE=1`). It requires one real, pinned, `--locked`
   build for the Debug simulator stage (`--target aarch64-apple-ios-sim`) and one
   for the Release device stage (`--target aarch64-apple-ios`), rejects any stray
   build (wrong toolchain, no `--locked`, foreign target) and fails when there is
   no such line. There is no source-grep fallback: an INFO `Building ... for`
   message or a `builder.dart` grep is not build evidence.
9. `check_linkage` — the linker on both final `.app` bundles.
10. `record_tools` / `write_manifest` / `summarize` / `report_verdict` — evidence,
    a per-step exit table, and `verdict.txt` with `accepted=1` only when no stage
    was skipped.

`--skip-tests` and `--skip-probe` exist for local debugging only. They are not
treated as CI-grade evidence: the run still finishes but writes `accepted=0`
with the reason, so a skipped stage can never be reported as accepted.

`flutter test` does not emit an `.xcresult`. The probe is therefore evidenced by
its machine event stream, while the xcresults above come from `xcodebuild`.
Nothing is fabricated to look like a probe xcresult.

## The linkage checker

```sh
tooling/ios/check-rust-linkage.py \
  --app debug-sim=/path/Runner.app \
  --app release-arm64=/path/Runner.app \
  --dart app/lib/src/rust \
  --rust-generated app/rust/src/frb_generated.rs \
  --out /tmp/linkage.json
```

What counts as "required" is derived, never invented:

1. `store_dart_post_cobject`, `frb_init_frb_dart_api_dl`,
   `frb_get_rust_content_hash`, `frb_pde_ffi_dispatcher_primary`,
   `frb_pde_ffi_dispatcher_sync`, `frb_dart_fn_deliver_output` — the FRB 2.13.0
   IO runtime looks these up on the process handle before any generated call
   can work.
2. Every symbol the generated Dart actually looks up: `_lookup<...>('name')`
   sites parsed from `app/lib/src/rust/frb_generated*.dart`. In this app that
   is the `frbgen_dsh_app_rust_arc_*_strong_count_*MuxReadyBridge*` and
   `*NoiseIkSession*` family; an `echo` C export is **not** required and would
   not be evidence of FFI linkage.
3. Every `pub extern "C" fn` in `app/rust/src/frb_generated.rs`.

Lazy/feature-gated symbols (`frb_create_shutdown_callback`,
`frb_rust_vec_u8_*`, `frb_free_wire_sync_rust2dart_*`) are reported but not
required; whether they exist depends on FRB features, not on the app's linkage.

For each app the checker:

* reads `CFBundleExecutable` from `Info.plist` and walks the bundle for Mach-O
  files (skipping `SC_Info`);
* thins each image to the requested slice (`lipo -archs` / `lipo -thin`), so a
  fat intermediate can never be mistaken for a device slice;
* reads defined global symbols with `nm -gU`, undefined with `nm -u`, the dyld
  dependencies with `otool -L`, rpaths from `otool -l` (`LC_RPATH`), and
  platform/minos/sdk with `vtool -show-build`;
* resolves `@rpath` / `@loader_path` / `@executable_path` into a dyld closure
  and records whether each required symbol lives in the main executable, in a
  bundled dylib of the same app, or outside the closure;
* fails if a required symbol is missing from the whole closure, or if a
  non-system dependency cannot be resolved.

A required symbol may legitimately live in any image of the closure, not just in
the main `Runner` executable: the Rust static library is `-force_load`ed into
the plugin framework, and the Dart side resolves it through
`DynamicLibrary.process()`, which searches every image loaded into the process.
The manifest therefore says *where* each symbol was found
(`process_lookup_visibility`) instead of demanding it in the main binary.

`-force_load` is also why the intermediate `libdsh_core.a` is never accepted as
evidence: the checker only looks at the final `.app`, after linking and
stripping.

Manifest contents: slice architecture, platform/minos/sdk, SHA-256 and size of
every inspected image, its dependencies, the resolved closure, which image
provides each required symbol, the codegen content hash comparison, and the
versions of `nm`/`otool`/`lipo`/`vtool`. Paths are bundle-relative; no sandbox
paths, keys or plaintext are recorded.

Exit codes: `0` pass, `1` linkage/evidence failure, `2` usage or host-tool
error.

The content hash is a staleness guard: `frb_generated.dart` carries
`rustContentHash` and `frb_generated.rs` carries
`FLUTTER_RUST_BRIDGE_CODEGEN_CONTENT_HASH`. The linker requires **exactly one**
value on each side and equality. A missing hash (no `--rust-generated`, no
`frb_generated*.dart`, or a file without the constant) and a conflicting value
(two different hashes) both fail — a missing hash is not a pass. The same rule
is available standalone as `check-evidence.py content-hash`.

The Dart probe no longer hardcodes the hash: it reads
`RustLib.instance.rustContentHash` from the current generated code and compares
it with the real `frb_get_rust_content_hash()` C function reached through
`DynamicLibrary.process()`, so the check tracks an upstream codegen bump instead
of pinning a stale literal.

## Evidence parsers

```sh
# real locked cargo builds per stage, from CARGOKIT_VERBOSE=1 xcodebuild logs
tooling/ios/check-evidence.py cargo-invocations --log-dir <logs> --toolchain 1.95.0

# flutter test --machine events + the IOS_RUST_PROBE stage prints
tooling/ios/check-evidence.py probe --machine <log> --exit-code 0

# xcresulttool get test-results summary|tests JSON, IOSVoicePlaybackTests suite
tooling/ios/check-evidence.py xcresult --summary <summary.json> --tests <tests.json>

# Dart/Rust FRB content hash agreement
tooling/ios/check-evidence.py content-hash --dart app/lib/src/rust --rust-generated app/rust/src/frb_generated.rs

# one newline-free Flutter archive URL
tooling/ios/check-evidence.py flutter-archive-url --base <base> --archive <name>
```

Every subcommand prints one verdict line, takes an optional `--json PATH`, and
exits `0` pass / `1` evidence failure / `2` usage or environment error. Each
failure names the concrete problem. Its behaviour is pinned by
`test_check_evidence.py`, which drives the CLI on fixtures for each public
format; the xcresult fixtures document that they follow the public schema and
must be re-captured from a real Xcode run if Apple changes it.

## CI

`.github/workflows/ios-rust-acceptance.yml` is manual (`workflow_dispatch`)
only, with `permissions: contents: read`. It takes a **full 40-hex commit**,
checks out exactly that commit on `macos-15`, re-verifies HEAD, origin, tree
cleanliness and submodules, downloads the pinned Flutter archive after checking
its SHA-256 against the official release metadata, installs the pinned Rust
toolchain and targets, then runs the same script. The evidence directory is
created before anything can fail, and every provisioning/build step tees into
`logs/`, so a failure before or during `accept-rust.sh` still uploads its
original log; artifacts are uploaded on success *and* failure. It never pushes,
releases, signs or uploads anywhere but the run's own artifacts.

The clean-tree check is a *source entry* gate: it runs on the checked-out commit
before `pod install`/Flutter generate anything. Generated and build inputs that
appear later are recorded in `generated-changes.txt` and are never mistaken for
a dirty checkout, so no generated diff can be used to re-reject the run.

## Boundary

A green run means: the pinned simulator build, the XCTest bundle and the Dart
probe ran, the unsigned arm64 release linked, and the FRB symbols the Dart side
looks up are exported inside the final `.app`.

It does **not** mean iOS is supported on a real device. Still unproven here:

* device code signing, provisioning profiles and entitlements (nothing is signed);
* real audio capture/playback behaviour on hardware;
* LAN / peer-to-peer networking between real devices;
* HUKS / secure-storage behaviour on device;
* interoperability across all five migration domains.

Those need a signed device run and a separate evidence trail.
