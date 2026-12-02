// Update sources without a beta channel token. A release build that was not
// told to check anything has no endpoints at all: no network, no download. An
// enabled build asks GitHub's Mr-cjf/dsh-app releases and nothing else unless
// it names a copy (DSH_UPDATE_MIRROR), another feed or accelerators.

import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/state/update_state.dart';
import 'package:dsh_app/update/checker.dart';
import 'package:dsh_app/update/release.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

const _api = 'https://api.github.com/repos/Mr-cjf/dsh-app/releases/latest';
const _apk = 'dsh-go-0.9.0-arm64.apk';
const _githubApk = 'https://github.com/Mr-cjf/dsh-app/releases/download/v0.9.0/$_apk';
const _manifest = 'https://github.com/Mr-cjf/dsh-app/releases/latest/download/update.json';
const _mirror = 'https://dl.example.com';
const _mirrorFeed = '$_mirror/update.json';
const _mirrorApk = '$_mirror/download/0.9.0/$_apk';

void main() {
  group('a build that was not told where updates come from', () {
    test('has no endpoint at all: no check, no download, no request', () async {
      final shipped = defaultUpdateSources();
      expect(updateConfigured, isFalse);
      expect(shipped.channel, isNull);
      expect(shipped.feed, isNull);
      expect(shipped.mirrors, isEmpty);
      expect(shipped.metadataEndpoints(), isEmpty);
      expect(shipped.isConfigured, isFalse);
      expect(shipped.downloadUrls([Uri.parse(_githubApk)]), isEmpty);
      expect(
        shipped.downloadUrls([Uri.parse(_mirrorApk)]),
        isEmpty,
        reason: 'a manifest remembered from another build names no URL here',
      );

      final http = FakeHttp();
      final result = await UpdateChecker(http: http, sources: shipped).check();
      expect((result as CheckFailed).failure, CheckFailure.noRelease);
      expect(http.requests, isEmpty);
    });
  });

  group('an enabled build', () {
    final sources = buildUpdateSources();

    test('asks GitHub\'s Mr-cjf/dsh-app releases only', () {
      expect(sources.channel, isNull);
      expect(sources.feed, isNull);
      expect(sources.mirrors.map((m) => m.id), ['github']);
      final endpoints = sources.metadataEndpoints();
      expect(endpoints.map((e) => e.id), ['manifest:github', 'api']);
      expect(endpoints.map((e) => e.url.toString()), [_manifest, _api]);
      expect(endpoints.every((e) => e.headers.isEmpty), isTrue);
      final urls = sources.downloadUrls([Uri.parse(_githubApk)]);
      expect(urls.map((u) => u.url.toString()), [_githubApk]);
      expect(urls.single.mirrorId, 'github');
      // Nothing of the old copy or the public accelerators comes back on its own.
      expect(endpoints.map((e) => e.url.host), isNot(contains('dl.dshtui.com')));
      expect(endpoints.map((e) => e.url.host), isNot(contains('ghfast.top')));
      expect(endpoints.map((e) => e.url.host), isNot(contains('gh-proxy.com')));
      expect(endpoints.map((e) => e.url.host), isNot(contains('go.dshtui.com')));
    });

    test('GitHub\'s manifest, then the API when it is down', () async {
      var http = FakeHttp({_manifest: (_, _) => textResponse(fixture('update.json'))});
      var result = await UpdateChecker(http: http, sources: sources).check();
      expect(http.urls, [_manifest]);
      expect((result as CheckFound).endpoint.id, 'manifest:github');

      http = FakeHttp({_api: (_, _) => textResponse(fixture('github_release.json'))});
      result = await UpdateChecker(http: http, sources: sources).check();
      expect(http.urls, [_manifest, _api]);
      expect((result as CheckFound).endpoint.id, 'api');
    });
  });

  group('another copy of the release files (DSH_UPDATE_MIRROR)', () {
    final sources = buildUpdateSources(mirror: '$_mirror/');

    test('its update.json comes first, then GitHub; downloads try it first', () {
      expect(sources.feed.toString(), _mirrorFeed);
      expect(sources.mirrors.map((m) => m.id), ['dshgo', 'github']);
      final urls = sources.downloadUrls([Uri.parse(_githubApk)]);
      expect(urls.map((u) => u.url.toString()), [_mirrorApk, _githubApk]);
      expect(urls.first.label, 'dl.example.com');
    });

    test('a manifest from the mirror: its URL first, no duplicate', () {
      final urls = sources.downloadUrls([Uri.parse(_mirrorApk), Uri.parse(_githubApk)]);
      expect(urls.map((u) => u.url.toString()), [_mirrorApk, _githubApk]);
    });

    test('whatever worked last still moves to the front', () {
      final urls = sources.downloadUrls([Uri.parse(_githubApk)], preferredMirror: 'github');
      expect(urls.first.url.toString(), _githubApk);
      expect(urls[1].url.toString(), _mirrorApk);
    });

    test('checksums go through the mirror too', () {
      final sums = githubReleaseAsset('v0.9.0', checksumsName);
      expect(sources.downloadUrls([sums]).first.url.toString(), '$_mirror/download/0.9.0/SHA256SUMS');
    });

    test('the configured feed answers when GitHub is down', () async {
      final manifest = jsonEncode({
        'schema': 1,
        'version': '0.9.0+10251518',
        'tag': 'v0.9.0',
        'assets': {
          'arm64': {'name': _apk, 'size': 185254217, 'sha256': '1c' * 32, 'url': _mirrorApk},
        },
      });
      final http = FakeHttp({_mirrorFeed: (_, _) => textResponse(manifest)});
      final result = await UpdateChecker(http: http, sources: sources).check();
      expect(http.urls, [_mirrorFeed, _manifest, _api]);
      final found = result as CheckFound;
      expect(found.endpoint.id, 'feed');
      expect(found.release.apks[ApkFlavor.arm64]!.url.toString(), _mirrorApk);
    });

    test('the mirror is down or answers with an error page: GitHub answers', () async {
      var http = FakeHttp({_manifest: (_, _) => textResponse(fixture('update.json'))});
      var result = await UpdateChecker(http: http, sources: sources).check();
      expect(http.urls, [_mirrorFeed, _manifest]);
      expect((result as CheckFound).endpoint.id, 'manifest:github');

      http = FakeHttp({
        _mirrorFeed: (_, _) => textResponse('<html>502</html>', status: 502),
        _manifest: (_, _) => textResponse(fixture('update.json')),
      });
      result = await UpdateChecker(http: http, sources: sources).check();
      expect((result as CheckFound).endpoint.id, 'manifest:github');
    });
  });

  group('the mirror only maps tagged release files', () {
    final mirror = UpdateMirror.selfHosted(_mirror);

    test('tag → version directory', () {
      expect(
        mirror.rewrite(githubReleaseAsset('v1.3.0-beta.1', 'dsh-go-1.3.0-beta.1-x64.apk')).toString(),
        '$_mirror/download/1.3.0-beta.1/dsh-go-1.3.0-beta.1-x64.apk',
      );
    });

    test('nothing else', () {
      expect(mirror.rewrite(githubLatestAsset(updateManifestName)), isNull);
      expect(mirror.rewrite(githubReleaseAsset('0.9.0', _apk)), isNull);
      expect(mirror.rewrite(Uri.parse('https://github.com/someone/else/releases/download/v1.0.0/a.apk')), isNull);
      expect(mirror.rewrite(Uri.parse(_mirrorApk)), isNull);
    });
  });

  group('overrides', () {
    test('another feed', () {
      final sources = buildUpdateSources(feed: 'https://update.example.com/dsh/update.json');
      expect(sources.feed.toString(), 'https://update.example.com/dsh/update.json');
      expect(sources.metadataEndpoints().first.id, 'feed');
      expect(buildUpdateSources(feed: '').feed, isNull);
      expect(buildUpdateSources(mirror: _mirror, feed: '').feed, isNull);
    });

    test('no copy named: GitHub only', () {
      final sources = buildUpdateSources(mirror: '');
      expect(sources.feed, isNull);
      expect(sources.mirrors.map((m) => m.id), ['github']);
      expect(sources.metadataEndpoints().map((e) => e.id), ['manifest:github', 'api']);
    });

    test('accelerators only when named', () {
      expect(buildUpdateSources(accelerators: 'https://a.example/').mirrors.map((m) => m.id), ['github', 'custom0']);
      expect(buildUpdateSources(accelerators: '').mirrors.map((m) => m.id), ['github']);
      expect(
        buildUpdateSources(mirror: _mirror, accelerators: 'https://a.example/').mirrors.map((m) => m.id),
        ['dshgo', 'github', 'custom0'],
      );
    });
  });

  group('in the app', () {
    late Directory dir;
    late FakeHttp http;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('dsh_mirror_config');
      http = FakeHttp();
      SharedPreferences.setMockInitialValues({});
    });
    tearDown(() => dir.deleteSync(recursive: true));

    ProviderContainer container(UpdateSources sources) {
      final c = ProviderContainer(
        overrides: [
          updateHttpProvider.overrideWithValue(http),
          updateInstallerProvider.overrideWithValue(FakeInstaller()),
          updateSourcesProvider.overrideWithValue(sources),
          updateClockProvider.overrideWithValue(() => DateTime(2026, 11, 2, 9)),
          updateFlavorNameProvider.overrideWithValue('arm64'),
          updateDirectoryProvider.overrideWithValue(() async => dir),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('a build that was not told: the launch and manual checks ask nobody', () async {
      final c = container(defaultUpdateSources());
      final controller = c.read(appUpdateProvider.notifier);
      await controller.ready;
      expect(await controller.autoCheckIfDue(), isFalse);
      expect(await controller.check(), UpdateCheckPhase.unavailable);
      expect(c.read(appUpdateProvider).checkFailure, CheckFailure.noRelease);
      expect(http.requests, isEmpty);
    });

    test('an offer remembered from an enabled build downloads from nowhere', () async {
      http.routes[_manifest] = (_, _) => textResponse(fixture('update.json'));
      final first = container(buildUpdateSources());
      final controller = first.read(appUpdateProvider.notifier);
      await controller.ready;
      await controller.check();
      expect(http.requests, isNotEmpty, reason: 'the enabled build did ask GitHub');

      http.requests.clear();
      final second = container(defaultUpdateSources());
      final again = second.read(appUpdateProvider.notifier);
      await again.ready;
      expect(second.read(appUpdateProvider).hasUpdate, isTrue);
      await again.startDownload();
      final state = second.read(appUpdateProvider);
      expect(state.task, UpdateTaskPhase.failed);
      expect(state.problem, UpdateProblem.network);
      expect(http.requests, isEmpty);
    });
  });
}
