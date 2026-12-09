// Runs the e-stim presets (lib/toys/estim_presets.json) through the generator
// and pins what it makes in test/estim_cases.json (frames of 100 ms). Rewrite
// the pins after a change you mean with: UPDATE_GOLDEN=1 flutter test test/estim_generator_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:flutter_test/flutter_test.dart';

final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());

const frames = [0, 1, 2, 10, 49, 120, 299];
const efforts = [0.0, 0.5, 1.0];

Map<String, Object?> snap(EstimFrame f) => {
  'a': f.channel('A'),
  'b': f.channel('B'),
};

List<Map<String, Object?>> run(String id, double effect, int seed) {
  final g = lib.generator(id, effect: effect, seed: seed);
  final out = <Map<String, Object?>>[];
  for (var n = 0; n <= frames.last; n++) {
    final f = g.next();
    if (frames.contains(n)) out.add({'n': n, ...snap(f)});
  }
  return out;
}

void main() {
  test('wire frequency', () {
    expect([10, 50, 100, 101, 350, 600, 601, 1000, 5, 5000].map(estimFreqToWire),
        [10, 50, 100, 100, 150, 200, 200, 240, 10, 240]);
  });

  test('every preset stays in the wire ranges and is deterministic', () {
    for (final p in lib.presets) {
      for (final e in efforts) {
        final a = lib.generator(p.id, effect: e, seed: 7), b = lib.generator(p.id, effect: e, seed: 7);
        for (var n = 0; n < 6000; n++) {
          final fa = a.next(), fb = b.next();
          expect(snap(fa), snap(fb), reason: '${p.id} frame $n');
          for (final v in [...fa.aFreq, ...fa.bFreq]) {
            expect(v >= 10 && v <= 240, true, reason: '${p.id} freq $v');
          }
          for (final v in [...fa.aInt, ...fa.bInt]) {
            expect(v >= 0 && v <= 100, true, reason: '${p.id} intensity $v');
          }
        }
      }
    }
  });

  test('shapes', () {
    List<int> levels(String id, String ch, int n, {double? effect}) {
      final g = lib.generator(id, effect: effect);
      final out = <int>[];
      for (var i = 0; i < n; i++) {
        final f = g.next();
        out.addAll(ch == 'A' ? f.aInt : f.bInt);
      }
      return out;
    }

    // Intense: steady and full.
    expect(levels('intense', 'A', 50).toSet(), {100});
    // Toggle: one channel on while the other is off.
    final ta = levels('toggle', 'A', 100), tb = levels('toggle', 'B', 100);
    for (var i = 0; i < ta.length; i++) {
      expect((ta[i] > 0) != (tb[i] > 0), true, reason: 'step $i');
    }
    // Climb: frequency falls through the first stage.
    final g = lib.generator('climb');
    final fs = [for (var i = 0; i < 100; i++) g.next().aFreq.first];
    expect(fs.first > fs.last, true);
    for (var i = 1; i < fs.length; i++) {
      expect(fs[i] <= fs[i - 1], true, reason: 'frame $i');
    }
    // Stroke: ramps up over the stage, then starts over.
    final st = levels('stroke', 'A', 100);
    expect(st[0] < st[60], true);
    expect(st[60] < st[150], true);
    expect(st[170] < st[150], true);
    // The effect value speeds Waves up: more direction changes at 1 than at 0.
    int turns(List<int> v) {
      var t = 0;
      for (var i = 2; i < v.length; i++) {
        if ((v[i] - v[i - 1]).sign * (v[i - 1] - v[i - 2]).sign < 0) t++;
      }
      return t;
    }
    expect(turns(levels('waves', 'A', 600, effect: 1)) > turns(levels('waves', 'A', 600, effect: 0)), true);
    // Random 1 plays something for a minute without stopping.
    final r = lib.generator('random1', seed: 3);
    var any = 0;
    for (var i = 0; i < 600; i++) {
      any += r.next().aInt.fold(0, (s, v) => s + v);
    }
    expect(any > 0, true);
  });

  test('effect changes mid-run without a jump in a wave', () {
    final g = lib.generator('waves', effect: 0, seed: 1);
    var last = -1;
    var worst = 0;
    for (var n = 0; n < 400; n++) {
      if (n == 200) g.effect = 1;
      for (final v in g.next().aInt) {
        if (last < 0) last = v;
        worst = worst > (v - last).abs() ? worst : (v - last).abs();
        last = v;
      }
    }
    expect(worst <= 6, true, reason: 'largest step $worst');
  });

  test('calibration map', () {
    const c = EstimCalibration(min: 20, max: 100);
    expect(c.strengthFor(0), 0);
    expect(c.strengthFor(0.05), 10); // halfway through the fade-in
    expect(c.strengthFor(0.1), 20);
    expect(c.strengthFor(1), 100);
    expect(c.strengthFor(2), 100);
    var prev = 0;
    for (var i = 0; i <= 1000; i++) {
      final s = c.strengthFor(i / 1000);
      expect(s >= prev && s <= 100, true, reason: 'level ${i / 1000}');
      prev = s;
    }
    expect(const EstimCalibration().strengthFor(0.5), 0); // not calibrated: nothing plays
    expect(const EstimCalibration(max: 80).strengthFor(0.5), 40); // no minimum: plain scale
    expect(const EstimCalibration(min: 150, max: 100).strengthFor(0.5), 100); // a min above the max can't pass it
    expect(const EstimCalibration(min: 20, max: 300).strengthFor(1), 200);
  });

  test('golden cases', () {
    final file = File('test/estim_cases.json');
    final now = [
      for (final p in lib.presets)
        for (final e in efforts) {'preset': p.id, 'effect': e, 'seed': 5, 'frames': run(p.id, e, 5)},
    ];
    if (Platform.environment['UPDATE_GOLDEN'] == '1') {
      file.writeAsStringSync('${const JsonEncoder.withIndent(' ').convert({'cases': now})}\n');
    }
    final pinned = (jsonDecode(file.readAsStringSync()) as Map)['cases'] as List;
    expect(pinned.length, now.length);
    for (var i = 0; i < now.length; i++) {
      expect(jsonDecode(jsonEncode(now[i])), pinned[i], reason: '${now[i]['preset']} effect ${now[i]['effect']}');
    }
  });
}
