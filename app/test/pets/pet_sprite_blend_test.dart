// Smooth packs crossfade from one animation into the next; pixel art cuts.
// No smooth pack ships: a smooth copy of the shipped sheets stands in for the
// ones people bring themselves.
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pets/pet_pack.dart';
import 'package:dsh_app/pets/pet_sheets.dart';
import 'package:dsh_app/pets/pet_state.dart';
import 'package:dsh_app/ui/pets/pet_sprite.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

final smooth = PetPack.parse({
  ...jsonDecode(File('assets/pets/dsh-pet/pack.json').readAsStringSync()) as Map<String, Object?>,
  'id': 'dsh-smooth',
  'name': 'Smooth dsh',
  'pixelArt': false,
}, dir: PetPack.folder('dsh-pet'));

Future<void> show(WidgetTester tester, PetPack pack, PetAnimation anim, {bool paused = false}) => tester.pumpWidget(
  MediaQuery(
    data: const MediaQueryData(),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: PetSprite(pack: pack, anim: anim, scale: 0.5, paused: paused),
      ),
    ),
  ),
);

PetSpriteState sprite(WidgetTester tester) => tester.state<PetSpriteState>(find.byType(PetSprite));

void main() {
  tearDown(PetSheets.instance.clear);

  testWidgets('a smooth pack fades the old animation out over petBlend', (tester) async {
    final idle = smooth.animFor(PetStateName.idle);
    final next = smooth.animFor(PetStateName.thinking);
    expect(smooth.pixelArt, isFalse);
    expect(next, isNot(same(idle)));
    await warmSheets(tester, smooth, [idle, next]);

    await show(tester, smooth, idle);
    await tester.pump();
    expect(sprite(tester).shown, same(idle));
    expect(sprite(tester).blending, isFalse);

    await show(tester, smooth, next);
    expect(sprite(tester).shown, same(next));
    expect(sprite(tester).blending, isTrue);

    await tester.pump(petBlend ~/ 2);
    expect(sprite(tester).blending, isTrue);
    await tester.pump(petBlend);
    expect(sprite(tester).blending, isFalse);
  });

  testWidgets('pausing mid-fade lands on the new picture at once', (tester) async {
    final idle = smooth.animFor(PetStateName.idle);
    final next = smooth.animFor(PetStateName.thinking);
    await warmSheets(tester, smooth, [idle, next]);

    await show(tester, smooth, idle);
    await tester.pump();
    await show(tester, smooth, next);
    expect(sprite(tester).blending, isTrue);
    await show(tester, smooth, next, paused: true);
    expect(sprite(tester).blending, isFalse);
    expect(sprite(tester).shown, same(next));
  });

  testWidgets('pixel art switches at once', (tester) async {
    final idle = dsh.animFor(PetStateName.idle);
    final next = dsh.animFor(PetStateName.thinking);
    await warmSheets(tester, dsh, [idle, next]);

    await show(tester, dsh, idle);
    await tester.pump();
    await show(tester, dsh, next);
    expect(sprite(tester).shown, same(next));
    expect(sprite(tester).blending, isFalse);
  });

  testWidgets('switching pets does not blend across packs', (tester) async {
    final from = dsh.animFor(PetStateName.idle);
    final to = smooth.animFor(PetStateName.idle);
    await warmSheets(tester, dsh, [from]);
    await warmSheets(tester, smooth, [to]);

    await show(tester, dsh, from);
    await tester.pump();
    await show(tester, smooth, to);
    expect(sprite(tester).shown, same(to));
    expect(sprite(tester).blending, isFalse);
  });
}
