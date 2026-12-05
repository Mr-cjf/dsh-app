#!/usr/bin/env python3
"""Fail-closed parsers for the iOS Rust acceptance evidence.

Each subcommand turns raw tool output into one structured verdict and exits
nonzero on the first unmet requirement:

  cargo-invocations    real `rustup run <toolchain> cargo build --locked ...`
                       per build stage, parsed from xcodebuild logs captured
                       with CARGOKIT_VERBOSE=1
  probe                `flutter test --machine` events plus the
                       IOS_RUST_PROBE stage prints
  xcresult             `xcrun xcresulttool get test-results summary|tests` JSON
  content-hash         exactly one Dart rustContentHash that equals one Rust
                       FLUTTER_RUST_BRIDGE_CODEGEN_CONTENT_HASH
  flutter-archive-url  one newline-free Flutter archive URL from base+archive

Exit codes: 0 pass, 1 evidence failure, 2 usage or environment error.

Evidence parser only: it never runs a build, a test or xcresulttool, never
edits sources, and never invents a missing value. Output it does not recognise
is a failure, not a pass. Standard library only; ASCII output.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys

# --------------------------------------------------------------- cargo builds

# The invocation cargokit really runs (builder.dart:187-210):
#   rustup run <toolchain> cargo build --locked <flags> --manifest-path ...
#   -p <pkg> [--release] --target <triple> --target-dir ...
# It is logged at log.finer (build_tool/lib/src/util.dart:109) and the root
# logger is pinned to Level.INFO (build_tool/lib/src/logging.dart:35), so only
# CARGOKIT_VERBOSE=1 (build_tool.dart:32-35) makes it appear in the log.
BUILD_CMD_RE = re.compile(r"rustup\s+run\s+(\S+)\s+cargo\s+build(?:\s+(.*))?$")
LOCKED_RE = re.compile(r"(?:^|\s)--locked(?:\s|$)")
TARGET_RE = re.compile(r"(?:^|\s)--target\s+(\S+)")

# One real build per stage, with that stage's ABI. The debug stage builds the
# simulator slice, the release stage the device slice; a build for the other
# ABI is a different build and never covers the stage.
STAGE_TARGETS = {
    "debug": "aarch64-apple-ios-sim",
    "release": "aarch64-apple-ios",
}
STAGE_LOGS = {
    "debug": "xcode-debug.log",
    "release": "xcode-release.log",
}
CARGO_LOG_PREFIX = "xcode-"
CARGO_LOG_SUFFIX = ".log"

PROBE_STAGES = (
    "bootstrap loads dsh_core and exposes the FRB exports",
    "backup store encrypts, authenticates and rejects bad bases",
    "noise initiator draws real OS entropy for the first handshake",
)
PROBE_STAGE_TAGS = ("link", "backup-store", "noise-handshake")
# flutter_tools test protocol (machine mode) event types; anything else means
# this parser is looking at output it does not understand.
KNOWN_EVENTS = {
    "start", "allSuites", "suite", "group", "testStart", "testDone", "print",
    "message", "error", "done", "debug",
}

DART_HASH_RE = re.compile(r"int get rustContentHash => (-?\d+)")
RUST_HASH_RE = re.compile(
    r"FLUTTER_RUST_BRIDGE_CODEGEN_CONTENT_HASH:\s*i32\s*=\s*(-?\d+)"
)

XCSUMMARY_INTS = ("totalTestCount", "passedTests", "failedTests", "skippedTests")


class EvidenceError(Exception):
    """An evidence failure (exit 1)."""


class UsageError(Exception):
    """Bad invocation or missing input (exit 2)."""


# --------------------------------------------------------------------- helpers

def read_text(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError as exc:
        raise UsageError("cannot read %s: %s" % (path, exc))


def load_json(path, label):
    text = read_text(path)
    try:
        return json.loads(text)
    except json.JSONDecodeError as exc:
        raise EvidenceError(
            "%s is not valid JSON (%s); the raw output is kept for review"
            % (label, exc)
        )


def write_json(path, payload):
    if not path:
        return
    parent = os.path.dirname(os.path.abspath(path))
    if parent:
        os.makedirs(parent, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(payload, indent=2, sort_keys=True) + "\n")


def toolchain_ok(token, version):
    """`1.95.0` or a host-qualified `1.95.0-<host>` (rustup.dart:77)."""
    return token == version or token.startswith(version + "-")


# -------------------------------------------------------------- cargo evidence

def cargo_invocations(log_dir, toolchain):
    if not os.path.isdir(log_dir):
        raise UsageError("log directory does not exist: %s" % log_dir)

    invocations = []
    for name in sorted(os.listdir(log_dir)):
        if not (name.startswith(CARGO_LOG_PREFIX) and name.endswith(CARGO_LOG_SUFFIX)):
            continue
        path = os.path.join(log_dir, name)
        if not os.path.isfile(path):
            continue
        for lineno, raw in enumerate(read_text(path).splitlines(), 1):
            match = BUILD_CMD_RE.search(raw.strip())
            if not match:
                continue
            rest = match.group(2) or ""
            target_match = TARGET_RE.search(rest)
            invocations.append({
                "log": name,
                "line": lineno,
                "toolchain": match.group(1),
                "locked": bool(LOCKED_RE.search(rest)),
                "target": target_match.group(1) if target_match else None,
                "command": raw.strip(),
            })

    if not invocations:
        raise EvidenceError(
            "no real `rustup run <toolchain> cargo build` line in the xcode "
            "logs: set CARGOKIT_VERBOSE=1 so cargokit logs the command "
            "(build_tool/lib/src/util.dart:109). An INFO 'Building ... for' "
            "line, a source grep or an exported env var is not build evidence."
        )

    # Every visible cargo build must be the pinned, locked, in-contract build;
    # one stray build (wrong toolchain, no --locked, foreign target) fails the
    # run instead of being averaged away.
    problems = []
    for entry in invocations:
        where = "%s:%d" % (entry["log"], entry["line"])
        allowed = sorted(set(STAGE_TARGETS.values()))
        if not toolchain_ok(entry["toolchain"], toolchain):
            problems.append("%s rustup toolchain %r is not %s"
                            % (where, entry["toolchain"], toolchain))
        if not entry["locked"]:
            problems.append("%s cargo build has no --locked (Cargo.lock could be "
                            "rewritten)" % where)
        if entry["target"] is None:
            problems.append("%s cargo build has no --target" % where)
        elif entry["target"] not in allowed:
            problems.append("%s cargo --target %s is not one of %s"
                            % (where, entry["target"], ", ".join(allowed)))

    stages = {}
    for stage, target in STAGE_TARGETS.items():
        log_name = STAGE_LOGS[stage]
        hits = [
            entry for entry in invocations
            if entry["log"] == log_name
            and entry["target"] == target
            and entry["locked"]
            and toolchain_ok(entry["toolchain"], toolchain)
        ]
        if not hits:
            problems.append(
                "stage %s (%s): no locked `rustup run %s... cargo build ... "
                "--target %s` line" % (stage, log_name, toolchain, target)
            )
        else:
            stages[stage] = {"target": target, "log": log_name,
                             "line": hits[0]["line"]}

    if problems:
        raise EvidenceError(
            "cargo invocation evidence failed:\n"
            + "\n".join("  " + item for item in problems)
        )
    return {
        "toolchain": toolchain,
        "targets": sorted({entry["target"] for entry in invocations}),
        "stages": stages,
        "invocations": invocations,
    }


# -------------------------------------------------------------- probe evidence

def parse_machine_events(text, source):
    """flutter test --machine writes one JSON event per line. Non-JSON lines
    (a human or verbose log mixed into the same file) are skipped, but a line
    that looks like JSON and does not parse, an event without a known `type`,
    or a non-object event is a hard failure: silent truncation must not look
    clean."""
    events = []
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line[0] not in "{[":
            continue
        try:
            payload = json.loads(line)
        except json.JSONDecodeError as exc:
            raise EvidenceError(
                "%s:%d looks like a machine event but is not valid JSON (%s)"
                % (source, lineno, exc)
            )
        items = payload if isinstance(payload, list) else [payload]
        for item in items:
            if not isinstance(item, dict):
                raise EvidenceError(
                    "%s:%d event is not a JSON object (%r)" % (source, lineno, item)
                )
            kind = item.get("type")
            if kind not in KNOWN_EVENTS:
                raise EvidenceError(
                    "%s:%d has unknown event type %r; the tool output format "
                    "changed and must be re-reviewed" % (source, lineno, kind)
                )
            events.append(item)
    return events


def _note_probe_message(message, stage_pass, stage_fail):
    for tag in PROBE_STAGE_TAGS:
        if ("IOS_RUST_PROBE PASS %s" % tag) in message:
            stage_pass.add(tag)
    if "IOS_RUST_PROBE FAIL" in message:
        stage_fail.append(message.strip())


def probe_evidence(machine_path, exit_code):
    if not os.path.isfile(machine_path):
        raise UsageError("probe machine log does not exist: %s" % machine_path)
    events = parse_machine_events(read_text(machine_path), machine_path)
    if not events:
        raise EvidenceError(
            "no flutter test --machine events in %s; a human or verbose log is "
            "not proof that the probe ran" % machine_path
        )

    names, passed_names = {}, []
    failures, errors, done = [], [], []
    stage_pass, stage_fail = set(), []

    for event in events:
        kind = event["type"]
        if kind == "testStart":
            test = event.get("test")
            if not isinstance(test, dict) or "id" not in test:
                raise EvidenceError(
                    "%s: testStart event without test.id; unknown machine format"
                    % machine_path
                )
            names[test["id"]] = test.get("name")
        elif kind == "testDone":
            if event.get("hidden"):
                continue
            test_id = event.get("testID")
            name = names.get(test_id)
            if name is None:
                raise EvidenceError(
                    "%s: testDone for unseen testID %r; unknown machine format"
                    % (machine_path, test_id)
                )
            if event.get("skipped"):
                failures.append({"id": test_id, "name": name,
                                 "result": "skipped"})
            elif event.get("result") == "success":
                passed_names.append(name)
            else:
                failures.append({"id": test_id, "name": name,
                                 "result": event.get("result")})
        elif kind == "error":
            errors.append(event)
        elif kind == "print":
            message = event.get("message") or ""
            _note_probe_message(message, stage_pass, stage_fail)
        elif kind == "message":
            # Some flutter_tools builds deliver test prints under `message`
            # instead of `print`; the stage text is what matters, the wrapper
            # is not. Unknown wrappers with no IOS_RUST_PROBE text simply do
            # not count, so a wrapped PASS cannot be silently lost either.
            _note_probe_message(event.get("message") or "", stage_pass, stage_fail)
        elif kind == "done":
            done.append(event)

    problems = []
    if failures:
        problems.append("not-successful testDone event(s): %r" % failures)
    if errors:
        problems.append("%d error event(s); the run did not even start cleanly"
                        % len(errors))
    # A group() in the test file makes package:test report "<group> <name>"; the
    # stage name itself must still be the tail of a passed test, so nothing is
    # dropped when the name is prefixed.
    def covered(stage):
        return any(name == stage or (name or "").endswith(" " + stage)
                   for name in passed_names)

    missing_tests = [name for name in PROBE_STAGES if not covered(name)]
    if missing_tests:
        problems.append("test(s) did not report a successful testDone: %s"
                        % "; ".join(missing_tests))
    missing_tags = [tag for tag in PROBE_STAGE_TAGS if tag not in stage_pass]
    if missing_tags:
        problems.append("missing IOS_RUST_PROBE PASS stage(s): %s"
                        % ", ".join(missing_tags))
    if stage_fail:
        problems.append("probe printed failure: %s" % "; ".join(stage_fail))
    if len(done) != 1:
        problems.append("expected exactly one framework `done` event, got %d"
                        % len(done))
    elif done[0].get("success") is not True:
        problems.append("framework `done` event is not success=true")
    if exit_code != 0:
        problems.append("flutter test exited %d" % exit_code)

    if problems:
        raise EvidenceError("probe evidence failed:\n"
                            + "\n".join("  " + item for item in problems))
    return {
        "exit_code": exit_code,
        "passed_tests": sorted(passed_names),
        "skipped_tests": 0,
        "stages": sorted(stage_pass),
        "framework_done": True,
    }


# ----------------------------------------------------------- xcresult evidence

def _require(mapping, key, label, keys_hint):
    if not isinstance(mapping, dict) or key not in mapping:
        raise EvidenceError(
            "unknown xcresult schema: %s has no %r (top-level keys: %s); the "
            "raw JSON and `xcresulttool` help were kept for the macOS follow-up"
            % (label, key, ", ".join(keys_hint) or "none")
        )
    return mapping[key]


def xcresult_evidence(summary_path, tests_path, suite):
    summary = load_json(summary_path, "xcresult summary")
    tests = load_json(tests_path, "xcresult tests")

    summary_keys = sorted(summary.keys()) if isinstance(summary, dict) else []
    result = _require(summary, "result", "summary", summary_keys)
    for key in XCSUMMARY_INTS:
        value = _require(summary, key, "summary", summary_keys)
        if not isinstance(value, int):
            raise EvidenceError(
                "unknown xcresult schema: summary[%r] is %r, not an integer"
                % (key, value)
            )
    if not isinstance(result, str):
        raise EvidenceError("unknown xcresult schema: summary['result'] is not a string")

    problems = []
    if summary["totalTestCount"] <= 0:
        problems.append("summary totalTestCount is %d: no test was executed"
                        % summary["totalTestCount"])
    if summary["passedTests"] <= 0:
        problems.append("summary passedTests is 0")
    if summary["failedTests"] != 0:
        problems.append("summary failedTests is %d" % summary["failedTests"])
    if summary["skippedTests"] != 0:
        problems.append("summary skippedTests is %d (a skip is not a pass)"
                        % summary["skippedTests"])
    if result != "Passed":
        problems.append("summary result is %r, not 'Passed'" % result)

    tests_keys = sorted(tests.keys()) if isinstance(tests, dict) else []
    nodes = _require(tests, "testNodes", "tests", tests_keys)
    if not isinstance(nodes, list):
        raise EvidenceError("unknown xcresult schema: tests['testNodes'] is not a list")

    def walk(node):
        if not isinstance(node, dict):
            return
        yield node
        children = node.get("children") or []
        if not isinstance(children, list):
            raise EvidenceError(
                "unknown xcresult schema: a testNodes entry has non-list children"
            )
        for child in children:
            yield from walk(child)

    suite_nodes = [
        node for top in nodes for node in walk(top)
        if node.get("nodeType") == "Test Suite" and node.get("name") == suite
    ]
    if not suite_nodes:
        problems.append("test tree has no Test Suite named %r" % suite)

    executed = []
    for parent in suite_nodes:
        for node in walk(parent):
            if node.get("nodeType") == "Test Case" and node.get("result") == "Passed":
                executed.append(node.get("name"))
    if suite_nodes and not executed:
        problems.append("suite %r has no passed Test Case leaf" % suite)

    if problems:
        raise EvidenceError("xcresult evidence failed:\n"
                            + "\n".join("  " + item for item in problems))
    return {
        "total": summary["totalTestCount"],
        "passed": summary["passedTests"],
        "failed": summary["failedTests"],
        "skipped": summary["skippedTests"],
        "result": result,
        "suite": suite,
        "suite_passed_tests": sorted(executed),
    }


# -------------------------------------------------------------- content hash

def content_hash(dart_dir, rust_generated):
    if not os.path.isdir(dart_dir):
        raise UsageError("generated Dart directory does not exist: %s" % dart_dir)
    if not os.path.isfile(rust_generated):
        raise UsageError("generated Rust file does not exist: %s" % rust_generated)

    dart_hashes, dart_files = set(), []
    for name in sorted(os.listdir(dart_dir)):
        if not (name.startswith("frb_generated") and name.endswith(".dart")):
            continue
        dart_files.append(name)
        dart_hashes |= set(DART_HASH_RE.findall(read_text(os.path.join(dart_dir, name))))
    rust_hashes = set(RUST_HASH_RE.findall(read_text(rust_generated)))

    problems = []
    if not dart_files:
        problems.append("no frb_generated*.dart under %s" % dart_dir)
    if len(dart_hashes) != 1:
        problems.append(
            "expected exactly one Dart rustContentHash, found %d: %s"
            % (len(dart_hashes), ", ".join(sorted(dart_hashes)) or "none")
        )
    if len(rust_hashes) != 1:
        problems.append(
            "expected exactly one Rust FLUTTER_RUST_BRIDGE_CODEGEN_CONTENT_HASH, "
            "found %d: %s"
            % (len(rust_hashes), ", ".join(sorted(rust_hashes)) or "none")
        )
    if not problems and dart_hashes != rust_hashes:
        problems.append(
            "generated code is stale: Dart rustContentHash %s != Rust hash %s"
            % (next(iter(dart_hashes)), next(iter(rust_hashes)))
        )
    if problems:
        raise EvidenceError("content hash evidence failed:\n"
                            + "\n".join("  " + item for item in problems))
    return {
        "dart_files": dart_files,
        "dart_hash": next(iter(dart_hashes)),
        "rust_hash": next(iter(rust_hashes)),
    }


# ------------------------------------------------------- flutter archive URL

def flutter_archive_url(base, archive):
    if not base or not archive:
        raise UsageError("--base and --archive are required")
    for label, value in (("base", base), ("archive", archive)):
        if "\n" in value or "\r" in value:
            raise EvidenceError(
                "flutter archive %s contains a newline; that splits the URL "
                "(base=%r archive=%r)" % (label, base, archive)
            )
    if not base.endswith("/"):
        base += "/"
    return base + archive


# ------------------------------------------------------------------------ CLI

def _dispatch(argv):
    parser = argparse.ArgumentParser(
        description="Parse iOS Rust acceptance evidence (fail closed).",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    cargo = sub.add_parser("cargo-invocations",
                           help="real cargo build commands from the xcode logs")
    cargo.add_argument("--log-dir", required=True)
    cargo.add_argument("--toolchain", required=True)
    cargo.add_argument("--commands-out", default=None,
                       help="write every accepted command line here")
    cargo.add_argument("--json", default=None)

    probe = sub.add_parser("probe", help="flutter test --machine probe events")
    probe.add_argument("--machine", required=True)
    probe.add_argument("--exit-code", type=int, required=True)
    probe.add_argument("--json", default=None)

    xcr = sub.add_parser("xcresult", help="xcresulttool summary and test tree")
    xcr.add_argument("--summary", required=True)
    xcr.add_argument("--tests", required=True)
    xcr.add_argument("--suite", default="IOSVoicePlaybackTests")
    xcr.add_argument("--json", default=None)

    chash = sub.add_parser("content-hash", help="Dart/Rust FRB content hash")
    chash.add_argument("--dart", required=True)
    chash.add_argument("--rust-generated", required=True)
    chash.add_argument("--json", default=None)

    url = sub.add_parser("flutter-archive-url", help="join base and archive")
    url.add_argument("--base", required=True)
    url.add_argument("--archive", required=True)

    args = parser.parse_args(argv)

    if args.command == "cargo-invocations":
        result = cargo_invocations(args.log_dir, args.toolchain)
        if args.commands_out:
            parent = os.path.dirname(os.path.abspath(args.commands_out))
            if parent:
                os.makedirs(parent, exist_ok=True)
            with open(args.commands_out, "w", encoding="utf-8") as handle:
                for entry in result["invocations"]:
                    handle.write("# %s:%d\n" % (entry["log"], entry["line"]))
                    handle.write(entry["command"] + "\n")
        write_json(args.json, result)
        print("cargo-invocations: %d command(s); stages %s"
              % (len(result["invocations"]),
                 ", ".join("%s=%s" % (stage, info["target"])
                           for stage, info in sorted(result["stages"].items()))))
        return 0

    if args.command == "probe":
        result = probe_evidence(args.machine, args.exit_code)
        write_json(args.json, result)
        print("probe: %d test(s) passed, 0 skipped, stages %s, framework done"
              % (len(result["passed_tests"]), ", ".join(result["stages"])))
        return 0

    if args.command == "xcresult":
        result = xcresult_evidence(args.summary, args.tests, args.suite)
        write_json(args.json, result)
        print("xcresult: %d/%d passed, 0 failed/skipped; suite %s has %d passed test(s)"
              % (result["passed"], result["total"], result["suite"],
                 len(result["suite_passed_tests"])))
        return 0

    if args.command == "content-hash":
        result = content_hash(args.dart, args.rust_generated)
        write_json(args.json, result)
        print("content-hash: Dart and Rust agree on %s" % result["dart_hash"])
        return 0

    if args.command == "flutter-archive-url":
        print(flutter_archive_url(args.base, args.archive))
        return 0

    raise UsageError("unknown command: %s" % args.command)


def main(argv):
    try:
        return _dispatch(argv)
    except UsageError as exc:
        print("check-evidence: usage error: %s" % exc, file=sys.stderr)
        return 2
    except EvidenceError as exc:
        print("check-evidence: FAIL: %s" % exc, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
