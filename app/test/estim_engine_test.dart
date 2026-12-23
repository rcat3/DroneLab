import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:dronelab/toys/coyote_driver.dart';
import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_engine.dart';
import 'package:dronelab/toys/estim_generator.dart';

/// A pretend Coyote: keeps its soft limits and strengths as the bench tests found them (a set above the limit puts
/// the channel at 0, increments clamp), answers numbered changes with a B1, and remembers every B0 it was sent.
class FakeCoyote implements CoyoteLink {
  int limitA = 200, limitB = 200, a = 0, b = 0;
  final List<Uint8List> writes = [];
  final List<Uint8List> frames = [];
  void Function(Uint8List)? notify;
  bool online = true;

  @override
  bool write(Uint8List d) {
    if (!online) return false;
    writes.add(d);
    if (d[0] == 0xBF) {
      limitA = d[1];
      limitB = d[2];
    } else if (d[0] == 0xB0) {
      frames.add(d);
      final seq = d[1] >> 4, ma = (d[1] >> 2) & 3, mb = d[1] & 3;
      int apply(int mode, int cur, int v, int limit) {
        switch (mode) {
          case 1:
            return (cur + v).clamp(0, limit);
          case 2:
            return (cur - v).clamp(0, limit);
          case 3:
            return v > limit ? 0 : v;
        }
        return cur;
      }

      a = apply(ma, a, d[2], limitA);
      b = apply(mb, b, d[3], limitB);
      if (seq != 0) notify?.call(Uint8List.fromList([0xB1, seq, a, b]));
    }
    return true;
  }
}

void main() {
  final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());

  late FakeCoyote fake;
  late CoyoteBox box;
  late EstimEngine eng;
  var now = 0;

  void tickFor(int ms, {int every = 20}) {
    for (var t = 0; t < ms; t += every) {
      now += every;
      eng.tick(now);
    }
  }

  setUp(() {
    now = 1000;
    fake = FakeCoyote();
    box = CoyoteBox(fake);
    eng = EstimEngine(box, lib)
      ..calibrationA = const EstimCalibration(min: 20, max: 80)
      ..calibrationB = const EstimCalibration(min: 10, max: 60);
    fake.notify = (d) => eng.onData(d, now);
  });

  test('B0, BF and B1 bytes', () {
    final w = List.generate(4, (i) => [100 + i, 10 * i]);
    final b0 = coyoteB0(seq: 5, modeA: 3, modeB: 1, strengthA: 12, strengthB: 200, waveA: w, waveB: null);
    expect(b0.length, 20);
    expect(b0.sublist(0, 4), [0xB0, 0x5D, 12, 200]);
    expect(b0.sublist(4, 12), [100, 101, 102, 103, 0, 10, 20, 30]);
    expect(b0.sublist(12, 20), [0, 0, 0, 0, 101, 101, 101, 101]); // invalid: the box drops that channel's pulses
    expect(coyoteBF(80, 60), [0xBF, 80, 60, 0, 0, 0, 0]);
    expect(coyoteBF(80, 60, freq: 100, width: 40), [0xBF, 80, 60, 100, 100, 40, 40]);
    expect(coyoteParseB1(Uint8List.fromList([0xB1, 3, 7, 9])), (seq: 3, a: 7, b: 9));
    expect(coyoteParseB1(Uint8List.fromList([0x53, 3, 7, 9])), null);
  });

  test('arming: limits first, then a confirmed 0 before any level or pulse', () {
    eng.setPreset('intense');
    eng.setLevels(1, 1);
    eng.connected(now);
    expect(fake.writes.first[0], 0xBF);
    expect(fake.limitA, 80);
    expect(fake.limitB, 60);
    expect(eng.state == EstimState.arming || eng.state == EstimState.playing, true);
    tickFor(500);
    expect(box.ready, true);
    expect(eng.state, EstimState.playing);
    // Until the box confirmed, no frame carried pulses: the first writes are BF and the probe only
    expect(fake.writes[1][0], 0xB0);
    expect(fake.writes[1].sublist(2, 4), [0, 0]);
  });

  test('a new preset cuts the old one at once and comes in gradually, as the MK-312 does', () {
    eng.setPreset('intense');
    eng.setLevels(1, 1);
    eng.connected(now);
    tickFor(500);
    tickFor(10000);
    expect(eng.strengthA, 80);
    eng.setPreset('waves');
    tickFor(40);
    expect(eng.strengthA, lessThan(5), reason: 'cut, and just starting to come up: ${eng.strengthA}');
    tickFor(1000);
    expect(eng.strengthA, inInclusiveRange(20, 50), reason: 'about 40 % of the way a second in: ${eng.strengthA}');
    tickFor(2000);
    expect(eng.strengthA, 80, reason: 'all the way after the fade');
    // The same preset again, or the level changing, is not a new preset
    eng.setPreset('waves');
    tickFor(40);
    expect(eng.strengthA, 80);
  });

  test('active: a level above 0 and not stopped', () {
    eng.setPreset('intense');
    eng.connected(now);
    expect(eng.active, false);
    eng.setLevels(0.5, 0);
    expect(eng.active, true);
    eng.stop(now);
    expect(eng.active, false);
  });

  test('a lost answer to the probe is asked again with the limits', () {
    fake.notify = null;
    eng.setPreset('intense');
    eng.setLevels(1, 1);
    eng.connected(now);
    tickFor(1000);
    expect(box.ready, false);
    expect(fake.writes.where((w) => w[0] == 0xBF).length >= 2, true);
    expect(fake.frames.every((f) => f[2] == 0 && f[3] == 0), true, reason: 'nothing above 0 while unconfirmed');
  });

  test('strength never passes the wearer maximum and rises no faster than the ramp limit', () {
    eng.setPreset('waves');
    eng.setLevels(1, 1);
    eng.rampUpPerSec = 20;
    eng.connected(now);
    var prevA = 0.0;
    final t0 = now;
    var first = -1;
    for (var i = 0; i < 400; i++) {
      tickFor(100, every: 20);
      expect(fake.a <= 80 && fake.b <= 60, true);
      if (fake.a > 0 && first < 0) first = now;
      // 20 steps a second: after n seconds at most 20 n (+ a step of slack for the tick that sent it)
      expect(fake.a <= 20 * (now - t0) / 1000 + 5, true, reason: 'A=${fake.a} at ${now - t0} ms');
      expect(fake.a >= prevA - 0, true);
      prevA = fake.a.toDouble();
    }
    expect(fake.a, 80);
    expect(fake.b, 60);
  });

  test('frames come every 100 ms and carry the generator shape, in the box range', () {
    eng.setPreset('intense');
    eng.setLevels(0.5, 0.5);
    eng.connected(now);
    tickFor(3000);
    final f = fake.frames;
    expect(f.length >= 25 && f.length <= 33, true, reason: '${f.length}');
    for (final d in f.skip(3)) {
      for (var i = 4; i < 8; i++) {
        expect(d[i] >= 10 && d[i] <= 240, true);
      }
      for (var i = 8; i < 12; i++) {
        expect(d[i] <= 100, true);
      }
    }
  });

  test('an uncalibrated channel stays at 0 whatever is asked', () {
    eng.calibrationB = const EstimCalibration();
    eng.setPreset('intense');
    eng.setLevels(1, 1);
    eng.connected(now);
    tickFor(30000);
    expect(fake.a, 80);
    expect(fake.b, 0);
  });

  test('no calibration at all: nothing is armed or sent', () {
    eng.calibrationA = const EstimCalibration();
    eng.calibrationB = const EstimCalibration();
    eng.setPreset('intense');
    eng.setLevels(1, 1);
    eng.connected(now);
    tickFor(2000);
    expect(fake.writes, isEmpty);
    expect(eng.state, EstimState.off);
  });

  test('STOP: 0 at once, pulses dropped, and levels stay 0 until new ones come', () {
    eng.setPreset('intense');
    eng.setLevels(1, 1);
    eng.connected(now);
    tickFor(20000);
    expect(fake.a > 0, true);
    eng.stop(now);
    expect(fake.a, 0);
    expect(fake.b, 0);
    final last = fake.frames.last;
    expect(last.sublist(12, 20), [0, 0, 0, 0, 101, 101, 101, 101]);
    final n = fake.frames.length;
    tickFor(2000);
    expect(fake.a, 0);
    expect(fake.frames.length - n <= 3, true, reason: 'a few silent frames, then quiet');
    eng.setLevels(0.5, 0.5);
    tickFor(10000);
    expect(fake.a > 0, true);
  });

  test('a link drop needs a fresh arming and starts again from 0', () {
    eng.setPreset('intense');
    eng.setLevels(1, 1);
    eng.connected(now);
    tickFor(20000);
    expect(fake.a, 80);
    eng.disconnected();
    fake.a = fake.b = 0; // the box forgets
    final n = fake.writes.length;
    tickFor(1000);
    expect(fake.writes.length, n, reason: 'nothing sent while off');
    now += 2000;
    box = CoyoteBox(fake);
    eng = EstimEngine(box, lib)
      ..calibrationA = const EstimCalibration(min: 20, max: 80)
      ..calibrationB = const EstimCalibration(min: 10, max: 60);
    fake.notify = (d) => eng.onData(d, now);
    eng.setPreset('intense');
    eng.setLevels(1, 1);
    eng.connected(now);
    expect(fake.writes[n][0], 0xBF);
    tickFor(300);
    expect(fake.a <= 14, true, reason: 'ramping from 0 at 40 a second');
  });

  test('a box that reports more than the wearer maximum is silenced', () {
    eng.setPreset('intense');
    eng.setLevels(0.5, 0.5);
    eng.connected(now);
    tickFor(2000);
    expect(box.ready, true);
    eng.onData(Uint8List.fromList([0xB1, 0, 120, 10]), now); // as if the limit had been lost
    tickFor(20, every: 20);
    expect(fake.a, 0);
    expect(fake.b, 0);
  });

  test('calibration min fades in: level 1 % is below the sensation threshold, never a jump', () {
    const c = EstimCalibration(min: 20, max: 80);
    expect(c.strengthFor(0.01) < 20, true);
    expect(c.strengthFor(1), 80);
    expect(jsonEncode([c.strengthFor(0.1)]), '[20]');
  });
}
