// The Rust-backed backup file layer: failure mapping onto the exceptions the
// existing store and UI already handle, plus the catalog/blob ordering that must
// stay in Dart.
//
// No FFI runs here: the five generated calls are replaced by [_FakeRustApi], and
// the start-failure case uses a bootstrap whose init throws before reaching the
// bridge.
//
//   flutter test test/remote/rust_backup_backend_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/remote/session_backup/backup_store.dart';
import 'package:dsh_app/remote/session_backup/rust_backup_backend.dart';
import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/src/rust/api/backup_store_api.dart' as rust;
import 'package:dsh_remote/dsh_remote.dart' show SessionTransferData;
import 'package:flutter_test/flutter_test.dart';

const _firstId = '00000000000000000000000000000001';

const _source = BackupPeer(
  server: 'https://source.example.invalid',
  hostId: 'private-source-host',
  hostName: 'Private source host',
  fingerprint: 'private-source-fingerprint',
  deviceId: 'private-source-device',
);

const _target = BackupPeer(
  server: 'https://target.example.invalid',
  hostId: 'private-target-host',
  hostName: 'Private target host',
  fingerprint: 'private-target-fingerprint',
  deviceId: 'private-target-device',
);

final SecretKey _secretKey = SecretKey(List<int>.filled(32, 0x2a));

SessionTransferData _data() => SessionTransferData(
  gzipBytes: Uint8List.fromList(const [31, 139, 8, 0, 1, 2, 3]),
  totalBytes: 7,
  sha256: '0000000000000000000000000000000000000000000000000000000000000000',
);

SessionBackup _backup(SessionTransferData data, {String id = _firstId}) => SessionBackup(
  id: id,
  source: _source,
  workspaceId: 'private-source-workspace',
  sessionId: 'private-source-session-$id',
  title: 'Private conversation title',
  throughSeq: 1729,
  createdAt: DateTime.utc(2026, 11, 19, 12, 30),
  totalBytes: data.totalBytes,
  sha256: data.sha256,
);

BackupRestore _pending(SessionBackup backup) => BackupRestore(
  backupId: backup.id,
  target: _target,
  workspaceId: 'private-target-workspace',
  batchId: 'private-batch',
  requestId: 'private-request',
);

/// The generated seam without the generated code: records every call and returns
/// the failure a test asks for.
class _FakeRustApi implements RustBackupApi {
  final calls = <String>[];
  final directories = <String>[];
  final keys = <List<int>>[];
  final catalogWrites = <List<int>>[];
  final blobWrites = <String, List<int>>{};
  final deleted = <String>[];

  rust.BackupReadOutput catalogRead = const rust.BackupReadOutput();
  rust.BackupReadOutput Function(String id)? blobRead;
  rust.BackupStoreFailure? Function()? catalogWriteFailure;
  rust.BackupStoreFailure? Function(String id)? blobWriteFailure;
  rust.BackupStoreFailure? Function(String id)? deleteFailure;
  bool blobExists = false;

  void _record(String call, String directory, List<int> key) {
    calls.add(call);
    directories.add(directory);
    keys.add(key);
  }

  void resetCalls() {
    calls.clear();
    directories.clear();
    keys.clear();
    catalogWrites.clear();
    blobWrites.clear();
    deleted.clear();
  }

  @override
  Future<rust.BackupReadOutput> readCatalog({required String directory, required List<int> key}) async {
    _record('read:catalog', directory, key);
    return catalogRead;
  }

  @override
  Future<rust.BackupReadOutput> readBlob({
    required String directory,
    required List<int> key,
    required String id,
  }) async {
    _record('read:$id', directory, key);
    return blobRead?.call(id) ?? const rust.BackupReadOutput();
  }

  @override
  Future<rust.BackupStoreFailure?> writeCatalog({
    required String directory,
    required List<int> key,
    required List<int> plaintext,
  }) async {
    _record('write:catalog', directory, key);
    catalogWrites.add(List<int>.of(plaintext));
    return catalogWriteFailure?.call();
  }

  @override
  Future<rust.BackupStoreFailure?> writeBlob({
    required String directory,
    required List<int> key,
    required String id,
    required List<int> plaintext,
  }) async {
    _record('write:$id', directory, key);
    blobWrites[id] = List<int>.of(plaintext);
    return blobWriteFailure?.call(id);
  }

  @override
  Future<rust.BackupDeleteOutput> deleteBlob({required String directory, required String id}) async {
    calls.add('delete:$id');
    directories.add(directory);
    final failure = deleteFailure?.call(id);
    if (failure != null) return rust.BackupDeleteOutput(deleted: false, failure: failure);
    deleted.add(id);
    return rust.BackupDeleteOutput(deleted: blobExists);
  }
}

RustBackupBackend _backend(_FakeRustApi api, {Directory? directory}) =>
    RustBackupBackend(directory ?? Directory('backup-root'), _secretKey, api: api);

Matcher _published({required bool published, required String path}) => isA<BackupPublishException>()
    .having((error) => error.published, 'published', published)
    .having((error) => error.path, 'path', path);

void main() {
  final directory = Directory('backup-root');

  group('reads', () {
    test('name the catalog call and return the core bytes', () async {
      final api = _FakeRustApi()..catalogRead = rust.BackupReadOutput(data: Uint8List.fromList(const [9, 8, 7]));

      expect(await _backend(api).read('catalog.enc'), orderedEquals(const [9, 8, 7]));
      expect(api.calls, ['read:catalog']);
      expect(api.directories, [directory.path]);
      expect(api.keys, everyElement(orderedEquals(List<int>.filled(32, 0x2a))));
    });

    test('resolve a blob name to its id and drop the .enc suffix', () async {
      final api = _FakeRustApi()..blobRead = (_) => rust.BackupReadOutput(data: Uint8List.fromList(const [4, 5]));

      expect(await _backend(api).read('$_firstId.enc'), orderedEquals(const [4, 5]));
      expect(api.calls, ['read:$_firstId']);
    });

    test('map notFound to the missing-file error', () async {
      final api = _FakeRustApi()
        ..blobRead = (_) => const rust.BackupReadOutput(failure: rust.BackupStoreFailure.notFound);

      await expectLater(_backend(api).read('$_firstId.enc'), throwsA(isA<PathNotFoundException>()));
    });

    test('map authentication to the AES-GCM key error', () async {
      final api = _FakeRustApi()
        ..catalogRead = const rust.BackupReadOutput(failure: rust.BackupStoreFailure.authentication);

      await expectLater(_backend(api).read('catalog.enc'), throwsA(isA<SecretBoxAuthenticationError>()));
    });

    test('map malformed to a corrupt-data error', () async {
      final api = _FakeRustApi()
        ..catalogRead = const rust.BackupReadOutput(failure: rust.BackupStoreFailure.malformed);

      await expectLater(
        _backend(api).read('catalog.enc'),
        throwsA(isA<FormatException>().having((error) => error.message, 'message', 'backup file is malformed')),
      );
    });

    test('map an invalid key length to an argument error', () async {
      final api = _FakeRustApi()
        ..catalogRead = const rust.BackupReadOutput(failure: rust.BackupStoreFailure.invalidKeyLength);

      await expectLater(
        _backend(api).read('catalog.enc'),
        throwsA(isA<ArgumentError>().having((error) => error.message, 'message', 'Invalid secret key length')),
      );
    });

    test('map an invalid name to an argument error', () async {
      final api = _FakeRustApi()
        ..blobRead = (_) => const rust.BackupReadOutput(failure: rust.BackupStoreFailure.invalidName);

      await expectLater(
        _backend(api).read('../escape.enc'),
        throwsA(isA<ArgumentError>().having((error) => error.message, 'message', 'Invalid backup name')),
      );
    });

    test('map io to a plain storage error, not a missing file', () async {
      final api = _FakeRustApi()..catalogRead = const rust.BackupReadOutput(failure: rust.BackupStoreFailure.io);

      await expectLater(
        _backend(api).read('catalog.enc'),
        throwsA(allOf(isA<FileSystemException>(), isNot(isA<PathNotFoundException>()))),
      );
    });

    test('treat the fresh-catalog answer as a file that vanished', () async {
      // data: None with failure: None is the core's "nothing here yet" answer.
      // The store checks existence before reading, so a read only happens when a
      // file was there; reporting it as an empty catalog would hide that race.
      final api = _FakeRustApi();

      await expectLater(_backend(api).read('catalog.enc'), throwsA(isA<PathNotFoundException>()));
    });
  });

  group('writes', () {
    test('pass the directory, the 32 key bytes and the plaintext', () async {
      final api = _FakeRustApi();
      final backend = _backend(api);

      await backend.write('catalog.enc', const [1, 2, 3]);
      await backend.write('$_firstId.enc', const [4, 5]);

      expect(api.calls, ['write:catalog', 'write:$_firstId']);
      expect(api.directories, everyElement(directory.path));
      expect(api.keys, everyElement(orderedEquals(List<int>.filled(32, 0x2a))));
      expect(api.catalogWrites.single, orderedEquals(const [1, 2, 3]));
      expect(api.blobWrites[_firstId], orderedEquals(const [4, 5]));
    });

    test('report a visible but unsynced catalog as published', () async {
      final api = _FakeRustApi()..catalogWriteFailure = () => rust.BackupStoreFailure.publishedDurabilityUnknown;

      await expectLater(
        _backend(api).write('catalog.enc', const [1]),
        throwsA(_published(published: true, path: '${directory.path}/catalog.enc')),
      );
    });

    test('report a visible but unsynced blob as published too', () async {
      final api = _FakeRustApi()..blobWriteFailure = (_) => rust.BackupStoreFailure.publishedDurabilityUnknown;

      await expectLater(
        _backend(api).write('$_firstId.enc', const [1]),
        throwsA(_published(published: true, path: '${directory.path}/$_firstId.enc')),
      );
    });

    test('report a failure before the rename as not published', () async {
      final api = _FakeRustApi()..catalogWriteFailure = () => rust.BackupStoreFailure.io;

      await expectLater(
        _backend(api).write('catalog.enc', const [1]),
        throwsA(_published(published: false, path: '${directory.path}/catalog.enc')),
      );
    });

    test('keep key and name checks out of the publish exception', () async {
      final api = _FakeRustApi()..catalogWriteFailure = () => rust.BackupStoreFailure.invalidKeyLength;

      await expectLater(_backend(api).write('catalog.enc', const [1]), throwsA(isA<ArgumentError>()));
    });

    test('forward an empty directory instead of pre-validating it', () async {
      // The core answers Io for an empty directory; the adapter must not turn
      // that into its own error before the call.
      final api = _FakeRustApi()..catalogWriteFailure = () => rust.BackupStoreFailure.io;

      await expectLater(
        _backend(api, directory: Directory('')).write('catalog.enc', const [1]),
        throwsA(_published(published: false, path: '/catalog.enc')),
      );
      expect(api.directories.single, '');
    });
  });

  group('deletes', () {
    test('treat an already-missing blob as success', () async {
      final api = _FakeRustApi()..blobExists = false;

      await _backend(api).delete('$_firstId.enc');

      expect(api.calls, ['delete:$_firstId']);
    });

    test('map a failed delete to a storage error', () async {
      final api = _FakeRustApi()..deleteFailure = (_) => rust.BackupStoreFailure.io;

      await expectLater(_backend(api).delete('$_firstId.enc'), throwsA(isA<FileSystemException>()));
    });

    test('map an invalid id to an argument error', () async {
      final api = _FakeRustApi()..deleteFailure = (_) => rust.BackupStoreFailure.invalidName;

      await expectLater(
        _backend(api).delete('$_firstId.enc'),
        throwsA(isA<ArgumentError>().having((error) => error.message, 'message', 'Invalid backup name')),
      );
    });
  });

  group('store ordering', () {
    late Directory root;
    late Directory storeDirectory;
    late _FakeRustApi api;
    late SessionBackupStore store;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('rust-backup-backend-');
      addTearDown(() async {
        await root.delete(recursive: true);
      });
      storeDirectory = Directory('${root.path}/app-private/session-backups');
      api = _FakeRustApi();
      store = await SessionBackupStore.open(
        storeDirectory,
        MemorySecretStore(),
        backend: (directory, key) => RustBackupBackend(directory, key, api: api),
      );
    });

    Map<String, dynamic> catalogJson() => jsonDecode(utf8.decode(api.catalogWrites.single)) as Map<String, dynamic>;

    test('add publishes the blob before the catalog', () async {
      final data = _data();

      await store.add(_backup(data), data);

      expect(api.calls, ['write:$_firstId', 'write:catalog']);
      expect(api.blobWrites[_firstId], orderedEquals(data.gzipBytes));
      final json = catalogJson();
      expect(json['version'], 1);
      expect((json['backups'] as List).single['id'], _firstId);
    });

    test('a blob whose durability is unknown stops the add before the catalog', () async {
      api.blobWriteFailure = (_) => rust.BackupStoreFailure.publishedDurabilityUnknown;
      final data = _data();

      await expectLater(
        store.add(_backup(data), data),
        throwsA(_published(published: true, path: '${storeDirectory.path}/$_firstId.enc')),
      );

      expect(api.calls, ['write:$_firstId']);
      expect(store.backups, isEmpty);
      expect(api.catalogWrites, isEmpty);
    });

    test('adopt the new catalog snapshot when its durability is unknown', () async {
      api.catalogWriteFailure = () => rust.BackupStoreFailure.publishedDurabilityUnknown;
      final data = _data();

      await expectLater(
        store.add(_backup(data), data),
        throwsA(_published(published: true, path: '${storeDirectory.path}/catalog.enc')),
      );

      expect(api.calls, ['write:$_firstId', 'write:catalog']);
      expect(store.backups.single.id, _firstId);
    });

    test('delete removes the catalog entry before the blob', () async {
      final data = _data();
      final backup = _backup(data);
      await store.add(backup, data);
      api.resetCalls();

      await store.delete(backup);

      expect(api.calls, ['write:catalog', 'delete:$_firstId']);
      expect(store.backups, isEmpty);
    });

    test('keep the blob when the catalog delete is not durable', () async {
      final data = _data();
      final backup = _backup(data);
      await store.add(backup, data);
      api
        ..resetCalls()
        ..catalogWriteFailure = () => rust.BackupStoreFailure.publishedDurabilityUnknown;

      await expectLater(
        store.delete(backup),
        throwsA(_published(published: true, path: '${storeDirectory.path}/catalog.enc')),
      );

      expect(api.calls, ['write:catalog']);
      expect(api.deleted, isEmpty);
      // The visible catalog no longer lists the backup, so memory follows it;
      // the blob is left behind as an encrypted orphan.
      expect(store.backups, isEmpty);
    });

    test('complete the delete when the blob was already gone', () async {
      final data = _data();
      final backup = _backup(data);
      await store.add(backup, data);
      api
        ..resetCalls()
        ..blobExists = false;

      await store.delete(backup);

      expect(api.calls, ['write:catalog', 'delete:$_firstId']);
      expect(store.backups, isEmpty);
    });

    test('a pending restore that is not durable fails before any Host commit', () async {
      final data = _data();
      final backup = _backup(data);
      await store.add(backup, data);
      final pending = _pending(backup);
      api
        ..resetCalls()
        ..catalogWriteFailure = () => rust.BackupStoreFailure.publishedDurabilityUnknown;

      // The UI's beforeCommit awaits saveRestore before calling the host, so this
      // throw is what keeps an unconfirmed pending restore off the host.
      await expectLater(
        store.saveRestore(pending),
        throwsA(_published(published: true, path: '${storeDirectory.path}/catalog.enc')),
      );

      expect(api.calls, ['write:catalog']);
      expect(store.restores.single.requestId, pending.requestId);
    });
  });

  group('core startup', () {
    test('start once and rethrow the original failure, with no Dart fallback', () async {
      final failure = StateError('native library missing');
      var starts = 0;
      final backend = RustBackupBackend(
        Directory('backup-root'),
        _secretKey,
        bootstrap: RustCoreBootstrap(
          init: () async {
            starts++;
            throw failure;
          },
          nativeAvailable: () => true,
        ),
      );

      await expectLater(backend.read('catalog.enc'), throwsA(same(failure)));
      await expectLater(backend.read('catalog.enc'), throwsA(same(failure)));
      expect(starts, 1);
    });
  });
}
