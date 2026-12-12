// Runs the e-stim presets (lib/toys/estim_presets.json) through the generator
// and pins what it makes in test/estim_cases.json (frames of 100 ms). Rewrite
// the pins after a change you mean with: UPDATE_GOLDEN=1 flutter test test/estim_generator_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_command.dart';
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
  estimEffectDirectionTests();
  test('the wire value is the pulse period in ms (scope-measured), 100 Hz at the fastest', () {
    // Hz in: 100, 50, 20, 10 (periods 10, 20, 50, 100 ms), 5, 2, 1 (200, 500, 1000 ms), then faster than the box can
    expect([100, 50, 20, 10, 5, 2, 1, 0.5, 333, 1000].map(estimFreqToWire), [10, 20, 50, 100, 120, 180, 240, 240, 10, 10]);
  });

  test('intensity is the level, widened above the box\'s fastest rate to keep the charge per second', () {
    expect(estimIntensity(0.5, 30), 50);
    expect(estimIntensity(0.5, 100), 50);
    expect(estimIntensity(0.2, 250), 50, reason: 'a 250 Hz pulse train at 0.2 is a 100 Hz one at 0.5');
    expect(estimIntensity(0.6, 333), 100, reason: 'never past the box\'s widest');
    expect(estimIntensity(0, 333), 0);
  });

  test('the calibration wave is the strongest the box makes, so no preset passes the wearer\'s limit', () {
    final c = lib.generator('calibrate').next();
    expect([c.aFreq[0], c.aInt[0]], [10, 100]);
    for (final p in lib.presets) {
      final g = lib.generator(p.id, effect: 0, seed: 3);
      for (var n = 0; n < 3000; n++) {
        final f = g.next();
        for (var k = 0; k < 4; k++) {
          expect(f.aFreq[k] >= 10 && f.aInt[k] <= 100, true, reason: p.id);
          // charge per second of the step, against the calibration wave's (100 Hz, widest)
          expect((1000 / (f.aFreq[k] <= 100 ? f.aFreq[k] : 100 + (f.aFreq[k] - 100) * 5)) * f.aInt[k] <= 100 * 100 + 1e-6, true, reason: p.id);
        }
      }
    }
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

  // Levels (0..100) or wire frequencies per 25 ms step for a channel, over [frames] frames of 100 ms.
  List<int> steps(String id, String ch, String what, int frames, {double? effect, int seed = 1}) {
    final g = lib.generator(id, effect: effect, seed: seed);
    final out = <int>[];
    for (var i = 0; i < frames; i++) {
      final f = g.next();
      out.addAll(what == 'level' ? (ch == 'A' ? f.aInt : f.bInt) : (ch == 'A' ? f.aFreq : f.bFreq));
    }
    return out;
  }

  int at(List<int> v, double seconds) => v[(seconds / 0.025).round()];

  // A wire value back as the pulse rate it makes (the wire value is the period in ms, in the vendor's steps).
  double hzOf(int wire) => 1000 / (wire <= 100 ? wire : (wire <= 200 ? 100 + (wire - 100) * 5 : 600 + (wire - 200) * 10));

  test('shapes (fitted to the scope captures)', () {
    // Intense: A steady 30 Hz and full; B the same but gated about 0.26 s on and off.
    expect(steps('intense', 'A', 'level', 50).toSet(), {100});
    expect(steps('intense', 'A', 'freq', 50).toSet(), {estimFreqToWire(30)});
    final ib = steps('intense', 'B', 'level', 50);
    expect(ib.contains(0) && ib.contains(100), true);
    // Toggle: one channel on while the other is off, 4.23 s each way.
    final ta = steps('toggle', 'A', 'level', 200), tb = steps('toggle', 'B', 'level', 200);
    for (var i = 0; i < ta.length; i++) {
      expect((ta[i] > 0) != (tb[i] > 0), true, reason: 'step $i');
    }
    expect(at(ta, 4.0) > 0 && at(ta, 4.5) == 0 && at(ta, 8.6) > 0, true);
    // Waves: A's pulse period sweeps 33 ms -> 3 ms -> 33 ms over about 130 s, B's 16 ms -> 3 ms and back in 60 s.
    final wa = steps('waves', 'A', 'freq', 1250), wb = steps('waves', 'B', 'freq', 1250);
    // (the box can't pulse faster than 100 Hz: what the MK-312 does above that is held there)
    expect((hzOf(at(wa, 55)) - 30).abs() <= 3, true, reason: 'A slowest ${at(wa, 55)}');
    expect(hzOf(at(wa, 5)) > hzOf(at(wa, 30)) && hzOf(at(wa, 30)) > hzOf(at(wa, 55)), true);
    expect(hzOf(at(wa, 120)), 100, reason: 'A fast ${at(wa, 120)}');
    expect((hzOf(at(wb, 21)) - 62).abs() <= 4, true, reason: 'B slowest ${at(wb, 21)}');
    expect(hzOf(at(wb, 50)), 100, reason: 'B fast ${at(wb, 50)}');
    expect(steps('waves', 'A', 'level', 50).toSet(), {100});
    // Climb: three sweeps of 130.5 s, 65.5 s and 33 s, the same on both channels, then round again.
    final ca = steps('climb', 'A', 'freq', 4000), cb = steps('climb', 'B', 'freq', 4000);
    expect(hzOf(at(ca, 10)) < hzOf(at(ca, 60)) && hzOf(at(ca, 60)) < hzOf(at(ca, 110)), true);
    expect(hzOf(at(ca, 129)) > 90 && hzOf(at(ca, 131)) < 40, true, reason: 'end of sweep 1: ${at(ca, 129)} -> ${at(ca, 131)}');
    expect(hzOf(at(ca, 195)) > 90 && hzOf(at(ca, 197)) < 40, true, reason: 'end of sweep 2');
    expect(hzOf(at(ca, 228)) > 90 && hzOf(at(ca, 230)) < 40, true, reason: 'end of sweep 3');
    expect(hzOf(at(ca, 360)) < 40, true);
    expect(ca, cb);
    // Stroke: steady 163 Hz (wire 163 -> 112); A's level is a slow triangle that rests at zero.
    final sa = steps('stroke', 'A', 'level', 700);
    expect(steps('stroke', 'A', 'freq', 20).toSet().length, 1);
    // its peak is 0.4 of Intense's pulse; at 163 Hz the box can only pulse at 100, so the pulse is widened by 1.63
    expect(sa.reduce((a, b) => a > b ? a : b) <= 67 && sa.reduce((a, b) => a > b ? a : b) >= 63, true);
    expect(sa.contains(0), true);
    final sb = steps('stroke', 'B', 'level', 700);
    expect(sb.reduce((a, b) => a < b ? a : b) >= 11, true);
    // Rhythm: 0.5 s on, 0.56 s off, so about 19 bursts in 20 s.
    final r = steps('rhythm', 'A', 'level', 200);
    var bursts = 0;
    for (var i = 1; i < r.length; i++) {
      if (r[i] > 0 && r[i - 1] == 0) bursts++;
    }
    expect(bursts >= 18 && bursts <= 20, true, reason: '$bursts bursts');
    // Orgasm: a 3 s sawtooth between 72 % and 100 %.
    final o = steps('orgasm', 'A', 'level', 200);
    expect(o.reduce((a, b) => a < b ? a : b) >= 71 && o.reduce((a, b) => a > b ? a : b) == 100, true);
    // Random 1 plays something for a minute without stopping.
    final rr = lib.generator('random1', seed: 3);
    var any = 0;
    for (var i = 0; i < 600; i++) {
      any += rr.next().aInt.fold(0, (s, v) => s + v);
    }
    expect(any > 0, true);
  });

  test('the multi-adjust effect scales times and pulse period like the box (0, 128, 255)', () {
    int onLen(double e) {
      final v = steps('toggle', 'A', 'level', 1300, effect: e);
      var n = 0;
      while (n < v.length && v[n] > 0) {
        n++;
      }
      return n;
    }

    expect((onLen(128 / 255) * 0.025 - 4.23).abs() < 0.06, true, reason: '${onLen(128 / 255)}');
    expect((onLen(1) * 0.025 - 8.43).abs() < 0.1, true, reason: '${onLen(1)}');
    expect(onLen(0) * 0.025 < 0.1, true);
    // Orgasm: 30 Hz at 128, 15 Hz at 255, 333 Hz (the top of the range) at 0.
    int hz(double e) => lib.generator('orgasm', effect: e).next().aFreq[0];
    expect((hz(128 / 255) - estimFreqToWire(30)).abs() <= 1, true);
    expect((hz(1) - estimFreqToWire(15)).abs() <= 1, true);
    expect(hz(0), estimFreqToWire(333));
  });

  test('measured multi-adjust points: 64 and 192 as well as 0, 128 and 255', () {
    // Rhythm's gate at 64, 128, 192, 255: 0.255/0.277, 0.50/0.555, 1.35/0.23, 1.92/0.18 s
    List<double> gate(double ma) {
      final v = steps('rhythm', 'A', 'level', 400, effect: ma / 255);
      final runs = <int>[];
      var n = 1;
      for (var i = 1; i < v.length; i++) {
        if ((v[i] > 0) == (v[i - 1] > 0)) {
          n++;
        } else {
          runs.add(n);
          n = 1;
        }
      }
      // the second on-run and the off-run before it
      final on = runs.length > 2 ? runs[2] : 0, off = runs.length > 1 ? runs[1] : 0;
      return [on * 0.025, off * 0.025];
    }

    final g192 = gate(192), g255 = gate(255), g64 = gate(64);
    expect((g64[0] - 0.255).abs() < 0.06 && (g64[1] - 0.277).abs() < 0.06, true, reason: '$g64');
    expect((g192[0] - 1.35).abs() < 0.2 && (g192[1] - 0.23).abs() < 0.06, true, reason: '$g192');
    expect((g255[0] - 1.92).abs() < 0.2 && (g255[1] - 0.18).abs() < 0.06, true, reason: '$g255');
    // Waves' slowest point (A) moves with the knob: 55 s at 128, about half that at 64, 1.5 times at 192
    int slowest(double ma) {
      final v = steps('waves', 'A', 'freq', 3000, effect: ma / 255);
      var at = 0;
      for (var i = 0; i < v.length ~/ 2; i++) {
        if (v[i] > v[at]) at = i;      // the slowest pulse is the longest period
      }
      return at;
    }

    expect((slowest(128) * 0.025 - 55).abs() < 3, true, reason: '${slowest(128) * 0.025}');
    expect((slowest(64) * 0.025 - 27.5).abs() < 4, true, reason: '${slowest(64) * 0.025}');
    // Combo's A is a 12 s sweep, 39 to 320 Hz; its gate alternates 4.22 s on and 4.23 s off
    final ca = steps('combo', 'A', 'freq', 300);
    // as periods: the fast end is held at the box's fastest (wire 10), the slow end is a 39 Hz pulse
    expect(ca.reduce((a, b) => a < b ? a : b), 10);
    expect(ca.reduce((a, b) => a > b ? a : b) >= estimFreqToWire(41), true);
  });

  test('an effect value moves what the preset names, live, without a jump in a wave', () {
    final tiny = EstimLibrary.parse(jsonEncode({
      'presets': [
        {
          'id': 't', 'name': 'T',
          'range': {'freq': [50, 150], 'level': [0.25, 1]},
          'effect': [{'target': 'level.period', 'at0': 1.6, 'at1': 0.4}],
          'stages': [{
            'both': {'level': {'shape': 'tri', 'period': 6, 'min': 0, 'max': 1}}
          }]
        }
      ]
    }));
    int turns(double e) {
      final g = tiny.generator('t', effect: e);
      final v = <int>[for (var i = 0; i < 600; i++) ...g.next().aInt];
      var t = 0;
      for (var i = 2; i < v.length; i++) {
        if ((v[i] - v[i - 1]).sign * (v[i - 1] - v[i - 2]).sign < 0) t++;
      }
      return t;
    }

    expect(turns(1) > turns(0), true);
    final g = tiny.generator('t', effect: 0, seed: 1);
    var last = -1, worst = 0;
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

void estimEffectDirectionTests() {
  group('the effect on the wire follows the dial: further is faster', () {
    test('the byte is turned over into the register the presets are fitted to', () {
      EstimCommand at(int b) => EstimCommand.parse(OthersCommand.setEstim(levelA: 0, levelB: 0, preset: 0x82, effect: b).what)!;
      expect(at(128).effect, 128 / 255, reason: 'rest is rest');
      expect(at(255).effect < at(128).effect, true, reason: 'the far end is the register near 0: fastest');
      expect(at(0).effect, 1, reason: 'the near end is the slowest');
    });

    test('Toggle at its fastest alternates quickly, not both on', () async {
      final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());
      final g = lib.generator('toggle', effect: 0);
      var changes = 0, last = -1, bothOn = 0;
      for (var i = 0; i < 400; i++) {
        final f = g.next();
        for (var k = 0; k < 4; k++) {
          final a = f.aInt[k] > 0, b = f.bInt[k] > 0;
          if (a && b) bothOn++;
          final now = a ? 1 : 0;
          if (last >= 0 && now != last) changes++;
          last = now;
        }
      }
      expect(changes > 20, true, reason: '$changes changes in 40 s of frames');
      expect(bothOn < 100, true, reason: '$bothOn frames with both on');
    });
  });
}
