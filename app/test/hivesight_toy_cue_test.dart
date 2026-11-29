import 'dart:convert';

import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/comm/hivesight_toy_cue.dart';
import 'package:dronelab/comm/patterns.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('what make_test_recordings.py writes reads back (V1 at 4, speed 100) and says so', () {
    // [0x41, mask 1, level 4, speed 100 lo, hi, react 0, no pattern]
    final v = base64Encode([0x41, 1, 4, 100, 0, 0, 0]);
    final c = ToyCue.parse(v);
    expect(c.kind, ToyKind.set);
    expect(c.levels, [4, 0, 0, 0, 0, 0]);
    expect(c.summary, 'Toys: V1 4');
    expect(ToyCue.set(1, [4]).encode(), v);
  });

  test('stop, a built-in pattern and several channels round trip', () {
    expect(ToyCue.parse('QA==').kind, ToyKind.stop);
    expect(const ToyCue.stop().encode(), 'QA==');
    final c = ToyCue.set(0x05, [3, 0, 9], speed: 150, builtIn: 'Wave');
    final back = ToyCue.parse(c.encode());
    expect([back.mask, back.levels[0], back.levels[2], back.speed, back.builtIn], [5, 3, 9, 150, 'Wave']);
    expect(back.summary, 'Toys: Wave on V1 at 3, V3 at 9');
    expect(ToyCue.set(3, [2, 0]).summary, 'Toys: V1 2, V2 off');
  });

  test('what can not be read is kept as other', () {
    expect(ToyCue.parse('!!').kind, ToyKind.other);
    expect(ToyCue.parse(base64Encode([0x45, 1, 2])).kind, ToyKind.part);
  });

  group('custom patterns', () {
    final p = VibePattern('Pulse', [
      PatternBlock(100, 0, [0, 5, 10, 5]),
    ]);

    TimelineDoc doc(List<Map<String, dynamic>> e) => TimelineDoc({}, e);
    Map<String, dynamic> set(double t, [int level = 6]) => {
      't': t,
      'type': 'toys',
      'v': ToyCue.set(1, [level], hash: p.hash).encode(),
    };

    test('a set by hash round trips', () {
      final c = ToyCue.parse(ToyCue.set(3, [6, 2], speed: 150, hash: p.hash).encode());
      expect([c.kind, c.custom, c.mask, c.levels[1], c.speed], [ToyKind.set, true, 3, 2, 150]);
      expect(c.hash, p.hash);
      expect(c.hashHex, p.hashHex);
    });

    test('the parts go in before the set, once', () {
      final s = set(5);
      final d = doc([s]);
      ToyParts.add(d, s, p);
      expect(d.events.length, greaterThan(1));
      expect(d.events.last, same(s));
      expect(d.events.take(d.events.length - 1).every((e) => ToyParts.partOf(e) == p.hashHex && e['t'] == 5), true);
      final n = d.events.length;
      ToyParts.add(d, s, p);
      expect(d.events.length, n);
    });

    test('tidy drops parts nothing sets and moves parts up with a cue moved ahead of them', () {
      final s = set(5);
      final d = doc([s]);
      ToyParts.add(d, s, p);
      d.move(d.events.indexOf(s), 2); // the set goes ahead of its parts
      ToyParts.tidy(d);
      expect(d.events.last, same(s));
      expect(d.events.take(d.events.length - 1).every((e) => ToyParts.partOf(e) != null && e['t'] == 2.0), true);
      d.events.remove(s);
      ToyParts.tidy(d);
      expect(d.events, isEmpty);
    });
  });
}
