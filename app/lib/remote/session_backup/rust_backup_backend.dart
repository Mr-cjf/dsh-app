// The encrypted backup-file layer backed by the Rust core (`backup_store_api`).
//
// The byte format, the on-disk names and the write ordering stay exactly as the
// Dart backend has them: AES-256-GCM `nonce[12] || ciphertext || tag[16]`,
// `catalog.enc`, `<id>.enc`, blob-before-catalog adds and catalog-before-blob
// deletes (both decided by `SessionBackupStore`, not here). This class only
// translates the five native calls and their fieldless failure variants into
// the exceptions the existing store and UI already handle.
//
// The one distinction that must not collapse: `publishedDurabilityUnknown` means
// the new frame is already the visible one and only the parent-directory sync
// failed, so it becomes `BackupPublishException(published: true)` and the store
// adopts the matching in-memory snapshot. It is never "not written".
//
// The core is main-isolate only (`RustCoreBootstrap`): every native call first
// awaits the process-wide start, and a failed start is thrown unchanged with no
// Dart fallback.

import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError, SecretKey;

import '../../rust_core/rust_core_bootstrap.dart';
import '../../src/rust/api/backup_store_api.dart' as rust;
import 'backup_store.dart';

/// The five generated calls behind one seam, so tests can drive this adapter
/// without FFI.
abstract class RustBackupApi {
  Future<rust.BackupReadOutput> readCatalog({required String directory, required List<int> key});

  Future<rust.BackupStoreFailure?> writeCatalog({
    required String directory,
    required List<int> key,
    required List<int> plaintext,
  });

  Future<rust.BackupReadOutput> readBlob({required String directory, required List<int> key, required String id});

  Future<rust.BackupStoreFailure?> writeBlob({
    required String directory,
    required List<int> key,
    required String id,
    required List<int> plaintext,
  });

  Future<rust.BackupDeleteOutput> deleteBlob({required String directory, required String id});
}

/// The production seam: starts the core on the first call, then delegates to the
/// generated API. `ensureInitialized` caches its one attempt, so a failed start
/// reaches every later call as the original error instead of retrying.
class _NativeRustBackupApi implements RustBackupApi {
  _NativeRustBackupApi(this._bootstrap);

  final RustCoreBootstrap _bootstrap;

  Future<void> _ready() => _bootstrap.ensureInitialized();

  @override
  Future<rust.BackupReadOutput> readCatalog({required String directory, required List<int> key}) async {
    await _ready();
    return rust.backupStoreReadCatalog(directory: directory, key: key);
  }

  @override
  Future<rust.BackupStoreFailure?> writeCatalog({
    required String directory,
    required List<int> key,
    required List<int> plaintext,
  }) async {
    await _ready();
    return rust.backupStoreWriteCatalog(directory: directory, key: key, plaintext: plaintext);
  }

  @override
  Future<rust.BackupReadOutput> readBlob({
    required String directory,
    required List<int> key,
    required String id,
  }) async {
    await _ready();
    return rust.backupStoreReadBlob(directory: directory, key: key, id: id);
  }

  @override
  Future<rust.BackupStoreFailure?> writeBlob({
    required String directory,
    required List<int> key,
    required String id,
    required List<int> plaintext,
  }) async {
    await _ready();
    return rust.backupStoreWriteBlob(directory: directory, key: key, id: id, plaintext: plaintext);
  }

  @override
  Future<rust.BackupDeleteOutput> deleteBlob({required String directory, required String id}) async {
    await _ready();
    return rust.backupStoreDeleteBlob(directory: directory, id: id);
  }
}

/// [BackupBackend] implemented by the Rust core; injectable in place of
/// [DartFileBackend] when `RustCoreBootstrap.nativeAvailable` is true.
class RustBackupBackend implements BackupBackend {
  RustBackupBackend(this.directory, SecretKey key, {RustBackupApi? api, RustCoreBootstrap? bootstrap})
    : _key = key.extractBytes(),
      _api = api ?? _NativeRustBackupApi(bootstrap ?? RustCoreBootstrap.instance);

  static const _catalog = 'catalog.enc';

  final Directory directory;
  final Future<List<int>> _key;
  final RustBackupApi _api;

  String _path(String name) => '${directory.path}/$name';

  bool _isCatalog(String name) => name == _catalog;

  /// `catalog.enc` is chosen by name; every other name is a blob id with the
  /// `.enc` suffix removed. The core validates the id itself.
  String _blobId(String name) => name.endsWith('.enc') ? name.substring(0, name.length - 4) : name;

  @override
  Future<Uint8List> read(String name) async {
    final key = await _key;
    final out = _isCatalog(name)
        ? await _api.readCatalog(directory: directory.path, key: key)
        : await _api.readBlob(directory: directory.path, key: key, id: _blobId(name));
    final failure = out.failure;
    if (failure != null) throw _readFailure(failure, _path(name));
    final data = out.data;
    if (data != null) return data;
    // `data: None, failure: None` is the core's "fresh directory" answer for the
    // catalog. `SessionBackupStore.open` checks existence before reading, so this
    // is only a file that vanished in between; the Dart backend reports that as
    // PathNotFoundException rather than an empty catalog.
    throw PathNotFoundException(_path(name), const OSError('backup file is missing'));
  }

  @override
  Future<void> write(String name, List<int> plaintext) async {
    final key = await _key;
    final failure = _isCatalog(name)
        ? await _api.writeCatalog(directory: directory.path, key: key, plaintext: plaintext)
        : await _api.writeBlob(directory: directory.path, key: key, id: _blobId(name), plaintext: plaintext);
    if (failure == null) return;
    if (failure == rust.BackupStoreFailure.publishedDurabilityUnknown) {
      // The rename already made this frame the visible one; only the parent
      // directory sync is unconfirmed. The store adopts the new snapshot and
      // still fails, exactly like the Dart backend's post-rename path.
      throw BackupPublishException(
        published: true,
        message: 'backup publish durability is unknown',
        path: _path(name),
      );
    }
    throw _writeFailure(failure, _path(name));
  }

  @override
  Future<void> delete(String name) async {
    final out = await _api.deleteBlob(directory: directory.path, id: _blobId(name));
    final failure = out.failure;
    // `deleted: false, failure: None` is an already-missing blob, not an error.
    if (failure == null) return;
    throw _deleteFailure(failure, _path(name));
  }

  // `ArgumentError` extends `Error`, not `Exception`, so those arms throw instead
  // of returning a value: the switch result stays `Exception` while the thrown
  // type stays the argument error the callers and tests already expect.
  Exception _readFailure(rust.BackupStoreFailure failure, String path) => switch (failure) {
    rust.BackupStoreFailure.notFound => PathNotFoundException(path, const OSError('backup file is missing')),
    rust.BackupStoreFailure.authentication => SecretBoxAuthenticationError(),
    rust.BackupStoreFailure.malformed => const FormatException('backup file is malformed'),
    rust.BackupStoreFailure.invalidKeyLength => throw ArgumentError('Invalid secret key length'),
    rust.BackupStoreFailure.invalidName => throw ArgumentError('Invalid backup name'),
    // io, and the variants a read cannot produce, keep the storage-error class.
    _ => FileSystemException('backup file operation failed', path),
  };

  Exception _writeFailure(rust.BackupStoreFailure failure, String path) => switch (failure) {
    // These checks fail before any file is touched, so they stay distinct from a
    // failed publish instead of becoming "nothing was written" storage errors.
    rust.BackupStoreFailure.invalidKeyLength => throw ArgumentError('Invalid secret key length'),
    rust.BackupStoreFailure.invalidName => throw ArgumentError('Invalid backup name'),
    // Everything else failed before the rename: the previous frame is still the
    // visible one, so `published` is false.
    _ => BackupPublishException(published: false, message: 'backup write failed', path: path),
  };

  Exception _deleteFailure(rust.BackupStoreFailure failure, String path) => switch (failure) {
    rust.BackupStoreFailure.invalidName => throw ArgumentError('Invalid backup name'),
    _ => FileSystemException('backup delete failed', path),
  };
}
