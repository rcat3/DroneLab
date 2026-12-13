import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/comm/rules.dart';
import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:dronelab/toys/estim_inbox.dart';
import 'package:dronelab/toys/phone_estim.dart';
import 'package:flutter_test/flutter_test.dart';

import 'estim_fakes.dart';

void main() {
  final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());
  var now = 1000;
  late FakeRadio radio;
  late PhoneEstim estim;
  late HiveRules rules;
  late EstimInbox inbox;

  Uint8List set(int a, int b, {int preset = 0x7A}) =>
      Uint8List.fromList(OthersCommand.setEstim(levelA: a, levelB: b, preset: preset).what);
  final stop = Uint8List.fromList(OthersCommand.stopEstim().what);

  void run(int ms) {
    for (var t = 0; t < ms; t += 25) {
      now += 25;
      estim.engine?.tick(now);
    }
  }

  setUp(() async {
    now = 1000;
    radio = FakeRadio();
    estim = PhoneEstim(lib, radio: radio, clock: () => now)..gather = const Duration(milliseconds: 20);
    rules = HiveRules();
    inbox = EstimInbox(() => rules, () => estim);
    estim.calibrate(const EstimCalibration(min: 10, max: 60), const EstimCalibration(min: 10, max: 60));
    await estim.find(window: const Duration(seconds: 2));
    run(500);
  });
  tearDown(() => estim.dispose());

  void allow(String key) => rules.note(key, 'A').allowed.add(RuleClass.estim);

  test('E-stim is Off to start with: nothing from anyone plays', () {
    allow('aa');
    expect(inbox.take('aa', 1, OthersCommand.scopeOne, set(100, 100)), false);
    run(20000);
    expect(radio.box.a, 0);
  });

  test('Allowed: those switched on play it, anyone else does not', () {
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    expect(inbox.take('aa', 1, OthersCommand.scopeOne, set(100, 100)), true);
    run(30000);
    expect(radio.box.a, 60);
    expect(inbox.take('bb', 1, OthersCommand.scopeOne, set(10, 10)), false);
    run(500);
    expect(radio.box.a, 60, reason: "a stranger's command changes nothing");
  });

  test('Anyone is taken as Allowed: a stranger still does not play', () {
    rules.rule(RuleClass.estim).policy = Policy.anyone;
    expect(inbox.take('bb', 1, OthersCommand.scopeOne, set(100, 100)), false);
    run(2000);
    expect(radio.box.a, 0);
  });

  test('a repeated or old command is not done again, a newer one is', () {
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    expect(inbox.take('aa', 5, OthersCommand.scopeOne, set(100, 100)), true);
    expect(inbox.take('aa', 5, OthersCommand.scopeOne, set(100, 100)), isNull, reason: 'the same one twice');
    expect(inbox.take('aa', 4, OthersCommand.scopeOne, stop), isNull, reason: 'an old one played back');
    expect(inbox.take('aa', 6, OthersCommand.scopeOne, stop), true);
    expect(radio.box.a, 0);
    expect(inbox.take('bb', 1, OthersCommand.scopeOne, set(1, 1)), false, reason: "each person's own count");
  });

  test('ignoring broadcasts and channel commands holds for E-stim too', () {
    rules.rule(RuleClass.estim)
      ..policy = Policy.ask
      ..ignore = ignoreEveryone | ignoreChannel;
    allow('aa');
    expect(inbox.take('aa', 1, OthersCommand.scopeEveryone, set(50, 50)), false);
    expect(inbox.take('aa', 2, OthersCommand.scopeChannel, set(50, 50)), false);
    expect(inbox.take('aa', 3, OthersCommand.scopeOne, set(50, 50)), true);
  });

  test('E-stim ignores broadcasts and channel commands to begin with, and opting in takes them', () {
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    expect(inbox.take('aa', 1, OthersCommand.scopeEveryone, set(50, 50)), false);
    expect(inbox.take('aa', 2, OthersCommand.scopeChannel, set(50, 50)), false);
    rules.rule(RuleClass.estim).ignore = 0;
    expect(inbox.take('aa', 3, OthersCommand.scopeChannel, set(50, 50)), true);
    expect(rules.rule(RuleClass.vibe).ignore, 0, reason: 'only E-stim starts that way');
  });

  test('a stop from someone allowed stops it at once', () {
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    inbox.take('aa', 1, OthersCommand.scopeOne, set(100, 100));
    run(30000);
    expect(radio.box.a > 0, true);
    expect(inbox.take('aa', 2, OthersCommand.scopeOne, stop), true);
    expect(radio.box.a, 0);
    expect(radio.box.b, 0);
  });

  test('nothing plays before the wearer has set their limits, though the command is allowed', () async {
    await estim.disable();
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    expect(inbox.take('aa', 1, OthersCommand.scopeOne, set(100, 100)), true, reason: 'allowed, so heard as done');
    run(2000);
    expect(radio.box.a, 0);
  });

  test('a dropped link keeps the limits: finding the box again plays from 0', () async {
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    inbox.take('aa', 1, OthersCommand.scopeOne, set(100, 100));
    run(30000);
    radio.dropped!();
    radio.box.a = radio.box.b = 0;
    expect(estim.calibrated, true);
    await estim.find(window: const Duration(seconds: 2));
    run(500);
    expect(estim.ready, true);
    expect(radio.box.a <= 14, true, reason: 'starts again from 0, not where it was: ${radio.box.a}');
    expect(inbox.take('aa', 2, OthersCommand.scopeOne, set(100, 100)), true);
    run(30000);
    expect(radio.box.a, 60);
  });

  test("after the wearer's STOP, others' commands are refused until they allow them again", () {
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    expect(inbox.take('aa', 1, OthersCommand.scopeOne, set(100, 100)), true);
    run(30000);
    expect(radio.box.a, 60);
    estim.stopByWearer();
    run(500);
    expect(radio.box.a, 0);
    expect(estim.locked, true);
    expect(inbox.take('aa', 2, OthersCommand.scopeOne, set(100, 100)), false, reason: 'refused, and said so');
    run(30000);
    expect(radio.box.a, 0, reason: 'a few seconds later or a long while: still off');
    expect(inbox.take('aa', 3, OthersCommand.scopeOne, stop), true, reason: 'a stop still goes through');
    estim.allow();
    expect(estim.locked, false);
    expect(inbox.take('aa', 4, OthersCommand.scopeOne, set(100, 100)), true);
    run(1500);
    expect(radio.box.a, lessThan(45), reason: "the sender's screen may show full: it comes up from 0, not at the ramp limit");
    run(30000);
    expect(radio.box.a, 60);
  });

  test('a STOP before anything has played locks nothing', () {
    estim.stopByWearer();
    expect(estim.locked, false);
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    expect(inbox.take('aa', 1, OthersCommand.scopeOne, set(100, 100)), true);
  });

  test("someone else's stop does not lock the wearer out", () {
    rules.rule(RuleClass.estim).policy = Policy.ask;
    allow('aa');
    expect(inbox.take('aa', 1, OthersCommand.scopeOne, stop), true);
    expect(estim.locked, false);
    expect(inbox.take('aa', 2, OthersCommand.scopeOne, set(50, 50)), true);
  });

  group('what others are told', () {
    test('E-stim is offered, by asking, only while ready and on', () {
      expect(Capabilities.withEstim(null, ready: false, on: true), isNull);
      expect(Capabilities.withEstim(null, ready: true, on: false), isNull);
      final c = Capabilities.withEstim(null, ready: true, on: true)!;
      expect(c[Capabilities.estim], CapOpen.ask);
    });

    test('it is added to what a unit or the phone toys already offer, and those keep their data', () {
      const base = Capabilities({Capabilities.vibe: CapOpen.open}, {Capabilities.vibe: 0x83});
      final c = Capabilities.withEstim(base, ready: true, on: true)!;
      expect(c[Capabilities.vibe], CapOpen.open);
      expect(c.vibeChannels, 3);
      expect(c.reacts, false);
      expect(c[Capabilities.estim], CapOpen.ask, reason: 'never open, whatever the other kinds are');
      expect(Capabilities.decode(c.encode()), c);
    });
  });
}
