"""Unit tests for sshd_fixture's pure log parsing (stdlib only, no sshd).

The log fragments below are the real OpenSSH 9.6 DEBUG3 shapes observed in a
WSL2 loopback run, with ports/usernames/keys replaced by neutral values.

Run directly:

    python3 tooling/ssh-interop/test_sshd_fixture.py -v
"""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import tempfile
import types
import unittest

MODULE_PATH = Path(__file__).with_name("sshd_fixture.py")
_SPEC = importlib.util.spec_from_file_location("sshd_fixture_under_test", MODULE_PATH)
assert _SPEC is not None and _SPEC.loader is not None
fixture_mod = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(fixture_mod)


# Real 9.6 local banner (the daemon's own version), followed by the client's
# remote banner which must never be reported as the server version.
REAL_LOCAL_AND_REMOTE = """\
Connection from 127.0.0.1 port 45132 on 127.0.0.1 port 47057 rdomain ""
debug1: Local version string SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.20
debug1: Remote protocol version 2.0, remote software version OpenSSH_9.6p1 Ubuntu-3ubuntu13.15
debug1: compat_banner: match: OpenSSH_9.6p1 Ubuntu-3ubuntu13.15 pat OpenSSH* compat 0x04000000
"""

REAL_KEX_NONE = """\
debug1: SSH2_MSG_KEXINIT sent [preauth]
debug1: SSH2_MSG_KEXINIT received [preauth]
debug1: kex: algorithm: sntrup761x25519-sha512@openssh.com [preauth]
debug1: kex: host key algorithm: ssh-ed25519 [preauth]
debug1: kex: client->server cipher: chacha20-poly1305@openssh.com MAC: <implicit> compression: none [preauth]
debug1: kex: server->client cipher: chacha20-poly1305@openssh.com MAC: <implicit> compression: none [preauth]
debug1: SSH2_MSG_NEWKEYS sent [preauth]
debug1: expecting SSH2_MSG_NEWKEYS [preauth]
debug1: SSH2_MSG_NEWKEYS received [preauth]
"""

REAL_KEX_DELAYED = """\
debug1: kex: client->server cipher: aes256-gcm@openssh.com MAC: <implicit> compression: zlib@openssh.com [preauth]
debug1: kex: server->client cipher: aes256-gcm@openssh.com MAC: <implicit> compression: zlib@openssh.com [preauth]
"""


class SshdVersionTests(unittest.TestCase):
    def test_local_version_string_is_the_server_version(self):
        self.assertEqual(
            fixture_mod._extract_sshd_version(REAL_LOCAL_AND_REMOTE),
            "OpenSSH_9.6p1",
        )

    def test_legacy_sshd_version_line_still_matches(self):
        text = "debug1: sshd version OpenSSH_7.4p1 Debian-10+deb9u7\n"
        self.assertEqual(
            fixture_mod._extract_sshd_version(text),
            "OpenSSH_7.4p1",
        )

    def test_remote_client_version_is_never_reported_as_server(self):
        text = (
            "debug1: Remote protocol version 2.0, "
            "remote software version OpenSSH_8.9p1 Ubuntu-3ubuntu0.6\n"
        )
        self.assertIsNone(fixture_mod._extract_sshd_version(text))

    def test_unknown_log_yields_null(self):
        text = "Server listening on 127.0.0.1 port 47057.\nReceived signal 15; terminating.\n"
        self.assertIsNone(fixture_mod._extract_sshd_version(text))

    def test_descriptor_refresh_reads_version_from_log(self):
        fixture = object.__new__(fixture_mod.SshdFixture)
        tmp = Path(tempfile.mkdtemp(prefix="sshd-fixture-test-"))
        try:
            fixture.artifact_dir = tmp
            fixture._log_path = tmp / "sshd.log"
            fixture._log_path.write_text(REAL_LOCAL_AND_REMOTE, encoding="utf-8")
            fixture._sshd_version = None
            fixture._proc = types.SimpleNamespace(pid=4242)
            fixture._port = 47057
            fixture._temp = tmp
            fixture._username = "tester"
            fixture._host_key_type = "ssh-ed25519"
            fixture._host_key_fingerprint = "SHA256:test"
            fixture._host_key = tmp / "host_ed25519"
            fixture._user_key = tmp / "user_ed25519"
            fixture._authorized_keys = tmp / "authorized_keys"
            fixture._config = tmp / "sshd_config"
            fixture._pid_file = tmp / "sshd.pid"
            fixture.sshd = "/usr/sbin/sshd"
            fixture.ssh_client = None
            fixture.compression = "yes"
            fixture.rekey_limit = "32K"
            fixture._started_at = "2026-12-03T01:15:19Z"
            path = fixture.write_descriptor()
            self.assertEqual(
                json.loads(path.read_text(encoding="utf-8"))["sshd_version"],
                "OpenSSH_9.6p1",
            )
        finally:
            for child in tmp.iterdir():
                child.unlink()
            tmp.rmdir()


class CompressionTests(unittest.TestCase):
    def test_none_in_both_directions(self):
        summary = fixture_mod.summarize_debug_log(REAL_KEX_NONE)
        self.assertEqual(
            summary["compression"],
            {"client->server": "none", "server->client": "none"},
        )

    def test_delayed_compression_in_both_directions(self):
        summary = fixture_mod.summarize_debug_log(REAL_KEX_DELAYED)
        self.assertEqual(
            summary["compression"],
            {
                "client->server": "zlib@openssh.com",
                "server->client": "zlib@openssh.com",
            },
        )

    def test_direction_is_kept_and_cipher_is_not_read(self):
        summary = fixture_mod.summarize_debug_log(
            "debug1: kex: client->server cipher: aes128-ctr MAC: hmac-sha2-256 "
            "compression: none [preauth]\n"
            "debug1: kex: server->client cipher: aes128-ctr MAC: hmac-sha2-256 "
            "compression: zlib@openssh.com [preauth]\n"
        )
        self.assertEqual(
            summary["compression"],
            {"client->server": "none", "server->client": "zlib@openssh.com"},
        )

    def test_algorithm_lines_do_not_set_compression(self):
        summary = fixture_mod.summarize_debug_log(
            "debug1: kex: algorithm: sntrup761x25519-sha512@openssh.com [preauth]\n"
            "debug1: kex: host key algorithm: ssh-ed25519 [preauth]\n"
            "debug1: rekey after 32768 bytes, 0 seconds [preauth]\n"
        )
        self.assertEqual(
            summary["compression"], {"client->server": None, "server->client": None}
        )

    def test_no_cross_line_match(self):
        # A kex line split across lines (missing MAC on the kex line) and a
        # bare "compression: none" line must not be combined into a fake hit.
        summary = fixture_mod.summarize_debug_log(
            "debug1: kex: client->server cipher: aes128-ctr\n"
            "MAC: hmac-sha2-256 compression: none [preauth]\n"
            "compression: none\n"
        )
        self.assertEqual(
            summary["compression"], {"client->server": None, "server->client": None}
        )

    def test_multiple_rekeys_report_last_value_per_direction(self):
        # Existing semantics: one slot per direction, last KEX wins. This is
        # why a final "none" cannot prove nothing was compressed earlier.
        summary = fixture_mod.summarize_debug_log(REAL_KEX_DELAYED + REAL_KEX_NONE)
        self.assertEqual(
            summary["compression"],
            {"client->server": "none", "server->client": "none"},
        )
        first = fixture_mod.summarize_debug_log(REAL_KEX_NONE + REAL_KEX_DELAYED)
        self.assertEqual(
            first["compression"],
            {
                "client->server": "zlib@openssh.com",
                "server->client": "zlib@openssh.com",
            },
        )


class SummaryShapeTests(unittest.TestCase):
    def test_kex_and_newkeys_counters_still_counted(self):
        summary = fixture_mod.summarize_debug_log(
            "Server listening on 127.0.0.1 port 47057.\n"
            + REAL_LOCAL_AND_REMOTE
            + REAL_KEX_NONE
        )
        self.assertEqual(summary["status"], "ok")
        self.assertEqual(summary["listen_address"], "127.0.0.1")
        self.assertEqual(summary["listen_port"], 47057)
        self.assertEqual(summary["connections"], 1)
        self.assertEqual(summary["remote_version"], "OpenSSH_9.6p1")
        self.assertEqual(summary["kexinit_sent"], 1)
        self.assertEqual(summary["kexinit_received"], 1)
        self.assertEqual(summary["newkeys_sent"], 1)
        self.assertEqual(summary["newkeys_received"], 1)

    def test_unknown_log_stays_unknown(self):
        summary = fixture_mod.summarize_debug_log(
            "Server listening on 127.0.0.1 port 47057.\n"
            "Received signal 15; terminating.\n"
        )
        self.assertEqual(summary["status"], "unknown")
        self.assertIsNone(summary["remote_version"])
        self.assertEqual(summary["connections"], 0)


if __name__ == "__main__":
    unittest.main()
