import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/rules.dart';
import 'package:dronelab/toys/coyote_driver.dart';
import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_command.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:dronelab/toys/phone_estim.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeBox implements CoyoteLink {
  int limitA = 200, limitB = 200, a = 0, b = 0;
  final writes = <Uint8List>[];
  void Function(Uint8List)? notify;
  @override
  bool write(Uint8List d) {
    writes.add(d);
    if (d[0] == 0xBF) {
      limitA = d[1];
      limitB = d[2];
    } else if (d[0] == 0xB0) {
      final seq = d[1] >> 4, ma = (d[1] >> 2) & 3, mb = d[1] & 3;
      int ap(int mode, int cur, int v, int limit) => mode == 3 ? (v > limit ? 0 : v) : cur;
      a = ap(ma, a, d[2], limitA);
      b = ap(mb, b, d[3], limitB);
      if (seq != 0) notify?.call(Uint8List.fromList([0xB1, seq, a, b]));
    }
    return true;
  }
}

class FakeRadio implements EstimRadio {
  final box = FakeBox();
  void Function(String)? found;
  void Function()? dropped;
  bool failConnect = false;
  @override
  Future<void> scan(void Function(String id) onFound, {bool ask = true}) async {
    found = onFound;
    Future<void>.delayed(const Duration(milliseconds: 5), () => onFound('C2:7E:77:E0:DA:12'));
  }

  @override
  Future<void> stopScan() async {}
  @override
  Future<CoyoteLink> connect(String id, void Function(Uint8List) onData, void Function() onDropped) async {
    if (failConnect) throw StateError("Couldn't connect to it");
    box.notify = onData;
    dropped = onDropped;
    return box;
  }

  @override
  Future<void> disconnect(String id) async {}
}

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
    estim = PhoneEstim(lib, radio: radio, clock: () => now);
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
}
