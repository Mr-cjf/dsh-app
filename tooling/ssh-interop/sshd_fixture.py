#!/usr/bin/env python3
"""Throwaway, real-OpenSSH loopback endpoint for SSH acceptance runs.

One fixture owns exactly one `sshd` process and one temporary directory:

  * `sshd -t` preflights a generated config; `sshd -D -e -f` then runs in the
    foreground of this process inside its own process group, and is stopped as
    a group (so no per-connection child survives a failed driver).
  * The host key and the user key are ed25519, generated per run by the
    caller's `ssh-keygen`. They live only in a `mkdtemp` directory (0700) with
    files at 0600. This module never opens a private key file.
  * The daemon listens on 127.0.0.1 only, on a port the kernel just handed
    out. Readiness is the daemon's own DEBUG3 "Server listening" line, not a
    TCP probe, so the handshake log stays clean for the acceptance checks.
  * Logs persist in the caller's artifact directory; the descriptor is JSON.

See README.md for the runner protocol, descriptor fields and the acceptance
matrix this endpoint only supports evidence for (it does not prove a client
passes anything).
"""

from __future__ import annotations

import argparse
import base64
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

SCHEMA = 1
LOG_LEVEL = "DEBUG3"
DEFAULT_STARTUP_TIMEOUT = 15.0
REKEY_LIMIT_RE = re.compile(r"^\d+[KMGT]?$", re.IGNORECASE)
REPO_ROOT = Path(__file__).resolve().parents[2]

_PEM_RE = re.compile(r"-----BEGIN [^-]+-----.*?-----END [^-]+-----", re.DOTALL)
_SECRET_RE = re.compile(r"(?i)\b(passphrase|password|token|secret)\b(\s*[=:]\s*)(\S+)")


class FixtureError(RuntimeError):
    """Setup or teardown failed; nothing usable was started or it was stopped."""


def redact(text: str) -> str:
    """Strip PEM bodies and credential-shaped values from text we emit."""
    text = _PEM_RE.sub("[redacted key material]", text)
    return _SECRET_RE.sub(r"\1\2[redacted]", text)


def _require_executable(value: str, label: str) -> str:
    path = Path(value)
    if not path.is_absolute():
        raise FixtureError(f"{label} must be an absolute path, got {value!r}")
    if not path.is_file():
        raise FixtureError(f"{label} does not exist: {path}")
    if not os.access(path, os.X_OK):
        raise FixtureError(f"{label} is not executable: {path}")
    return str(path)


def _current_username() -> str:
    import pwd  # POSIX only; callers are already gated on os.name == "posix"

    return pwd.getpwuid(os.getuid()).pw_name


def _free_loopback_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def _killpg(pgid: int, sig: int) -> None:
    try:
        os.killpg(pgid, sig)
    except ProcessLookupError:
        pass


class SshdFixture:
    """Context manager and descriptor holder for one loopback sshd run.

    >>> with SshdFixture(sshd="/usr/sbin/sshd", ssh_keygen="/usr/bin/ssh-keygen",
    ...                  artifacts="/var/tmp/dsh-ssh") as fixture:
    ...     connect_to(fixture.descriptor)          # host/port/fingerprint/key
    """

    def __init__(
        self,
        *,
        sshd: str,
        ssh_keygen: str,
        artifacts: str,
        compression: str = "yes",
        rekey_limit: str = "32K",
        ssh_client: str | None = None,
        startup_timeout: float = DEFAULT_STARTUP_TIMEOUT,
    ) -> None:
        if os.name != "posix":
            raise FixtureError(
                "a real sshd fixture needs POSIX (WSL2 or Linux). Native Windows "
                "cannot run OpenSSH sshd with these semantics; run this module "
                "inside WSL2. Nothing was started."
            )
        if compression not in ("yes", "no"):
            raise FixtureError(f"compression must be 'yes' or 'no', got {compression!r}")
        if not REKEY_LIMIT_RE.match(rekey_limit):
            raise FixtureError(f"rekey_limit must look like 32K, got {rekey_limit!r}")
        if startup_timeout <= 0:
            raise FixtureError("startup_timeout must be positive")

        self.sshd = _require_executable(sshd, "sshd")
        self.ssh_keygen = _require_executable(ssh_keygen, "ssh-keygen")
        self.ssh_client = _require_executable(ssh_client, "ssh") if ssh_client else None
        self.artifacts = self._resolve_artifacts(artifacts)
        self.compression = compression
        self.rekey_limit = rekey_limit
        self.startup_timeout = startup_timeout

        self._temp: Path | None = None
        self._proc: subprocess.Popen[bytes] | None = None
        self._log_fh = None
        self.artifact_dir: Path | None = None
        self._log_path: Path | None = None
        self._port: int | None = None
        self._username: str | None = None
        self._host_key: Path | None = None
        self._user_key: Path | None = None
        self._authorized_keys: Path | None = None
        self._config: Path | None = None
        self._pid_file: Path | None = None
        self._host_key_type: str | None = None
        self._host_key_fingerprint: str | None = None
        self._sshd_version: str | None = None
        self._started_at: str | None = None

    # -- lifecycle ---------------------------------------------------------

    def __enter__(self) -> "SshdFixture":
        return self.start()

    def __exit__(self, exc_type, exc, tb) -> bool:
        self.close()
        return False

    def start(self) -> "SshdFixture":
        if self._proc is not None:
            return self
        self._check_privilege_separation()
        self._temp = Path(tempfile.mkdtemp(prefix="dsh-ssh-interop-"))
        try:
            stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
            self.artifact_dir = self.artifacts / f"run-{stamp}-{os.getpid()}"
            self.artifact_dir.mkdir(parents=True, exist_ok=False)
            os.chmod(self.artifact_dir, 0o700)
            self._log_path = self.artifact_dir / "sshd.log"
            self._port = _free_loopback_port()
            self._username = _current_username()
            self._host_key = self._temp / "host_ed25519"
            self._user_key = self._temp / "user_ed25519"
            self._authorized_keys = self._temp / "authorized_keys"
            self._config = self._temp / "sshd_config"
            self._pid_file = self._temp / "sshd.pid"

            self._generate_keys()
            self._read_host_fingerprint()
            self._write_config()
            self._preflight()
            self._spawn()
            self._wait_ready()
            self._started_at = datetime.datetime.now(datetime.timezone.utc).strftime(
                "%Y-%m-%dT%H:%M:%SZ"
            )
        except BaseException:
            self.close()
            raise
        return self

    def close(self) -> None:
        proc, self._proc = self._proc, None
        if proc is not None:
            if proc.poll() is None:
                _killpg(proc.pid, signal.SIGTERM)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                _killpg(proc.pid, signal.SIGKILL)
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
            # Sweep per-connection children the master may have left behind.
            _killpg(proc.pid, signal.SIGKILL)
        if self._log_fh is not None:
            self._log_fh.close()
            self._log_fh = None
        if self._temp is not None:
            shutil.rmtree(self._temp, ignore_errors=True)
            self._temp = None

    # -- descriptor --------------------------------------------------------

    @property
    def descriptor(self) -> dict:
        if self._proc is None or self._port is None or self._temp is None:
            raise FixtureError("fixture is not running")
        return {
            "schema": SCHEMA,
            "host": "127.0.0.1",
            "port": self._port,
            "username": self._username,
            "host_key_type": self._host_key_type,
            "host_key_fingerprint": self._host_key_fingerprint,
            "host_public_key": str(self._host_key) + ".pub",
            "user_public_key": str(self._user_key) + ".pub",
            "user_private_key": str(self._user_key),
            "authorized_keys": str(self._authorized_keys),
            "server_config": str(self._config),
            "server_log": str(self._log_path),
            "pid_file": str(self._pid_file),
            "sshd_pid": self._proc.pid,
            "sshd_binary": self.sshd,
            "ssh_client": self.ssh_client,
            "compression": self.compression,
            "rekey_limit": self.rekey_limit,
            "log_level": LOG_LEVEL,
            "sshd_version": self._sshd_version,
            "artifact_dir": str(self.artifact_dir),
            "started_at": self._started_at,
        }

    def write_descriptor(self) -> Path:
        # sshd prints its local banner only when a client connects, i.e. after
        # the ready-time descriptor was written; refresh it when the run has
        # produced the line so the artifact carries the real version.
        if self._sshd_version is None and self._log_path is not None:
            self._sshd_version = _extract_sshd_version(self._log_text())
        path = self.artifact_dir / "ssh-fixture.json"
        path.write_text(
            json.dumps(self.descriptor, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        os.chmod(path, 0o600)
        return path

    # -- setup steps -------------------------------------------------------

    @staticmethod
    def _resolve_artifacts(value: str) -> Path:
        path = Path(value)
        if not path.is_absolute():
            raise FixtureError(f"--artifacts must be an absolute path, got {value!r}")
        resolved = path.resolve()
        if resolved == REPO_ROOT or REPO_ROOT in resolved.parents:
            raise FixtureError(
                f"--artifacts must point outside the repository ({REPO_ROOT}); "
                f"got {resolved}"
            )
        return resolved

    def _check_privilege_separation(self) -> None:
        if os.geteuid() == 0 and not Path("/run/sshd").is_dir():
            raise FixtureError(
                "/run/sshd is missing while sshd would run as root. Create it the "
                "host's usual way (for example `sudo mkdir -p /run/sshd`) and "
                "re-run; this fixture never uses sudo and never edits system sshd "
                "configuration. Nothing was started."
            )

    def _generate_keys(self) -> None:
        for key in (self._host_key, self._user_key):
            result = subprocess.run(
                [
                    self.ssh_keygen,
                    "-q",
                    "-t",
                    "ed25519",
                    "-N",
                    "",
                    "-C",
                    "dsh-ssh-interop",
                    "-f",
                    str(key),
                ],
                capture_output=True,
                text=True,
            )
            if result.returncode != 0:
                raise FixtureError(
                    f"ssh-keygen failed for {key.name} (exit {result.returncode}): "
                    f"{redact(result.stderr.strip())}"
                )
            os.chmod(key, 0o600)
            os.chmod(str(key) + ".pub", 0o600)
        self._authorized_keys.write_text(
            Path(str(self._user_key) + ".pub").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        os.chmod(self._authorized_keys, 0o600)

    def _read_host_fingerprint(self) -> None:
        pub = Path(str(self._host_key) + ".pub")
        fields = pub.read_text(encoding="utf-8").split()
        if len(fields) < 2:
            raise FixtureError(f"unexpected host public key format: {pub}")
        self._host_key_type = fields[0]
        try:
            blob = base64.b64decode(fields[1], validate=True)
        except ValueError as exc:
            raise FixtureError(f"host public key blob is not base64: {exc}") from exc
        digest = base64.b64encode(hashlib.sha256(blob).digest()).decode("ascii").rstrip("=")
        self._host_key_fingerprint = f"SHA256:{digest}"

        check = subprocess.run(
            [self.ssh_keygen, "-lf", str(pub), "-E", "sha256"],
            capture_output=True,
            text=True,
        )
        if check.returncode != 0:
            raise FixtureError(
                f"ssh-keygen -lf failed (exit {check.returncode}): "
                f"{redact(check.stderr.strip())}"
            )
        parts = check.stdout.split()
        printed = parts[1] if len(parts) > 1 else ""
        if printed != self._host_key_fingerprint:
            raise FixtureError(
                "host key fingerprint self-check failed: computed "
                f"{self._host_key_fingerprint}, ssh-keygen printed "
                f"{printed or '(nothing)'}"
            )

    def _write_config(self) -> None:
        lines = [
            "# One-run config generated by tooling/ssh-interop/sshd_fixture.py.",
            "# Keys, pid file and authorized_keys are ephemeral paths in a mkdtemp dir.",
            f"Port {self._port}",
            "ListenAddress 127.0.0.1",
            "AddressFamily inet",
            f"HostKey {self._host_key}",
            f"PidFile {self._pid_file}",
            f"AuthorizedKeysFile {self._authorized_keys}",
            f"AllowUsers {self._username}",
            "StrictModes no",
            "UsePAM no",
            "PasswordAuthentication no",
            "KbdInteractiveAuthentication no",
            "PubkeyAuthentication yes",
            "AuthenticationMethods publickey",
            "PermitRootLogin prohibit-password",
            "AllowTcpForwarding yes",
            "GatewayPorts no",
            f"Compression {self.compression}",
            f"RekeyLimit {self.rekey_limit}",
            f"LogLevel {LOG_LEVEL}",
        ]
        self._config.write_text("\n".join(lines) + "\n", encoding="utf-8")
        os.chmod(self._config, 0o600)

    def _preflight(self) -> None:
        result = subprocess.run(
            [self.sshd, "-t", "-f", str(self._config)],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            detail = redact(result.stderr.strip()) or redact(result.stdout.strip())
            raise FixtureError(
                f"sshd -t rejected the generated config (exit {result.returncode}):\n{detail}"
            )

    def _spawn(self) -> None:
        self._log_fh = open(self._log_path, "wb")
        try:
            self._proc = subprocess.Popen(
                [self.sshd, "-D", "-e", "-f", str(self._config)],
                stdin=subprocess.DEVNULL,
                stdout=self._log_fh,
                stderr=self._log_fh,
                start_new_session=True,
                close_fds=True,
            )
        except BaseException:
            self._log_fh.close()
            self._log_fh = None
            raise

    def _wait_ready(self) -> None:
        marker = f"Server listening on 127.0.0.1 port {self._port}"
        deadline = time.monotonic() + self.startup_timeout
        while time.monotonic() < deadline:
            if self._proc.poll() is not None:
                raise FixtureError(
                    f"sshd exited before listening (exit {self._proc.returncode}); "
                    f"log tail:\n{self._log_tail()}"
                )
            text = self._log_text()
            if marker in text:
                self._sshd_version = _extract_sshd_version(text)
                return
            time.sleep(0.05)
        raise FixtureError(
            f"sshd did not report {marker!r} within {self.startup_timeout:.0f}s; "
            f"log tail:\n{self._log_tail()}"
        )

    def _log_text(self) -> str:
        try:
            return self._log_path.read_text(encoding="utf-8", errors="replace")
        except FileNotFoundError:
            return ""

    def _log_tail(self, limit: int = 40) -> str:
        lines = self._log_text().splitlines()
        return redact("\n".join(lines[-limit:])) or "(no log yet)"


_LISTEN_RE = re.compile(r"Server listening on (\S+) port (\d+)")
_VERSION_RE = re.compile(r"Remote protocol version \S+, remote software version (\S+)")
_USERAUTH_RE = re.compile(r"userauth-request for user (\S+) service (\S+) method (\S+)")
_ACCEPTED_RE = re.compile(r"Accepted (\S+) for (\S+)")
_COMPRESSION_RE = re.compile(
    r"kex: (?P<direction>client->server|server->client) cipher: \S+ "
    r"MAC: \S+ compression: (?P<compression>\S+)"
)
_GLOBAL_REQUEST_RE = re.compile(r"server_input_global_request: rtype (\S+) want_reply (\d)")
_LOCAL_VERSION_RE = re.compile(r"Local version string SSH-\d+\.\d+-(\S+)")
_SSHD_VERSION_RE = re.compile(r"sshd version (\S+)")


def _extract_sshd_version(text: str) -> str | None:
    """Return the server's own software version, never the peer's.

    OpenSSH logs its local banner only when a client connects, as
    ``Local version string SSH-2.0-OpenSSH_9.6p1 ...``; older daemons logged
    ``sshd version <token>`` at startup. The ``Remote ... remote software
    version`` line belongs to the connecting client and must never be read as
    this server's version.
    """
    for pattern in (_LOCAL_VERSION_RE, _SSHD_VERSION_RE):
        match = pattern.search(text)
        if match:
            return match.group(1)
    return None


def summarize_debug_log(text: str) -> dict:
    """Count auth / NEWKEYS / compression evidence in one sshd DEBUG3 log.

    `status` is "ok" only when the log proves a loopback listener, at least one
    client that completed the version exchange, and thus reached the auth
    phase. Anything else is "unknown": a missing version line must never be
    read as "zero auth attempts".
    """
    listen_address = None
    listen_port = None
    connections = 0
    closed_connections = 0
    remote_version = None
    methods: dict[str, int] = {}
    accepted = 0
    kexinit_sent = 0
    kexinit_received = 0
    newkeys_sent = 0
    newkeys_received = 0
    compression = {"client->server": None, "server->client": None}
    global_requests: dict[str, int] = {}
    disconnects = 0

    for line in text.splitlines():
        match = _LISTEN_RE.search(line)
        if match:
            listen_address, listen_port = match.group(1), int(match.group(2))
        if "Connection from " in line:
            connections += 1
        if "Connection closed by " in line:
            closed_connections += 1
        match = _VERSION_RE.search(line)
        if match:
            remote_version = match.group(1)
        match = _USERAUTH_RE.search(line)
        if match:
            method = match.group(3)
            methods[method] = methods.get(method, 0) + 1
        if _ACCEPTED_RE.search(line):
            accepted += 1
        if "SSH2_MSG_KEXINIT sent" in line:
            kexinit_sent += 1
        elif "SSH2_MSG_KEXINIT received" in line:
            kexinit_received += 1
        if "SSH2_MSG_NEWKEYS sent" in line:
            newkeys_sent += 1
        elif "SSH2_MSG_NEWKEYS received" in line:
            newkeys_received += 1
        match = _COMPRESSION_RE.search(line)
        if match:
            compression[match.group("direction")] = match.group("compression")
        match = _GLOBAL_REQUEST_RE.search(line)
        if match:
            rtype = match.group(1)
            global_requests[rtype] = global_requests.get(rtype, 0) + 1
        if "Received disconnect from " in line:
            disconnects += 1

    complete = (
        listen_address == "127.0.0.1"
        and connections > 0
        and remote_version is not None
    )
    return {
        "status": "ok" if complete else "unknown",
        "listen_address": listen_address,
        "listen_port": listen_port,
        "connections": connections,
        "closed_connections": closed_connections,
        "remote_version": remote_version,
        "userauth_requests": sum(methods.values()),
        "userauth_methods": dict(sorted(methods.items())),
        "accepted_publickey": accepted,
        "kexinit_sent": kexinit_sent,
        "kexinit_received": kexinit_received,
        "newkeys_sent": newkeys_sent,
        "newkeys_received": newkeys_received,
        "compression": compression,
        "global_requests": dict(sorted(global_requests.items())),
        "disconnects": disconnects,
    }


def _parse_args(opt_args: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="python3 -m sshd_fixture",
        description="Throwaway real-OpenSSH loopback endpoint for SSH acceptance runs.",
    )
    parser.add_argument("--sshd", help="absolute path to sshd")
    parser.add_argument("--ssh-keygen", help="absolute path to ssh-keygen")
    parser.add_argument("--ssh", help="optional absolute path to the ssh client")
    parser.add_argument("--compression", choices=("yes", "no"), default="yes")
    parser.add_argument("--rekey-limit", default="32K", metavar="SIZE")
    parser.add_argument("--artifacts", help="absolute directory outside the repository")
    parser.add_argument("--startup-timeout", type=float, default=DEFAULT_STARTUP_TIMEOUT)
    parser.add_argument(
        "--summarize-log",
        metavar="PATH",
        help="print a JSON summary of one finished DEBUG3 sshd log and exit",
    )
    return parser.parse_args(opt_args)


def _emit(event: str, **fields) -> None:
    print(json.dumps({"event": event, **fields}, sort_keys=True), file=sys.stderr, flush=True)


def main(argv: list[str] | None = None) -> int:
    raw = list(sys.argv[1:] if argv is None else argv)
    if "--" in raw:
        cut = raw.index("--")
        opt_args, driver = raw[:cut], raw[cut + 1 :]
    else:
        opt_args, driver = raw, []
    args = _parse_args(opt_args)

    if args.summarize_log:
        try:
            text = Path(args.summarize_log).read_text(encoding="utf-8", errors="replace")
        except OSError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 2
        summary = summarize_debug_log(text)
        print(json.dumps(summary, indent=2, sort_keys=True))
        return 0 if summary["status"] == "ok" else 1

    if not (args.sshd and args.ssh_keygen and args.artifacts):
        print(
            "error: --sshd, --ssh-keygen and --artifacts are required for a fixture run",
            file=sys.stderr,
        )
        return 2
    if not driver:
        print("error: no driver command; append `-- <driver> [args...]`", file=sys.stderr)
        return 2

    fixture = None
    try:
        fixture = SshdFixture(
            sshd=args.sshd,
            ssh_keygen=args.ssh_keygen,
            ssh_client=args.ssh,
            artifacts=args.artifacts,
            compression=args.compression,
            rekey_limit=args.rekey_limit,
            startup_timeout=args.startup_timeout,
        )
        fixture.start()
        descriptor_path = fixture.write_descriptor()
        env = dict(os.environ)
        env["DSH_SSH_FIXTURE_DESCRIPTOR"] = str(descriptor_path)
        if fixture.ssh_client:
            env["DSH_SSH_FIXTURE_SSH"] = fixture.ssh_client
        descriptor = fixture.descriptor
        _emit(
            "ready",
            descriptor=str(descriptor_path),
            host=descriptor["host"],
            port=descriptor["port"],
            username=descriptor["username"],
            host_key_fingerprint=descriptor["host_key_fingerprint"],
            server_log=descriptor["server_log"],
        )
        completed = subprocess.run(driver, env=env)
        # The local SSH banner appears only after a client connects, so the
        # ready-time descriptor usually has sshd_version null; refresh the
        # artifact now that the run has produced the line (schema unchanged).
        try:
            fixture.write_descriptor()
        except OSError:
            pass  # never let an artifact refresh replace the driver's exit code
        _emit("done", driver_exit=completed.returncode)
        return completed.returncode
    except (FixtureError, OSError) as exc:
        print(f"error: {redact(str(exc))}", file=sys.stderr)
        return 2
    finally:
        if fixture is not None:
            fixture.close()


if __name__ == "__main__":
    sys.exit(main())
