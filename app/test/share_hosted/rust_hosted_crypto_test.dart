// The Rust hosted-share crypto adapter: which path it takes, the core's one
// start, the failure kinds it maps, and the WebCrypto bytes both paths agree on.
//
//   flutter test test/share_hosted/rust_hosted_crypto_test.dart
//
// Every test injects the native API and the bootstrap; nothing here touches FFI.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/share_hosted/hosted_client.dart';
import 'package:dsh_app/share_hosted/hosted_crypto.dart';
import 'package:dsh_app/share_hosted/hosted_link.dart';
import 'package:dsh_app/share_hosted/rust_hosted_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _fixtures = '${Directory.current.path}/test/share_hosted/fixtures';

Uint8List _b64(String s) => base64.decode(s);

Uint8List _key() => Uint8List.fromList(List.generate(32, (i) => i));

RustCoreBootstrap _bootstrap({required bool native, List<String>? calls}) => RustCoreBootstrap(
  init: () async {
    calls?.add('init');
  },
  nativeAvailable: () => native,
);

RustHostedCrypto _withOpenFailure(RustHostedCryptoFailure failure) => RustHostedCrypto(
  bootstrap: _bootstrap(native: true),
  open: ({required blob, required key}) async => (data: null, failure: failure),
);

void main() {
  group('success', () {
    test('the core output is returned unchanged for seal and open', () async {
      final calls = <String>[];
      final crypto = RustHostedCrypto(
        bootstrap: _bootstrap(native: true, calls: calls),
        seal: ({required file, required key}) async {
          calls.add('seal');
          return (data: Uint8List.fromList([1, 2, 3]), failure: null);
        },
        open: ({required blob, required key}) async {
          calls.add('open');
          return (data: Uint8List.fromList([4]), failure: null);
        },
      );

      expect(await crypto.seal(Uint8List(1), _key()), [1, 2, 3]);
      expect(await crypto.open(Uint8List(2), _key()), [4]);
      // The one start precedes the first native call; later calls reuse it.
      expect(calls, ['init', 'seal', 'open']);
    });

    test('a Dart-only host never starts the core and never calls the native API', () async {
      final calls = <String>[];
      final crypto = RustHostedCrypto(
        bootstrap: _bootstrap(native: false, calls: calls),
        seal: ({required file, required key}) async {
          calls.add('seal');
          throw StateError('native seal on a Dart-only host');
        },
        open: ({required blob, required key}) async {
          calls.add('open');
          throw StateError('native open on a Dart-only host');
        },
      );

      final file = Uint8List.fromList(utf8.encode('{"dshgo":2,"kind":"conversation"}'));
      final sealed = await crypto.seal(file, _key());

      expect(calls, isEmpty);
      expect(sealed.sublist(0, hostedMagic.length), hostedMagic);
      expect(await crypto.open(sealed, _key()), file);
    });

    test('seal and open pass the file bytes and the 32-byte key through unchanged', () async {
      final seen = <String, List<int>>{};
      final crypto = RustHostedCrypto(
        bootstrap: _bootstrap(native: true),
        seal: ({required file, required key}) async {
          seen['file'] = file;
          seen['seal key'] = key;
          return (data: Uint8List.fromList([9]), failure: null);
        },
        open: ({required blob, required key}) async {
          seen['blob'] = blob;
          seen['open key'] = key;
          return (data: Uint8List.fromList([8]), failure: null);
        },
      );

      final file = Uint8List.fromList([1, 2]);
      final key = _key();
      await crypto.seal(file, key);
      await crypto.open(file, key);

      expect(seen['file'], file);
      expect(seen['seal key'], key);
      expect(seen['blob'], file);
      expect(seen['open key'], key);
    });
  });

  group('failure mapping', () {
    test('authentication is the existing wrong-key error', () async {
      await expectLater(
        _withOpenFailure(RustHostedCryptoFailure.authentication).open(Uint8List(1), _key()),
        throwsA(isA<HostedFormatException>().having((e) => e.reason, 'reason', 'key')),
      );
    });

    test('format is a broken-blob format error', () async {
      await expectLater(
        _withOpenFailure(RustHostedCryptoFailure.format).open(Uint8List(1), _key()),
        throwsA(isA<HostedFormatException>().having((e) => e.reason, 'reason', 'format')),
      );
    });

    test('a runtime failure is kept apart from a format failure', () async {
      await expectLater(
        _withOpenFailure(RustHostedCryptoFailure.runtime).open(Uint8List(1), _key()),
        throwsA(isA<HostedCryptoRuntimeException>()),
      );
    });

    test('seal maps the core failure the same way', () async {
      final crypto = RustHostedCrypto(
        bootstrap: _bootstrap(native: true),
        seal: ({required file, required key}) async =>
            (data: null, failure: RustHostedCryptoFailure.runtime),
      );

      await expectLater(crypto.seal(Uint8List(1), _key()), throwsA(isA<HostedCryptoRuntimeException>()));
    });

    test('an outcome with no data is never a silent success', () async {
      final crypto = RustHostedCrypto(
        bootstrap: _bootstrap(native: true),
        seal: ({required file, required key}) async => (data: null, failure: null),
      );

      await expectLater(crypto.seal(Uint8List(1), _key()), throwsA(isA<StateError>()));
    });
  });

  group('start failure', () {
    test('a failed start reaches the caller unchanged and is not retried or replaced by Dart', () async {
      final failure = StateError('library missing');
      var starts = 0;
      final crypto = RustHostedCrypto(
        bootstrap: RustCoreBootstrap(
          init: () async {
            starts++;
            throw failure;
          },
          nativeAvailable: () => true,
        ),
        seal: ({required file, required key}) async => throw StateError('must not run'),
        open: ({required blob, required key}) async => throw StateError('must not run'),
      );

      await expectLater(crypto.seal(Uint8List(1), _key()), throwsA(same(failure)));
      await expectLater(crypto.open(Uint8List(1), _key()), throwsA(same(failure)));
      expect(starts, 1);
    });
  });

  group('WebCrypto vectors', () {
    // Made by node's crypto.subtle (fixtures/make_vectors.mjs), the API the web
    // viewer decrypts with.
    final vectors = (jsonDecode(File('$_fixtures/webcrypto_vectors.json').readAsStringSync())['vectors'] as List)
        .cast<Map<String, Object?>>();

    test('the Dart path opens every vector', () async {
      final crypto = RustHostedCrypto(bootstrap: _bootstrap(native: false));
      for (final v in vectors) {
        final key = decodeHostedKey(v['key']! as String)!;
        expect(utf8.decode(await crypto.open(_b64(v['blob']! as String), key)), v['text']);
      }
    });

    test('the native path receives the vector bytes and returns the core output unchanged', () async {
      final v = vectors.last;
      final expectedKey = decodeHostedKey(v['key']! as String)!;
      final expectedBlob = _b64(v['blob']! as String);
      final expectedPlain = Uint8List.fromList(utf8.encode(v['text']! as String));
      final crypto = RustHostedCrypto(
        bootstrap: _bootstrap(native: true),
        open: ({required blob, required key}) async {
          expect(blob, expectedBlob);
          expect(key, expectedKey);
          return (data: expectedPlain, failure: null);
        },
      );

      expect(await crypto.open(expectedBlob, expectedKey), expectedPlain);
    });
  });

  group('hosted client failures', () {
    test('a native runtime failure while sealing is a create failure, not a broken link', () async {
      final client = HostedShareClient(
        client: MockClient((_) async => throw StateError('the host must not be called')),
        origin: 'https://go.example',
        seal: (_, __) async => throw const HostedCryptoRuntimeException(),
      );

      await expectLater(
        client.upload(Uint8List(1), HostedTtl.month),
        throwsA(isA<HostedShareException>().having((e) => e.kind, 'kind', HostedShareError.rejected)),
      );
    });

    test('a native format failure while sealing is a create failure too', () async {
      final client = HostedShareClient(
        client: MockClient((_) async => throw StateError('the host must not be called')),
        origin: 'https://go.example',
        seal: (_, __) async => throw const HostedFormatException('format'),
      );

      await expectLater(
        client.upload(Uint8List(1), HostedTtl.month),
        throwsA(isA<HostedShareException>().having((e) => e.kind, 'kind', HostedShareError.rejected)),
      );
    });

    test('a runtime failure while opening stays distinct from a broken link', () async {
      final client = HostedShareClient(
        client: MockClient((_) async => http.Response.bytes(Uint8List.fromList([1, 2, 3]), 200)),
        origin: 'https://go.example',
        open: (_, __) async => throw const HostedCryptoRuntimeException(),
      );

      await expectLater(
        client.download('https://go.example/c/M000000001#k=${encodeHostedKey(Uint8List(32))}'),
        throwsA(isA<HostedCryptoRuntimeException>()),
      );
    });
  });
}
