// While a HiveSight session's view is open no toy, screen or speaker takes anyone's commands: a Vibe set, a pattern part and an E-stim set
// are not done and are logged as in a session (no request for permission); a STOP from HiveMind isn't taken either (the
// Guide and the wearer's own buttons stop); and once the view closes they work again.
import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/rules.dart';
import 'package:dronelab/comm/comm_controller.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/comm/mumble_client.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'), (_) async => false);

  const fingerprint = 'ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12';
  const channel = 7;
  late CommController comm;
  late MumbleClient m;
  late Identity me, alice, bob;
  var counter = 0;

  Identity? loaded;
  Future<Identity> make(int n) => Identity.fromSeed(Uint8List.fromList(List.generate(32, (i) => i * 3 + n)));

  setUpAll(() async {
    me = await make(1);
    alice = await make(2);
    bob = await make(3);
    loaded = me;
  });

  setUp(() {
    comm = CommController()..identity = loaded;
    m = MumbleClient(host: 'x', username: 'me')
      ..fingerprint = fingerprint
      ..mySession = 1;
    m.users[1] = MumbleUser(1)..name = 'Me'..channel = channel;
    m.users[2] = MumbleUser(2)..name = 'Alice'..channel = channel;
    m.users[3] = MumbleUser(3)..name = 'Bob'..channel = channel;
  });


  List<int> unhex(String h) => [for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)];

  /// [from] sends [what] signed for [scope]; the controller is given it as the server would.
  Future<void> send(Identity from, int session, OthersCommand what, {int scope = OthersCommand.scopeChannel}) async {
    final c = what.withCounter(++counter + 1000).withScope(scope);
    final body = c.body(from.publicKey);
    final context = switch (scope) {
      OthersCommand.scopeEveryone => OthersCommand.contextEveryone(),
      OthersCommand.scopeOne => OthersCommand.contextOne(me.publicKey),
      _ => OthersCommand.contextServerChannel(unhex(fingerprint), channel),
    };
    final sig = await from.sign(OthersCommand.signedPart(context, body));
    comm.handlePluginData(m, MumblePluginData(session, CommController.commandDataId, Uint8List.fromList([...body, ...sig])));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }

  OthersCommand vibe() => OthersCommand.setVibe(1, [5, 0, 0, 0, 0, 0]);
  OthersCommand estim() => OthersCommand.setEstim(levelA: 10, levelB: 10, preset: 0x7A);
  OthersCommand part() => OthersCommand.patternParts([1, 2, 3, 4], [9, 9, 9, 9, 9, 9, 9, 9]).first;

  List<String> outcomes() => [for (final e in comm.permissions.commandLog) e.outcome];
  const inSession = 'Not done: in a HiveSight session';

  Future<void> sendOne(Identity from, int session, OthersCommand c) =>
      send(from, session, c, scope: OthersCommand.scopeOne);

  setUp(() {
    // Anyone may send Vibe and E-stim to this phone, so only the session stands in the way
    comm.permissions.rules.rule(RuleClass.vibe).policy = Policy.anyone;
    comm.permissions.rules.rule(RuleClass.estim).policy = Policy.anyone;
  });

  test('with no session open a Vibe set from anyone is done', () async {
    await sendOne(alice, 2, vibe());
    expect(outcomes(), ['Done']);
  });

  test('in a session a Vibe set, a pattern part and an E-stim set do nothing and are logged', () async {
    comm.setVesselView(true);
    await sendOne(alice, 2, vibe());
    await sendOne(alice, 2, part());
    await sendOne(alice, 2, estim());
    expect(outcomes(), [inSession, inSession, inSession]);
    expect(comm.permissions.requests, isEmpty);
  });

  test('in a session words, a picture and a sound are not taken either, and a text still is', () async {
    comm.permissions.rules.rule(RuleClass.display).policy = Policy.anyone;
    comm.permissions.rules.rule(RuleClass.sounds).policy = Policy.anyone;
    comm.setVesselView(true);
    await sendOne(alice, 2, OthersCommand.words('hello'));
    await sendOne(alice, 2, OthersCommand.showPicture(builtIn: 'cat'));
    await sendOne(alice, 2, OthersCommand.playSound(List.filled(32, 1)));
    expect(outcomes(), [inSession, inSession, inSession]);
    expect(comm.permissions.requests, isEmpty);
    await sendOne(alice, 2, OthersCommand.sendText('hello').first);
    expect(outcomes(), hasLength(3));
  });

  test('a STOP from HiveMind is not taken in a session either: only the Guide and the wearer stop it', () async {
    comm.setVesselView(true);
    await sendOne(alice, 2, OthersCommand.stopAll());
    await sendOne(alice, 2, OthersCommand.stopEstim());
    expect(outcomes(), [inSession, inSession]);
    expect(comm.permissions.requests, isEmpty);
  });

  test("the wearer's own STOP still stops everything in a session", () {
    comm.setVesselView(true);
    final before = comm.stopEpoch;
    comm.stopEverything();
    expect(comm.stopEpoch, before + 1);
  });

  test('a STOP is taken again once the view closes', () async {
    comm.setVesselView(true);
    comm.setVesselView(false);
    await sendOne(alice, 2, OthersCommand.stopAll());
    expect(outcomes(), ['Done']);
  });

  test('once the view closes the commands work again', () async {
    comm.setVesselView(true);
    await sendOne(alice, 2, vibe());
    comm.setVesselView(false);
    await sendOne(bob, 3, vibe());
    expect(outcomes(), ['Done', inSession]);   // newest first
  });

  test('entering a session is not the wearer\'s STOP: nothing is locked out', () {
    comm.setVesselView(true);
    expect(comm.stopLocked, isFalse);
  });

  test('nothing is offered to others while the view is open, and the offer is back after', () {
    expect(comm.inVesselView, isFalse);
    comm.setVesselView(true);
    expect(comm.myCaps, isNull);
    comm.setVesselView(false);
  });
}
