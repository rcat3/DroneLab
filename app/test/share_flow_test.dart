// A wearer and two senders end to end, with the messages passed between them in memory: the inbox and arbiter that
// decide commands, the host that tells watchers, and the views the senders' pages keep.
import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/comm/rules.dart';
import 'package:dronelab/toys/arbiter.dart';
import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:dronelab/toys/estim_inbox.dart';
import 'package:dronelab/toys/phone_estim.dart';
import 'package:dronelab/toys/share_host.dart';
import 'package:dronelab/toys/share_messages.dart';
import 'package:dronelab/toys/share_view.dart';
import 'package:flutter_test/flutter_test.dart';

import 'estim_fakes.dart';

void main() {
  final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());
  var now = 1000;
  late FakeRadio radio;
  late PhoneEstim estim;
  late HiveRules rules;
  late Arbiter arbiter;
  late ShareHost host;
  late EstimInbox inbox;
  late Map<String, ShareView> views;
  var counter = 0;

  Uint8List set(int a, int b, {int preset = 0x7A}) =>
      Uint8List.fromList(OthersCommand.setEstim(levelA: a, levelB: b, preset: preset).what);
  final stop = Uint8List.fromList(OthersCommand.stopEstim().what);

  void run(int ms) {
    for (var t = 0; t < ms; t += 25) {
      now += 25;
      estim.engine?.tick(now);
    }
    host.tick();
  }

  bool? send(String who, Uint8List what) => inbox.take(who, ++counter, OthersCommand.scopeOne, what, name: who);

  ShareView sender(String key) {
    final v = ShareView(
        wearerKey: 'wearer',
        send: (w) => host.onWatch(key, key, key, w, {Capabilities.estim}),
        classes: [Capabilities.estim]);
    views[key] = v;
    v.start(keepalive: false);
    return v;
  }

  setUp(() async {
    now = 1000;
    counter = 0;
    views = {};
    radio = FakeRadio();
    estim = PhoneEstim(lib, radio: radio, clock: () => now)..gather = const Duration(milliseconds: 20);
    rules = HiveRules();
    rules.rule(RuleClass.estim).policy = Policy.ask;
    for (final k in ['bob', 'carol']) {
      rules.note(k, k).allowed.add(RuleClass.estim);
    }
    arbiter = Arbiter(() => rules.sharing);
    host = ShareHost(arbiter, clock: () => now, send: (to, what) {
      final v = views[to];
      if (v == null) return;
      switch (what[0]) {
        case OthersCommand.shareState:
          v.onState(ShareState.parse(what)!);
        case OthersCommand.shareAccess:
          v.onAccess(ShareAccess.parse(what)!);
      }
    });
    inbox = EstimInbox(() => rules, () => estim,
        arbiter: arbiter,
        now: () => now,
        onApplied: (key, what) => host.record(
            Capabilities.estim, ShareHost.estimBody(host.body(Capabilities.estim), what),
            fromKey: key));
    estim.calibrate(const EstimCalibration(min: 10, max: 60), const EstimCalibration(min: 10, max: 60));
    await estim.find(window: const Duration(seconds: 2));
    run(500);
  });
  tearDown(() => estim.dispose());

  const e = Capabilities.estim;

  test('a sender sees what the other did, and that the other is in control', () {
    final bob = sender('bob'), carol = sender('carol');
    final carolSaw = <List<int>>[];
    carol.onBody = (cls, body) => carolSaw.add(body.toList());
    expect(bob.standing(e), Standing.free);
    expect(send('bob', set(40, 20)), true);
    run(1000);
    expect(radio.box.a, greaterThan(0));
    expect(carolSaw.last.take(2), [40, 20]);
    expect(carol.standing(e), Standing.locked);
    expect(carol.holders(e), ['bob']);
    expect(carol.locked(e), isTrue);
    expect(bob.standing(e), Standing.yours);
  });

  test("the one who sent isn't handed their own state back", () {
    final bob = sender('bob');
    var applied = 0;
    bob.onBody = (_, __) => applied++;
    send('bob', set(40, 20));
    run(2000);
    send('bob', set(50, 20));
    run(2000);
    expect(applied, 0);
    expect(bob.of(e).stateRev, host.rev(e), reason: 'but it keeps the revision');
  });

  test("someone else's command while a turn is held is not played, and the other's levels stay", () {
    sender('bob');
    sender('carol');
    send('bob', set(40, 20));
    run(30000);
    final held = radio.box.a;
    expect(send('carol', set(100, 100)), false);
    run(1000);
    expect(radio.box.a, held);
    expect(host.body(e).take(2), [40, 20]);
  });

  test("a STOP from someone without a turn still stops, and doesn't take or end a turn", () {
    final bob = sender('bob'), carol = sender('carol');
    send('bob', set(40, 20));
    run(30000);
    expect(send('carol', stop), true);
    run(2000);
    expect(radio.box.a, 0);
    expect(bob.standing(e), Standing.yours);
    expect(carol.standing(e), Standing.locked);
    expect(host.body(e).take(2), [0, 0]);
  });

  test('the turn runs out, and the next sender takes it', () {
    final carol = sender('carol');
    send('bob', set(40, 20));
    run(1000);
    expect(send('carol', set(10, 10)), false);
    run(61000);
    expect(carol.standing(e), Standing.free);
    expect(send('carol', set(10, 10)), true);
    run(1000);
    expect(carol.standing(e), Standing.yours);
  });

  test("the wearer's STOP ends every turn and tells everyone, until they allow commands", () {
    final bob = sender('bob'), carol = sender('carol');
    send('bob', set(40, 20));
    run(1000);
    estim.stopByWearer();
    arbiter.stopByWearer(locks: estim.locked);
    host.record(e, ShareHost.estimBody(host.body(e), stop));
    run(1500);
    expect(bob.standing(e), Standing.stopped);
    expect(carol.standing(e), Standing.stopped);
    expect(arbiter.holds('bob'), isFalse);
    expect(send('bob', set(40, 20)), false, reason: 'locked out until allowed');
    estim.allow();
    arbiter.allow();
    run(1500);
    expect(carol.standing(e), Standing.free);
  });

  test('a page that missed a push is brought up to date by its next keepalive', () {
    final carol = sender('carol');
    carol.onAccess(ShareAccess(e, 0, Standing.open, const []));   // a stale picture
    send('bob', set(40, 20));
    run(1000);
    // pretend the push was lost: forget it, then keep alive with the old revision
    carol.of(e)
      ..stateRev = 1
      ..accessRev = 1
      ..standing = Standing.open
      ..holders = const [];
    run(2000);
    host.onWatch('carol', 'carol', 'carol', ShareWatch({e: carol.of(e).have}), {e});
    expect(carol.standing(e), Standing.locked);
    expect(carol.holders(e), ['bob']);
  });
}
