import 'package:dsh_app/remote/relay/dsh_remote_backend.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_remote/dsh_remote.dart' as remote;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer containerOn(String os) =>
      ProviderContainer(overrides: [operatingSystemProvider.overrideWithValue(os)]);

  test('Android turns compact history on without a stored key and never writes one', () async {
    SharedPreferences.setMockInitialValues({});
    final container = containerOn('android');
    addTearDown(container.dispose);
    final preference = container.read(remoteCompactHistoryProvider.notifier);
    await preference.ready;
    expect(container.read(remoteCompactHistoryProvider), isTrue);
    expect(
      (await SharedPreferences.getInstance()).getBool(RemoteCompactHistoryController.prefsKey),
      isNull,
      reason: 'the default is not persisted',
    );
  });

  test('an explicit choice overrides the Android default across containers', () async {
    SharedPreferences.setMockInitialValues({});
    final first = containerOn('android');
    final preference = first.read(remoteCompactHistoryProvider.notifier);
    await preference.ready;
    expect(first.read(remoteCompactHistoryProvider), isTrue);
    await preference.set(false);
    expect((await SharedPreferences.getInstance()).getBool(RemoteCompactHistoryController.prefsKey), isFalse);
    first.dispose();

    final restored = containerOn('android');
    addTearDown(restored.dispose);
    await restored.read(remoteCompactHistoryProvider.notifier).ready;
    expect(restored.read(remoteCompactHistoryProvider), isFalse);

    SharedPreferences.setMockInitialValues({RemoteCompactHistoryController.prefsKey: true});
    final enabled = containerOn('android');
    addTearDown(enabled.dispose);
    await enabled.read(remoteCompactHistoryProvider.notifier).ready;
    expect(enabled.read(remoteCompactHistoryProvider), isTrue);
  });

  test('other platforms keep the opt-in default', () async {
    SharedPreferences.setMockInitialValues({});
    final container = containerOn('ohos');
    addTearDown(container.dispose);
    await container.read(remoteCompactHistoryProvider.notifier).ready;
    expect(container.read(remoteCompactHistoryProvider), isFalse);
  });

  test('a lost compact capability has an actionable terminal error', () {
    final error = DshRemoteRelayBackend.describe(
      const remote.RemoteFailure('HISTORY_MODE_CHANGED', 'The Host history mode changed.', retryable: false),
    );
    expect(error.retryable, isFalse);
    expect(error.message, contains('切换到其他主机'));
    expect(error.message, contains('重新加载历史'));
  });

  test('restoring or toggling history preference does not recreate the live backend', () async {
    SharedPreferences.setMockInitialValues({RemoteCompactHistoryController.prefsKey: true});
    final container = ProviderContainer(overrides: [
      secretStoreProvider.overrideWithValue(MemorySecretStore()),
      operatingSystemProvider.overrideWithValue('android'),
    ]);
    addTearDown(container.dispose);
    final backend = container.read(relayBackendProvider) as DshRemoteRelayBackend;
    final preference = container.read(remoteCompactHistoryProvider.notifier);
    await preference.ready;
    expect(backend.account.compactHistory, isTrue);
    await preference.set(false);
    expect(container.read(relayBackendProvider), same(backend));
    expect(backend.account.compactHistory, isFalse);
  });
}
