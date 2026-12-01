//! The FFI surface of the encrypted backup-file layer (`crate::backup_store`).
//!
//! Only a directory path, a logical id and raw bytes cross the boundary. Dart
//! keeps the key custody (`SecretStore`), the catalog JSON schema, the
//! catalog-vs-blob ordering and every user-facing message; Rust owns exactly the
//! encrypted file layer.
//!
//! # Asynchronous by default, on purpose
//!
//! None of these functions is `#[frb(sync)]`, so flutter_rust_bridge dispatches
//! each call to its worker thread pool and Dart awaits a `Future`. Marking one
//! `sync` would run the file I/O on the UI isolate; that is why the sync
//! attribute is deliberately absent even where the work looks trivial.
//!
//! # Error contract (why nothing here throws)
//!
//! Failures come back as [`BackupStoreFailure`] instead of an exception, the same
//! shape `share_code_api` uses, so no `toString()` of a Rust error can ever reach
//! a log or a dialog. Nothing carries a key, plaintext, path or the raw OS/crypto
//! message: the variant alone is the contract, and Dart supplies the text.
//!
//! [`BackupStoreFailure::NotFound`] is the *catalog absent* case when it comes
//! from [`backup_store_read_catalog`] (a fresh directory), and the *blob missing*
//! case when it comes from [`backup_store_read_blob`]. Both are "the file is not
//! there", never "the contents are empty": a decryptable empty payload is a
//! successful read of zero bytes.
//!
//! [`BackupStoreFailure::PublishedDurabilityUnknown`] means the rename already
//! published the new frame and only the parent-directory fsync failed. The caller
//! must not treat it as "not written": the new bytes are on disk, their survival
//! across a crash is what is unconfirmed.
//!
//! # Key handling and directory ownership
//!
//! The 32 key bytes are passed per call and dropped when the call returns; Rust
//! caches no key and never formats one. The directory must already exist and be
//! permissioned by Dart (it is application-private storage): these functions
//! never create or widen it, so a missing directory surfaces as
//! [`BackupStoreFailure::Io`]. Ids are validated here, not taken on faith.

use crate::backup_store::{BackupKey, BackupStore, BackupStoreError};

/// Why a backup-file call failed. Fieldless: the payload of the Rust error never
/// crosses the boundary, so no OS text, path, key or ciphertext can leak.
pub enum BackupStoreFailure {
    /// The named file does not exist. For the catalog this is a fresh directory.
    NotFound,
    /// AES-GCM tag verification failed: wrong key, or the bytes were tampered
    /// with. Distinct from [`Self::Malformed`] and never degraded to "empty".
    Authentication,
    /// The frame was too short to be a nonce plus a tag: a damaged file.
    Malformed,
    /// A plain OS file operation failed before anything was published.
    Io,
    /// The frame **is** published, but the parent-directory fsync that makes the
    /// new name durable was not confirmed. Not "not written".
    PublishedDurabilityUnknown,
    /// The key bytes were not exactly 32 bytes long.
    InvalidKeyLength,
    /// The id does not match the 32 lowercase hex naming contract.
    InvalidName,
    /// Should not occur (encryption failure, unavailable OS entropy).
    Internal,
}

/// The result of a read. Both fields `None` means "the file is not there"
/// (only reachable on a catalog read, where a fresh directory is normal); any
/// other failure sets `failure` and leaves `data` `None`.
pub struct BackupReadOutput {
    /// Decrypted plaintext bytes; `None` when absent or on any failure.
    pub data: Option<Vec<u8>>,
    /// Why the read failed; `None` on success and on an absent catalog.
    pub failure: Option<BackupStoreFailure>,
}

/// Whether [`backup_store_delete_blob`] removed a file.
pub struct BackupDeleteOutput {
    /// `true` when a file was removed, `false` when there was none to remove.
    pub deleted: bool,
    /// Set when the delete failed; `deleted` is then always `false`.
    pub failure: Option<BackupStoreFailure>,
}

/// Map a Rust error to its boundary variant. Every payload is dropped here on
/// purpose: see the module's error contract.
fn failure_of(error: BackupStoreError) -> BackupStoreFailure {
    match error {
        BackupStoreError::NotFound(_) => BackupStoreFailure::NotFound,
        BackupStoreError::Authentication => BackupStoreFailure::Authentication,
        BackupStoreError::Malformed(_) => BackupStoreFailure::Malformed,
        BackupStoreError::Io { .. } => BackupStoreFailure::Io,
        BackupStoreError::PublishedUnconfirmed { .. } => {
            BackupStoreFailure::PublishedDurabilityUnknown
        }
        BackupStoreError::InvalidKeyLen(_) => BackupStoreFailure::InvalidKeyLength,
        BackupStoreError::InvalidName(_) => BackupStoreFailure::InvalidName,
        BackupStoreError::Entropy(_) | BackupStoreError::Internal(_) => {
            BackupStoreFailure::Internal
        }
    }
}

/// Build a key for this call, or report the length problem as a variant.
fn key_of(bytes: &[u8]) -> Result<BackupKey, BackupStoreFailure> {
    BackupKey::from_bytes(bytes).map_err(failure_of)
}

/// Run one store operation with the key for this call: the key is built from the
/// supplied bytes, used, and dropped with the closure. Nothing outlives the call.
fn with_key<T>(
    bytes: &[u8],
    operation: impl FnOnce(&BackupKey) -> Result<T, BackupStoreError>,
) -> Result<T, BackupStoreFailure> {
    let key = key_of(bytes)?;
    operation(&key).map_err(failure_of)
}

/// Read and decrypt the catalog of the store rooted at `directory`.
///
/// Absent file: `data` and `failure` are both `None` (a fresh directory, not an
/// error and not an empty catalog). Corrupt or wrong-key file: `failure` set.
pub fn backup_store_read_catalog(directory: String, key: Vec<u8>) -> BackupReadOutput {
    let store = BackupStore::at(directory);
    match with_key(&key, |key| store.read_catalog(key)) {
        Ok(Some(data)) => BackupReadOutput {
            data: Some(data),
            failure: None,
        },
        Ok(None) => BackupReadOutput {
            data: None,
            failure: None,
        },
        Err(failure) => BackupReadOutput {
            data: None,
            failure: Some(failure),
        },
    }
}

/// Encrypt and atomically publish `plaintext` as `catalog.enc`.
///
/// `None` means the catalog was written and its name confirmed durable. The
/// catalog contents (JSON version, record lists, ordering) stay in Dart.
pub fn backup_store_write_catalog(
    directory: String,
    key: Vec<u8>,
    plaintext: Vec<u8>,
) -> Option<BackupStoreFailure> {
    let store = BackupStore::at(directory);
    with_key(&key, |key| store.write_catalog(key, &plaintext)).err()
}

/// Read and decrypt the snapshot blob `id` of the store rooted at `directory`.
///
/// A missing blob is [`BackupStoreFailure::NotFound`] (unlike the catalog, that
/// is never a normal state for a blob referenced by the catalog).
pub fn backup_store_read_blob(directory: String, key: Vec<u8>, id: String) -> BackupReadOutput {
    let store = BackupStore::at(directory);
    match with_key(&key, |key| store.read_blob(key, &id)) {
        Ok(data) => BackupReadOutput {
            data: Some(data),
            failure: None,
        },
        Err(failure) => BackupReadOutput {
            data: None,
            failure: Some(failure),
        },
    }
}

/// Encrypt and atomically publish the snapshot blob `id` as `<id>.enc`.
///
/// The catalog update that references this blob is a separate call, so Dart
/// keeps the write ordering (blob first, catalog second).
pub fn backup_store_write_blob(
    directory: String,
    key: Vec<u8>,
    id: String,
    plaintext: Vec<u8>,
) -> Option<BackupStoreFailure> {
    let store = BackupStore::at(directory);
    with_key(&key, |key| store.write_blob(key, &id, &plaintext)).err()
}

/// Delete the snapshot blob `id` from the store rooted at `directory`.
///
/// A missing blob is `deleted: false`, not an error, so a repeated delete is
/// harmless; the catalog entry must already have been dropped by Dart.
pub fn backup_store_delete_blob(directory: String, id: String) -> BackupDeleteOutput {
    match BackupStore::at(directory).delete_blob(&id) {
        Ok(deleted) => BackupDeleteOutput {
            deleted,
            failure: None,
        },
        Err(error) => BackupDeleteOutput {
            deleted: false,
            failure: Some(failure_of(error)),
        },
    }
}