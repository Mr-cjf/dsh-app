#!/usr/bin/env bash
# iOS Rust acceptance: build the Runner with the CocoaPods fallback for
# rust_lib_dsh_core, run RunnerTests and the Rust link probe on a simulator,
# link an unsigned arm64 release, and prove the FRB symbols the Dart side looks
# up are really exported by the final .app.
#
#   tooling/ios/accept-rust.sh --commit <40-hex sha>
#   tooling/ios/accept-rust.sh --commit <sha> --sim-udid <UDID> --log-dir /tmp/run
#
# Every version below is pinned: the run fails with the exact mismatch instead
# of quietly using another Flutter/Xcode/Rust/CocoaPods.
#
#   --commit SHA        required; must be the full 40-hex commit that is checked out
#   --sim-udid UDID     reuse this simulator (never deleted by this script)
#   --log-dir DIR       evidence directory; default outside the repo
#   --allow-dirty       skip the clean-worktree check (local debugging only)
#   --skip-probe        skip the on-device Rust link probe (local only, not accepted)
#   --skip-tests        skip RunnerTests (local only, not accepted)
#   --expect-remote URL expected git origin (default: dsh-app on GitHub)
#
# Outputs under --log-dir: logs/<step>.log, steps.tsv (real exit codes),
# tools.txt, manifest.txt, verdict.txt, xcresult/*.xcresult, linkage-*.json,
# cargo-invocations.txt, cargo-verdict.json, probe.machine.log, probe-verdict.json,
# xcresult-summary.json, xcresult-tests.json, xcresult-verdict.json,
# generated-changes.txt. Never prints keys or the whole environment.
#
# Boundary: a passing run is simulator evidence plus an unsigned arm64 link.
# It is NOT proof of on-device signing, audio, LAN, HUKS or all five domains.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(CDPATH= cd "$SCRIPT_DIR/../.." && pwd)
APP="$ROOT/app"
IOS_DIR="$APP/ios"

FLUTTER_VERSION=3.50.1
DART_VERSION=3.14.0
FRB_VERSION=2.13.0
RUST_VERSION=1.95.0
RUBY_VERSION=3.3.8
BUNDLER_VERSION=2.6.9
COCOAPODS_VERSION=1.16.2
XCODE_VERSION=16.4
XCODE_BUILD=16F6
IOS_SDK_VERSION=18.5
IOS_RUNTIME=com.apple.CoreSimulator.SimRuntime.iOS-18-5
DEFAULT_REMOTE=https://github.com/Mr-cjf/dsh-app.git

# Cargokit reads these; both writers set them explicitly and the vendored
# builder.dart validates each (builder.dart:150-196).
export CARGOKIT_RUST_TOOLCHAIN="$RUST_VERSION"
export CARGOKIT_CARGO_LOCKED=1
export COCOAPODS_DISABLE_STATS=true
# Cargokit logs the real `rustup run ... cargo build` line only at log.finer
# (build_tool/lib/src/util.dart:109) and pins the root logger to Level.INFO
# (logging.dart:35). This raises it to Level.ALL (build_tool.dart:32-35) so the
# invocation itself lands in the xcodebuild log; assert_cargo_flags then parses
# that line instead of grepping sources. Without it the step fails.
export CARGOKIT_VERBOSE=1

usage() { sed -n '2,28p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
die() { printf 'accept-rust: %s\n' "$*" >&2; exit 1; }
note() { printf 'accept-rust: %s\n' "$*"; }

commit=''
sim_udid=''
log_dir=''
allow_dirty=0
skip_probe=0
skip_tests=0
expect_remote="$DEFAULT_REMOTE"
fingerprint_before=''
SIM_UDID=''
DEBUG_APP=''
RELEASE_APP=''
while (($#)); do
  case "$1" in
    --commit) (($# >= 2)) || die "--commit needs a value"; commit=$2; shift 2 ;;
    --sim-udid) (($# >= 2)) || die "--sim-udid needs a value"; sim_udid=$2; shift 2 ;;
    --log-dir) (($# >= 2)) || die "--log-dir needs a value"; log_dir=$2; shift 2 ;;
    --expect-remote) (($# >= 2)) || die "--expect-remote needs a value"; expect_remote=$2; shift 2 ;;
    --allow-dirty) allow_dirty=1; shift ;;
    --skip-probe) skip_probe=1; shift ;;
    --skip-tests) skip_tests=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
done

[[ -n $commit ]] || die "--commit is required; refusing to accept an unpinned tree"
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "--commit must be a full lowercase 40-hex commit, got: $commit"

if [[ -z $log_dir ]]; then
  log_dir="${HOME}/dsh-ios-acceptance/$(date -u +%Y%m%dT%H%M%SZ)"
fi
mkdir -p "$log_dir"
LOG_DIR=$(CDPATH= cd "$log_dir" && pwd)
case "$LOG_DIR/" in
  "$ROOT"/*) die "log dir must live outside the checkout, got $LOG_DIR" ;;
esac
LOGS="$LOG_DIR/logs"
XCRESULT="$LOG_DIR/xcresult"
DERIVED="$LOG_DIR/derived"
mkdir -p "$LOGS" "$XCRESULT" "$DERIVED"
STEPS="$LOG_DIR/steps.tsv"
: > "$STEPS"

created_udid=''
cleanup() {
  local status=$?
  if [[ -n $created_udid ]]; then
    note "deleting simulator created by this run ($created_udid)"
    xcrun simctl shutdown "$created_udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$created_udid" >/dev/null 2>&1 || true
  fi
  # Any exit before the final verdict (a failed step) still leaves an explicit
  # not-accepted verdict, so a half-finished run can never be read as accepted.
  if [[ ! -f $LOG_DIR/verdict.txt ]]; then
    {
      printf 'accepted=0\n'
      printf 'commit=%s\n' "${commit:-unknown}"
      printf 'not_accepted_because=run ended before the final verdict (a step failed); see steps.tsv\n'
    } > "$LOG_DIR/verdict.txt" 2>/dev/null || true
  fi
  note "evidence: $LOG_DIR (exit $status)"
  exit "$status"
}
trap cleanup EXIT INT TERM

# run_step NAME CMD... - tees output, records the real exit code, then fails.
run_step() {
  local name=$1; shift
  local log="$LOGS/$name.log" start rc
  start=$(date +%s)
  note "step $name"
  set +e
  "$@" 2>&1 | tee "$log"
  rc=${PIPESTATUS[0]}
  set -e
  printf '%s\t%s\t%ss\n' "$name" "$rc" "$(( $(date +%s) - start ))" >> "$STEPS"
  (( rc == 0 )) || die "step $name failed with exit $rc (log: $log)"
}

# run_capture NAME CMD... - like run_step but only stores output, prints little.
capture_step() {
  local name=$1; shift
  local log="$LOGS/$name.log" rc
  set +e
  "$@" >"$log" 2>&1
  rc=$?
  set -e
  printf '%s\t%s\t-\n' "$name" "$rc" >> "$STEPS"
  (( rc == 0 )) || die "step $name failed with exit $rc (log: $log)"
}

json_field() { # json_field FILE FIELD
  python3 - "$1" "$2" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as handle:
    print(json.load(handle)[sys.argv[2]])
PY
}

# ---------------------------------------------------------------- host checks
check_host() {
  [[ $(uname -s) == Darwin ]] || die "this script runs on macOS only (got $(uname -s))"
  [[ -d $APP ]] || die "missing app directory: $APP"
  [[ -f $IOS_DIR/Podfile ]] || die "missing $IOS_DIR/Podfile; the Rust podspec is linked through CocoaPods"
  [[ -f $IOS_DIR/Runner.xcworkspace/contents.xcworkspacedata ]] || die "missing Runner.xcworkspace"

  for tool in git python3 flutter ruby bundle xcodebuild xcrun; do
    command -v "$tool" >/dev/null 2>&1 || die "required tool not on PATH: $tool"
  done

  # Xcode: exact version and build, and the exact iOS SDK. No "latest" fallback.
  xcodebuild -version > "$LOGS/xcodebuild-version.log" 2>&1
  local xcode_line build_line
  xcode_line=$(sed -n '1p' "$LOGS/xcodebuild-version.log")
  build_line=$(sed -n '2p' "$LOGS/xcodebuild-version.log")
  [[ $xcode_line == "Xcode $XCODE_VERSION" ]] \
    || die "needs Xcode $XCODE_VERSION, found: ${xcode_line:-none}"
  [[ $build_line == "Build version $XCODE_BUILD" ]] \
    || die "needs Xcode build $XCODE_BUILD, found: ${build_line:-none}"
  xcodebuild -showsdks > "$LOGS/xcode-sdks.log" 2>&1
  grep -q -- "-sdk iphoneos$IOS_SDK_VERSION" "$LOGS/xcode-sdks.log" \
    || die "missing iOS $IOS_SDK_VERSION device SDK (xcodebuild -showsdks has no iphoneos$IOS_SDK_VERSION)"
  grep -q -- "-sdk iphonesimulator$IOS_SDK_VERSION" "$LOGS/xcode-sdks.log" \
    || die "missing iOS $IOS_SDK_VERSION simulator SDK"

  # Flutter/Dart: the pinned SDK only; an older Flutter on PATH is a hard fail.
  flutter --version --machine > "$LOGS/flutter-version.json" 2>&1 \
    || die "flutter --version --machine failed"
  local fw dart
  fw=$(json_field "$LOGS/flutter-version.json" frameworkVersion)
  dart=$(json_field "$LOGS/flutter-version.json" dartSdkVersion)
  [[ $fw == "$FLUTTER_VERSION" ]] || die "needs Flutter $FLUTTER_VERSION, found: $fw"
  [[ $dart == "$DART_VERSION" ]] || die "needs Dart $DART_VERSION, found: $dart"

  # FRB must match between app/pubspec.yaml and app/rust/Cargo.toml.
  grep -q "flutter_rust_bridge: $FRB_VERSION" "$APP/pubspec.yaml" \
    || die "app/pubspec.yaml does not pin flutter_rust_bridge $FRB_VERSION"
  grep -qE "^flutter_rust_bridge *= *\"=?$FRB_VERSION\"" "$APP/rust/Cargo.toml" \
    || die "app/rust/Cargo.toml does not pin flutter_rust_bridge = \"=$FRB_VERSION\""

  # Rust: pinned toolchain plus both Apple targets.
  rustup run "$RUST_VERSION" rustc --version > "$LOGS/rustc.log" 2>&1 \
    || die "rustup toolchain $RUST_VERSION is not installed (rustup toolchain install $RUST_VERSION)"
  grep -q "^rustc $RUST_VERSION" "$LOGS/rustc.log" \
    || die "needs rustc $RUST_VERSION, found: $(cat "$LOGS/rustc.log")"
  rustup target list --installed --toolchain "$RUST_VERSION" > "$LOGS/rust-targets.log" 2>&1
  for target in aarch64-apple-ios aarch64-apple-ios-sim; do
    grep -qx "$target" "$LOGS/rust-targets.log" \
      || die "missing rust target $target for toolchain $RUST_VERSION"
  done

  # Ruby/Bundler/CocoaPods: exact versions through the Gemfile.
  ruby -v > "$LOGS/ruby.log" 2>&1
  grep -q "ruby $RUBY_VERSION" "$LOGS/ruby.log" \
    || die "needs Ruby $RUBY_VERSION, found: $(cat "$LOGS/ruby.log")"
  bundle -v > "$LOGS/bundler.log" 2>&1
  grep -q "$BUNDLER_VERSION" "$LOGS/bundler.log" \
    || die "needs Bundler $BUNDLER_VERSION, found: $(cat "$LOGS/bundler.log")"
}

# --------------------------------------------------------------- repo identity
worktree_fingerprint() {
  # A source fingerprint: HEAD plus every tracked/untracked deviation, hashed.
  # It deliberately ignores Pods/, build output and anything .gitignore drops,
  # so pod install/pod get do not look like source edits.
  {
    git -C "$ROOT" rev-parse HEAD
    git -C "$ROOT" status --porcelain --untracked-files=normal
  } | shasum -a 256 | awk '{print $1}'
}

check_repo() {
  local head toplevel remote dirty
  toplevel=$(git -C "$ROOT" rev-parse --show-toplevel)
  [[ $(CDPATH= cd "$toplevel" && pwd -P) == $(CDPATH= cd "$ROOT" && pwd -P) ]] \
    || die "script root $ROOT is not the git top level ($toplevel)"
  head=$(git -C "$ROOT" rev-parse HEAD)
  [[ $head == "$commit" ]] \
    || die "checked-out HEAD is $head, not the requested commit $commit"
  remote=$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)
  [[ $remote == "$expect_remote" ]] \
    || die "origin is '${remote:-none}', expected $expect_remote (pass --expect-remote for a fork)"
  if [[ -e $ROOT/.gitmodules ]] || [[ -n $(git -C "$ROOT" submodule status 2>/dev/null) ]]; then
    die "submodules are not part of this acceptance contract"
  fi
  dirty=$(git -C "$ROOT" status --porcelain)
  if [[ -n $dirty ]]; then
    if (( allow_dirty )); then
      note "worktree is dirty (--allow-dirty): this run is local debugging evidence"
      printf '%s\n' "$dirty" > "$LOG_DIR/dirty-worktree.txt"
    else
      printf '%s\n' "$dirty" > "$LOG_DIR/dirty-worktree.txt"
      die "worktree is dirty; evidence would not match $commit (see dirty-worktree.txt)"
    fi
  fi
  fingerprint_before=$(worktree_fingerprint)
  {
    printf 'commit=%s\n' "$commit"
    printf 'tree=%s\n' "$(git -C "$ROOT" rev-parse "$commit^{tree}")"
    printf 'origin=%s\n' "$remote"
    printf 'dirty=%s\n' "$([[ -n $dirty ]] && echo yes || echo no)"
    git -C "$ROOT" log -1 --format='subject=%s' "$commit"
  } > "$LOG_DIR/repo-identity.txt"
}

# ------------------------------------------------------------- dependencies
setup_ruby() {
  # A shim keeps Flutter's own internal `pod install` on the pinned CocoaPods.
  mkdir -p "$LOG_DIR/bin"
  export BUNDLE_PATH="$LOG_DIR/bundle"
  export BUNDLE_APP_CONFIG="$LOG_DIR/.bundle"

  if [[ -f $SCRIPT_DIR/Gemfile.lock ]]; then
    note "Gemfile.lock present: installing frozen (no implicit gem upgrades)"
    export BUNDLE_GEMFILE="$SCRIPT_DIR/Gemfile"
    export BUNDLE_FROZEN=true
    run_step gems-install bundle install --jobs 4 --retry 2
    capture_step gems-verify bundle exec pod --version
    grep -qx "$COCOAPODS_VERSION" "$LOGS/gems-verify.log" \
      || die "needs CocoaPods $COCOAPODS_VERSION from the lock, got: $(cat "$LOGS/gems-verify.log")"
  else
    # No reviewed lock yet: generate one with the real tool outside the repo,
    # keep it as an artifact for review, and say so. Never hand-written, never
    # auto-committed.
    note "no tooling/ios/Gemfile.lock: generating one with bundle (reviewable artifact)"
    cp "$SCRIPT_DIR/Gemfile" "$LOG_DIR/Gemfile"
    export BUNDLE_GEMFILE="$LOG_DIR/Gemfile"
    export BUNDLE_FROZEN=false
    run_step gems-bootstrap bundle install --jobs 4 --retry 2
    [[ -f $LOG_DIR/Gemfile.lock ]] || die "bundle install did not produce $LOG_DIR/Gemfile.lock"
    cp "$LOG_DIR/Gemfile.lock" "$LOG_DIR/Gemfile.lock.generated"
    capture_step gems-verify bundle exec pod --version
    grep -qx "$COCOAPODS_VERSION" "$LOGS/gems-verify.log" \
      || die "Gemfile resolved CocoaPods $(cat "$LOGS/gems-verify.log"), expected $COCOAPODS_VERSION"
    printf 'Gemfile.lock was generated by bundle during this run; it is not committed.\n' \
      > "$LOG_DIR/GEMFILE_LOCK_GENERATED.txt"
  fi

  printf '#!/bin/sh\nexec "%s" exec pod "$@"\n' "$(command -v bundle)" > "$LOG_DIR/bin/pod"
  chmod +x "$LOG_DIR/bin/pod"
  PATH="$LOG_DIR/bin:$PATH"
  export PATH
  capture_step pod-tool pod --version
}

# ------------------------------------------------------------- dependencies
pub_get() {
  cd "$APP"
  run_step pub-get flutter pub get --enforce-lockfile
  cd "$ROOT"
}

pod_install() {
  cd "$IOS_DIR"
  if [[ -f Podfile.lock ]]; then
    note "Podfile.lock present: pod install --deployment (no silent upgrades)"
    run_step pod-install pod install --deployment
  else
    note "no Podfile.lock: generating one with pod install (reviewable artifact)"
    run_step pod-install pod install
    cp Podfile.lock "$LOG_DIR/Podfile.lock.generated"
    printf 'Podfile.lock was generated by pod install during this run; it is not committed.\n' \
      > "$LOG_DIR/PODFILE_LOCK_GENERATED.txt"
  fi
  cd "$ROOT"
}

# ------------------------------------------------------------------ simulator
select_simulator() {
  xcrun simctl list devices --json > "$LOGS/simctl-devices.json"
  xcrun simctl list runtimes --json > "$LOGS/simctl-runtimes.json"
  python3 - "$LOGS/simctl-runtimes.json" "$IOS_RUNTIME" <<'PY' \
    || die "iOS $IOS_RUNTIME simulator runtime is not installed; install it in Xcode (no fallback)"
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as handle:
    runtimes = json.load(handle)["runtimes"]
wanted = sys.argv[2]
found = [r for r in runtimes if r.get("identifier") == wanted and r.get("isAvailable")]
if not found:
    sys.exit("missing runtime %s" % wanted)
print("%s %s" % (found[0].get("name"), found[0].get("version")))
PY
  if [[ -n $sim_udid ]]; then
    local state
    state=$(python3 - "$LOGS/simctl-devices.json" "$sim_udid" "$IOS_RUNTIME" <<'PY' || true
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as handle:
    groups = json.load(handle)["devices"]
udid, runtime = sys.argv[2], sys.argv[3]
for key, devices in groups.items():
    for device in devices:
        if device.get("udid") == udid:
            if key != runtime:
                sys.exit("device %s uses runtime %s, not %s" % (udid, key, runtime))
            if not device.get("isAvailable"):
                sys.exit("device %s is unavailable" % udid)
            print(device.get("state", "Unknown"))
            sys.exit(0)
sys.exit("device %s not found" % udid)
PY
)
    [[ -n $state ]] || die "reused simulator $sim_udid is missing or not on iOS $IOS_SDK_VERSION"
    SIM_UDID=$sim_udid
    note "reusing simulator $SIM_UDID (state: $state); this run will not delete it"
    if [[ $state != Booted ]]; then
      run_step sim-boot xcrun simctl boot "$SIM_UDID"
    fi
  else
    local picked udid
    picked=$(python3 - "$LOGS/simctl-devices.json" "$IOS_RUNTIME" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as handle:
    groups = json.load(handle)["devices"]
runtime = sys.argv[2]
candidates = [d for d in groups.get(runtime, [])
              if d.get("isAvailable") and d.get("name", "").startswith("iPhone")]
if not candidates:
    sys.exit(0)
booted = [d for d in candidates if d.get("state") == "Booted"]
chosen = (booted or candidates)[0]
print("%s\t%s" % (chosen["udid"], chosen.get("name", "?")))
PY
)
    if [[ -n $picked ]]; then
      udid=${picked%%$'\t'*}
      note "using existing iPhone simulator ${picked#*$'\t'} ($udid)"
      SIM_UDID=$udid
      if ! xcrun simctl list devices --json | python3 -c '
import json, sys
groups = json.load(sys.stdin)["devices"]
udid = sys.argv[1]
print(any(d.get("udid") == udid and d.get("state") == "Booted" for ds in groups.values() for d in ds))
' "$SIM_UDID" | grep -qx True; then
        run_step sim-boot xcrun simctl boot "$SIM_UDID"
      fi
    else
      local devtype
      devtype=$(xcrun simctl list devicetypes --json | python3 -c '
import json, sys
types = [t for t in json.load(sys.stdin)["devicetypes"] if "iPhone" in t["identifier"]]
print(types[-1]["identifier"] if types else "")
')
      [[ -n $devtype ]] || die "no iPhone simulator device type is installed in this Xcode"
      SIM_UDID=$(xcrun simctl create "dsh-accept-${commit:0:8}" "$devtype" "$IOS_RUNTIME")
      [[ -n $SIM_UDID ]] || die "simctl create returned no UDID"
      created_udid=$SIM_UDID
      note "created simulator $SIM_UDID ($devtype, $IOS_RUNTIME); it will be deleted on exit"
      run_step sim-boot xcrun simctl boot "$SIM_UDID"
    fi
    run_step sim-bootstatus xcrun simctl bootstatus "$SIM_UDID" -b
  fi
  printf 'udid=%s\nruntime=%s\ncreated_by_run=%s\n' "$SIM_UDID" "$IOS_RUNTIME" "$created_udid" \
    > "$LOG_DIR/simulator.txt"
}

# --------------------------------------------------------------- build & test
build_debug_sim() {
  cd "$IOS_DIR"
  run_step xcode-debug xcodebuild \
    -workspace Runner.xcworkspace \
    -scheme Runner \
    -configuration Debug \
    -sdk iphonesimulator \
    -destination "id=$SIM_UDID" \
    -derivedDataPath "$DERIVED/debug" \
    -resultBundlePath "$XCRESULT/debug-build.xcresult" \
    COMPILER_INDEX_STORE_ENABLE=NO \
    build
  DEBUG_APP="$DERIVED/debug/Build/Products/Debug-iphonesimulator/Runner.app"
  [[ -d $DEBUG_APP ]] || die "debug build produced no Runner.app at $DEBUG_APP"
  cd "$ROOT"
}

run_runner_tests() {
  cd "$IOS_DIR"
  # RunnerTests is an XCTest bundle inside the Runner scheme: it must run on a
  # simulator through xcodebuild, never through host `flutter test`.
  local bundle="$XCRESULT/RunnerTests-debug.xcresult"
  run_step xcode-runnertests xcodebuild \
    -workspace Runner.xcworkspace \
    -scheme Runner \
    -configuration Debug \
    -sdk iphonesimulator \
    -destination "id=$SIM_UDID" \
    -derivedDataPath "$DERIVED/tests" \
    -resultBundlePath "$bundle" \
    -only-testing:RunnerTests \
    COMPILER_INDEX_STORE_ENABLE=NO \
    test
  cd "$ROOT"

  # A produced .xcresult is not proof that any test ran. `xcresulttool get
  # test-results` is the current JSON interface (Xcode 16): summary gives the
  # counters, tests gives the tree that shows the IOSVoicePlaybackTests suite
  # really executed a passed leaf. Both are captured verbatim; the parser fails
  # closed on an unknown schema instead of guessing, and the raw JSON plus the
  # tool help stay in the evidence directory for the macOS follow-up.
  [[ -d $bundle ]] || die "RunnerTests produced no xcresult bundle at $bundle"
  xcrun xcresulttool get test-results summary --path "$bundle" \
    > "$LOGS/xcresult-summary.json" 2> "$LOGS/xcresult-summary.stderr.log" \
    || die "xcresulttool test-results summary failed; see $LOGS/xcresult-summary.stderr.log"
  xcrun xcresulttool get test-results tests --path "$bundle" \
    > "$LOGS/xcresult-tests.json" 2> "$LOGS/xcresult-tests.stderr.log" \
    || die "xcresulttool test-results tests failed; see $LOGS/xcresult-tests.stderr.log"
  xcrun xcresulttool get test-results summary --help \
    > "$LOG_DIR/xcresulttool-summary-help.txt" 2>&1 || true
  python3 "$SCRIPT_DIR/check-evidence.py" xcresult \
    --summary "$LOGS/xcresult-summary.json" \
    --tests "$LOGS/xcresult-tests.json" \
    --suite IOSVoicePlaybackTests \
    --json "$LOG_DIR/xcresult-verdict.json" \
    || die "RunnerTests did not run the IOSVoicePlaybackTests suite cleanly (see xcresult-verdict.json)"
}

run_probe() {
  cd "$APP"
  # `flutter test --machine` emits one JSON event per line (pub test's JSON
  # reporter): testStart/testDone/print/error/done. Its exit code and those
  # events are the only evidence; a human line like `IOS_RUST_PROBE PASS link`
  # on its own proves nothing. check-evidence.py requires all three probe tests
  # to pass, all three stage prints, no skip, one framework `done` with
  # success=true, and exit 0.
  local machine="$LOGS/probe.machine.log" rc
  set +e
  flutter test --machine integration_test/ios_rust_link_probe_test.dart \
    -d "$SIM_UDID" > "$machine" 2> "$LOGS/probe.stderr.log"
  rc=$?
  set -e
  printf 'probe\t%s\t-\n' "$rc" >> "$STEPS"
  if ! python3 "$SCRIPT_DIR/check-evidence.py" probe \
      --machine "$machine" --exit-code "$rc" --json "$LOG_DIR/probe-verdict.json"; then
    note "raw probe machine log kept at $machine (stderr: $LOGS/probe.stderr.log)"
    tail -n 40 "$LOGS/probe.stderr.log" >&2 || true
    die "probe evidence failed (see probe-verdict.json)"
  fi
  # Human-readable copy for review only; the machine log stays untouched and is
  # the evidence that matters.
  python3 - "$machine" > "$LOGS/probe.log" <<'PY' || true
import json, sys
with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as handle:
    for line in handle:
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if event.get("type") == "print":
            print(event.get("message", ""))
PY
  cd "$ROOT"
}

build_release_arm64() {
  cd "$IOS_DIR"
  # Unsigned device build: proves link + strip for arm64 without any identity.
  run_step xcode-release xcodebuild \
    -workspace Runner.xcworkspace \
    -scheme Runner \
    -configuration Release \
    -sdk iphoneos \
    -destination "generic/platform=iOS" \
    -derivedDataPath "$DERIVED/release" \
    -resultBundlePath "$XCRESULT/release-build.xcresult" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    COMPILER_INDEX_STORE_ENABLE=NO \
    build
  RELEASE_APP="$DERIVED/release/Build/Products/Release-iphoneos/Runner.app"
  [[ -d $RELEASE_APP ]] || die "release build produced no Runner.app at $RELEASE_APP"
  cd "$ROOT"
}

assert_cargo_flags() {
  # CARGOKIT_VERBOSE=1 (exported above) makes cargokit log the invocation it
  # actually runs — `rustup run <toolchain> cargo build --locked ... --target
  # <triple>` (build_tool/lib/src/util.dart:109, builder.dart:187-210) — into the
  # xcodebuild logs. The parser reads that line, never a source grep and never an
  # INFO 'Building ... for' message. It requires one locked build for the Debug
  # simulator stage (aarch64-apple-ios-sim) and one for the Release device stage
  # (aarch64-apple-ios), the pinned toolchain on every visible build, and it
  # fails on a stray build (wrong toolchain, missing --locked, foreign target).
  # There is no fallback: no real command line means the step fails.
  python3 "$SCRIPT_DIR/check-evidence.py" cargo-invocations \
    --log-dir "$LOGS" \
    --toolchain "$RUST_VERSION" \
    --commands-out "$LOG_DIR/cargo-invocations.txt" \
    --json "$LOG_DIR/cargo-verdict.json" \
    || die "needs a real locked cargo build per stage with CARGOKIT_VERBOSE=1; the source-grep fallback was removed"
}

record_generated_changes() {
  # pod install rewrites tracked Xcode files (Runner.xcworkspace) and creates
  # Pods/. That is build input, never a source edit: record what changed and
  # the worktree fingerprint, and never `git add` anything.
  local now
  now=$(worktree_fingerprint)
  {
    printf 'pinned_commit=%s\n' "$commit"
    printf 'pinned_tree=%s\n' "$(git -C "$ROOT" rev-parse "$commit^{tree}")"
    printf 'worktree_fingerprint_before=%s\n' "$fingerprint_before"
    printf 'worktree_fingerprint_after=%s\n' "$now"
    printf -- '-- git status --porcelain (after pub get/pod install) --\n'
    git -C "$ROOT" status --porcelain
    printf -- '-- tracked generated files --\n'
    git -C "$ROOT" diff --stat -- app/ios/Runner.xcworkspace 2>/dev/null || true
  } > "$LOG_DIR/generated-changes.txt"
  if git -C "$ROOT" diff --quiet -- app/ios/Runner.xcworkspace; then
    note "Runner.xcworkspace unchanged; CocoaPods integration came from Pods/ only"
  else
    note "Runner.xcworkspace was rewritten by pod install (recorded, not staged)"
  fi
}

# ------------------------------------------------------------------ linkage
app_archs() { # app_archs /path/to/Foo.app -> space separated architectures
  local exe
  exe=$(plutil -extract CFBundleExecutable raw -o - "$1/Info.plist")
  [[ -n $exe ]] || die "cannot read CFBundleExecutable from $1/Info.plist"
  xcrun lipo -archs "$1/$exe"
}

check_linkage() {
  local dart_dir="$APP/lib/src/rust" rust_gen="$APP/rust/src/frb_generated.rs"
  local debug_archs release_archs
  [[ -f $rust_gen ]] || die "missing generated Rust FFI file: $rust_gen"
  debug_archs=$(app_archs "$DEBUG_APP")

  # Debug simulator .app: the exact bundle RunnerTests ran against.
  run_step linkage-debug python3 "$SCRIPT_DIR/check-rust-linkage.py" \
    --app "debug-sim=$DEBUG_APP" \
    --dart "$dart_dir" \
    --rust-generated "$rust_gen" \
    --arch "${debug_archs%% *}" \
    --out "$LOG_DIR/linkage-debug.json"

  # Release device .app: arm64 only, unsigned, final product (not the .a).
  release_archs=$(app_archs "$RELEASE_APP")
  [[ $release_archs == arm64 ]] \
    || die "release app executable is not arm64-only (archs: ${release_archs:-none})"
  run_step linkage-release python3 "$SCRIPT_DIR/check-rust-linkage.py" \
    --app "release-arm64=$RELEASE_APP" \
    --dart "$dart_dir" \
    --rust-generated "$rust_gen" \
    --arch arm64 \
    --out "$LOG_DIR/linkage-release.json"
}

record_tools() {
  # Versions only: never dump the environment, never print credentials.
  {
    printf 'commit=%s\n' "$commit"
    printf 'xcodebuild=%s\n' "$(sed -n '1p' "$LOGS/xcodebuild-version.log")"
    printf 'xcode_build=%s\n' "$(sed -n '2p' "$LOGS/xcodebuild-version.log")"
    printf 'swift=%s\n' "$(xcrun swift --version 2>&1 | sed -n '1p')"
    printf 'flutter=%s\n' "$(sed -n 's/.*"frameworkVersion" *: *"\([^"]*\)".*/\1/p' "$LOGS/flutter-version.json")"
    printf 'dart=%s\n' "$(sed -n 's/.*"dartSdkVersion" *: *"\([^"]*\)".*/\1/p' "$LOGS/flutter-version.json")"
    printf 'rustc=%s\n' "$(cat "$LOGS/rustc.log")"
    printf 'ruby=%s\n' "$(cat "$LOGS/ruby.log")"
    printf 'bundler=%s\n' "$(cat "$LOGS/bundler.log")"
    printf 'cocoapods=%s\n' "$(cat "$LOGS/gems-verify.log")"
    printf 'nm=%s\n' "$(xcrun --find nm)"
    printf 'otool=%s\n' "$(xcrun --find otool)"
    printf 'lipo=%s\n' "$(xcrun --find lipo)"
    printf 'vtool=%s\n' "$(xcrun --find vtool)"
  } > "$LOG_DIR/tools.txt"
}

write_manifest() {
  local rel
  {
    printf 'kind=ios-rust-acceptance\n'
    printf 'commit=%s\n' "$commit"
    printf 'source_tree=%s\n' "$(git -C "$ROOT" rev-parse "$commit^{tree}")"
    printf 'flutter=%s dart=%s frb=%s rust=%s\n' \
      "$FLUTTER_VERSION" "$DART_VERSION" "$FRB_VERSION" "$RUST_VERSION"
    printf 'xcode=%s build=%s ios_sdk=%s\n' "$XCODE_VERSION" "$XCODE_BUILD" "$IOS_SDK_VERSION"
    printf 'ruby=%s bundler=%s cocoapods=%s\n' \
      "$RUBY_VERSION" "$BUNDLER_VERSION" "$COCOAPODS_VERSION"
    printf 'simulator_udid=%s\n' "${SIM_UDID:-none}"
    printf 'simulator_created_by_run=%s\n' "${created_udid:-none}"
    for rel in steps.tsv tools.txt repo-identity.txt generated-changes.txt \
               cargo-invocations.txt cargo-verdict.json \
               probe.machine.log probe-verdict.json \
               xcresult-summary.json xcresult-tests.json xcresult-verdict.json \
               xcresulttool-summary-help.txt \
               simulator.txt linkage-debug.json linkage-release.json \
               Gemfile.lock.generated Podfile.lock.generated; do
      [[ -f $LOG_DIR/$rel ]] && printf 'artifact=%s\n' "$rel"
    done
    printf -- '-- xcresult --\n'
    find "$XCRESULT" -maxdepth 1 -name '*.xcresult' -exec basename {} \; | sort | sed 's/^/artifact=xcresult\//'
    printf -- '-- boundary --\n'
    printf 'simulator evidence + unsigned arm64 link; not device signing, audio, LAN, HUKS or five-domain proof\n'
  } > "$LOG_DIR/manifest.txt"
}

summarize() {
  local failed=0
  while IFS=$'\t' read -r name rc _; do
    [[ -n $name ]] || continue
    printf '  %-22s exit=%s\n' "$name" "$rc"
    [[ $rc == 0 ]] || failed=1
  done < "$STEPS"
  (( failed == 0 )) || die "one or more steps failed; see $STEPS"
}

# A skipped stage is not a passing one: the run is still useful locally, but it
# must never be reported (or uploaded as CI evidence) as an accepted run.
write_verdict() {
  accepted=1
  not_accepted_because=''
  # A failing step already exits through run_step/die, so this only records the
  # deliberately skipped stages that let a run finish without being accepted.
  if (( skip_tests )); then
    accepted=0
    not_accepted_because='RunnerTests skipped (--skip-tests)'
  fi
  if (( skip_probe )); then
    accepted=0
    not_accepted_because="${not_accepted_because:+$not_accepted_because; }Rust link probe skipped (--skip-probe)"
  fi
  {
    printf 'accepted=%s\n' "$accepted"
    printf 'commit=%s\n' "$commit"
    if [[ -n $not_accepted_because ]]; then
      printf 'not_accepted_because=%s\n' "$not_accepted_because"
    fi
  } > "$LOG_DIR/verdict.txt"
}

report_verdict() {
  if (( accepted )); then
    note "PASS: simulator build, RunnerTests (with xcresult counts), Rust link probe"
    note "      (machine events), real locked cargo builds for both stages, unsigned"
    note "      arm64 link and FRB symbol export all verified for $commit"
  else
    note "LOCAL-ONLY: $not_accepted_because"
    note "      this run is NOT accepted evidence; rerun without the skip flags"
  fi
  note "evidence: $LOG_DIR"
}

# --------------------------------------------------------------------- main
check_host
check_repo
setup_ruby
pub_get
pod_install
record_generated_changes
select_simulator
build_debug_sim
if (( skip_tests )); then
  note "RunnerTests skipped (--skip-tests); this is not CI-grade evidence"
else
  run_runner_tests
fi
if (( skip_probe )); then
  note "Rust link probe skipped (--skip-probe); this is not CI-grade evidence"
else
  run_probe
fi
build_release_arm64
assert_cargo_flags
check_linkage
record_tools
write_manifest
summarize
write_verdict
report_verdict
