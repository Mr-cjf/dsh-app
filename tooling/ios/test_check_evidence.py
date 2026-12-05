#!/usr/bin/env python3
"""Behaviour tests for tooling/ios/check-evidence.py.

Every case drives the real parser through its CLI on a fixture shaped like a
public tool format, then asserts the exit code and (for accepted inputs) the
structured verdict. A wrong verdict therefore fails these assertions; no test
re-implements a parser as a text grep.

The xcresult fixtures follow the `xcresulttool get test-results
summary|tests` JSON shape (top-level summary counters plus a `testNodes`
tree). They are written from that public shape, not captured from a real Xcode
run: if Apple changes the schema the parser fails closed ("unknown xcresult
schema"), and fixing that needs a real macOS capture, not an edit here.

Standard library only; run with `python3 tooling/ios/test_check_evidence.py`.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "check-evidence.py")

TOOLCHAIN = "1.95.0"
DEBUG_TARGET = "aarch64-apple-ios-sim"
RELEASE_TARGET = "aarch64-apple-ios"


def run(*argv):
    proc = subprocess.run([sys.executable, SCRIPT, *argv],
                          capture_output=True, text=True)
    return proc.returncode, proc.stdout, proc.stderr


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def write_json(path, payload):
    write(path, json.dumps(payload, indent=2) + "\n")


# ----------------------------------------------------------------- cargo cases

def cargo_line(toolchain, target, *, locked=True, release=False):
    parts = [
        "rustup", "run", toolchain, "cargo", "build",
        "--locked" if locked else "",
        "--manifest-path", "/w/app/rust/Cargo.toml",
        "-p", "dsh_core",
        "--release" if release else "",
        "--target", target,
        "--target-dir", "/tmp/cargokit/target",
    ]
    return "FINE: Running command " + " ".join(p for p in parts if p)


def log_with(line):
    return (
        "note: Building targets in dependency order\n"
        + line + "\n"
        + "    Finished `dev` profile [unoptimized + debuginfo] target(s)\n"
    )


class CargoInvocationsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.logs = os.path.join(self.tmp.name, "logs")
        os.makedirs(self.logs)

    def tearDown(self):
        self.tmp.cleanup()

    def write_pair(self, debug_line, release_line):
        write(os.path.join(self.logs, "xcode-debug.log"), log_with(debug_line))
        write(os.path.join(self.logs, "xcode-release.log"), log_with(release_line))

    def check(self):
        return run("cargo-invocations", "--log-dir", self.logs,
                   "--toolchain", TOOLCHAIN)

    def test_two_locked_stage_builds_pass(self):
        self.write_pair(
            cargo_line("1.95.0-aarch64-apple-darwin", DEBUG_TARGET),
            cargo_line("1.95.0", RELEASE_TARGET, release=True),
        )
        code, out, err = self.check()
        self.assertEqual(code, 0, err)
        self.assertIn("debug=" + DEBUG_TARGET, out)
        self.assertIn("release=" + RELEASE_TARGET, out)

    def test_build_without_locked_fails(self):
        self.write_pair(
            cargo_line("1.95.0", DEBUG_TARGET, locked=False),
            cargo_line("1.95.0", RELEASE_TARGET, release=True),
        )
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("no --locked", err)

    def test_wrong_stage_target_fails(self):
        self.write_pair(
            cargo_line("1.95.0", RELEASE_TARGET),
            cargo_line("1.95.0", RELEASE_TARGET, release=True),
        )
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("stage debug", err)
        self.assertIn("--target " + DEBUG_TARGET, err)

    def test_foreign_target_fails(self):
        self.write_pair(
            cargo_line("1.95.0", "x86_64-apple-ios"),
            cargo_line("1.95.0", RELEASE_TARGET, release=True),
        )
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("is not one of", err)

    def test_wrong_toolchain_fails(self):
        self.write_pair(
            cargo_line("stable", DEBUG_TARGET),
            cargo_line("1.95.0", RELEASE_TARGET, release=True),
        )
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("rustup toolchain", err)

    def test_only_debug_stage_logged_fails(self):
        write(os.path.join(self.logs, "xcode-debug.log"),
              log_with(cargo_line("1.95.0", DEBUG_TARGET)))
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("stage release", err)

    def test_info_building_line_is_not_evidence(self):
        write(os.path.join(self.logs, "xcode-debug.log"),
              "INFO: Building dsh_core for aarch64-apple-ios-sim\n")
        write(os.path.join(self.logs, "xcode-release.log"),
              "INFO: Building dsh_core for aarch64-apple-ios\n")
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("no real `rustup run <toolchain> cargo build`", err)

    def test_no_logs_at_all_fails(self):
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("no real `rustup run <toolchain> cargo build`", err)


# ----------------------------------------------------------------- probe cases

BOOTSTRAP = "bootstrap loads dsh_core and exposes the FRB exports"
BACKUP = "backup store encrypts, authenticates and rejects bad bases"
NOISE = "noise initiator draws real OS entropy for the first handshake"

GOOD_PRINTS = [
    "IOS_RUST_PROBE PASS link core=0.1.0 codegen=2.13.0 contentHash=1479266298",
    "IOS_RUST_PROBE PASS backup-store fresh=ok roundtrip=ok",
    "IOS_RUST_PROBE PASS noise-handshake length=96 ephemeral=fresh",
]


def machine_log(tests, *, done=True, done_success=True, extra=(), human=()):
    """tests: list of (name, result, skipped)."""
    events = [{"type": "start", "protocolVersion": "0.1.1"}]
    for index, (name, result, skipped) in enumerate(tests):
        events.append({"type": "testStart", "test": {"id": index + 1, "name": name}})
        events.append({"type": "testDone", "testID": index + 1, "result": result,
                       "skipped": skipped, "hidden": False})
    for message in extra:
        events.append({"type": "print", "message": message})
    if done:
        events.append({"type": "done", "success": done_success})
    lines = [json.dumps(event) for event in events]
    lines[1:1] = list(human)  # mix verbose/human lines into the same file
    return "\n".join(lines) + "\n"


GOOD_TESTS = [(BOOTSTRAP, "success", False),
              (BACKUP, "success", False),
              (NOISE, "success", False)]


class ProbeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.tmp.cleanup()

    def check(self, text, exit_code=0):
        path = os.path.join(self.tmp.name, "probe.machine.log")
        write(path, text)
        return run("probe", "--machine", path, "--exit-code", str(exit_code))

    def test_three_successes_with_stages_and_mixed_log_pass(self):
        text = machine_log(GOOD_TESTS, extra=GOOD_PRINTS,
                          human=["00:01 +1: loading probe", "some verbose line"])
        code, out, err = self.check(text)
        self.assertEqual(code, 0, err)
        self.assertIn("3 test(s) passed", out)

    def test_single_pass_is_not_a_pass(self):
        text = machine_log(GOOD_TESTS[:1], extra=GOOD_PRINTS[:1])
        code, _, err = self.check(text)
        self.assertEqual(code, 1)
        self.assertIn(BACKUP, err)
        self.assertIn(NOISE, err)

    def test_all_tests_pass_but_one_stage_tag_missing_fails(self):
        text = machine_log(GOOD_TESTS, extra=GOOD_PRINTS[:2])
        code, _, err = self.check(text)
        self.assertEqual(code, 1)
        self.assertIn("missing IOS_RUST_PROBE PASS stage(s): noise-handshake", err)

    def test_skipped_test_fails(self):
        tests = list(GOOD_TESTS[:2]) + [(NOISE, "success", True)]
        code, _, err = self.check(machine_log(tests, extra=GOOD_PRINTS))
        self.assertEqual(code, 1)
        self.assertIn("skipped", err)

    def test_missing_framework_done_fails(self):
        code, _, err = self.check(machine_log(GOOD_TESTS, done=False, extra=GOOD_PRINTS))
        self.assertEqual(code, 1)
        self.assertIn("done", err)

    def test_failed_framework_done_fails(self):
        code, _, err = self.check(
            machine_log(GOOD_TESTS, done_success=False, extra=GOOD_PRINTS))
        self.assertEqual(code, 1)
        self.assertIn("not success=true", err)

    def test_zero_machine_events_fails(self):
        code, _, err = self.check("IOS_RUST_PROBE PASS link\n")
        self.assertEqual(code, 1)
        self.assertIn("no flutter test --machine events", err)

    def test_probe_fail_print_fails(self):
        extra = list(GOOD_PRINTS) + ["IOS_RUST_PROBE FAIL backup-store code=auth"]
        code, _, err = self.check(machine_log(GOOD_TESTS, extra=extra))
        self.assertEqual(code, 1)
        self.assertIn("probe printed failure", err)

    def test_nonzero_exit_fails(self):
        code, _, err = self.check(machine_log(GOOD_TESTS, extra=GOOD_PRINTS),
                                 exit_code=1)
        self.assertEqual(code, 1)
        self.assertIn("exited 1", err)

    def test_truncated_event_line_fails(self):
        good = machine_log(GOOD_TESTS, extra=GOOD_PRINTS)
        code, _, err = self.check(good + '{"type": "testDone", "testID": \n')
        self.assertEqual(code, 1)
        self.assertIn("not valid JSON", err)

    def test_message_wrapped_stage_pass_counts(self):
        # package:test_core also emits {"type":"message"}; flutter_tools may
        # route debugPrint through it instead of "print". The stage text must
        # still count, or a real pass would be lost.
        events = [{"type": "start"}]
        for index, name in enumerate((BOOTSTRAP, BACKUP, NOISE)):
            events.append({"type": "testStart", "test": {"id": index + 1, "name": name}})
            events.append({"type": "testDone", "testID": index + 1,
                           "result": "success", "skipped": False, "hidden": False})
        for message in GOOD_PRINTS:
            events.append({"type": "message", "messageType": "print",
                           "message": message})
        events.append({"type": "done", "success": True})
        text = "\n".join(json.dumps(event) for event in events) + "\n"
        code, out, err = self.check(text)
        self.assertEqual(code, 0, err)
        self.assertIn("3 test(s) passed", out)

    def test_message_wrapped_failure_fails(self):
        events = [{"type": "start"}]
        for index, name in enumerate((BOOTSTRAP, BACKUP, NOISE)):
            events.append({"type": "testStart", "test": {"id": index + 1, "name": name}})
            events.append({"type": "testDone", "testID": index + 1,
                           "result": "success", "skipped": False, "hidden": False})
        for message in list(GOOD_PRINTS) + ["IOS_RUST_PROBE FAIL noise-handshake code=entropy"]:
            events.append({"type": "message", "messageType": "print",
                           "message": message})
        events.append({"type": "done", "success": True})
        text = "\n".join(json.dumps(event) for event in events) + "\n"
        code, _, err = self.check(text)
        self.assertEqual(code, 1)
        self.assertIn("probe printed failure", err)

    def test_unknown_event_type_fails(self):
        events = json.loads("[" + ",".join(
            line for line in machine_log(GOOD_TESTS, extra=GOOD_PRINTS).splitlines()
        ) + "]")
        events.append({"type": "someFutureEvent", "payload": 1})
        text = "\n".join(json.dumps(event) for event in events) + "\n"
        code, _, err = self.check(text)
        self.assertEqual(code, 1)
        self.assertIn("unknown event type", err)


# -------------------------------------------------------------- xcresult cases

def voice_suite(passed_cases=2):
    leaves = [
        {"nodeType": "Test Case", "name": "testReadyOnly_%d()" % i,
         "result": "Passed", "children": []}
        for i in range(passed_cases)
    ]
    return {"testNodes": [{
        "nodeType": "Test Plan", "name": "Runner", "result": "Passed",
        "children": [{"nodeType": "Test Suite", "name": "IOSVoicePlaybackTests",
                      "result": "Passed", "children": leaves}],
    }]}


def summary(total, passed, failed=0, skipped=0, result="Passed"):
    return {"result": result, "totalTestCount": total, "passedTests": passed,
            "failedTests": failed, "skippedTests": skipped, "finishTime": 0.0}


class XcresultTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.tmp.cleanup()

    def check(self, summary_payload, tests_payload):
        summary_path = os.path.join(self.tmp.name, "summary.json")
        tests_path = os.path.join(self.tmp.name, "tests.json")
        write_json(summary_path, summary_payload)
        write_json(tests_path, tests_payload)
        return run("xcresult", "--summary", summary_path, "--tests", tests_path,
                   "--suite", "IOSVoicePlaybackTests")

    def test_executed_clean_voice_suite_passes(self):
        code, out, err = self.check(summary(2, 2), voice_suite(2))
        self.assertEqual(code, 0, err)
        self.assertIn("2/2", out)

    def test_zero_tests_fails(self):
        code, _, err = self.check(summary(0, 0), {"testNodes": []})
        self.assertEqual(code, 1)
        self.assertIn("no test was executed", err)

    def test_failed_tests_fail(self):
        code, _, err = self.check(summary(3, 2, failed=1, result="Failed"),
                                  voice_suite(2))
        self.assertEqual(code, 1)
        self.assertIn("failedTests is 1", err)

    def test_skipped_tests_fail(self):
        code, _, err = self.check(summary(3, 2, skipped=1), voice_suite(2))
        self.assertEqual(code, 1)
        self.assertIn("skippedTests is 1", err)

    def test_missing_voice_suite_fails(self):
        other = {"testNodes": [{"nodeType": "Test Suite", "name": "RunnerTests",
                                "result": "Passed", "children": []}]}
        code, _, err = self.check(summary(1, 1), other)
        self.assertEqual(code, 1)
        self.assertIn("no Test Suite named 'IOSVoicePlaybackTests'", err)

    def test_suite_without_passed_leaf_fails(self):
        empty = {"testNodes": [{"nodeType": "Test Suite",
                                "name": "IOSVoicePlaybackTests",
                                "result": "Passed", "children": []}]}
        code, _, err = self.check(summary(1, 1), empty)
        self.assertEqual(code, 1)
        self.assertIn("no passed Test Case leaf", err)

    def test_unknown_summary_schema_fails(self):
        code, _, err = self.check({"schemaVersion": "1.0"}, voice_suite(1))
        self.assertEqual(code, 1)
        self.assertIn("unknown xcresult schema", err)

    def test_unknown_tests_schema_fails(self):
        code, _, err = self.check(summary(1, 1), {"formatVersion": "1.0"})
        self.assertEqual(code, 1)
        self.assertIn("unknown xcresult schema", err)

    def test_non_integer_counter_fails(self):
        payload = summary(1, 1)
        payload["passedTests"] = "1"
        code, _, err = self.check(payload, voice_suite(1))
        self.assertEqual(code, 1)
        self.assertIn("not an integer", err)


# ------------------------------------------------------------ content hash cases

DART_HASH = "int get rustContentHash => 1479266298;\n"
RUST_HASH = "pub const FLUTTER_RUST_BRIDGE_CODEGEN_CONTENT_HASH: i32 = 1479266298;\n"


class ContentHashTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dart_dir = os.path.join(self.tmp.name, "dart")
        self.rust = os.path.join(self.tmp.name, "frb_generated.rs")
        os.makedirs(self.dart_dir)

    def tearDown(self):
        self.tmp.cleanup()

    def check(self):
        return run("content-hash", "--dart", self.dart_dir,
                   "--rust-generated", self.rust)

    def test_matching_hashes_pass(self):
        write(os.path.join(self.dart_dir, "frb_generated.dart"),
              "@generated by `flutter_rust_bridge`@ 2.13.0\n" + DART_HASH)
        write(os.path.join(self.dart_dir, "frb_generated.io.dart"),
              "// generated companion without the getter\n")
        write(self.rust, RUST_HASH)
        code, out, err = self.check()
        self.assertEqual(code, 0, err)
        self.assertIn("1479266298", out)

    def test_missing_dart_hash_fails(self):
        write(os.path.join(self.dart_dir, "frb_generated.dart"), "// no hash\n")
        write(self.rust, RUST_HASH)
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("exactly one Dart rustContentHash", err)

    def test_conflicting_dart_hashes_fail(self):
        write(os.path.join(self.dart_dir, "frb_generated.dart"), DART_HASH)
        write(os.path.join(self.dart_dir, "frb_generated.io.dart"),
              "int get rustContentHash => 42;\n")
        write(self.rust, RUST_HASH)
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("exactly one Dart rustContentHash", err)

    def test_missing_rust_hash_fails(self):
        write(os.path.join(self.dart_dir, "frb_generated.dart"), DART_HASH)
        write(self.rust, "// no rust hash\n")
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("exactly one Rust", err)

    def test_stale_pair_fails(self):
        write(os.path.join(self.dart_dir, "frb_generated.dart"), DART_HASH)
        write(self.rust, RUST_HASH.replace("1479266298", "1234"))
        code, _, err = self.check()
        self.assertEqual(code, 1)
        self.assertIn("stale", err)


# --------------------------------------------------------------- URL cases

BASE = "https://storage.googleapis.com/flutter_infra_release/releases/"
ARCHIVE = "stable/macos/flutter_macos_arm64_3.50.1-stable.zip"


class ArchiveUrlTest(unittest.TestCase):
    def test_join_has_no_newline(self):
        code, out, err = run("flutter-archive-url", "--base", BASE,
                             "--archive", ARCHIVE)
        self.assertEqual(code, 0, err)
        self.assertEqual(out.strip(), BASE + ARCHIVE)
        self.assertNotIn("\n" + ARCHIVE, out)

    def test_broken_base_line_fails(self):
        code, _, err = run("flutter-archive-url", "--base", BASE + "\n",
                           "--archive", ARCHIVE)
        self.assertEqual(code, 1)
        self.assertIn("contains a newline", err)


if __name__ == "__main__":
    unittest.main(verbosity=2)
