//! Encrypted backup-file core for the DSH session backup store.
//!
//! This module is the Rust half of the session-backup persistence contract that
//! today lives in `app/lib/remote/session_backup/backup_store.dart`. It owns only
//! the encrypted-file layer:
//!
//! * read an existing encrypted file and decrypt it, or report a precise failure;
//! * write through a sibling, uniquely-named temporary file, flush + fsync it,
//!   then atomically replace `<name>`;
//! * generate nonces from the OS CSPRNG;
//! * keep the existing on-disk naming contract (`catalog.enc`, `<id>.enc`) and
//!   reject any id that could escape the backup directory.
//!
//! It intentionally does **not** own: catalog JSON decoding, key custody
//! (`SecretStore`), `BACKUP_KEY_MISSING`, restore records, or the catalog-vs-blob
//! write/delete ordering. Those stay in Dart for a later adaptation wave. This
//! module therefore never changes the catalog schema or restore behaviour.
//!
//! # Registration
//!
//! This module is declared privately in `src/lib.rs` (`mod backup_store;`) and
//! reached through `src/api/backup_store_api.rs`, which is the only FFI surface.
//! `aes-gcm` (`=0.11.1`, `aes` + `alloc`) and `getrandom` (`0.2`) are the two
//! dependencies it needs; nothing else in the crate uses them.
//!
//! # Wire format (must stay byte-compatible with Dart's `DartAesGcm`)
//!
//! ```text
//! frame := nonce[12] || ciphertext || tag[16]
//! ```
//!
//! AES-256-GCM, 96-bit nonce, 128-bit tag, **no additional authenticated data**.
//! `DartAesGcm.with256bits().encrypt(...).concatenation()` produces exactly this
//! layout, and `SecretBox.fromConcatenation(bytes, nonceLength: 12, macLength: 16)`
//! reads it back, so files written by either side stay readable by the other.
//!
//! # Authentication failures never degrade to "no data"
//!
//! [`open`] returns [`BackupStoreError::Authentication`] on a tag mismatch and
//! [`BackupStoreError::Malformed`] on a truncated frame. It never returns an
//! empty buffer, so a corrupt or wrong-key file can never be mistaken for an
//! empty catalog or an empty snapshot.
//!
//! # Write protocol: one temporary file per write
//!
//! A fixed `<name>.tmp` is **not** safe under concurrency: two writers that
//! interleave `truncate` + `write` + `rename` can publish a frame assembled from
//! both buffers, which then fails authentication and loses the backup. So every
//! write creates its own sibling `<name>.<16 hex chars>.tmp` with
//! `create_new(true)` (exclusive create: a name collision is an error, never a
//! silent overwrite of another writer's bytes), `0600` permissions on Unix, and
//! removes that exact file if any step before the rename fails. Two writers to
//! the same target therefore each produce a complete, self-consistent frame and
//! the last rename wins.
//!
//! # Durability, stated precisely
//!
//! * The temp file's *contents* are fsynced and the handle is closed before the
//!   rename, so the published name never refers to a partially written file.
//! * On Unix (incl. Android) the parent directory is fsynced after the rename so
//!   the new name itself survives a crash. **If that fsync fails the new, complete
//!   file is already published** — [`BackupStoreError::PublishedUnconfirmed`]
//!   reports that the bytes are there but their durability is unknown; no
//!   rollback is possible or attempted, and this variant must never be reported
//!   to the user as "not written".
//! * On Windows there is no portable directory fsync through `std`, so durability
//!   of the rename across power loss is **not** promised. Rename failures are
//!   surfaced as OS errors and are **not** retried: retrying could mask a
//!   destination that is a directory or a file held without share-delete.
//!
//! # Parent-sync fault injection (tests only)
//!
//! The "rename succeeded, directory sync failed" branch cannot be triggered
//! portably: on Unix a readable directory handle essentially always fsyncs, and
//! Windows has no directory sync at all. `BackupStore::with_parent_sync_fault`
//! arms that failure on a *single* store instance (behind `#[cfg(test)]`, so it
//! does not exist in a production build and is unreachable from the FFI). The
//! fault is raised only after the real create/write/fsync/rename have happened,
//! so a test observes the true post-publish state; because the switch lives on the
//! instance rather than in a process global, parallel tests never see each
//! other's faults.

#![forbid(unsafe_code)]

use std::error::Error;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};

use aes_gcm::aead::{Aead, KeyInit, Nonce as AeadNonce};
use aes_gcm::Aes256Gcm;

/// Length of the AES-GCM nonce, in bytes (96-bit, as used by DartAesGcm).
pub const NONCE_LEN: usize = 12;
/// Length of the AES-GCM authentication tag, in bytes (128-bit).
pub const TAG_LEN: usize = 16;
/// Length of the AES-256 key, in bytes.
pub const KEY_LEN: usize = 32;
/// Smallest possible valid frame: nonce + tag, i.e. an empty plaintext.
pub const MIN_FRAME_LEN: usize = NONCE_LEN + TAG_LEN;

/// Catalog file name, unchanged from the Dart store.
pub const CATALOG_FILE: &str = "catalog.enc";
/// Suffix of the per-write temporary file: `<name>.<token>.tmp`.
pub const TEMP_SUFFIX: &str = ".tmp";
/// Suffix of every encrypted snapshot blob.
pub const BLOB_SUFFIX: &str = ".enc";

/// Bytes of OS entropy in a temp-file token (rendered as 16 hex characters).
const TEMP_TOKEN_LEN: usize = 8;
/// Hex digits used to render a temp-file token.
const HEX_DIGITS: [u8; 16] = *b"0123456789abcdef";

/// The nonce type for `Aes256Gcm`: a fixed-size 12-byte array.
type Nonce96 = AeadNonce<Aes256Gcm>;

/// Why an operation failed. Each variant is actionable: it names the file, the
/// authentication result, or the rejected input — never a swallowed error.
#[derive(Debug)]
pub enum BackupStoreError {
    /// The named file does not exist. Distinct from an empty/corrupt payload.
    NotFound(PathBuf),
    /// An OS file operation failed; carries the path for diagnosis.
    Io { path: PathBuf, source: io::Error },
    /// AES-GCM tag verification failed (wrong key or tampered bytes).
    Authentication,
    /// A frame was too short or structurally impossible; carries the detail.
    Malformed(String),
    /// The supplied key bytes were not exactly 32 bytes long.
    InvalidKeyLen(usize),
    /// A backup id does not match the on-disk naming contract.
    InvalidName(String),
    /// The OS entropy source failed while generating a nonce or temp-file token.
    Entropy(String),
    /// An unexpected internal failure (e.g. encryption itself); should not occur.
    Internal(String),
    /// The rename succeeded — the new frame **is** published under the path — but
    /// the parent-directory fsync that makes the new *name* durable was never
    /// confirmed. Carries the target path and the sync failure.
    ///
    /// This is deliberately a separate variant from [`Self::Io`]: `Io` on the same
    /// path means "nothing was published", while this one means "published, crash
    /// durability unknown". Reporting them as one class would let a caller that
    /// retries or, worse, reports "not written" resurrect an older frame.
    PublishedUnconfirmed { path: PathBuf, source: io::Error },
}

impl fmt::Display for BackupStoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotFound(path) => write!(f, "backup file not found: {}", path.display()),
            Self::Io { path, source } => write!(f, "io error on {}: {source}", path.display()),
            Self::Authentication => write!(f, "backup authentication failed"),
            Self::Malformed(detail) => write!(f, "malformed backup frame: {detail}"),
            Self::InvalidKeyLen(len) => {
                write!(f, "backup key must be {KEY_LEN} bytes, got {len}")
            }
            Self::InvalidName(name) => write!(f, "invalid backup id: {name:?}"),
            Self::Entropy(detail) => write!(f, "os entropy unavailable: {detail}"),
            Self::Internal(detail) => write!(f, "internal error: {detail}"),
            Self::PublishedUnconfirmed { path, source } => write!(
                f,
                "published {} but the parent directory sync failed: {source}",
                path.display()
            ),
        }
    }
}

impl Error for BackupStoreError {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::Io { source, .. } | Self::PublishedUnconfirmed { source, .. } => Some(source),
            _ => None,
        }
    }
}

fn io_error(path: &Path, source: io::Error) -> BackupStoreError {
    BackupStoreError::Io {
        path: path.to_path_buf(),
        source,
    }
}

/// A 256-bit AES key with its cipher pre-keyed. Debug output is redacted so a key
/// can never reach a log.
#[derive(Clone)]
pub struct BackupKey {
    cipher: Aes256Gcm,
}

impl BackupKey {
    /// Build a key from exactly 32 bytes (the decoded form of the base64 value in
    /// the platform secret store). This is the single validation point: after it
    /// succeeds the cipher is always usable, so no call site carries an
    /// unreachable "bad key length" branch.
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, BackupStoreError> {
        let cipher = Aes256Gcm::new_from_slice(bytes)
            .map_err(|_| BackupStoreError::InvalidKeyLen(bytes.len()))?;
        Ok(Self { cipher })
    }
}

impl fmt::Debug for BackupKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("BackupKey(<redacted>)")
    }
}

/// Fill a 12-byte nonce from the OS CSPRNG. Every frame gets a fresh nonce.
fn random_nonce() -> Result<[u8; NONCE_LEN], BackupStoreError> {
    let mut nonce = [0u8; NONCE_LEN];
    getrandom::getrandom(&mut nonce).map_err(|e| BackupStoreError::Entropy(e.to_string()))?;
    Ok(nonce)
}

/// Encrypt `plaintext` into `nonce[12] || ciphertext || tag[16]`, no AAD.
pub fn seal(key: &BackupKey, plaintext: &[u8]) -> Result<Vec<u8>, BackupStoreError> {
    let nonce = Nonce96::from(random_nonce()?);
    let ciphertext = key
        .cipher
        .encrypt(&nonce, plaintext)
        .map_err(|_| BackupStoreError::Internal("encryption failed".into()))?;

    let mut frame = Vec::with_capacity(NONCE_LEN + ciphertext.len());
    frame.extend_from_slice(nonce.as_slice());
    frame.extend_from_slice(&ciphertext);
    Ok(frame)
}

/// Decrypt a `nonce[12] || ciphertext || tag[16]` frame.
///
/// Returns [`BackupStoreError::Authentication`] when the tag does not verify and
/// [`BackupStoreError::Malformed`] when the frame cannot be split. It never
/// returns an empty buffer, so a failed read can never look like empty content.
pub fn open(key: &BackupKey, frame: &[u8]) -> Result<Vec<u8>, BackupStoreError> {
    if frame.len() < MIN_FRAME_LEN {
        return Err(BackupStoreError::Malformed(format!(
            "frame is {} bytes, need at least {MIN_FRAME_LEN}",
            frame.len()
        )));
    }
    let (nonce_bytes, ciphertext) = frame.split_at(NONCE_LEN);
    let mut nonce = [0u8; NONCE_LEN];
    nonce.copy_from_slice(nonce_bytes);
    key.cipher
        .decrypt(&Nonce96::from(nonce), ciphertext)
        .map_err(|_| BackupStoreError::Authentication)
}

/// Whether `id` matches the on-disk naming contract: exactly 32 lowercase hex
/// characters (the shape `newBackupId()` in Dart already produces). Anything
/// else — separators, `..`, upper case, other lengths — is rejected so a blob
/// name can never escape [`BackupStore::directory`].
pub fn is_valid_backup_id(id: &str) -> bool {
    id.len() == 32 && id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// File name for a snapshot id: `<id>.enc`.
pub fn blob_file_name(id: &str) -> Result<String, BackupStoreError> {
    if !is_valid_backup_id(id) {
        return Err(BackupStoreError::InvalidName(id.to_string()));
    }
    Ok(format!("{id}{BLOB_SUFFIX}"))
}

/// Encrypted files rooted at one directory. The directory is assumed to have
/// been created and permissioned by the caller (Dart passes application-private
/// storage); this type does not create or widen it.
pub struct BackupStore {
    directory: PathBuf,
    /// Test-only: make the parent-directory sync fail *after* the rename, so the
    /// `PublishedUnconfirmed` branch is reachable on every platform. Instance
    /// state, not a process global, so parallel tests cannot affect each other,
    /// and `#[cfg(test)]` keeps it out of production builds entirely.
    #[cfg(test)]
    parent_sync_fault: bool,
}

impl BackupStore {
    /// Bind to `directory` without touching the filesystem.
    pub fn at(directory: impl Into<PathBuf>) -> Self {
        Self {
            directory: directory.into(),
            #[cfg(test)]
            parent_sync_fault: false,
        }
    }

    /// Arm the test-only parent-sync fault: the next write on *this* store
    /// performs the real create/write/fsync/rename and then reports the sync as
    /// failed. Never compiled into a production build.
    #[cfg(test)]
    pub(crate) fn with_parent_sync_fault(mut self) -> Self {
        self.parent_sync_fault = true;
        self
    }

    /// The directory this store reads and writes.
    pub fn directory(&self) -> &Path {
        &self.directory
    }

    /// Reject an empty directory before any filesystem call.
    ///
    /// `Path::join` on an empty base yields the bare file name, which the OS
    /// resolves against the process working directory — a backup could land in
    /// (or be deleted from) an unrelated directory. Every entry point calls this
    /// first, so no operation ever reaches the filesystem with an empty base.
    fn ensure_directory(&self) -> Result<(), BackupStoreError> {
        if self.directory.as_os_str().is_empty() {
            return Err(BackupStoreError::Io {
                path: self.directory.clone(),
                source: io::Error::new(io::ErrorKind::InvalidInput, "backup directory is empty"),
            });
        }
        Ok(())
    }

    /// Read and decrypt `catalog.enc`, returning the raw plaintext bytes for the
    /// Dart layer to JSON-decode. `None` means the catalog file does not exist
    /// yet (a fresh directory); a corrupt or wrong-key catalog is an error, never
    /// `None`.
    pub fn read_catalog(&self, key: &BackupKey) -> Result<Option<Vec<u8>>, BackupStoreError> {
        self.ensure_directory()?;
        match self.read_file(CATALOG_FILE)? {
            Some(frame) => Ok(Some(open(key, &frame)?)),
            None => Ok(None),
        }
    }

    /// Encrypt and atomically persist `plaintext` as `catalog.enc`. Selecting or
    /// creating the key, and deciding what goes inside the plaintext, remain the
    /// caller's job.
    pub fn write_catalog(&self, key: &BackupKey, plaintext: &[u8]) -> Result<(), BackupStoreError> {
        self.ensure_directory()?;
        self.write_encrypted(CATALOG_FILE, key, plaintext)
    }

    /// Read and decrypt the snapshot blob for `id`.
    pub fn read_blob(&self, key: &BackupKey, id: &str) -> Result<Vec<u8>, BackupStoreError> {
        self.ensure_directory()?;
        let name = blob_file_name(id)?;
        let path = self.directory.join(&name);
        match self.read_file(&name)? {
            Some(frame) => open(key, &frame),
            None => Err(BackupStoreError::NotFound(path)),
        }
    }

    /// Encrypt and atomically persist the snapshot blob for `id` as `<id>.enc`.
    pub fn write_blob(
        &self,
        key: &BackupKey,
        id: &str,
        plaintext: &[u8],
    ) -> Result<(), BackupStoreError> {
        self.ensure_directory()?;
        let name = blob_file_name(id)?;
        self.write_encrypted(&name, key, plaintext)
    }

    /// Delete `<id>.enc` if present. Returns whether a file was removed. A
    /// missing file is `false`, not an error, so a repeated delete is harmless.
    pub fn delete_blob(&self, id: &str) -> Result<bool, BackupStoreError> {
        self.ensure_directory()?;
        let name = blob_file_name(id)?;
        let path = self.directory.join(&name);
        match fs::remove_file(&path) {
            Ok(()) => Ok(true),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
            Err(e) => Err(io_error(&path, e)),
        }
    }

    /// Read a sibling file, mapping "not found" to `None` and every other OS
    /// failure to a path-carrying error.
    fn read_file(&self, name: &str) -> Result<Option<Vec<u8>>, BackupStoreError> {
        let path = self.directory.join(name);
        match fs::read(&path) {
            Ok(bytes) => Ok(Some(bytes)),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(io_error(&path, e)),
        }
    }

    fn write_encrypted(
        &self,
        name: &str,
        key: &BackupKey,
        plaintext: &[u8],
    ) -> Result<(), BackupStoreError> {
        let frame = seal(key, plaintext)?;
        self.commit(name, &frame)
    }

    /// Write `frame` to a fresh `<name>.<token>.tmp`, flush + fsync it, close it,
    /// then atomically replace `<name>`.
    ///
    /// The token makes the temp name unique per write, so concurrent writers to
    /// the same target never share a buffer and each publishes a complete frame.
    /// `<name>` is untouched until the rename; if this write created a temp file,
    /// every failure path removes that exact file again.
    fn commit(&self, name: &str, frame: &[u8]) -> Result<(), BackupStoreError> {
        let target = self.directory.join(name);
        let temp = self.directory.join(temp_file_name(name)?);

        let mut file = open_new_private(&temp).map_err(|e| io_error(&temp, e))?;

        // From here the temp file exists and belongs to this call.
        let written = file.write_all(frame).and_then(|()| file.sync_all());
        drop(file);
        if let Err(source) = written {
            let _ = fs::remove_file(&temp);
            return Err(io_error(&temp, source));
        }

        if let Err(source) = replace_file(&temp, &target) {
            // Nothing was published: drop our temp file and report the target.
            let _ = fs::remove_file(&temp);
            return Err(io_error(&target, source));
        }

        #[cfg(test)]
        if self.parent_sync_fault {
            // The rename has already published the new frame; report exactly what
            // a failed directory fsync would: published, durability unknown.
            return Err(BackupStoreError::PublishedUnconfirmed {
                path: target,
                source: io::Error::other("injected parent-directory sync failure"),
            });
        }

        sync_parent_dir(&self.directory, &target)
    }
}

/// A unique sibling temp name for one write: `<name>.<16 hex chars>.tmp`.
fn temp_file_name(name: &str) -> Result<String, BackupStoreError> {
    let mut token = [0u8; TEMP_TOKEN_LEN];
    getrandom::getrandom(&mut token).map_err(|e| BackupStoreError::Entropy(e.to_string()))?;

    let mut rendered = String::with_capacity(TEMP_TOKEN_LEN * 2);
    for byte in token {
        rendered.push(char::from(HEX_DIGITS[usize::from(byte >> 4)]));
        rendered.push(char::from(HEX_DIGITS[usize::from(byte & 0x0f)]));
    }
    Ok(format!("{name}.{rendered}{TEMP_SUFFIX}"))
}

/// Create a brand-new file, refusing to reuse an existing name, and keep it
/// readable only by the owner on Unix (`0600`), matching the private-directory
/// assumption this store already makes.
// `mode()` is Unix-only, so on other targets `options` is never mutated; the
// allow keeps `clippy -D warnings` green without a target-specific split.
#[cfg_attr(not(unix), allow(unused_mut))]
fn open_new_private(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path)
}

/// Atomically replace `target` with `from`, both in the same directory.
///
/// Platform semantics (checked, not assumed):
/// * Android/Linux `rename(2)`: atomically replaces an existing regular file
///   within one filesystem; the destination name always refers to either the old
///   or the new inode, never a partial file.
/// * Windows `std::fs::rename`: uses `MoveFileExW(MOVEFILE_REPLACE_EXISTING)`,
///   which replaces an existing file. It fails with an OS error if the
///   destination is a directory or is held open without share-delete, which is
///   why a failure is surfaced as an `Io` error with the target path rather than
///   retried or swallowed.
///
/// The temp path is derived from the target name in the same directory, so the
/// rename never crosses filesystems.
fn replace_file(from: &Path, to: &Path) -> io::Result<()> {
    fs::rename(from, to)
}

/// fsync the containing directory so the new name itself is durable.
///
/// On Unix (incl. Android) this is `fsync` on the directory handle. On Windows
/// `std` exposes no portable directory sync, so nothing is promised here; see
/// the module docs.
#[cfg(unix)]
fn sync_parent_dir(directory: &Path, target: &Path) -> Result<(), BackupStoreError> {
    let published = |source: io::Error| BackupStoreError::PublishedUnconfirmed {
        path: target.to_path_buf(),
        source,
    };
    let handle = File::open(directory).map_err(published)?;
    // NOTE: by the time this runs the new file is already published under
    // `target`. A failure here means "durability unknown", not "write rejected",
    // which is exactly what `PublishedUnconfirmed` says.
    handle.sync_all().map_err(published)
}

#[cfg(not(unix))]
fn sync_parent_dir(_directory: &Path, _target: &Path) -> Result<(), BackupStoreError> {
    Ok(())
}

// The tests below are the prototype's targeted suite, kept in this module so the
// file layer and its failure semantics are verified together. They encode the
// failure semantics the Dart suite
// (`app/test/remote/session_backup_store_test.dart`) already guarantees, so the
// Rust file layer can be dropped in behind the same Dart adapters without a
// user-visible behaviour change. Two kinds of check go beyond the original
// contract, because the prototype's fixed `<name>.tmp` write protocol could
// corrupt a backup under concurrency: writers racing on the *same* name must
// always leave a complete, authentic frame on disk (never a splice of two
// buffers), and writers on *different* ids must never interfere. A fixed
// old-format vector (generated with an independent AES-256-GCM implementation)
// pins the on-disk byte layout so a re-framed writer cannot silently break
// compatibility with files the Dart app already wrote.
#[cfg(test)]
mod tests {
    use super::*;

    use std::thread;

    const KEY_BYTES: [u8; 32] = [0x2a; 32];
    const FIRST_ID: &str = "00000000000000000000000000000001";
    const SECOND_ID: &str = "00000000000000000000000000000002";

    /// Deterministic xorshift64*: enough randomness to prove per-frame nonce
    /// uniqueness without pulling in `rand`.
    struct Xorshift(u64);

    impl Xorshift {
        fn new(seed: u64) -> Self {
            Self(seed | 1)
        }

        fn next_u64(&mut self) -> u64 {
            let mut x = self.0;
            x ^= x >> 12;
            x ^= x << 25;
            x ^= x >> 27;
            self.0 = x;
            x.wrapping_mul(0x2545_F491_4F6C_DD1D)
        }

        fn fill(&mut self, buf: &mut [u8]) {
            for chunk in buf.chunks_mut(8) {
                let v = self.next_u64().to_le_bytes();
                chunk.copy_from_slice(&v[..chunk.len()]);
            }
        }
    }

    struct TempDir(PathBuf);

    impl TempDir {
        fn create(tag: &str) -> Self {
            let mut prng = Xorshift::new(0x5eed_0000_1234_abcd);
            let mut nonce = [0u8; 8];
            prng.fill(&mut nonce);

            let path = std::env::temp_dir().join(format!(
                "dsh-rust-backup-{tag}-{}-{}",
                std::process::id(),
                hex(&nonce)
            ));
            // Start clean even if a previous aborted run left the same name behind.
            let _ = fs::remove_dir_all(&path);
            fs::create_dir_all(&path).expect("create temp dir");
            Self(path)
        }

        fn path(&self) -> &Path {
            &self.0
        }

        fn file(&self, name: &str) -> PathBuf {
            self.0.join(name)
        }

        fn entries(&self) -> Vec<String> {
            let mut names: Vec<String> = fs::read_dir(&self.0)
                .expect("list dir")
                .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
                .collect();
            names.sort();
            names
        }

        /// Names of leftover per-write temporary files. A clean write path leaves none.
        fn temp_files(&self) -> Vec<String> {
            self.entries()
                .into_iter()
                .filter(|name| name.ends_with(TEMP_SUFFIX))
                .collect()
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn hex(bytes: &[u8]) -> String {
        let mut out = String::with_capacity(bytes.len() * 2);
        for b in bytes {
            out.push_str(&format!("{b:02x}"));
        }
        out
    }

    fn unhex(text: &str) -> Vec<u8> {
        assert!(
            text.len().is_multiple_of(2),
            "hex input must have an even length"
        );
        (0..text.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&text[i..i + 2], 16).expect("valid hex digit"))
            .collect()
    }

    fn key() -> BackupKey {
        BackupKey::from_bytes(&KEY_BYTES).expect("fixed key")
    }

    fn store_at(dir: &TempDir) -> BackupStore {
        BackupStore::at(dir.path())
    }

    /// Rough gzip-ish payload: the point is that it is non-trivial binary, not
    /// that it decompresses.
    fn snapshot(seed: u64, len: usize) -> Vec<u8> {
        let mut prng = Xorshift::new(seed);
        let mut bytes = vec![0u8; len];
        prng.fill(&mut bytes);
        bytes
    }

    // --- unit checks (formerly the core's inline tests) ---------------------

    #[test]
    fn valid_id_matches_dart_shape() {
        assert!(is_valid_backup_id("00000000000000000000000000000001"));
        assert!(is_valid_backup_id("abcdef0123456789abcdef0123456789"));
        assert!(!is_valid_backup_id("ABCDEF0123456789abcdef0123456789"));
        assert!(!is_valid_backup_id("0000000000000000000000000000000"));
        assert!(!is_valid_backup_id("000000000000000000000000000000001"));
        assert!(!is_valid_backup_id("../000000000000000000000000000001"));
        assert!(!is_valid_backup_id("catalog"));
        assert!(!is_valid_backup_id(""));
    }

    #[test]
    fn key_length_is_enforced() {
        assert!(BackupKey::from_bytes(&[7u8; 32]).is_ok());
        assert!(matches!(
            BackupKey::from_bytes(&[7u8; 31]),
            Err(BackupStoreError::InvalidKeyLen(31))
        ));
        assert_eq!(
            format!("{:?}", BackupKey::from_bytes(&[7u8; 32]).unwrap()),
            "BackupKey(<redacted>)"
        );
    }

    #[test]
    fn frame_round_trips_and_has_expected_shape() {
        let key = BackupKey::from_bytes(&[9u8; 32]).unwrap();
        let plaintext = b"gzip snapshot bytes";
        let frame = seal(&key, plaintext).unwrap();
        assert_eq!(frame.len(), NONCE_LEN + plaintext.len() + TAG_LEN);
        assert_eq!(open(&key, &frame).unwrap(), plaintext.to_vec());
    }

    #[test]
    fn empty_plaintext_is_a_nonce_plus_tag() {
        let key = BackupKey::from_bytes(&[9u8; 32]).unwrap();
        let frame = seal(&key, b"").unwrap();
        assert_eq!(frame.len(), MIN_FRAME_LEN);
        assert!(open(&key, &frame).unwrap().is_empty());
    }

    #[test]
    fn temp_names_are_unique_and_keep_the_contract_suffix() {
        let first = temp_file_name(CATALOG_FILE).unwrap();
        let second = temp_file_name(CATALOG_FILE).unwrap();
        assert_ne!(first, second);
        assert!(first.starts_with(CATALOG_FILE));
        assert!(first.ends_with(TEMP_SUFFIX));
        assert_eq!(
            first.len(),
            CATALOG_FILE.len() + 1 + TEMP_TOKEN_LEN * 2 + TEMP_SUFFIX.len()
        );
        assert!(first[CATALOG_FILE.len() + 1..first.len() - TEMP_SUFFIX.len()]
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')));
    }

    // --- framing -----------------------------------------------------------

    #[test]
    fn frame_is_nonce_plus_ciphertext_plus_tag_without_aad() {
        let plaintext = snapshot(1, 64);
        let frame = seal(&key(), &plaintext).expect("seal");
        assert_eq!(frame.len(), NONCE_LEN + plaintext.len() + TAG_LEN);
        // The whole ciphertext body differs from the plaintext (no bypass).
        assert_ne!(
            &frame[NONCE_LEN..NONCE_LEN + plaintext.len()],
            plaintext.as_slice()
        );
        assert_eq!(open(&key(), &frame).expect("open"), plaintext);
    }

    #[test]
    fn empty_plaintext_round_trips() {
        let frame = seal(&key(), b"").expect("seal");
        assert_eq!(frame.len(), MIN_FRAME_LEN);
        assert!(open(&key(), &frame).expect("open").is_empty());
    }

    #[test]
    fn identical_snapshots_get_different_nonces_and_ciphertexts() {
        let dir = TempDir::create("reuse");
        let store = store_at(&dir);
        let data = snapshot(7, 4096);
        store.write_blob(&key(), FIRST_ID, &data).unwrap();
        store.write_blob(&key(), SECOND_ID, &data).unwrap();

        let first = fs::read(dir.file(&format!("{FIRST_ID}{BLOB_SUFFIX}"))).unwrap();
        let second = fs::read(dir.file(&format!("{SECOND_ID}{BLOB_SUFFIX}"))).unwrap();
        assert_ne!(first[..NONCE_LEN], second[..NONCE_LEN]);
        assert_ne!(first, second);
        assert_eq!(store.read_blob(&key(), FIRST_ID).unwrap(), data);
        assert_eq!(store.read_blob(&key(), SECOND_ID).unwrap(), data);
    }

    // --- legacy on-disk format ---------------------------------------------

    /// A frame produced by an independent AES-256-GCM implementation
    /// (Python `cryptography`, OpenSSL backend), not by this crate: 32-byte key
    /// `00 01 .. 1f`, 12-byte nonce `00 01 .. 0b`, plaintext
    /// `{"version":1,"backups":[],"restores":[]}`, no AAD.
    ///
    /// It pins `nonce[12] || ciphertext || tag[16]`, so any change to nonce length,
    /// tag placement, or AAD breaks this test instead of silently making the app's
    /// existing `.enc` files unreadable.
    #[test]
    fn legacy_frame_opens_with_the_fixed_vector() {
        // 68 bytes: nonce(12) || ciphertext(40) || tag(16).
        const LEGACY_FRAME: &str = concat!(
            "000102030405060708090a0b",
            "3c20a07eb796ab74e363adba9dcb1a0ce0bdf24483596527654bc7f7781a74dd",
            "7375ddde959a4fe53ddebe1bf09986bf7ec780cfc8da2a15",
        );
        let plaintext = br#"{"version":1,"backups":[],"restores":[]}"#;

        let frame = unhex(LEGACY_FRAME);
        assert_eq!(
            frame.len(),
            NONCE_LEN + plaintext.len() + TAG_LEN,
            "vector must follow the nonce||ciphertext||tag layout"
        );
        // Tag is the trailing 16 bytes, position fixed by AeadCore::TAG_POSITION.
        assert_eq!(
            hex(&frame[frame.len() - TAG_LEN..]),
            "3ddebe1bf09986bf7ec780cfc8da2a15"
        );

        let legacy_key: [u8; 32] = core::array::from_fn(|i| i as u8);
        let opened = open(&BackupKey::from_bytes(&legacy_key).unwrap(), &frame);

        match opened {
            Ok(bytes) => assert_eq!(
                bytes,
                plaintext.to_vec(),
                "existing Dart-written catalog must decrypt to the same plaintext"
            ),
            Err(other) => panic!("legacy frame must decrypt, got {other:?}"),
        }
    }

    // --- authentication failures never degrade to empty content ------------

    #[test]
    fn tampering_any_region_fails_with_authentication() {
        let dir = TempDir::create("tamper");
        let store = store_at(&dir);
        store.write_blob(&key(), FIRST_ID, &snapshot(3, 512)).unwrap();

        let path = store.directory().join(blob_file_name(FIRST_ID).unwrap());
        let pristine = fs::read(&path).unwrap();

        let regions = [
            ("nonce", 0),
            ("ciphertext", NONCE_LEN),
            ("tag", pristine.len() - 1),
        ];
        for (label, index) in regions {
            let mut tampered = pristine.clone();
            tampered[index] ^= 0x01;
            fs::write(&path, &tampered).unwrap();

            match store.read_blob(&key(), FIRST_ID) {
                Err(BackupStoreError::Authentication) => {}
                other => panic!("{label}: expected Authentication, got {other:?}"),
            }
            // The tampered bytes stay on disk; nothing is rewritten or deleted.
            assert_eq!(fs::read(&path).unwrap(), tampered);
        }
    }

    #[test]
    fn a_different_key_is_authentication_not_empty() {
        let dir = TempDir::create("wrong-key");
        let store = store_at(&dir);
        store.write_catalog(&key(), b"{\"version\":1}").unwrap();

        let mut other = KEY_BYTES;
        other[0] ^= 0x01;
        let wrong = BackupKey::from_bytes(&other).unwrap();

        assert!(matches!(
            store.read_catalog(&wrong),
            Err(BackupStoreError::Authentication)
        ));
    }

    #[test]
    fn truncated_frame_is_malformed_not_empty() {
        for len in 0..MIN_FRAME_LEN {
            let frame = vec![0u8; len];
            match open(&key(), &frame) {
                Err(BackupStoreError::Malformed(_)) => {}
                other => panic!("len {len}: expected Malformed, got {other:?}"),
            }
        }
    }

    // --- catalog presence semantics ----------------------------------------

    #[test]
    fn missing_catalog_is_none_but_missing_blob_is_not_found() {
        let dir = TempDir::create("missing");
        let store = store_at(&dir);

        assert!(matches!(store.read_catalog(&key()).unwrap(), None));
        assert!(matches!(
            store.read_blob(&key(), FIRST_ID),
            Err(BackupStoreError::NotFound(_))
        ));
    }

    #[test]
    fn catalog_round_trips_through_reopen() {
        let dir = TempDir::create("catalog");
        let plaintext = b"{\"version\":1,\"backups\":[],\"restores\":[]}";
        store_at(&dir).write_catalog(&key(), plaintext).unwrap();

        // A fresh store bound to the same directory reads it back.
        let reopened = store_at(&dir);
        assert_eq!(
            reopened.read_catalog(&key()).unwrap().unwrap(),
            plaintext.to_vec()
        );
    }

    // --- atomic replacement ------------------------------------------------

    #[test]
    fn atomic_write_replaces_existing_and_leaves_no_temp() {
        let dir = TempDir::create("atomic");
        let store = store_at(&dir);

        store.write_blob(&key(), FIRST_ID, b"first version").unwrap();
        store.write_blob(&key(), FIRST_ID, b"second version").unwrap();

        assert_eq!(
            store.read_blob(&key(), FIRST_ID).unwrap(),
            b"second version".to_vec()
        );
        assert_eq!(dir.entries(), vec![format!("{FIRST_ID}{BLOB_SUFFIX}")]);
        assert_eq!(dir.temp_files(), Vec::<String>::new());
    }

    // --- concurrent writers ------------------------------------------------

    /// The original defect: `File('$name.tmp')` + `writeAsBytes` + `rename` let two
    /// writers share one buffer, so a reader could see a frame spliced from both and
    /// fail authentication. With one unique temp file per write, whatever hits disk
    /// last is a complete frame from a single writer.
    #[test]
    fn concurrent_writes_to_the_same_name_publish_one_complete_frame() {
        const WRITERS: usize = 8;

        let dir = TempDir::create("race-same");
        let path = dir.path().to_path_buf();

        let handles: Vec<_> = (0..WRITERS)
            .map(|writer| {
                let path = path.clone();
                thread::spawn(move || {
                    let store = BackupStore::at(&path);
                    let payload = snapshot(writer as u64 + 1, 4096);
                    let result = store.write_catalog(&key(), &payload);
                    (payload, result)
                })
            })
            .collect();

        let mut succeeded = 0usize;
        let mut payloads: Vec<Vec<u8>> = Vec::with_capacity(WRITERS);
        for handle in handles {
            let (payload, result) = handle.join().expect("writer thread");
            match result {
                Ok(()) => succeeded += 1,
                // Windows can report a transient sharing violation when two
                // MoveFileExW calls replace the same destination at once. That is a
                // legitimate `Io` failure of this call, never a corrupt publish.
                Err(BackupStoreError::Io { .. }) => {}
                Err(other) => panic!("unexpected write error under concurrency: {other:?}"),
            }
            payloads.push(payload);
        }
        assert!(succeeded >= 1, "at least one concurrent write must be accepted");

        // Whoever won, the published file must be one writer's complete payload:
        // it decrypts without an Authentication/Malformed error and matches exactly.
        let published = store_at(&dir)
            .read_catalog(&key())
            .expect("published frame must authenticate")
            .expect("published catalog must exist");
        assert!(
            payloads.contains(&published),
            "published catalog must equal one writer's payload, not a splice"
        );

        // Exactly one target file, and every writer cleaned up its own temp file.
        assert_eq!(dir.entries(), vec![CATALOG_FILE.to_string()]);
        assert_eq!(dir.temp_files(), Vec::<String>::new());
    }

    /// Different ids must not contend at all: each blob is written to its own name,
    /// so all of them survive and stay readable.
    #[test]
    fn concurrent_writes_to_different_ids_all_survive() {
        const WRITERS: usize = 8;

        let dir = TempDir::create("race-distinct");
        let path = dir.path().to_path_buf();

        let ids: Vec<String> = (0..WRITERS).map(|writer| format!("{writer:032x}")).collect();
        let payloads: Vec<Vec<u8>> = (0..WRITERS)
            .map(|writer| snapshot(writer as u64 + 100, 1024))
            .collect();

        let handles: Vec<_> = ids
            .iter()
            .zip(payloads.iter())
            .map(|(id, payload)| {
                let path = path.clone();
                let id = id.clone();
                let payload = payload.clone();
                thread::spawn(move || {
                    BackupStore::at(&path)
                        .write_blob(&key(), &id, &payload)
                        .expect("concurrent blob write");
                })
            })
            .collect();
        for handle in handles {
            handle.join().expect("writer thread");
        }

        let store = store_at(&dir);
        for (id, payload) in ids.iter().zip(payloads.iter()) {
            assert_eq!(
                store
                    .read_blob(&key(), id)
                    .expect("blob must be readable")
                    .as_slice(),
                payload.as_slice()
            );
        }
        assert_eq!(dir.entries().len(), WRITERS);
        assert_eq!(dir.temp_files(), Vec::<String>::new());
    }

    // --- failure cleanup ---------------------------------------------------

    /// A failing write must remove the temp file it created and leave the rest of
    /// the directory (including other backups) untouched.
    ///
    /// Failure is injected portably by squatting a directory on the *target* name:
    /// `rename(tmp, target)` cannot replace a directory on any platform.
    #[test]
    fn failed_write_removes_its_temp_file_and_keeps_other_backups() {
        let dir = TempDir::create("write-fail");
        let store = store_at(&dir);

        store
            .write_blob(&key(), SECOND_ID, b"untouched snapshot")
            .unwrap();
        fs::create_dir(dir.file(CATALOG_FILE)).unwrap();

        match store.write_catalog(&key(), b"rejected catalog") {
            Err(BackupStoreError::Io { path, .. }) => assert_eq!(path, dir.file(CATALOG_FILE)),
            other => panic!("expected Io on the target path, got {other:?}"),
        }

        // Only the injected directory and the other backup remain: no temp litter.
        // (`entries()` is sorted, so the hex-named blob precedes `catalog.enc`.)
        assert_eq!(
            dir.entries(),
            vec![
                format!("{SECOND_ID}{BLOB_SUFFIX}"),
                CATALOG_FILE.to_string()
            ]
        );
        assert!(dir.file(CATALOG_FILE).is_dir());
        assert_eq!(
            store.read_blob(&key(), SECOND_ID).unwrap(),
            b"untouched snapshot".to_vec()
        );
    }

    /// The previous contents of a blob survive a blocked replacement byte-for-byte.
    ///
    /// Windows: the destination is opened with `share_mode(0)` (no sharing at all),
    /// so `MoveFileExW(MOVEFILE_REPLACE_EXISTING)` cannot take the delete access it
    /// needs and the rename fails with a sharing violation while the destination
    /// file stays untouched. Sharing is explicit here (std's own default shares
    /// read/write/delete) so the failure does not depend on an implicit default.
    ///
    /// There is no Unix equivalent: a writable directory always lets `rename(2)`
    /// replace a regular file, and every Unix failure mode that does block it
    /// (read-only directory, directory at the target) either also blocks the temp
    /// cleanup — so cleanup could not be asserted — or has no previous regular file
    /// to preserve. The portable injection above covers that half.
    #[cfg(windows)]
    #[test]
    fn blocked_replacement_keeps_previous_blob_and_cleans_temp() {
        use std::os::windows::fs::OpenOptionsExt;

        let dir = TempDir::create("blob-blocked");
        let store = store_at(&dir);
        store.write_blob(&key(), FIRST_ID, b"good snapshot").unwrap();

        let target = dir.file(&format!("{FIRST_ID}{BLOB_SUFFIX}"));
        let before = fs::read(&target).unwrap();
        let guard = OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(&target)
            .expect("hold the target with no sharing");

        assert!(matches!(
            store.write_blob(&key(), FIRST_ID, b"blocked snapshot"),
            Err(BackupStoreError::Io { .. })
        ));
        drop(guard);

        assert_eq!(fs::read(&target).unwrap(), before);
        assert_eq!(
            store.read_blob(&key(), FIRST_ID).unwrap(),
            b"good snapshot".to_vec()
        );
        assert_eq!(dir.temp_files(), Vec::<String>::new());
    }

    // --- naming contract ---------------------------------------------------

    #[test]
    fn rejects_ids_that_could_escape_the_directory() {
        let dir = TempDir::create("bad-id");
        let store = store_at(&dir);
        for bad in [
            "../catalog",
            "..",
            ".",
            "catalog",
            "00000000000000000000000000000001/../x",
            "0000000000000000000000000000000G",
            "",
        ] {
            assert!(!is_valid_backup_id(bad), "{bad:?} must be rejected");
            assert!(matches!(
                blob_file_name(bad),
                Err(BackupStoreError::InvalidName(_))
            ));
            assert!(matches!(
                store.write_blob(&key(), bad, b"x"),
                Err(BackupStoreError::InvalidName(_))
            ));
            assert!(matches!(
                store.read_blob(&key(), bad),
                Err(BackupStoreError::InvalidName(_))
            ));
        }
        // Nothing was written outside the directory.
        assert_eq!(dir.entries(), Vec::<String>::new());
        assert_eq!(
            blob_file_name(FIRST_ID).unwrap(),
            format!("{FIRST_ID}{BLOB_SUFFIX}")
        );
    }

    #[test]
    fn delete_blob_is_idempotent_and_preserves_other_backups() {
        let dir = TempDir::create("delete");
        let store = store_at(&dir);
        store.write_blob(&key(), FIRST_ID, b"one").unwrap();
        store.write_blob(&key(), SECOND_ID, b"two").unwrap();

        assert!(store.delete_blob(FIRST_ID).unwrap());
        assert!(!store.delete_blob(FIRST_ID).unwrap());
        assert!(!dir.file(&format!("{FIRST_ID}{BLOB_SUFFIX}")).exists());
        assert_eq!(store.read_blob(&key(), SECOND_ID).unwrap(), b"two".to_vec());
    }

    #[test]
    fn injected_parent_sync_failure_publishes_before_reporting() {
        // Inject "rename succeeded, parent-dir fsync failed" on one store
        // instance. The write performs the real create/write/fsync/rename first,
        // so what we assert afterwards is the actual on-disk state.
        let dir = TempDir::create("published-unconfirmed");
        let store = store_at(&dir);
        store.write_blob(&key(), FIRST_ID, b"first version").unwrap();

        let faulted = BackupStore::at(dir.path()).with_parent_sync_fault();
        match faulted.write_blob(&key(), FIRST_ID, b"second version") {
            Err(BackupStoreError::PublishedUnconfirmed { path, source }) => {
                assert_eq!(path, dir.file(&format!("{FIRST_ID}{BLOB_SUFFIX}")));
                assert!(source.to_string().contains("injected"));
            }
            other => panic!("expected PublishedUnconfirmed, got {other:?}"),
        }

        // The new frame really is published: the target decrypts to the new bytes,
        // and the temp file that carried them was consumed by the rename.
        assert_eq!(
            store.read_blob(&key(), FIRST_ID).unwrap(),
            b"second version".to_vec()
        );
        assert_eq!(dir.entries(), vec![format!("{FIRST_ID}{BLOB_SUFFIX}")]);
        assert_eq!(dir.temp_files(), Vec::<String>::new());
    }

    #[test]
    fn injected_parent_sync_failure_also_covers_the_catalog() {
        let dir = TempDir::create("published-catalog");
        let faulted = BackupStore::at(dir.path()).with_parent_sync_fault();

        assert!(matches!(
            faulted.write_catalog(&key(), b"{\"version\":1}"),
            Err(BackupStoreError::PublishedUnconfirmed { .. })
        ));

        // The catalog was published by the real rename and is readable back.
        assert_eq!(
            store_at(&dir).read_catalog(&key()).unwrap().unwrap(),
            b"{\"version\":1}".to_vec()
        );
        assert_eq!(dir.entries(), vec![CATALOG_FILE.to_string()]);
        assert_eq!(dir.temp_files(), Vec::<String>::new());
    }

    /// The two failure classes must stay distinguishable at the store level too:
    /// pre-publication is `Io` (nothing written, old frame intact), and the
    /// injected post-publication failure is `PublishedUnconfirmed` with the new
    /// frame already in place.
    #[test]
    fn pre_publish_failure_keeps_old_frame_post_publish_failure_replaces_it() {
        let dir = TempDir::create("before-after");
        let store = store_at(&dir);
        store.write_blob(&key(), FIRST_ID, b"old").unwrap();

        // Pre-publication: a directory squatting the target makes the rename fail,
        // so the previous frame survives and the temp file is cleaned up.
        let blocked_dir = TempDir::create("before-after-blocked");
        let blocked = store_at(&blocked_dir);
        blocked.write_blob(&key(), FIRST_ID, b"old").unwrap();
        fs::create_dir(blocked_dir.file(&format!("{SECOND_ID}{BLOB_SUFFIX}"))).unwrap();
        assert!(matches!(
            blocked.write_blob(&key(), SECOND_ID, b"new"),
            Err(BackupStoreError::Io { .. })
        ));
        assert_eq!(blocked_dir.temp_files(), Vec::<String>::new());
        assert_eq!(blocked.read_blob(&key(), FIRST_ID).unwrap(), b"old".to_vec());

        // Post-publication: the injected sync failure leaves the new frame in place
        // and reports durability-unknown, never "not written".
        assert!(matches!(
            BackupStore::at(dir.path())
                .with_parent_sync_fault()
                .write_blob(&key(), FIRST_ID, b"new"),
            Err(BackupStoreError::PublishedUnconfirmed { .. })
        ));
        assert_eq!(store.read_blob(&key(), FIRST_ID).unwrap(), b"new".to_vec());
    }

    /// An empty directory base must be rejected before any filesystem call: an
    /// empty `Path::join` would otherwise resolve `<name>` against the process
    /// working directory.
    #[test]
    fn empty_directory_is_rejected_before_any_filesystem_call() {
        let empty = BackupStore::at("");

        assert!(matches!(
            empty.read_catalog(&key()),
            Err(BackupStoreError::Io { source, .. })
                if source.kind() == io::ErrorKind::InvalidInput
        ));
        assert!(matches!(
            empty.write_catalog(&key(), b"x"),
            Err(BackupStoreError::Io { .. })
        ));
        assert!(matches!(
            empty.read_blob(&key(), FIRST_ID),
            Err(BackupStoreError::Io { .. })
        ));
        assert!(matches!(
            empty.write_blob(&key(), FIRST_ID, b"x"),
            Err(BackupStoreError::Io { .. })
        ));
        assert!(matches!(
            empty.delete_blob(FIRST_ID),
            Err(BackupStoreError::Io { .. })
        ));

        // `read_catalog` on an empty base is an error, not the "fresh directory"
        // `None`: reaching the filesystem would have produced `Ok(None)` here.
        assert!(!matches!(empty.read_catalog(&key()), Ok(None)));
    }

    #[test]
    fn os_error_carries_the_target_path() {
        let dir = TempDir::create("os-error");
        let store = store_at(&dir);
        // A directory at the target name makes the final rename fail after the temp
        // write; on both Windows and Linux that surfaces as an OS error naming the
        // destination, not as a silent success or a missing-file report.
        fs::create_dir(dir.file(CATALOG_FILE)).unwrap();

        match store.write_catalog(&key(), b"x") {
            Err(BackupStoreError::Io { path, source }) => {
                assert_eq!(path, dir.file(CATALOG_FILE));
                assert_ne!(source.kind(), io::ErrorKind::NotFound);
            }
            other => panic!("expected Io on the target path, got {other:?}"),
        }
    }
}