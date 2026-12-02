// The plugin share link: the async RustShareCodec path the app uses, and the
// synchronous Dart fallback kept for callers that can't await.

import 'package:dsh_app/share_code/plugin_share.dart';
import 'package:dsh_app/share_code/share_codec.dart';
import 'package:dsh_app/share_code/share_link.dart';
import 'package:dsh_app/share_code/share_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/sheet_support.dart';

void main() {
  test('the async link is the sync link of the same plugin', () async {
    expect(await pluginShareWebLinkAsync(notesPlugin), pluginShareWebLink(notesPlugin));
  });

  test('the async link decodes back to the plugin', () async {
    final link = (await pluginShareWebLinkAsync(notesPlugin))!;
    final parsed = ShareLink.parse(Uri.parse(link))!;
    final decoded = decodeShareCode(parsed.code!) as PluginShare;
    expect(decoded.plugin.name, '@acme/dsh-notes');
    expect(decoded.plugin.spec, '@acme/dsh-notes@1.4.2');
    expect(decoded.plugin.integrity, notesIntegrity);
  });

  test('a missing plugin has no async link', () async {
    expect(await pluginShareWebLinkAsync(null), isNull);
  });

  test('the market async link follows the newest version', () async {
    expect(await marketPluginShareWebLinkAsync(notesEntry.plugin), marketPluginShareWebLink(notesEntry.plugin));
  });
}
