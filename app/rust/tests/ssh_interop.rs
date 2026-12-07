//! Real-network interop tests for the Rust SSH layer.
//!
//! Each test starts one throwaway OpenSSH 9.6p1 `sshd` inside WSL (Ubuntu-24.04
//! by default, override with `DSH_SSH_WSL_DISTRO`) through
//! `tooling/ssh-interop/sshd_fixture.py` (loopback only, ephemeral ed25519
//! host/user keys, publickey-only, `RekeyLimit 32K`, compression on), then
//! drives it through the public FFI surface in `dsh_core::api::ssh_api`.
//! Nothing is faked: every assertion below is about bytes that crossed a TCP
//! socket.
//!
//! Portability: the pre-unpacked OpenSSH root (the thing that provides
//! `usr/sbin/sshd`) has no portable default, so it must be supplied through
//! `DSH_SSH_FIXTURE_ROOT` as a **WSL path** (e.g. `/mnt/c/.../root`). When that
//! variable is unset the suite fails loudly instead of skipping — setup lives in
//! `tooling/ssh-interop/README.md`.
//!
//! Crate-structure notes (why this file is the only place it could live):
//!  * `src/ssh/` is a *private* module (`mod ssh;` in `lib.rs`), so an
//!    integration test cannot name `SshError`, `ChannelEvent` or
//!    `HostKeyRequest`. It can still call the functions, read `pub` fields and
//!    compare `Debug` output; those are the only handles available and each
//!    assertion says which one it used.
//!  * `Cargo.toml` originally declared `crate-type = ["cdylib", "staticlib"]`,
//!    which produces no `rlib`; a `tests/` target then fails to link the crate
//!    ("cannot find module or crate `dsh_core`"). `rlib` was added to that list
//!    (no dependency version changed) so this file can exist at all.
//!
//! WSL path mapping: the fixture writes descriptors and logs to `/mnt/c/...`,
//! which is the same bytes as `C:\...`; [`win_path`] does the translation so
//! the assertions can read the server-side log from the Windows test process.
//! [`windows_to_wsl`] is the inverse: it turns `CARGO_MANIFEST_DIR` (and the
//! temp artifact/verify dirs) into a `/mnt/<drive>/...` path without assuming a
//! fixed drive letter.

use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use base64::Engine as _;
use sha2::{Digest, Sha256};

use dsh_core::api::ssh_api::{
    ssh_authenticate_prepared_public_key, ssh_begin_host_key, ssh_begin_host_key_with,
    ssh_channel_close, ssh_channel_read, ssh_channel_release, ssh_channel_send_eof,
    ssh_channel_wait_closed, ssh_close, ssh_host_key_decision, ssh_open_direct_tcpip,
    ssh_open_exec, ssh_prepare_private_key, ssh_probe_host_key, ssh_session_release,
    ssh_write_reserve, ssh_write_submit, ssh_write_wait, SshCancel,
};

fn wsl_distro() -> String {
    std::env::var("DSH_SSH_WSL_DISTRO").unwrap_or_else(|_| "Ubuntu-24.04".to_owned())
}

/// Repository root, derived from `CARGO_MANIFEST_DIR` (= `<repo>/app/rust`).
fn repo_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(2)
        .expect("app/rust has two ancestors")
        .to_path_buf()
}

/// Turn a Windows path into a WSL `/mnt/<drive>/...` path without assuming a
/// fixed drive letter: `C:\a\b` -> `/mnt/c/a/b`.
fn windows_to_wsl(path: &Path) -> String {
    let s = path.to_string_lossy();
    let drive = s
        .chars()
        .next()
        .filter(|c| c.is_ascii_alphabetic())
        .unwrap_or_else(|| panic!("expected a drive-letter path, got {s}"));
    let rest = s
        .get(2..)
        .unwrap_or_else(|| panic!("expected `<drive>:\\...`, got {s}"));
    let rest = rest.trim_start_matches(['\\', '/']);
    format!(
        "/mnt/{}/{}",
        drive.to_ascii_lowercase(),
        rest.replace('\\', "/")
    )
}

/// `tooling/ssh-interop/sshd_fixture.py`, derived from the repo root, as WSL.
fn fixture_py_wsl() -> String {
    windows_to_wsl(
        &repo_root()
            .join("tooling")
            .join("ssh-interop")
            .join("sshd_fixture.py"),
    )
}

/// Artifact/verify root, outside the repo, under the OS temp directory.
fn verify_root_win() -> PathBuf {
    std::env::temp_dir().join("dsh-ssh-interop")
}

fn artifacts_win() -> PathBuf {
    verify_root_win().join("artifacts")
}

fn artifacts_wsl() -> String {
    windows_to_wsl(&artifacts_win())
}

/// The pre-unpacked OpenSSH root (the directory holding `usr/sbin/sshd`),
/// supplied as a **WSL path**. There is no portable default, so an unset
/// variable is a hard failure — never a skip.
fn fixture_root_wsl() -> String {
    match std::env::var("DSH_SSH_FIXTURE_ROOT") {
        Ok(v) if !v.trim().is_empty() => v,
        _ => panic!(
            "DSH_SSH_FIXTURE_ROOT is not set.\n\
             The ssh interop suite needs a pre-unpacked OpenSSH root (the directory \
             holding usr/sbin/sshd), exposed inside WSL.\n\
             Set it to a WSL path, e.g. DSH_SSH_FIXTURE_ROOT=/mnt/c/.../root, or \
             prepare the fixture per tooling/ssh-interop/README.md.\n\
             This is a real failure, not a skip: the suite never pretends to pass \
             without a live sshd."
        ),
    }
}

/// `<fixture root>/usr/sbin/sshd` as a WSL path.
fn sshd_wsl() -> String {
    format!("{}/usr/sbin/sshd", fixture_root_wsl().trim_end_matches('/'))
}

const SSH_KEYGEN: &str = "/usr/bin/ssh-keygen";
const CONNECT_MS: u64 = 8_000;
const HANDSHAKE_MS: u64 = 15_000;
const AUTH_MS: u64 = 15_000;
const OP_MS: u64 = 15_000;

// ---------------------------------------------------------------------------
// fixture process
// ---------------------------------------------------------------------------

struct Fixture {
    child: Child,
    stdin: Option<ChildStdin>,
    descriptor: serde_json::Value,
}

fn wsl(args: &[&str]) -> Command {
    let mut cmd = Command::new("wsl");
    cmd.arg("-d").arg(wsl_distro()).arg("--");
    cmd.args(args);
    cmd
}

fn win_path(wsl_path: &str) -> PathBuf {
    let rest = wsl_path
        .strip_prefix("/mnt/")
        .unwrap_or_else(|| panic!("expected a /mnt/<drive> path, got {wsl_path}"));
    let (drive, tail) = rest
        .split_once('/')
        .unwrap_or_else(|| panic!("expected a /mnt/<drive>/... path, got {wsl_path}"));
    PathBuf::from(format!(
        "{}:\\{}",
        drive.to_ascii_uppercase(),
        tail.replace('/', "\\")
    ))
}

/// Run a short command inside WSL and return its stdout.
fn wsl_output(args: &[&str]) -> String {
    let out = wsl(args).output().expect("run wsl command");
    assert!(
        out.status.success(),
        "wsl {:?} failed: {}",
        args,
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8(out.stdout).expect("utf-8 stdout")
}

fn existing_runs() -> Vec<PathBuf> {
    let mut names = Vec::new();
    if let Ok(entries) = std::fs::read_dir(artifacts_win()) {
        for entry in entries.filter_map(|e| e.ok()) {
            if entry.file_name().to_string_lossy().starts_with("run-") {
                names.push(entry.path());
            }
        }
    }
    names
}

impl Fixture {
    fn start(compression: &str, rekey_limit: &str) -> Fixture {
        std::fs::create_dir_all(artifacts_win()).expect("create artifacts dir");
        let before = existing_runs();

        // The driver blocks on stdin, so closing our pipe is the deterministic
        // "stop" signal: the driver exits, the fixture kills the sshd group and
        // deletes its mkdtemp directory.
        let mut child = wsl(&[
            "python3",
            &fixture_py_wsl(),
            "--sshd",
            &sshd_wsl(),
            "--ssh-keygen",
            SSH_KEYGEN,
            "--compression",
            compression,
            "--rekey-limit",
            rekey_limit,
            "--artifacts",
            &artifacts_wsl(),
            "--",
            "/bin/sh",
            "-c",
            "read _",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn wsl sshd fixture");
        let stdin = child.stdin.take();

        let deadline = Instant::now() + Duration::from_secs(40);
        let mut descriptor = None;
        while Instant::now() < deadline {
            // The fixture creates the descriptor file before it finishes
            // writing it, so a failed parse means "not ready yet", not "bad
            // file": keep polling instead of failing on a half-written file.
            for dir in existing_runs() {
                if before.contains(&dir) {
                    continue;
                }
                let path = dir.join("ssh-fixture.json");
                if let Ok(text) = std::fs::read_to_string(&path) {
                    if let Ok(value) = serde_json::from_str::<serde_json::Value>(&text) {
                        if value.get("port").is_some() {
                            descriptor = Some(value);
                            break;
                        }
                    }
                }
            }
            if descriptor.is_some() {
                break;
            }
            if let Ok(Some(status)) = child.try_wait() {
                let mut err = String::new();
                if let Some(mut e) = child.stderr.take() {
                    let _ = e.read_to_string(&mut err);
                }
                panic!("fixture exited early ({status}): {err}");
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        let descriptor = descriptor.expect("fixture descriptor appeared within 40s");
        Fixture {
            child,
            stdin,
            descriptor,
        }
    }

    fn port(&self) -> u16 {
        self.descriptor["port"].as_u64().expect("port") as u16
    }

    fn username(&self) -> String {
        self.descriptor["username"]
            .as_str()
            .expect("username")
            .to_owned()
    }

    fn fingerprint(&self) -> String {
        self.descriptor["host_key_fingerprint"]
            .as_str()
            .expect("fingerprint")
            .to_owned()
    }

    fn user_private_key_pem(&self) -> String {
        let path = self.descriptor["user_private_key"]
            .as_str()
            .expect("user_private_key");
        wsl_output(&["cat", path])
    }

    fn host_public_blob(&self) -> Vec<u8> {
        let path = self.descriptor["host_public_key"]
            .as_str()
            .expect("host_public_key");
        let text = wsl_output(&["cat", path]);
        let mut fields = text.split_whitespace();
        let _algo = fields.next().expect("host key algorithm");
        let b64 = fields.next().expect("host key blob");
        base64::engine::general_purpose::STANDARD
            .decode(b64)
            .expect("host key blob decodes")
    }

    fn log_wsl_path(&self) -> String {
        format!("{}/sshd.log", self.descriptor["artifact_dir"].as_str().unwrap())
    }

    fn log_text(&self) -> String {
        let path = win_path(&self.log_wsl_path());
        std::fs::read_to_string(path).unwrap_or_default()
    }

    /// The fixture's own DEBUG3 summary (parsing lives in the fixture, not here).
    fn summary(&self) -> serde_json::Value {
        let out = wsl_output(&[
            "python3",
            &fixture_py_wsl(),
            "--summarize-log",
            &self.log_wsl_path(),
        ]);
        serde_json::from_str(&out).expect("fixture summary is JSON")
    }

    fn evidence(&self, name: &str, body: &str) {
        let dir = verify_root_win();
        std::fs::create_dir_all(&dir).expect("verify dir");
        std::fs::write(dir.join(name), body).expect("write evidence");
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        // Closing stdin lets the driver's `read _` return; the fixture then
        // tears the sshd group down and removes its temp directory.
        drop(self.stdin.take());
        let deadline = Instant::now() + Duration::from_secs(15);
        while Instant::now() < deadline {
            match self.child.try_wait() {
                Ok(Some(_)) => return,
                Ok(None) => std::thread::sleep(Duration::from_millis(100)),
                Err(_) => break,
            }
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

// ---------------------------------------------------------------------------
// channel-event decoding
// ---------------------------------------------------------------------------

/// `ChannelEvent` is not nameable from an integration test (`src/ssh` is
/// private), so the enum is decoded from its `Debug` form. This is the only
/// handle available; the fields themselves are what the layer emits.
fn debug_variant(event_debug: &str) -> &str {
    event_debug.split([' ', '{']).next().unwrap_or("")
}

fn debug_bytes(event_debug: &str, tag: &str) -> Option<Vec<u8>> {
    let body = event_debug.strip_prefix(tag)?.strip_prefix(" { data: [")?;
    let list = &body[..body.find(']')?];
    if list.trim().is_empty() {
        return Some(Vec::new());
    }
    Some(
        list.split(',')
            .map(|n| n.trim().parse::<u8>().expect("u8 in debug list"))
            .collect(),
    )
}

struct ExecOutput {
    stdout: Vec<u8>,
    stderr: Vec<u8>,
    status: Option<u32>,
}

async fn read_channel_to_end(
    session: u64,
    channel: u64,
    cancel: &SshCancel,
    max_bytes: u32,
) -> ExecOutput {
    let mut out = Vec::new();
    let mut err = Vec::new();
    loop {
        let event = tokio::time::timeout(
            Duration::from_secs(30),
            ssh_channel_read(session, channel, max_bytes, cancel),
        )
        .await
        .expect("channel_read did not hang")
        .expect("channel_read ok");
        let debug = format!("{event:?}");
        if let Some(data) = debug_bytes(&debug, "Stdout") {
            out.extend_from_slice(&data);
            continue;
        }
        if let Some(data) = debug_bytes(&debug, "Stderr") {
            err.extend_from_slice(&data);
            continue;
        }
        match debug_variant(&debug) {
            "Eof" | "Close" => break,
            "ExitStatus" => continue,
            other => panic!("unexpected channel event variant {other}: {debug}"),
        }
    }
    let status = tokio::time::timeout(
        Duration::from_secs(10),
        ssh_channel_wait_closed(session, channel, cancel),
    )
    .await
    .expect("wait_closed did not hang")
    .expect("wait_closed ok");
    ExecOutput {
        stdout: out,
        stderr: err,
        status,
    }
}

/// Connect, verify the host key, authenticate with the fixture's user key and
/// return `(session_id, descriptor views)`.
async fn connect(fixture: &Fixture, compress: bool) -> u64 {
    let cancel = SshCancel::new();
    let request = tokio::time::timeout(
        Duration::from_secs(40),
        ssh_begin_host_key_with(
            "127.0.0.1".to_owned(),
            fixture.port(),
            CONNECT_MS,
            HANDSHAKE_MS,
            compress,
            &cancel,
        ),
    )
    .await
    .expect("begin_host_key did not hang")
    .expect("begin_host_key ok");

    // TOFU: the pin is the fingerprint the fixture computed from the host key.
    assert_eq!(request.fingerprint, fixture.fingerprint());

    ssh_host_key_decision(request.request_id, request.kex_id, true, &cancel)
        .await
        .expect("host key accepted");

    let pem = fixture.user_private_key_pem();
    let key = ssh_prepare_private_key(pem, None).expect("parse user key");
    ssh_authenticate_prepared_public_key(
        request.request_id,
        fixture.username(),
        &key,
        AUTH_MS,
        &cancel,
    )
    .await
    .expect("publickey authentication");
    request.request_id
}

// ---------------------------------------------------------------------------
// 1. host key: format, and equality with the value computed from the wire blob
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn host_key_probe_matches_the_servers_own_key() {
    let started = Instant::now();
    let fixture = Fixture::start("yes", "32K");
    let cancel = SshCancel::new();

    let info = ssh_probe_host_key(
        "127.0.0.1".to_owned(),
        fixture.port(),
        CONNECT_MS,
        HANDSHAKE_MS,
        &cancel,
    )
    .await
    .expect("probe host key");

    // Format: SHA256:<unpadded base64 of the key blob digest>.
    assert_eq!(info.key_type, "ssh-ed25519");
    let digest_b64 = info
        .fingerprint
        .strip_prefix("SHA256:")
        .expect("fingerprint has the SHA256: prefix");
    assert!(!digest_b64.contains('='), "no base64 padding: {digest_b64}");
    let raw = base64::engine::general_purpose::STANDARD_NO_PAD
        .decode(digest_b64)
        .expect("fingerprint body is base64");
    assert_eq!(raw.len(), 32, "sha256 digest is 32 bytes");

    // Independent recomputation from the host public key blob on the wire side.
    let blob = fixture.host_public_blob();
    let expected = format!(
        "SHA256:{}",
        base64::engine::general_purpose::STANDARD_NO_PAD.encode(Sha256::digest(&blob))
    );
    assert_eq!(info.fingerprint, expected, "probe fingerprint is the real key");
    assert_eq!(info.fingerprint, fixture.fingerprint());

    // A probe stops before authentication: the server must have seen none.
    let summary = fixture.summary();
    assert_eq!(summary["status"], "ok");
    assert_eq!(summary["userauth_requests"], 0, "probe sent no USERAUTH: {summary}");
    fixture.evidence(
        "test1-hostkey.txt",
        &format!(
            "fingerprint={}\nkey_type={}\nsummary={}\nelapsed_ms={}\n",
            info.fingerprint,
            info.key_type,
            summary,
            started.elapsed().as_millis()
        ),
    );
}

// ---------------------------------------------------------------------------
// 2. host key rejection: no USERAUTH may follow
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn rejecting_the_host_key_sends_no_userauth() {
    let started = Instant::now();
    let fixture = Fixture::start("yes", "32K");
    let cancel = SshCancel::new();

    let request = ssh_begin_host_key(
        "127.0.0.1".to_owned(),
        fixture.port(),
        CONNECT_MS,
        HANDSHAKE_MS,
        &cancel,
    )
    .await
    .expect("begin_host_key");

    // A pin check needs a *stable* value to compare against, so first prove
    // the server presents the same key on an independent connection: the
    // fingerprint from `begin_host_key` must equal one from a fresh probe.
    // (The saved-pin store itself is Dart-side —
    // `app/lib/remote/relay/dsh_remote_backend.dart:175` — so the comparison
    // and the refusal are the caller's job; Rust's job is to never authenticate
    // before that answer arrives.)
    let probe = ssh_probe_host_key(
        "127.0.0.1".to_owned(),
        fixture.port(),
        CONNECT_MS,
        HANDSHAKE_MS,
        &SshCancel::new(),
    )
    .await
    .expect("second, independent host key probe");
    assert_eq!(
        probe.fingerprint, request.fingerprint,
        "the same server key is presented on every connection, so a saved pin is usable"
    );

    // Reject exactly like a mismatched pin would, then prove the server never
    // saw an authentication attempt.
    //
    // What this can and cannot show: the public API has **no** "expected pin"
    // parameter (see `ssh_begin_host_key*` in `src/api/ssh_api.rs:134-207`) —
    // the first key seen is pinned automatically (TOFU, `src/ssh/actor.rs:580-585`).
    // `SshError::HostKeyMismatch` is therefore only reachable when a *re*-KEX
    // presents a different key (`src/ssh/actor.rs:571-579`, surfaced by
    // `enrich` at `src/ssh/actor.rs:662-667`) — a scenario this fixture cannot
    // produce, since one sshd process serves one host key for its lifetime.
    // So the reachable, true assertion is: rejection is typed `HostKeyRejected`
    // and stops before USERAUTH. The `HostKeyMismatch` variant stays unproven
    // here and is reported as such.
    let rejected = ssh_host_key_decision(request.request_id, request.kex_id, false, &cancel).await;
    let debug = format!("{rejected:?}");
    assert_eq!(
        debug, "Err(HostKeyRejected)",
        "rejection is typed HostKeyRejected, not a silent close"
    );

    // The fixture's DEBUG3 summary is the server-side witness.
    let summary = fixture.summary();
    assert_eq!(summary["status"], "ok", "the server did accept the TCP connection");
    assert_eq!(
        summary["userauth_requests"], 0,
        "no USERAUTH_REQUEST reached the server: {summary}"
    );
    assert!(
        !fixture.log_text().contains("userauth-request"),
        "no userauth line in the raw DEBUG3 log"
    );
    ssh_session_release(request.request_id);
    fixture.evidence(
        "test2-hostkey-reject.txt",
        &format!(
            "pinned_pin={}\nprobe_pin={}\ndecision_error={debug}\nsummary={summary}\nelapsed_ms={}\n",
            request.fingerprint,
            probe.fingerprint,
            started.elapsed().as_millis()
        ),
    );
}

// ---------------------------------------------------------------------------
// 3. publickey auth + exec: stdout, stderr, exit status
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn exec_separates_streams_and_reports_exit_status() {
    let started = Instant::now();
    let fixture = Fixture::start("yes", "32K");
    let session = connect(&fixture, true).await;
    let cancel = SshCancel::new();

    let hello = ssh_open_exec(session, "echo hello".to_owned(), OP_MS, &cancel)
        .await
        .expect("open exec echo");
    // EOF on an exec channel's stdin is a real protocol round trip; sending it
    // twice is documented as harmless and must not break the output.
    //
    // `echo hello` exits at once, so the server can send CHANNEL_CLOSE before
    // this EOF arrives. The channel is then already dropped and the call
    // reports ChannelClosed: the peer closed first, which is normal here and
    // not what this test asserts (it asserts stream separation and status).
    for label in ["send EOF", "send EOF again"] {
        if let Err(error) = ssh_channel_send_eof(session, hello, &cancel).await {
            assert_eq!(
                format!("{error:?}"),
                "ChannelClosed",
                "{label}: only a peer-initiated close is tolerated"
            );
        }
    }
    let out = read_channel_to_end(session, hello, &cancel, 4096).await;
    assert_eq!(out.stdout, b"hello\n", "stdout: {:?}", out.stdout);
    assert!(out.stderr.is_empty(), "stderr must stay empty");
    assert_eq!(out.status, Some(0));
    ssh_channel_release(session, hello);

    let mixed = ssh_open_exec(
        session,
        "sh -c 'echo out; echo err >&2; exit 3'".to_owned(),
        OP_MS,
        &cancel,
    )
    .await
    .expect("open exec mixed");
    let out = read_channel_to_end(session, mixed, &cancel, 4096).await;
    assert_eq!(out.stdout, b"out\n", "stdout: {:?}", out.stdout);
    assert_eq!(out.stderr, b"err\n", "stderr: {:?}", out.stderr);
    assert_eq!(out.status, Some(3), "exit status is preserved");
    ssh_channel_release(session, mixed);

    let summary = fixture.summary();
    assert!(summary["accepted_publickey"].as_u64().unwrap_or(0) >= 1);
    assert!(summary["userauth_methods"]["publickey"].as_u64().unwrap_or(0) >= 1);
    ssh_close(session, &SshCancel::new()).await.expect("close");
    ssh_session_release(session);
    fixture.evidence(
        "test3-exec.txt",
        &format!("summary={summary}\nelapsed_ms={}\n", started.elapsed().as_millis()),
    );
}

// ---------------------------------------------------------------------------
// 4. direct-tcpip: bytes round trip, and a real refusal maps to TunnelRefused
// ---------------------------------------------------------------------------

/// Start a loopback echo server inside WSL and return (child, port).
fn spawn_echo_server() -> (Child, u16) {
    // A raw string keeps the Python indentation intact: Rust's `\`-newline
    // continuation would swallow the leading spaces and break the `while`
    // bodies.
    const SCRIPT: &str = r#"
import socket
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('127.0.0.1', 0))
s.listen(2)
print(s.getsockname()[1], flush=True)
while True:
    c, _ = s.accept()
    while True:
        d = c.recv(65536)
        if not d:
            break
        c.sendall(d)
    c.close()
"#;
    let mut child = wsl(&["python3", "-c", SCRIPT])
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn echo server");
    let stdout = child.stdout.take().expect("echo server stdout");
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let mut reader = BufReader::new(stdout);
        let mut line = String::new();
        let _ = reader.read_line(&mut line);
        let _ = tx.send(line);
    });
    let line = rx
        .recv_timeout(Duration::from_secs(20))
        .expect("echo server printed its port");
    let port: u16 = match line.trim().parse() {
        Ok(port) => port,
        Err(_) => {
            let mut err = String::new();
            if let Some(mut e) = child.stderr.take() {
                let _ = e.read_to_string(&mut err);
            }
            panic!("echo server port line was {line:?}, stderr: {err}");
        }
    };
    (child, port)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn direct_tcpip_round_trips_bytes_and_maps_refusal() {
    let started = Instant::now();
    let fixture = Fixture::start("yes", "32K");
    let (mut echo, echo_port) = spawn_echo_server();
    let session = connect(&fixture, true).await;
    let cancel = SshCancel::new();

    let tunnel = ssh_open_direct_tcpip(
        session,
        "127.0.0.1".to_owned(),
        echo_port,
        "127.0.0.1".to_owned(),
        OP_MS,
        &cancel,
    )
    .await
    .expect("open direct-tcpip to echo server");

    let payload = b"direct-tcpip-round-trip-\x00\x01\xfe".to_vec();
    let permit = ssh_write_reserve(session, tunnel, payload.len()).expect("reserve write");
    ssh_write_submit(&permit, payload.clone()).expect("submit write");
    ssh_write_wait(&permit, &cancel).await.expect("write accepted");

    let mut received = Vec::new();
    while received.len() < payload.len() {
        let event = tokio::time::timeout(
            Duration::from_secs(20),
            ssh_channel_read(session, tunnel, 4096, &cancel),
        )
        .await
        .expect("tunnel read did not hang")
        .expect("tunnel read ok");
        let debug = format!("{event:?}");
        let data = debug_bytes(&debug, "Stdout")
            .or_else(|| debug_bytes(&debug, "Stderr"))
            .unwrap_or_else(|| panic!("unexpected tunnel event {debug}"));
        received.extend_from_slice(&data);
    }
    assert_eq!(received, payload, "tunnel echoed the exact bytes");
    ssh_channel_release(session, tunnel);

    // A port nothing listens on: sshd answers reason 2
    // (SSH_OPEN_CONNECT_FAILED), which must map to TunnelRefused and nothing
    // else.
    //
    // The target is 127.0.0.9, not 127.0.0.1: WSL2 relays `127.0.0.1:<port>`
    // to the Windows host, so connecting to an unused loopback port there
    // *hangs* (verified: `connect_ex(('127.0.0.1', 1))` returns EAGAIN after
    // the full timeout, while `127.0.0.9` returns ECONNREFUSED immediately).
    // A hanging connect would test the client's open timeout, not the
    // refusal mapping.
    let refused = ssh_open_direct_tcpip(
        session,
        "127.0.0.9".to_owned(),
        1,
        "127.0.0.1".to_owned(),
        OP_MS,
        &cancel,
    )
    .await;
    let debug = format!("{refused:?}");
    assert!(
        debug.contains("TunnelRefused"),
        "refused target maps to TunnelRefused, got {debug}"
    );

    ssh_close(session, &SshCancel::new()).await.expect("close");
    ssh_session_release(session);
    let _ = echo.kill();
    let _ = echo.wait();
    fixture.evidence(
        "test4-direct-tcpip.txt",
        &format!(
            "echo_port={echo_port}\npayload_len={}\nrefusal={debug}\nelapsed_ms={}\n",
            payload.len(),
            started.elapsed().as_millis()
        ),
    );
}

// ---------------------------------------------------------------------------
// 5. compression: > 32 KiB through a compressed session
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn compressed_session_carries_more_than_32k() {
    let started = Instant::now();
    let fixture = Fixture::start("yes", "32K");
    let session = connect(&fixture, true).await;
    let cancel = SshCancel::new();

    const SIZE: usize = 40_000;
    let channel = ssh_open_exec(
        session,
        format!("head -c {SIZE} /dev/zero | tr '\\0' x"),
        OP_MS,
        &cancel,
    )
    .await
    .expect("open exec generator");
    let out = read_channel_to_end(session, channel, &cancel, 65536).await;
    assert_eq!(out.stdout.len(), SIZE, "received the whole payload");
    assert!(out.stdout.iter().all(|b| *b == b'x'), "payload intact");
    assert_eq!(out.status, Some(0));
    ssh_channel_release(session, channel);

    // Compression is a session-level negotiation: the server log records what
    // the two sides agreed on. Any value other than `none` is a real compressed
    // stream (this client asks for zlib when `compress` is on).
    let summary = fixture.summary();
    let c2s = summary["compression"]["client->server"]
        .as_str()
        .unwrap_or("none");
    let s2c = summary["compression"]["server->client"]
        .as_str()
        .unwrap_or("none");
    assert_ne!(c2s, "none", "client->server compression negotiated: {summary}");
    assert_ne!(s2c, "none", "server->client compression negotiated: {summary}");

    ssh_close(session, &SshCancel::new()).await.expect("close");
    ssh_session_release(session);
    fixture.evidence(
        "test5-compression.txt",
        &format!(
            "bytes={}\ncompression={c2s}/{s2c}\nsummary={summary}\nelapsed_ms={}\n",
            out.stdout.len(),
            started.elapsed().as_millis()
        ),
    );
}

// ---------------------------------------------------------------------------
// 6. rekey under RekeyLimit 32K: the connection survives and stays correct
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn rekey_mid_stream_keeps_the_session_usable() {
    let started = Instant::now();
    let fixture = Fixture::start("no", "32K");
    let session = connect(&fixture, false).await;
    let cancel = SshCancel::new();

    // Well past the 32K rekey limit, so the server renegotiates while the
    // stream is in flight.
    const SIZE: usize = 200_000;
    let channel = ssh_open_exec(
        session,
        format!("head -c {SIZE} /dev/zero | tr '\\0' y"),
        OP_MS,
        &cancel,
    )
    .await
    .expect("open exec generator");
    let out = read_channel_to_end(session, channel, &cancel, 65536).await;
    assert_eq!(out.stdout.len(), SIZE, "all bytes arrived across the rekey");
    assert!(out.stdout.iter().all(|b| *b == b'y'), "no corruption at the rekey boundary");
    assert_eq!(out.status, Some(0));
    ssh_channel_release(session, channel);

    // A second channel after the rekeys proves the session is still usable.
    let after = ssh_open_exec(session, "echo after-rekey".to_owned(), OP_MS, &cancel)
        .await
        .expect("open exec after rekey");
    let tail = read_channel_to_end(session, after, &cancel, 4096).await;
    assert_eq!(tail.stdout, b"after-rekey\n");
    ssh_channel_release(session, after);

    let summary = fixture.summary();
    let kex_sent = summary["kexinit_sent"].as_u64().unwrap_or(0);
    let kex_recv = summary["kexinit_received"].as_u64().unwrap_or(0);
    assert!(kex_sent >= 2, "server sent a second KEXINIT: {summary}");
    assert!(kex_recv >= 2, "server received a second KEXINIT: {summary}");
    assert!(summary["newkeys_sent"].as_u64().unwrap_or(0) >= 2);
    assert!(summary["newkeys_received"].as_u64().unwrap_or(0) >= 2);

    // This session connected with `compress` off, so the two sides must have
    // agreed on plain `none` in both directions. Asserted on the log's string
    // value (not `unwrap_or`) so a missing `kex:`/`compression:` log line fails
    // instead of passing vacuously.
    let c2s = summary["compression"]["client->server"].as_str();
    let s2c = summary["compression"]["server->client"].as_str();
    assert_eq!(
        c2s,
        Some("none"),
        "client->server compression is off: {summary}"
    );
    assert_eq!(
        s2c,
        Some("none"),
        "server->client compression is off: {summary}"
    );

    ssh_close(session, &SshCancel::new()).await.expect("close");
    ssh_session_release(session);
    fixture.evidence(
        "test6-rekey.txt",
        &format!(
            "bytes={}\nkexinit_sent={kex_sent}\nkexinit_received={kex_recv}\ncompression={:?}/{:?}\nsummary={summary}\nelapsed_ms={}\n",
            out.stdout.len(),
            c2s,
            s2c,
            started.elapsed().as_millis()
        ),
    );
}

// ---------------------------------------------------------------------------
// 7. cancel a pending read, then close twice
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn cancelling_a_read_and_closing_twice_is_clean() {
    let started = Instant::now();
    let fixture = Fixture::start("yes", "32K");
    let session = connect(&fixture, true).await;
    let cancel = SshCancel::new();

    // A channel that stays silent long enough to park a read on it.
    let quiet = ssh_open_exec(session, "sleep 30".to_owned(), OP_MS, &cancel)
        .await
        .expect("open exec sleep");

    // A dedicated token: cancelling a read must not tear the session down.
    // `SshCancel` is opaque and intentionally not `Clone`, so the handle is
    // shared with the waiting task through an `Arc` (both halves point at the
    // same flag).
    let read_cancel = std::sync::Arc::new(SshCancel::new());
    let waiter = tokio::spawn({
        let read_cancel = read_cancel.clone();
        async move { ssh_channel_read(session, quiet, 4096, &read_cancel).await }
    });
    tokio::time::sleep(Duration::from_millis(300)).await;
    read_cancel.cancel();
    let outcome = tokio::time::timeout(Duration::from_secs(10), waiter)
        .await
        .expect("cancelled read returned promptly")
        .expect("read task joined");
    let debug = format!("{outcome:?}");
    assert!(
        debug.contains("Cancelled"),
        "cancelled read reports Cancelled, got {debug}"
    );

    // The session survives the cancelled read: a fresh read on another channel
    // still works, which is what proves nothing leaked.
    let alive = ssh_open_exec(session, "echo still-alive".to_owned(), OP_MS, &cancel)
        .await
        .expect("open exec after cancel");
    let tail = read_channel_to_end(session, alive, &cancel, 4096).await;
    assert_eq!(tail.stdout, b"still-alive\n");
    ssh_channel_release(session, alive);
    // A real CHANNEL_CLOSE round trip on the still-open `sleep 30` channel.
    ssh_channel_close(session, quiet, &cancel)
        .await
        .expect("close the quiet channel");
    ssh_channel_release(session, quiet);

    // Close is idempotent.
    ssh_close(session, &SshCancel::new()).await.expect("first close");
    ssh_close(session, &SshCancel::new()).await.expect("second close");
    ssh_session_release(session);
    ssh_session_release(session);
    fixture.evidence(
        "test7-cancel-close.txt",
        &format!(
            "cancel_debug={debug}\nsummary_status={}\nelapsed_ms={}\n",
            fixture.summary()["status"],
            started.elapsed().as_millis()
        ),
    );
}

// ---------------------------------------------------------------------------
// cleanup witness: after a fixture is dropped, its port is gone
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn dropping_the_fixture_releases_the_port() {
    use std::net::TcpStream;
    let port;
    {
        let fixture = Fixture::start("yes", "32K");
        port = fixture.port();
        assert!(
            TcpStream::connect(("127.0.0.1", port)).is_ok(),
            "fixture port is live while the fixture is"
        );
    }
    // The fixture has been dropped and its driver saw EOF.
    let deadline = Instant::now() + Duration::from_secs(15);
    let mut closed = false;
    while Instant::now() < deadline {
        if TcpStream::connect_timeout(
            &format!("127.0.0.1:{port}").parse().unwrap(),
            Duration::from_millis(300),
        )
        .is_err()
        {
            closed = true;
            break;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
    assert!(closed, "sshd on port {port} was stopped with the fixture");
    let verify = verify_root_win();
    std::fs::create_dir_all(&verify).ok();
    std::fs::write(
        verify.join("test8-port-release.txt"),
        format!("port={port}\nreleased={closed}\n"),
    )
    .ok();
}
