// The runtime pack format (docs/design/pets.md §3): the shipped pack (终端浮宠,
// dsh-pet) parses with its measured values, animations resolve by state
// (the pack has no tiers), hit boxes by the documented lookup order, and
// broken packs are refused whole.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dsh_app/pets/pet_pack.dart';
import 'package:dsh_app/pets/pet_state.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Map<String, Object?> _json(String id) =>
    jsonDecode(File('assets/pets/$id/pack.json').readAsStringSync()) as Map<String, Object?>;

/// A [math.Random] whose draw is fixed, so a pick can be checked.
class _Pick implements math.Random {
  _Pick(this.index);

  final int index;

  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;

  @override
  int nextInt(int max) => index % max;
}

void main() {
  group('终端浮宠', () {
    test('canvas, 2× sheets, foot point, body', () {
      expect(dsh.id, 'dsh-pet');
      expect(dsh.name, '终端浮宠');
      expect(dsh.scale, 2);
      expect(dsh.pixelArt, isTrue);
      expect(dsh.canvas, const Size(64, 64));
      expect(dsh.anchorX, 32);
      expect(dsh.baseline, 56);
      expect(dsh.contentBox, const Rect.fromLTWH(12, 0, 42, 60));
      expect(dsh.animations, hasLength(18));
      expect(dsh.tiers, isEmpty);
    });

    test('cells sit in a grid of cols, cropped to box', () {
      final idle = dsh.animFor(PetStateName.idle);
      expect(idle.name, 'idle');
      expect(idle.frameWidth, idle.box.width * 2);
      expect(idle.frameHeight, idle.box.height * 2);
      expect(idle.cols, 8);
      expect(idle.frames.map((f) => f.ms), everyElement(200));
      expect(idle.loop, isTrue);
    });

    test('every sheet is one row that fits a 4096 texture', () {
      for (final a in dsh.animations.values) {
        final rows = (a.frames.map((f) => f.i).reduce(math.max) ~/ a.cols) + 1;
        expect(rows, 1, reason: a.name);
        expect(a.frameWidth * a.cols, lessThanOrEqualTo(4096), reason: a.name);
        expect(a.frameHeight * rows, lessThanOrEqualTo(4096), reason: a.name);
      }
    });

    test('states pick their animations (no tiers in this pack)', () {
      expect(dsh.animFor(PetStateName.idle).name, 'idle');
      expect(dsh.animFor(PetStateName.thinking).name, 'thinking');
      expect(dsh.animFor(PetStateName.working, tier: 1).name, 'working');
      expect(dsh.animFor(PetStateName.working, tier: 3).name, 'working');
      expect(dsh.animFor(PetStateName.working, tier: 7).name, 'working');
      expect(dsh.animFor(PetStateName.juggling, tier: 1).name, 'juggling');
      expect(dsh.animFor(PetStateName.juggling, tier: 2).name, 'juggling');
      expect(dsh.animFor(PetStateName.notification).name, 'notification');
      expect(dsh.animFor(PetStateName.attention).name, 'happy');
      expect(dsh.animFor(PetStateName.error).name, 'error');
      expect(dsh.animFor(PetStateName.sweeping).name, 'sweeping');
      expect(dsh.animFor(PetStateName.carrying).name, 'carrying');
      expect(dsh.animFor(PetStateName.sleeping).name, 'sleeping');
      expect(dsh.animFor(PetStateName.waking).name, 'waking');
    });

    test('reactions, walking, waking, timings', () {
      expect(dsh.reaction('tapLeft')!.name, 'poke');
      expect(dsh.reaction('tapRight')!.name, 'poke');
      expect(dsh.reaction('tickle')!.name, 'tickle');
      expect(dsh.reaction('annoyed')!.name, 'annoyed');
      expect(dsh.reaction('drag')!.name, 'drag');
      expect(dsh.reaction('tapLeft')!.loop, isFalse);
      expect(dsh.reaction('drag')!.loop, isTrue);

      expect(dsh.roam.name, 'roam');
      expect(dsh.roamFacing, PetFacing.front);
      expect(dsh.mirrorWalking(right: true), isFalse);
      expect(dsh.mirrorWalking(right: false), isFalse);

      expect(dsh.wakeDuration, 800);
      expect(dsh.sleepAfter, const Duration(seconds: 60));
      expect(dsh.autoReturn.containsKey('notification'), isFalse);
      expect(dsh.bonus, isEmpty);
    });

    test('hit boxes: byAnim, then sleeping, then wide, then default', () {
      final hits = _json('dsh-pet')['hitBoxes']! as Map<String, Object?>;
      Rect? rect(Object? v) {
        final m = v! as Map<String, Object?>;
        return Rect.fromLTWH(
          (m['x']! as num).toDouble(),
          (m['y']! as num).toDouble(),
          (m['w']! as num).toDouble(),
          (m['h']! as num).toDouble(),
        );
      }

      final byAnim = hits['byAnim']! as Map<String, Object?>;
      for (final MapEntry(key: name, value: box) in byAnim.entries) {
        expect(dsh.hitBoxFor(dsh.animations[name]!), rect(box), reason: name);
      }
      for (final name in (hits['wideAnims']! as List).cast<String>()) {
        expect(dsh.hitBoxFor(dsh.animations[name]!), rect(hits['wide']), reason: name);
      }
      for (final name in (hits['sleepingAnims']! as List).cast<String>()) {
        expect(dsh.hitBoxFor(dsh.animations[name]!), rect(hits['sleeping']), reason: name);
      }
      expect(dsh.hitBoxFor(dsh.animations['thinking']!), rect(hits['default']), reason: 'the default box');
      expect(rect(hits['wide']), const Rect.fromLTWH(8, 0, 48, 60));
      expect(rect(hits['sleeping']), const Rect.fromLTWH(12, 0, 42, 60));
    });

    test('idle extras with their play times and interval', () {
      expect(dsh.idles.map((e) => e.anim), ['idle-look', 'idle-blip']);
      expect(dsh.idles.map((e) => e.ms), [2100, 1320]);

      expect(dsh.idleEvery.mean, 120000);
      expect(dsh.idleEvery.min, 45000);
      expect(dsh.idleEvery.max, 300000);
      expect(dsh.idleEvery.draw(0), const Duration(seconds: 45));
      expect(dsh.idleEvery.draw(0.5).inSeconds, inInclusiveRange(95, 98));
      expect(dsh.idleEvery.draw(0.999999), const Duration(minutes: 5));
    });
  });

  group('reaction entries', () {
    PetPack withReactions(Object? reactions) => PetPack.parse({..._json('dsh-pet'), 'reactions': reactions});

    test('a string is one animation; a list is variants; numbered keys continue it', () {
      final pack = withReactions({'tickle': ['tickle', 'poke'], 'tickle2': 'drag'});
      expect(pack.reactions['tickle'], ['tickle', 'poke', 'drag']);
      expect(pack.reactions.containsKey('tickle2'), isFalse);
      expect(pack.reaction('tickle')!.name, 'tickle');
      expect(pack.reactionOutOf('tickle', _Pick(2))!.name, 'drag');
    });

    test('a pick takes one variant', () {
      final pack = withReactions({
        'tickle': ['tickle', 'drag'],
      });
      expect(pack.reactionOutOf('tickle', _Pick(0))!.name, 'tickle');
      expect(pack.reactionOutOf('tickle', _Pick(1))!.name, 'drag');
      expect(pack.reactionOutOf('tickle', _Pick(2))!.name, 'tickle');
    });

    test('an empty array is no reaction', () {
      final pack = withReactions({'tapLeft': [], 'tickle': 'tickle'});
      expect(pack.reactions.containsKey('tapLeft'), isFalse);
      expect(pack.reaction('tapLeft'), isNull);
      expect(pack.reaction('tickle')!.name, 'tickle');
    });
  });

  group('a minimal pack', () {
    Map<String, Object?> animation(String sheet, {int ms = 100, int frames = 1, bool loop = false}) => {
      'sheet': sheet,
      'frameW': 8,
      'frameH': 8,
      'cols': frames,
      'box': {'x': 0, 'y': 0, 'w': 4, 'h': 4},
      'loop': loop,
      'frames': [
        for (var i = 0; i < frames; i++) {'i': i, 'ms': ms},
      ],
    };

    Map<String, Object?> minimal({
      Map<String, Object?>? animations,
      Map<String, Object?>? states,
      Map<String, Object?>? reactions,
    }) => {
      'schema': 1,
      'id': 'minimal',
      'canvas': {'w': 8, 'h': 8},
      'contentBox': {'x': 0, 'y': 0, 'w': 8, 'h': 8},
      'animations': animations ?? {'idle': animation('idle.png')},
      'states': states ?? {'idle': ['idle']},
      if (reactions != null) 'reactions': reactions,
    };

    test('defaults fill in', () {
      final pack = PetPack.parse(minimal());
      expect(pack.name, 'minimal');
      expect(pack.scale, 1);
      expect(pack.pixelArt, isTrue);
      expect(pack.anchorX, 4);
      expect(pack.baseline, 8);
      expect(pack.contentBox, const Rect.fromLTWH(0, 0, 8, 8));
      expect(pack.animations, hasLength(1));
      expect(pack.tiers, isEmpty);
      expect(pack.minDisplay, isEmpty);
      expect(pack.autoReturn, isEmpty);
      expect(pack.bonus, isEmpty);
      expect(pack.roamAnim, isNull);
      expect(pack.roamFacing, PetFacing.front);
      expect(pack.mirrorWalking(right: true), isFalse);
      expect(pack.sleepAfter, const Duration(seconds: 60));
      expect(pack.wakeDuration, 1500, reason: 'no waking animation, no wakeMs');
      expect(pack.hitBoxFor(pack.animations['idle']!), pack.contentBox);
    });

    test('an unknown state name falls back to idle', () {
      final pack = PetPack.parse(minimal());
      for (final state in PetStateName.values) {
        expect(pack.animFor(state).name, 'idle', reason: state.name);
      }
    });

    test('idle extras fall back to the idle state’s second animation', () {
      final pack = PetPack.parse(
        minimal(
          animations: {'idle': animation('idle.png'), 'idle-look': animation('idle-look.png')},
          states: {
            'idle': ['idle', 'idle-look'],
          },
        ),
      );
      expect(pack.idlePool, isEmpty);
      expect(pack.idles.map((e) => e.anim), ['idle-look']);
      expect(pack.idles.single.ms, pack.animations['idle-look']!.durationMs * 2);
    });
  });

  group('broken packs are refused', () {
    Map<String, Object?> base() => _json('dsh-pet');

    test('another schema', () {
      expect(() => PetPack.parse({...base(), 'schema': 2}), throwsFormatException);
    });

    test('a state naming a missing animation', () {
      final json = base();
      final states = {
        ...json['states']! as Map<String, Object?>,
        'error': ['nope'],
      };
      expect(() => PetPack.parse({...json, 'states': states}), throwsFormatException);
    });

    test('a frame without time', () {
      final json = base();
      final anims = {...json['animations']! as Map<String, Object?>};
      final idle = {...anims['idle']! as Map<String, Object?>};
      idle['frames'] = [
        {'i': 0, 'ms': 0},
      ];
      anims['idle'] = idle;
      expect(() => PetPack.parse({...json, 'animations': anims}), throwsFormatException);
    });

    test('a reaction naming a missing animation', () {
      final json = base();
      expect(
        () => PetPack.parse({
          ...json,
          'reactions': {'tapLeft': 'nope'},
        }),
        throwsFormatException,
      );
    });
  });
}
