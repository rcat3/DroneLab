// A Guide driving the wearer's E-stim box in a live HiveSight session (hivesight_vessel_toys.dart): the E-stim
// class's rules, the box's own calibration and STOP lock-out, the lease the Guide keeps up, and every way it ends.
import 'dart:convert';
import 'dart:io';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/comm_controller.dart';
import 'package:dronelab/comm/hivesight_guide.dart';
import 'package:dronelab/comm/hivesight_condition.dart';
import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_toys.dart';
import 'package:dronelab/comm/hivesight_vars.dart';
import 'package:dronelab/comm/hivesight_vessel_facts.dart';
import 'package:dronelab/comm/hivesight_vessel_toys.dart';
import 'package:dronelab/ui/hivesight_button.dart' show JoinToysDialog, joinEstimLine, joinVibeLine;
import 'package:dronelab/comm/rules.dart';
import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:dronelab/toys/phone_estim.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'estim_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'), (_) async => false);

  final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());
  const guide = 'aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11';
  const lease = Duration(milliseconds: 300);
  const channel = MethodChannel('vessel_estim_test');
  late CommController comm;
  late PhoneEstim estim;
  late VesselToys toys;
  final states = <Map<String, dynamic>>[];
  var now = 1000;

  void tick(int ms) {
    for (var t = 0; t < ms; t += 25) {
      now += 25;
      estim.engine?.tick(now);
    }
  }

  Map<String, dynamic> lastEstim() => (states.last['estim'] as Map).cast<String, dynamic>();

  /// The box connected and calibrated, the Guide on the list, E-stim set to ask.
  Future<void> ready() async {
    estim.calibrate(const EstimCalibration(min: 10, max: 60), const EstimCalibration(min: 10, max: 40));
    await estim.find(window: const Duration(seconds: 2));
    tick(500);
    final r = comm.permissions.rules;
    r.rule(RuleClass.estim).policy = Policy.ask;
    r.people[guide] = RulePerson(guide, 'Guide', {RuleClass.estim});
  }

  VesselToys make({bool live = true}) {
    final t = VesselToys(comm, guide, channel, estim: live, estimLease: lease);
    addTearDown(t.dispose);
    return t;
  }

  void send(VesselToys t, OthersCommand c) => t.onCommand(base64Encode(c.what));
  OthersCommand set([int a = 50, int b = 50]) => OthersCommand.setEstim(levelA: a, levelB: b, preset: 0x76);

  setUp(() {
    now = 1000;
    states.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'toysState') states.add(jsonDecode(call.arguments as String) as Map<String, dynamic>);
      return null;
    });
    comm = CommController();
    estim = PhoneEstim(lib, radio: FakeRadio(), clock: () => now)..gather = const Duration(milliseconds: 20);
    comm.phoneEstim = estim;
  });
  tearDown(() => estim.dispose());

  test('what the phone tells the Guide: E-stim, and why not, one reason at a time', () async {
    toys = make();
    comm.permissions.rules.rule(RuleClass.estim).policy = Policy.off;
    expect(toys.estimPermission, (false, 'off'));
    comm.permissions.rules.rule(RuleClass.estim).policy = Policy.ask;
    expect(toys.estimPermission, (false, 'not allowed'));
    comm.permissions.rules.people[guide] = RulePerson(guide, 'Guide', {RuleClass.estim});
    expect(toys.estimPermission, (false, 'no box'));
    estim.calibrate(const EstimCalibration(min: 10, max: 60), const EstimCalibration(min: 10, max: 40));
    await estim.find(window: const Duration(seconds: 2));
    tick(500);
    expect(toys.estimPermission, (true, ''));
    estim.stopByWearer();
    estim.allow();
    estim.locked = true;
    expect(toys.estimPermission, (false, 'stopped'));
    estim.locked = false;
    comm.permissions.rules.rule(RuleClass.hiveSight).ignore |= ignoreToys;
    expect(toys.estimPermission, (false, 'ignored'));
  });

  test('the toy-type facts say what this Guide could drive now', () async {
    final vars = <Map<String, dynamic>>[];
    const factsChannel = MethodChannel('vessel_facts_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(factsChannel, (call) async {
      if (call.method == 'vars') vars.add(jsonDecode(call.arguments as String) as Map<String, dynamic>);
      return null;
    });
    Map<String, dynamic> types() => (vars.last['types'] as Map).cast<String, dynamic>();
    toys = make();
    final facts = VesselFacts(comm, factsChannel, toys);
    addTearDown(facts.dispose);
    expect(types(), {'vibe': 0, 'estim': 0}, reason: 'E-stim off, no toys');
    await ready();
    comm.notifyListeners();
    expect(types(), {'vibe': 0, 'estim': 1});
    comm.permissions.rules.people.remove(guide);
    comm.notifyListeners();
    expect(types()['estim'], 0, reason: 'this Guide is not on the list');
    comm.permissions.rules.people[guide] = RulePerson(guide, 'Guide', {RuleClass.estim});
    comm.notifyListeners();
    expect(types()['estim'], 1);
    estim.locked = true;
    comm.notifyListeners();
    expect(types()['estim'], 0, reason: 'stopped until allowed again');
    estim.allow();
    expect(types()['estim'], 1);
    comm.permissions.rules.rule(RuleClass.hiveSight).ignore |= ignoreToys;
    comm.notifyListeners();
    expect(types(), {'vibe': 0, 'estim': 0}, reason: 'Ignore toys');
    // a view with E-stim off (or joined without toys) has none
    comm.permissions.rules.rule(RuleClass.hiveSight).ignore = 0;
    final rec = make(live: false);
    expect(rec.estimCount, 0);
    expect(VesselToys(comm, guide, channel, estim: true, toysOff: true).estimCount, 0, reason: 'joined without toys');
  });

  test('story conditions and words read them', () {
    final f = VarsFacts(now: DateTime(2026), vibeCount: 2, estimCount: 1);
    expect(storyFacts(f)['has_estim'], true);
    expect(storyFacts(f)['vibe_count'], 2);
    expect(Cond.parse('estim_count >= 1 and has_vibe').holds(storyFacts(f)), true);
    expect(Cond.parse('has_estim').holds(storyFacts(VarsFacts(now: DateTime(2026)))), false);
    expect(fillWordsVariables('{{vibe_count}}/{{estim_count}}', f), '2/1');
  });

  test('toys_state carries estim, and a recording player (no estim) leaves it out', () async {
    await ready();
    toys = make();
    expect(lastEstim(), {'ready': true, 'allowed': true, 'why': ''});
    final info = VesselToysInfo.of(states.last)!;
    expect(info.estimReady, true);
    expect(VesselToysInfo.of({'host': 'none'})!.estim, isNull);
    states.clear();
    make(live: false);
    expect(states.last.containsKey('estim'), false);
  });

  test('the Guide is told batteries only with permission', () async {
    await ready();
    // The fake radio's battery
    await Future<void>.delayed(Duration.zero);
    comm.myToyBatteries = const [('Lush', 1, 55), ('Mystery', 2, -1)];
    toys = make();
    expect(VesselToysInfo.of(states.last)!.estim!.battery, 80);
    comm.permissions.rules.people.remove(guide);
    comm.notifyListeners();
    expect(states.last.containsKey('batteries'), false);
    expect(VesselToysInfo.of(states.last)!.estim!.battery, -1);
  });

  test('a set plays through the box, as a share of what the wearer accepts', () async {
    await ready();
    toys = make();
    send(toys, set(100, 100));
    tick(5000);
    expect(estim.active, true);
    expect(estim.engine!.levelA, closeTo(1.0, 0.01));
  });

  test('a set from someone not on the list, or while not ready, does nothing', () async {
    await ready();
    comm.permissions.rules.people.remove(guide);
    toys = make();
    send(toys, set());
    tick(500);
    expect(estim.active, false);
    comm.permissions.rules.people[guide] = RulePerson(guide, 'Guide', {RuleClass.estim});
    send(toys, set());
    tick(1000);
    expect(estim.engine!.levelA, greaterThan(0));
    estim.stopByWearer();
    tick(500);
    send(toys, set());
    tick(1000);
    expect(estim.engine!.levelA, 0, reason: "the wearer's STOP holds in a session too");
  });

  test('with E-stim switched off for the view, the box is left alone', () async {
    await ready();
    toys = make(live: false);
    send(toys, set());
    tick(500);
    expect(estim.active, false);
  });

  test('the Guide goes quiet: the box stops after the lease, and saying it again keeps it going', () async {
    await ready();
    toys = make();
    send(toys, set());
    await Future<void>.delayed(const Duration(milliseconds: 200));
    send(toys, set());
    await Future<void>.delayed(const Duration(milliseconds: 200));
    tick(200);
    expect(estim.engine!.levelA, greaterThan(0), reason: 'kept up past the first lease');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    tick(2000);
    expect(estim.engine!.levelA, 0, reason: 'quiet for longer than the lease');
    expect(estim.locked, false, reason: 'a lease ending is not the wearer stopping');
  });

  test('a set to zero ends the lease and stays at zero', () async {
    await ready();
    toys = make();
    send(toys, set());
    send(toys, set(0, 0));
    tick(500);
    expect(estim.engine!.levelA, 0);
    await Future<void>.delayed(lease + const Duration(milliseconds: 100));
    send(toys, set(0, 0));
  });

  test('each stop is for its own class, and applies even when nothing else is allowed', () async {
    await ready();
    toys = make();
    send(toys, set());
    tick(1000);
    comm.permissions.rules.people.remove(guide);
    send(toys, OthersCommand.stopEstim());
    tick(500);
    expect(estim.engine!.levelA, 0);
    comm.permissions.rules.people[guide] = RulePerson(guide, 'Guide', {RuleClass.estim});
    send(toys, set());
    tick(1000);
    expect(estim.engine!.levelA, greaterThan(0));
    send(toys, OthersCommand.stopAll());
    tick(500);
    expect(estim.engine!.levelA, greaterThan(0), reason: "a Vibe stop (a recording's, or the Guide's) leaves the box playing");
    send(toys, OthersCommand.stopEstim());
    tick(500);
    expect(estim.engine!.levelA, 0);
  });

  test("the wearer's STOP counts, for the recording player to pause on, and also stops the box", () async {
    await ready();
    toys = make();
    send(toys, set());
    tick(1000);
    await comm.hush('test', true); // no tone
    final before = comm.wearerStops;
    comm.stopEverything();
    tick(500);
    expect(comm.wearerStops, before + 1);
    expect(estim.engine!.levelA, 0);
    comm.allowCommands();
    expect(comm.wearerStops, before + 1, reason: 'allowing is not a stop');
  });

  test("a STOP in the view locks the Guide out even when nothing was playing, until the wearer allows commands", () async {
    await ready();
    toys = make();
    await comm.hush('test', true);
    comm.setVesselView(true);
    comm.stopEverything(); // idle: the box and toys' own locks don't engage
    expect(estim.locked, false);
    expect(toys.estimPermission, (false, 'stopped'));
    expect(toys.permission, (false, 'stopped'));
    expect(lastEstim()['why'], 'stopped');
    send(toys, set());
    tick(1000);
    expect(estim.active, false);
    comm.allowCommands();
    expect(toys.estimPermission, (true, ''));
    send(toys, set());
    tick(1000);
    expect(estim.engine!.levelA, greaterThan(0));
    // a STOP before a view was open is not held against the next one
    comm.setVesselView(false);
    comm.stopEverything();
    comm.setVesselView(true);
    expect(comm.viewStopped, false);
  });

  test('the wearer\'s STOP, losing the permission, the box and the view closing each stop it', () async {
    await ready();
    toys = make();
    send(toys, set());
    tick(1000);
    estim.stopByWearer();
    tick(500);
    expect(estim.engine!.levelA, 0);
    expect(lastEstim()['why'], 'stopped');
    estim.allow();
    expect(lastEstim()['allowed'], true);

    send(toys, set());
    tick(1000);
    expect(estim.engine!.levelA, greaterThan(0));
    comm.permissions.rules.people.remove(guide);
    estim.notifyListeners();
    tick(500);
    expect(estim.engine!.levelA, 0, reason: 'taken off the list mid-session');
    expect(lastEstim()['why'], 'not allowed');
    comm.permissions.rules.people[guide] = RulePerson(guide, 'Guide', {RuleClass.estim});
    estim.notifyListeners();

    send(toys, set());
    tick(1000);
    expect(estim.engine!.levelA, greaterThan(0));
    toys.stop(); // toysStop: the link to the Guide went, the session ended
    tick(500);
    expect(estim.engine!.levelA, 0);

    send(toys, set());
    tick(1000);
    toys.dispose(); // the view closed
    tick(500);
    expect(estim.engine!.levelA, 0);
  });

  test("the view closing leaves the wearer's own preset running", () async {
    await ready();
    toys = make();
    estim.engine!
      ..setPreset(lib.presets.first.id)
      ..setLevels(0.5, 0.5);
    tick(2000);
    expect(estim.active, true);
    toys.dispose();
    tick(100);
    expect(estim.active, true);
  });

  group('the join dialog', () {
    test('nothing is said when there is nothing to use', () {
      expect(JoinToys.of(comm, guide).any, false, reason: 'no box used, nobody allowed on one, and no toys connected');
    });

    test('E-stim is listed once it is used or the box is there, with the reason it cannot be used', () async {
      final r = comm.permissions.rules;
      estim.remembered = 'AA:BB:CC:DD:EE:FF';
      expect(JoinToys.of(comm, guide).estim, 'not allowed');
      estim.remembered = null;
      r.people[guide] = RulePerson(guide, 'Guide', {RuleClass.estim});
      expect(JoinToys.of(comm, guide).estim, 'no box');
      estim.calibrate(const EstimCalibration(min: 10, max: 60), const EstimCalibration(min: 10, max: 40));
      await estim.find(window: const Duration(seconds: 2));
      tick(500);
      final t = JoinToys.of(comm, guide);
      expect((t.estim, t.usable, t.vibe), ('', true, null));
      r.rule(RuleClass.hiveSight).ignore |= ignoreToys;
      expect(JoinToys.of(comm, guide).estim, 'ignored');
      expect(JoinToys.of(comm, guide).usable, false);
    });

    testWidgets('a Guide not on the list can be allowed from it', (tester) async {
      estim.remembered = 'AA:BB:CC:DD:EE:FF';
      final r = comm.permissions.rules;
      expect(r.allows(guide, RuleClass.estim), false);
      await tester.pumpWidget(
          MaterialApp(home: JoinToysDialog(comm: comm, keyHex: guide, from: 'Sam', savedName: 'Sam')));
      await tester.tap(find.byKey(const ValueKey('join-allow-${RuleClass.estim}')));
      await tester.pumpAndSettle();
      expect(r.allows(guide, RuleClass.estim), true);
      expect(r.allows(guide, RuleClass.vibe), false, reason: 'only the kind that was pressed');
      expect(find.textContaining('Sam stays allowed'), findsOneWidget);
      expect(find.text("Off: your E-stim box isn't connected."), findsOneWidget);
      expect(find.text('Set up E-stim'), findsOneWidget);
      expect(find.byKey(const ValueKey('join-allow-${RuleClass.estim}')), findsNothing);
      await tester.pump(const Duration(minutes: 1)); // the save's timers
    });

    test('every reason has words that say what to change', () {
      for (final why in ['', 'ignored', 'off', 'not allowed', 'no box', 'calibrating', 'not calibrated', 'stopped']) {
        expect(joinEstimLine(why, 'Sam'), isNotEmpty);
      }
      expect(joinEstimLine('', 'Sam'), allOf(contains('Sam is on your E-stim list'), contains('STOP')));
      expect(joinEstimLine('not allowed', 'Sam'), contains('Permissions → E-stim'));
      expect(joinVibeLine('not allowed', 'Sam'), contains('Permissions → Vibe'));
    });

    test('joining without toys: nothing the Guide sends is taken, and nothing is saved', () async {
      await ready();
      final t = VesselToys(comm, guide, channel, estim: true, toysOff: true, estimLease: lease);
      addTearDown(t.dispose);
      expect(t.estimPermission, (false, 'ignored'));
      expect(t.permission, (false, 'ignored'));
      send(t, set());
      tick(500);
      expect(estim.engine!.levelA, 0);
      expect(comm.permissions.rules.rule(RuleClass.hiveSight).ignore & ignoreToys, 0);
      send(t, OthersCommand.stopEstim()); // a STOP still applies
    });
  });

  group("the Guide's side", () {
    late GuideToys t;
    final sent = <List<int>>[];

    GuideVessel vessel({required bool allowed, String why = ''}) => GuideVessel('v1', 'Vee', '', null, true, false, const {},
        toys: VesselToysInfo(ToyHost.none, 0, false, '', VesselEstimInfo(allowed, allowed, why)));

    setUp(() {
      sent.clear();
      final g = HiveSightGuide.of(comm);
      g.vessels = [vessel(allowed: true)];
      t = g.toys
        ..send = ((v, what) => sent.add(what))
        ..estimRefreshEvery = const Duration(milliseconds: 100)
        ..target = 'v1';
      addTearDown(t.stop);
    });

    test('info parses', () {
      final e = VesselEstimInfo.of({'ready': true, 'allowed': false, 'why': 'stopped'})!;
      expect((e.ready, e.allowed, e.why), (true, false, 'stopped'));
    });

    test('a level is sent, and said again while it is above zero, until it is zero', () async {
      t.setEstim(a: 40);
      expect(sent, [
        [0x51, 40, 0, 0x76, 128]
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(sent.length, greaterThanOrEqualTo(3));
      expect(sent.every((w) => w[0] == 0x51 && w[1] == 40), true);
      t.setEstim(a: 0);
      await Future<void>.delayed(const Duration(milliseconds: 400)); // past the drag throttle
      sent.clear();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(sent, isEmpty, reason: 'nothing said again at zero');
    });

    test('a held slider sends the first value now and the last one after', () async {
      t.setEstim(a: 10);
      t.setEstim(a: 20);
      t.setEstim(a: 30);
      expect(sent.length, 1);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(sent.where((w) => w[1] == 30), isNotEmpty);
      expect(sent.map((w) => w[1]).toSet().contains(20), false);
    });

    test('nothing is sent while their box is not taking commands, and levels let go when it stops', () async {
      final g = HiveSightGuide.of(comm);
      t.setEstim(a: 40);
      sent.clear();
      g.vessels = [vessel(allowed: false, why: 'stopped')];
      t.vesselChanged();
      expect((t.estimA, t.estimB), (0, 0));
      g.vessels = [vessel(allowed: true)];
      t.vesselChanged();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(sent, isEmpty, reason: 'it must not start up again by itself when they allow it');
      g.vessels = [vessel(allowed: false, why: 'no box')];
      t.setEstim(a: 50);
      expect(sent, isEmpty);
    });

    test('STOP sends both stops, twice, and clears the levels', () async {
      t.setEstim(a: 40, b: 40);
      sent.clear();
      t.stop();
      expect(sent, [
        [0x40],
        [0x50]
      ]);
      expect((t.estimA, t.estimB), (0, 0));
      await Future<void>.delayed(const Duration(milliseconds: 1700));
      expect(sent, [
        [0x40],
        [0x50],
        [0x40],
        [0x50]
      ]);
    });
  });
}
