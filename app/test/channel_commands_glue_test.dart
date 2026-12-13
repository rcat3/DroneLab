// What the controller does with a command to a server channel: a channel whose rules keep the sender out drops it
// (logged once, no request, nothing played), one that's open lets it through, and a broadcast carries no command.
import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/channel_rules.dart';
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

  void describe(ChannelRules r) => m.channelDescriptions[channel] = r.applyTo('');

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
  List<String> dropped() => [for (final e in comm.permissions.commandLog) if (e.outcome.contains('channel')) e.outcome];

  Commander commander(Identity i, String name) => Commander(i.id, name);

  test('an open channel drops nothing', () async {
    await send(alice, 2, vibe());
    expect(dropped(), isEmpty);
  });

  test('with commanders listed, only they get through; the rest are dropped and logged once', () async {
    describe(ChannelRules(commanders: [commander(alice, 'Alice')]));
    await send(bob, 3, vibe());
    expect(dropped(), ["Not done: only this channel's commanders can send to it"]);
    final e = comm.permissions.commandLog.first;
    expect([e.who, e.via, e.scope], ['Bob', 'Cloud', 'To the channel']);
    expect(e.key, isNotNull);
    // Another step of the same slider within 10 s makes no new line, and nothing makes a request
    await send(bob, 3, vibe());
    expect(dropped(), hasLength(1));
    expect(comm.permissions.requests, isEmpty);
    // The commander isn't dropped
    await send(alice, 2, vibe());
    expect(dropped(), hasLength(1));
  });

  test("a STOP to the channel from someone who isn't a commander is dropped too", () async {
    describe(ChannelRules(commanders: [commander(alice, 'Alice')]));
    await send(bob, 3, OthersCommand.stopAll());
    expect(dropped(), hasLength(1));
    await send(alice, 2, OthersCommand.stopAll());
    expect(dropped(), hasLength(1));
  });

  test('a blocked channel drops everyone, commanders too', () async {
    describe(ChannelRules(blocked: true, commanders: [commander(alice, 'Alice')]));
    await send(alice, 2, vibe());
    expect(dropped(), ['Not done: this channel takes no commands sent to it']);
  });

  test('a channel whose marker lines cannot be read takes no commands', () async {
    m.channelDescriptions[channel] = 'DroneLab: commander xyz';
    await send(alice, 2, vibe());
    expect(dropped(), ["Not done: this channel's settings aren't known yet"]);
  });

  test("rules of another channel don't apply", () async {
    m.channelDescriptions[channel + 1] = ChannelRules(blocked: true).applyTo('');
    await send(alice, 2, vibe());
    expect(dropped(), isEmpty);
  });

  test('a text to a blocked channel is not a command and is not dropped by its rules', () async {
    describe(ChannelRules(blocked: true));
    await send(alice, 2, OthersCommand.sendText('hello').first);
    expect(dropped(), isEmpty);
  });

  test('a command to one person is not touched by the channel rules', () async {
    describe(ChannelRules(blocked: true));
    await send(alice, 2, vibe(), scope: OthersCommand.scopeOne);
    expect(dropped(), isEmpty);
  });

  test('a broadcast carries no command: dropped without a line or a request', () async {
    await send(alice, 2, vibe(), scope: OthersCommand.scopeEveryone);
    expect(comm.permissions.commandLog, isEmpty);
    expect(comm.permissions.requests, isEmpty);
  });
}
