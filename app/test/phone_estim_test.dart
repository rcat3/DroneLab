import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/rules.dart';
import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_command.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:dronelab/toys/phone_estim.dart';
import 'package:flutter_test/flutter_test.dart';

import 'estim_fakes.dart';

void main() {
  final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());
  var now = 1000;
  late FakeRadio radio;
  late PhoneEstim estim;

  Future<void> run(int ms) async {
    for (var t = 0; t < ms; t += 25) {
      now += 25;
      estim.engine?.tick(now);
    }
  }

  Future<void> connected() async {
    estim.calibrate(const EstimCalibration(min: 10, max: 60), const EstimCalibration(min: 10, max: 40));
    await estim.find(window: const Duration(seconds: 2));
    await run(500);
  }

  setUp(() {
    now = 1000;
    radio = FakeRadio();
    estim = PhoneEstim(lib, radio: radio, clock: () => now)..gather = const Duration(milliseconds: 20);
  });
  tearDown(() => estim.dispose());

  test('commands: stop and set bytes', () {
    expect(OthersCommand.stopEstim().what, [0x50]);
    final set = OthersCommand.setEstim(levelA: 50, levelB: 100, preset: 0x7A, effect: 128).what;
    expect(set, [0x51, 50, 100, 0x7A, 128]);
    final c = EstimCommand.parse(set)!;
    expect((c.levelA, c.levelB, c.preset), (0.5, 1.0, 0x7A));
    expect(EstimCommand.parse(Uint8List.fromList([0x51, 101, 0, 0, 0])), isNull);
    expect(EstimCommand.parse(Uint8List.fromList([0x51, 1])), isNull);
    expect(isEstimCommand(Uint8List.fromList(set)), true);
    expect(isEstimCommand(Uint8List.fromList([0x41, 0])), false);
  });

  test('E-stim starts Off and never goes to Anyone', () {
    final r = HiveRules();
    expect(r.policy(RuleClass.estim), Policy.off);
    expect(r.decide(RuleClass.estim, 'aa', muted: false, everyone: false, channel: false), Decision.off);
    r.rule(RuleClass.estim).policy = Policy.anyone;
    expect(r.decide(RuleClass.estim, 'aa', muted: false, everyone: false, channel: false), Decision.notAllowed);
    expect(r.allows('aa', RuleClass.estim), false);
    r.note('aa', 'A').allowed.add(RuleClass.estim);
    expect(r.decide(RuleClass.estim, 'aa', muted: false, everyone: false, channel: false), Decision.taken);
    r.rule(RuleClass.vibe).policy = Policy.anyone;
    expect(r.decide(RuleClass.vibe, 'zz', muted: false, everyone: false, channel: false), Decision.taken);
  });

  test('nothing plays until the wearer has calibrated this session', () async {
    await estim.find(window: const Duration(seconds: 2));
    expect(estim.link, EstimLink.connected);
    expect(estim.ready, false);
    expect(estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: 0x7A).what), false);
    await run(1000);
    expect(radio.box.a, 0);
    expect(radio.box.writes.where((w) => w[0] == 0xB0 && w[2] > 0), isEmpty);
  });

  test('a set plays on the box within the wearer maximum, a stop silences it, disable forgets the calibration', () async {
    await connected();
    expect(estim.ready, true);
    expect(radio.box.limitA, 60);
    expect(radio.box.limitB, 40);
    expect(estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: 0x7A).what), true);
    await run(30000);
    expect(radio.box.a, 60);
    expect(radio.box.b, 40);
    expect(estim.apply(OthersCommand.stopEstim().what), true);
    expect(radio.box.a, 0);
    expect(radio.box.b, 0);
    await estim.disable();
    expect(estim.calibrated, false);
    expect(estim.link, EstimLink.off);
  });

  test('a preset this app does not have is not played', () async {
    await connected();
    expect(estim.apply(OthersCommand.setEstim(levelA: 50, levelB: 50, preset: 0x55).what), false);
  });

  test('a link drop stops it and it needs to be found again', () async {
    await connected();
    estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: 0x7A).what);
    await run(2000);
    radio.dropped!();
    expect(estim.link, EstimLink.off);
    expect(estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: 0x7A).what), false);
    radio.box.a = radio.box.b = 0;
    await estim.find(window: const Duration(seconds: 2));
    await run(500);
    expect(estim.link, EstimLink.connected);
    expect(radio.box.a, 0);
  });

  test('the box found is remembered, and only that one is connected to again', () async {
    String? kept;
    estim.onRememberedChanged = (id) => kept = id;
    await connected();
    expect(kept, 'C2:7E:77:E0:DA:12');
    await estim.disconnect();
    estim.remembered = 'AA:AA:AA:AA:AA:AA';
    await estim.find(window: const Duration(milliseconds: 50));
    expect(estim.link, EstimLink.off);
    expect(estim.error, isNotNull);
  });

  test('a failed connect leaves it off with the reason', () async {
    radio.failConnect = true;
    await estim.find(window: const Duration(seconds: 2));
    expect(estim.link, EstimLink.off);
    expect(estim.error, "Couldn't connect to it");
  });

  test('a calibration test raises a steady wave at the ramp limit, never past its ceiling, and commands wait', () async {
    await estim.find(window: const Duration(seconds: 2));
    estim.beginTest(ceiling: 50);
    await run(500);
    expect(estim.testing, true);
    expect(radio.box.limitA, 50);
    expect(radio.box.a, 0);
    estim.testStrength(200, 30);
    await run(10000);
    expect(radio.box.a, 50);
    expect(radio.box.b, 30);
    expect(estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: 0x7A).what), false);
    estim.testStrength(0, 0);
    await run(100);
    expect(radio.box.a, 0, reason: 'down at once');
    estim.testStrength(40, 0);
    await run(300);
    expect(radio.box.a <= 8, true, reason: 'up at the ramp limit (20 a second): ${radio.box.a}');
    estim.finishTest(const EstimCalibration(min: 12, max: 40), const EstimCalibration(min: 5, max: 30));
    await run(500);
    expect(estim.testing, false);
    expect(estim.ready, true);
    expect(radio.box.limitA, 40);
    expect(radio.box.a, 0);
    // The test wave is not a preset a command can name
    expect(estim.apply(OthersCommand.setEstim(levelA: 50, levelB: 50, preset: 0x01).what), false);
  });

  test('cancelling a test leaves it uncalibrated and silent', () async {
    await estim.find(window: const Duration(seconds: 2));
    estim.beginTest();
    estim.testStrength(30, 30);
    await run(3000);
    expect(radio.box.a > 0, true);
    estim.cancelTest();
    expect(radio.box.a, 0);
    expect(estim.ready, false);
  });

  test('several boxes in range and none remembered: they are listed and the wearer picks', () async {
    radio.inRange = ['C2:7E:77:E0:DA:12', 'D1:00:11:22:33:44'];
    await estim.find(window: const Duration(seconds: 2));
    expect(estim.link, EstimLink.off);
    expect(estim.seen, ['C2:7E:77:E0:DA:12', 'D1:00:11:22:33:44']);
    expect(radio.connected, isEmpty, reason: 'nothing is connected to without asking');
    await estim.connect('D1:00:11:22:33:44');
    expect(estim.link, EstimLink.connected);
    expect(estim.remembered, 'D1:00:11:22:33:44');
    expect(estim.seen, isEmpty);
  });

  test('a remembered box is connected to at once, among others', () async {
    radio.inRange = ['C2:7E:77:E0:DA:12', 'D1:00:11:22:33:44'];
    estim.remembered = 'd1:00:11:22:33:44';
    await estim.find(window: const Duration(seconds: 2));
    expect(estim.link, EstimLink.connected);
    expect(radio.connected.single.toLowerCase(), 'd1:00:11:22:33:44');
  });

  test('the feel goes to the box with its limits, at connect and when changed', () async {
    estim.setFeel(120, 30);
    await connected();
    final first = radio.box.writes.firstWhere((w) => w[0] == 0xBF);
    expect(first.sublist(3), [120, 120, 30, 30]);
    final n = radio.box.writes.length;
    estim.setFeel(80, 10);
    expect(radio.box.writes.length, n + 1);
    expect(radio.box.writes.last.sublist(0, 1), [0xBF]);
    expect(radio.box.writes.last.sublist(1), [60, 40, 80, 80, 10, 10]);
    expect(estim.feelFreq, 80);
  });

  test('the feel starts at the box defaults and stays within 0 to 255', () {
    expect([estim.feelFreq, estim.feelWidth], [160, 0]);
    estim.setFeel(300, -5);
    expect([estim.feelFreq, estim.feelWidth], [255, 0]);
  });
}
