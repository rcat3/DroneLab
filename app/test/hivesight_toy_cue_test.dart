import 'dart:convert';

import 'package:dronelab/comm/hivesight_toy_cue.dart';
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
}
