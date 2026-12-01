import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/pets/pet_library.dart';
import 'package:dsh_app/workshop/workshop_client.dart';
import 'package:dsh_app/workshop/workshop_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

import 'support.dart';

void main() {
  test('real App exports round-trip and can emit exact ZIPs for the Worker contract check', () async {
    final temp = Directory.systemTemp.createTempSync('workshop-contract');
    addTearDown(() => temp.deleteSync(recursive: true));
    final pets = PetLibrary(() async => Directory('${temp.path}/pets'));
    await pets.install(workshopZip(temp, {'pack.json': utf8.encode(jsonEncode(workshopPet())), 'idle.png': workshopPng()}));
    final http = FakeWorkshopHttp((_, _, _, _) => throw StateError('unexpected network'));
    final client = WorkshopClient(origin: workshopTestOrigin, cacheFile: File('${temp.path}/catalog.json'), http: http);
    addTearDown(client.close);
    final repository = WorkshopRepository(client: client, packages: LocalWorkshopPackages(pets: pets),
      downloadDirectory: Directory('${temp.path}/downloads'), appVersion: '1.0.15');
    final pet = await repository.preparePet(pets, 'user-cat', File('${temp.path}/pet.zip'), WorkshopPublication(workshopMeta()));
    final reimport = PetLibrary(() async => Directory('${temp.path}/reimport'));
    expect((await reimport.install(pet.file)).id, 'user-cat');
    expect(http.requests, isEmpty);

    // Local/CI opt-in evidence only. The default test has no persistent output.
    final output = Platform.environment['DSH_WORKSHOP_CONTRACT_OUT'];
    if (output != null && output.isNotEmpty) {
      final folder = Directory(output);
      await folder.create(recursive: true);
      final zip = File('${folder.path}/${pet.metadata.kind}.zip');
      final metadata = File('${folder.path}/${pet.metadata.kind}.metadata.json');
      if (await zip.exists() || await metadata.exists()) throw StateError('contract_output_exists');
      await pet.file.copy(zip.path);
      await metadata.writeAsString(jsonEncode(pet.metadata.toJson()), flush: true);
    }
  });

  test('real App exports preserve referenced Unicode paths and resource bytes across reinstallation', () async {
    final temp = Directory.systemTemp.createTempSync('workshop-contract-unicode');
    addTearDown(() => temp.deleteSync(recursive: true));
    // Pet sheets stay flat in schema 1; the input ZIP may have one top folder.
    // The combining accent is deliberately kept decomposed, without aliases.
    const sheet = '小猫 e\u0301.PNG';
    final petPng = workshopPng();
    final petJson = workshopPet();
    ((petJson['animations'] as Map)['idle'] as Map)['sheet'] = sheet;
    final pets = PetLibrary(() async => Directory('${temp.path}/pets'));
    await pets.install(workshopZip(temp, {
      '宠物包/pack.json': utf8.encode(jsonEncode(petJson)), '宠物包/$sheet': petPng,
    }));
    final http = FakeWorkshopHttp((_, _, _, _) => throw StateError('unexpected network'));
    final client = WorkshopClient(origin: workshopTestOrigin, cacheFile: File('${temp.path}/catalog.json'), http: http);
    addTearDown(client.close);
    final repository = WorkshopRepository(client: client, packages: LocalWorkshopPackages(pets: pets),
      downloadDirectory: Directory('${temp.path}/downloads'), appVersion: '1.0.15');
    final pet = await repository.preparePet(pets, 'user-cat', File('${temp.path}/pet-unicode.zip'), WorkshopPublication(workshopMeta()));

    final petFiles = workshopUnzip(pet.file);
    expect(petFiles.keys.toSet(), {'pack.json', sheet});
    expect(pet.files.toSet(), petFiles.keys.toSet());
    final manifest = jsonDecode(utf8.decode(petFiles['pack.json']!)) as Map;
    expect(manifest['id'], pet.metadata.id);
    expect(((manifest['animations'] as Map)['idle'] as Map)['sheet'], sheet);
    expect(petFiles[sheet], orderedEquals(petPng));
    for (final key in ['author', 'license', 'source']) {
      expect(manifest[key], pet.metadata.toJson()[key]);
    }

    final reimport = PetLibrary(() async => Directory('${temp.path}/pet-reimport'));
    expect((await reimport.install(pet.file)).id, 'user-cat');
    expect((await reimport.load('user-cat')).animations['idle']!.sheet, sheet);
    expect(File('${(await reimport.folder('user-cat')).path}/$sheet').readAsBytesSync(), orderedEquals(petPng));
    expect(http.requests, isEmpty);

    final output = Platform.environment['DSH_WORKSHOP_CONTRACT_OUT'];
    if (output != null && output.isNotEmpty) {
      final folder = Directory(output);
      await folder.create(recursive: true);
      final stem = '${pet.metadata.kind}-unicode';
      final zip = File('${folder.path}/$stem.zip');
      final metadata = File('${folder.path}/$stem.metadata.json');
      if (await zip.exists() || await metadata.exists()) throw StateError('contract_output_exists');
      await pet.file.copy(zip.path);
      await metadata.writeAsString(jsonEncode(pet.metadata.toJson()), flush: true);
    }
  });

  test('real App preview preparations emit the same ZIP bytes for Worker validation and derivation', () async {
    final temp = Directory.systemTemp.createTempSync('workshop-contract-preview');
    addTearDown(() => temp.deleteSync(recursive: true));
    final sprite = image.Image(width: 4, height: 2, numChannels: 4);
    for (var y = 0; y < 2; y++) {
      for (var x = 0; x < 4; x++) {
        sprite.setPixelRgba(x, y, 20 + x * 40, 30 + y * 50, 40 + x + y, 255);
      }
    }
    final spritePng = image.encodePng(sprite);
    final petJson = <String, Object?>{
      ...workshopPet(),
      'canvas': {'w': 2, 'h': 1}, 'contentBox': {'x': 0, 'y': 0, 'w': 2, 'h': 1},
      'animations': {'idle': {
        'sheet': 'idle.png', 'frameW': 2, 'frameH': 1, 'cols': 2,
        'box': {'x': 0, 'y': 0, 'w': 2, 'h': 1},
        // The selected cell is the second half of the second row, not cell 0.
        'frames': [{'i': 3, 'ms': 200}, {'i': 0, 'ms': 300}],
      }},
    };
    final pets = PetLibrary(() async => Directory('${temp.path}/pets'));
    await pets.install(workshopZip(temp, {'pack.json': utf8.encode(jsonEncode(petJson)), 'idle.png': spritePng}));
    final http = FakeWorkshopHttp((_, _, _, _) => throw StateError('unexpected network'));
    final client = WorkshopClient(origin: workshopTestOrigin, cacheFile: File('${temp.path}/catalog.json'), http: http);
    addTearDown(client.close);
    final repository = WorkshopRepository(client: client, packages: LocalWorkshopPackages(pets: pets),
      downloadDirectory: Directory('${temp.path}/downloads'), appVersion: '1.0.15');
    final pet = await repository.preparePet(pets, 'user-cat', File('${temp.path}/pet-idle.zip'),
      WorkshopPublication({...workshopMeta(), 'previewSource': 'pet-idle'}));

    final petFiles = workshopUnzip(pet.file);
    expect(petFiles.keys.toSet(), {'pack.json', 'idle.png'});
    expect(petFiles['idle.png'], orderedEquals(spritePng));
    final manifest = jsonDecode(utf8.decode(petFiles['pack.json']!)) as Map;
    final idle = (manifest['animations'] as Map)['idle'] as Map;
    expect((manifest['states'] as Map)['idle'], ['idle']);
    expect((idle['frames'] as List).first, {'i': 3, 'ms': 200});
    expect((idle['frameW'], idle['frameH'], idle['cols']), (2, 1, 2));
    final bytes = await pet.file.readAsBytes();
    expect(pet.metadata.previewSource, 'pet-idle');
    expect(pet.metadata.size, bytes.length);
    expect(pet.metadata.sha256, sha256.convert(bytes).toString());
    expect(pet.files, workshopUnzip(pet.file).keys.toList()..sort());
    expect(http.requests, isEmpty);

    // The Worker's contract test reads these fixed names. This emits the actual prepared
    // files; the Worker consumer must read them, never recreate Node ZIPs.
    final output = Platform.environment['DSH_WORKSHOP_CONTRACT_OUT'];
    if (output != null && output.isNotEmpty) {
      final folder = Directory(output);
      await folder.create(recursive: true);
      final zip = File('${folder.path}/pet-idle.zip');
      final metadata = File('${folder.path}/pet-idle.metadata.json');
      if (await zip.exists() || await metadata.exists()) throw StateError('contract_output_exists');
      await pet.file.copy(zip.path);
      await metadata.writeAsString(jsonEncode(pet.metadata.toJson()), flush: true);
    }
  });
}