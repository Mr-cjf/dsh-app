// 「打开发布页」: only a real web page the feed names is opened — HTTP(S), a
// host, no embedded credentials. Anything else (or nothing) falls back to the
// compiled-in repository's releases page, so the tap never opens a non-web
// scheme or a URL carrying credentials.

import 'package:dsh_app/ui/update/update_sheet.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('releasePageToOpen', () {
    test('a self-hosted page is opened as named', () {
      final page = Uri.parse('https://updates.example/ohos/releases/1.2.0');
      expect(releasePageToOpen(page), page);
      expect(releasePageToOpen(Uri.parse('http://mirror.example/dsh/1.2.0')), Uri.parse('http://mirror.example/dsh/1.2.0'));
    });

    test('a page without a host falls back', () {
      expect(releasePageToOpen(Uri.parse('https:///releases')), githubReleasesPage);
      expect(releasePageToOpen(Uri(path: '/releases')), githubReleasesPage);
    });

    test('a non-web scheme falls back', () {
      expect(releasePageToOpen(Uri.parse('file:///sdcard/update.json')), githubReleasesPage);
      expect(releasePageToOpen(Uri.parse('javascript:alert(1)')), githubReleasesPage);
      expect(releasePageToOpen(Uri.parse('intent://scan/#Intent;scheme=zxing;end')), githubReleasesPage);
      expect(releasePageToOpen(Uri.parse('ftp://updates.example/1.2.0')), githubReleasesPage);
    });

    test('a page carrying credentials falls back', () {
      expect(releasePageToOpen(Uri.parse('https://user:pass@updates.example/1.2.0')), githubReleasesPage);
      expect(releasePageToOpen(Uri.parse('https://token@updates.example/1.2.0')), githubReleasesPage);
    });

    test('no page at all falls back', () {
      expect(releasePageToOpen(null), githubReleasesPage);
    });
  });
}
