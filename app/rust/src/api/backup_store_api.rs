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
//! [`backup_store_read_catalog`] reports an absent catalog as `data: None` with
//! `failure: None` — a fresh directory, which is not an error and not an empty
//! catalog. [`BackupStoreFailure::NotFound`] is the *blob missing* case reported
//! by [`backup_store_read_blob`]. "The file is not there" is never "the contents
//! are empty": a decryptable empty payload is a successful read of zero bytes.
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
//! never create or widen it. A missing directory is not turned into a
//! [`BackupStoreFailure::Io`] on every call: writes fail with `Io`, a delete
//! reports `deleted: false` (a missing blob is harmless), a catalog read reports
//! the absent catalog (`data: None`, `failure: None`), and a blob read reports
//! [`BackupStoreFailure::NotFound`]. Ids are validated here, not taken on faith.
//!
//! # Empty directory is rejected before any filesystem call
//!
//! An empty `directory` would make `Path::join` yield the bare file name, which
//! the OS resolves against the process working directory — a backup could be
//! written to, or a blob deleted from, an unrelated directory. Every entry point
//! below goes through `crate::backup_store::BackupStore`, which rejects an empty
//! base with [`BackupStoreFailure::Io`] *before* touching the filesystem, so none
//! of the five calls can fall back to the cwd.

use crate::backup_store::{BackupKey, BackupStore, BackupStoreError};

/// Why a backup-file call failed. Fieldless: the payload of the Rust error never
/// crosses the boundary, so no OS text, path, key or ciphertext can leak.
pub enum BackupStoreFailure {
    /// The blob does not exist. A catalog read reports absence as a successful
    /// `None` instead, so this variant only ever describes a missing blob.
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
    read_catalog_of(&BackupStore::at(directory), &key)
}

/// Encrypt and atomically publish `plaintext` as `catalog.enc`.
///
/// `None` means the catalog was written and, on platforms that have a directory
/// sync, its name was confirmed durable. Where the rename succeeded but the
/// parent-directory fsync did not, the call reports
/// [`BackupStoreFailure::PublishedDurabilityUnknown`] instead of either
/// pretending the write failed or claiming durability. The catalog contents
/// (JSON version, record lists, ordering) stay in Dart.
pub fn backup_store_write_catalog(
    directory: String,
    key: Vec<u8>,
    plaintext: Vec<u8>,
) -> Option<BackupStoreFailure> {
    write_catalog_of(&BackupStore::at(directory), &key, &plaintext)
}

/// Read and decrypt the snapshot blob `id` of the store rooted at `directory`.
///
/// A missing blob is [`BackupStoreFailure::NotFound`] (unlike the catalog, that
/// is never a normal state for a blob referenced by the catalog).
pub fn backup_store_read_blob(directory: String, key: Vec<u8>, id: String) -> BackupReadOutput {
    read_blob_of(&BackupStore::at(directory), &key, &id)
}

/// Encrypt and atomically publish the snapshot blob `id` as `<id>.enc`.
///
/// The catalog update that references this blob is a separate call, so Dart
/// keeps the write ordering (blob first, catalog second). Durability is reported
/// exactly as for the catalog: `None` means written and, where the platform has
/// a directory sync, confirmed durable; a rename whose parent fsync failed is
/// [`BackupStoreFailure::PublishedDurabilityUnknown`], and such a visible but
/// unreferenced blob is harmless because the catalog was not updated.
pub fn backup_store_write_blob(
    directory: String,
    key: Vec<u8>,
    id: String,
    plaintext: Vec<u8>,
) -> Option<BackupStoreFailure> {
    write_blob_of(&BackupStore::at(directory), &key, &id, &plaintext)
}

/// Delete the snapshot blob `id` from the store rooted at `directory`.
///
/// A missing blob is `deleted: false`, not an error, so a repeated delete is
/// harmless; the catalog entry must already have been dropped by Dart.
pub fn backup_store_delete_blob(directory: String, id: String) -> BackupDeleteOutput {
    delete_blob_of(&BackupStore::at(directory), &id)
}

// The five bodies below take the store, so the tests can drive the exact same
// mapping code against a store carrying the test-only sync fault. Production
// entry points above are the only way in from Dart; these stay private.

fn read_catalog_of(store: &BackupStore, key: &[u8]) -> BackupReadOutput {
    match with_key(key, |key| store.read_catalog(key)) {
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

fn write_catalog_of(
    store: &BackupStore,
    key: &[u8],
    plaintext: &[u8],
) -> Option<BackupStoreFailure> {
    with_key(key, |key| store.write_catalog(key, plaintext)).err()
}

fn read_blob_of(store: &BackupStore, key: &[u8], id: &str) -> BackupReadOutput {
    match with_key(key, |key| store.read_blob(key, id)) {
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

fn write_blob_of(
    store: &BackupStore,
    key: &[u8],
    id: &str,
    plaintext: &[u8],
) -> Option<BackupStoreFailure> {
    with_key(key, |key| store.write_blob(key, id, plaintext)).err()
}

fn delete_blob_of(store: &BackupStore, id: &str) -> BackupDeleteOutput {
    match store.delete_blob(id) {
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

// The FFI surface is where the empty-directory guard has to hold for all five
// entry points, so it is exercised here rather than only on the store type. An
// empty base is rejected before any filesystem call and maps to `Io`; a real
// directory still works, proving the guard is not over-broad.
#[cfg(test)]
mod tests {
    use super::*;

    use std::path::PathBuf;

    const ID: &str = "00000000000000000000000000000001";

    fn key() -> Vec<u8> {
        vec![0x2a; 32]
    }

    fn scratch(tag: &str) -> PathBuf {
        let path = std::env::temp_dir().join(format!(
            "dsh-rust-backup-api-{tag}-{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&path);
        std::fs::create_dir_all(&path).expect("create scratch dir");
        path
    }

    #[test]
    fn all_five_entries_reject_an_empty_directory_as_io() {
        let empty = String::new();

        assert!(matches!(
            backup_store_read_catalog(empty.clone(), key()).failure,
            Some(BackupStoreFailure::Io)
        ));
        assert!(matches!(
            backup_store_write_catalog(empty.clone(), key(), b"x".to_vec()),
            Some(BackupStoreFailure::Io)
        ));
        assert!(matches!(
            backup_store_read_blob(empty.clone(), key(), ID.to_string()).failure,
            Some(BackupStoreFailure::Io)
        ));
        assert!(matches!(
            backup_store_write_blob(empty.clone(), key(), ID.to_string(), b"x".to_vec()),
            Some(BackupStoreFailure::Io)
        ));

        let deleted = backup_store_delete_blob(empty, ID.to_string());
        assert!(!deleted.deleted);
        assert!(matches!(deleted.failure, Some(BackupStoreFailure::Io)));

        // The catalog read on an empty base is an error, not the "fresh directory"
        // success shape (`data` and `failure` both `None`).
        let read = backup_store_read_catalog(String::new(), key());
        assert!(read.data.is_none() && read.failure.is_some());
    }

    #[test]
    fn a_real_directory_still_round_trips_through_the_ffi() {
        let dir = scratch("roundtrip");
        let directory = dir.to_string_lossy().into_owned();

        // A fresh directory is an absent catalog, not a failure and not an empty
        // catalog: this is the shape the Dart adapter branches on.
        let fresh = backup_store_read_catalog(directory.clone(), key());
        assert!(fresh.data.is_none() && fresh.failure.is_none());

        assert!(backup_store_write_catalog(directory.clone(), key(), b"cat".to_vec()).is_none());
        assert!(
            backup_store_write_blob(directory.clone(), key(), ID.to_string(), b"blob".to_vec())
                .is_none()
        );

        let catalog = backup_store_read_catalog(directory.clone(), key());
        assert_eq!(catalog.data.as_deref(), Some(&b"cat"[..]));
        assert!(catalog.failure.is_none());

        let blob = backup_store_read_blob(directory.clone(), key(), ID.to_string());
        assert_eq!(blob.data.as_deref(), Some(&b"blob"[..]));

        let deleted = backup_store_delete_blob(directory.clone(), ID.to_string());
        assert!(deleted.deleted && deleted.failure.is_none());

        // A blob the catalog no longer references is gone, and deleting it again
        // stays harmless rather than becoming an error.
        let gone = backup_store_read_blob(directory.clone(), key(), ID.to_string());
        assert!(gone.data.is_none());
        assert!(matches!(gone.failure, Some(BackupStoreFailure::NotFound)));

        let again = backup_store_delete_blob(directory, ID.to_string());
        assert!(!again.deleted && again.failure.is_none());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn wrong_key_length_maps_to_invalid_key_length() {
        let dir = scratch("bad-key");
        let directory = dir.to_string_lossy().into_owned();

        assert!(matches!(
            backup_store_write_catalog(directory, vec![0u8; 31], b"x".to_vec()),
            Some(BackupStoreFailure::InvalidKeyLength)
        ));

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The post-publication failure reaches the boundary through the normal
    /// mapping code (not a hand-built enum): the real create/write/fsync/rename
    /// happens first, so the assertions below are about actual on-disk state.
    #[test]
    fn post_publish_sync_failure_maps_to_durability_unknown_and_keeps_the_new_frame() {
        let dir = scratch("published-unconfirmed");
        let directory = dir.to_string_lossy().into_owned();

        assert!(backup_store_write_catalog(directory.clone(), key(), b"old".to_vec()).is_none());

        let faulted = BackupStore::at(directory.clone()).with_parent_sync_fault();
        assert!(matches!(
            write_catalog_of(&faulted, &key(), b"new"),
            Some(BackupStoreFailure::PublishedDurabilityUnknown)
        ));

        // The catalog really was replaced by the rename: it decrypts to the new
        // payload through the same read path Dart uses, and no temp file is left.
        let read = backup_store_read_catalog(directory.clone(), key());
        assert_eq!(read.data.as_deref(), Some(&b"new"[..]));
        assert!(read.failure.is_none());

        let leftovers: Vec<String> = std::fs::read_dir(&dir)
            .expect("list dir")
            .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
            .filter(|name| name.ends_with(".tmp"))
            .collect();
        assert_eq!(leftovers, Vec::<String>::new());

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A failure before publication stays `Io` ("nothing written"), leaves the
    /// existing frame readable and cleans up its temp file — the two classes never
    /// blur into each other.
    #[test]
    fn pre_publish_failure_maps_to_io_and_keeps_the_previous_frame() {
        const OTHER_ID: &str = "00000000000000000000000000000002";

        let dir = scratch("pre-publish");
        let directory = dir.to_string_lossy().into_owned();

        assert!(
            backup_store_write_blob(directory.clone(), key(), ID.to_string(), b"old".to_vec())
                .is_none()
        );
        // A directory squatting the target makes the final rename fail after the
        // temp write, which is the pre-publication path.
        std::fs::create_dir(dir.join(format!("{OTHER_ID}.enc"))).expect("squat target");

        assert!(matches!(
            backup_store_write_blob(
                directory.clone(),
                key(),
                OTHER_ID.to_string(),
                b"new".to_vec()
            ),
            Some(BackupStoreFailure::Io)
        ));

        // The earlier frame is untouched and still decrypts.
        let read = backup_store_read_blob(directory.clone(), key(), ID.to_string());
        assert_eq!(read.data.as_deref(), Some(&b"old"[..]));
        assert!(read.failure.is_none());

        let leftovers: Vec<String> = std::fs::read_dir(&dir)
            .expect("list dir")
            .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
            .filter(|name| name.ends_with(".tmp"))
            .collect();
        assert_eq!(leftovers, Vec::<String>::new());

        let _ = std::fs::remove_dir_all(&dir);
    }
}