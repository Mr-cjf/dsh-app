// How the HarmonyOS project wires the launcher's ways in: the parts a build
// accepts even when they're wrong, and a device only shows by doing nothing.
//
// The host in this repository is a slim runner: one launcher icon, no other
// entries. `alternateIcons` (desktop icon switching through LauncherIconPlugin
// .ets) and `shortcuts_config.json` (the long-press shortcuts through
// ShortcutsPlugin.ets) belong to the full ArkTS host, which is not part of this
// repository, so nothing here checks for them: config the host cannot act on
// would pass a build and do nothing on a device, which is what these checks
// exist to catch.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

const _project = 'ohos';

Map<String, dynamic> _json(String path) => jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

/// `$media:name` as a layered icon under [resources]: both layers exist, 1024 px.
void _expectLayered(String resources, String reference) {
  expect(reference, startsWith(r'$media:'));
  final icon = _json('$resources/base/media/${reference.substring(7)}.json')['layered-image'] as Map<String, dynamic>;
  for (final layer in icon.values.cast<String>()) {
    final file = File('$resources/base/media/${layer.substring(7)}.png');
    expect(file.existsSync(), isTrue, reason: layer);
    final bytes = file.readAsBytesSync();
    final data = ByteData.sublistView(bytes);
    expect((data.getUint32(16), data.getUint32(20)), (1024, 1024), reason: layer);
  }
}

void main() {
  group('the launcher icon', () {
    final app = _json('$_project/AppScope/app.json5')['app'] as Map<String, dynamic>;

    test('is the layered icon, both layers there, resolved from AppScope', () {
      _expectLayered('$_project/AppScope/resources', app['icon'] as String);
    });
  });

  group('EntryAbility', () {
    final module = _json('$_project/entry/src/main/module.json5')['module'] as Map<String, dynamic>;
    final ability = (module['abilities'] as List).single as Map<String, dynamic>;

    test('is the module\'s one ability, and what it names as its main element', () {
      expect(ability['name'], 'EntryAbility');
      expect(module['mainElement'], ability['name']);
    });

    test('is on the home screen, with one icon, and opens dshgo links', () {
      final skills = (ability['skills'] as List).cast<Map<String, dynamic>>();
      List<Object?> entities(Map<String, dynamic> skill) => skill['entities'] as List<Object?>? ?? const [];
      final home = skills.singleWhere((skill) => entities(skill).contains('entity.system.home'));
      expect(home['actions'], ['action.system.home']);
      final link = skills.singleWhere((skill) => entities(skill).contains('entity.system.browsable'));
      expect(link['actions'], ['ohos.want.action.viewData']);
      expect((link['uris'] as List).single, {'scheme': 'dshgo'});
    });
  });
}
