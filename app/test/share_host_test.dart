import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/comm/sharing_rules.dart';
import 'package:dronelab/toys/arbiter.dart';
import 'package:dronelab/toys/share_host.dart';
import 'package:dronelab/toys/share_messages.dart';
import 'package:dronelab/toys/share_view.dart';
import 'package:flutter_test/flutter_test.dart';

const vibe = Capabilities.vibe, estim = Capabilities.estim;

class Rig {
  int now = 0;
  final rules = SharingRules();
  late final arbiter = Arbiter(() => rules);
  final sent = <(String, Uint8List)>[];
  late final host = ShareHost(arbiter, send: (h, w) => sent.add((h, w)), clock: () => now);

  List<ShareState> states(String to) =>
      [for (final (h, w) in sent) if (h == to && w[0] == OthersCommand.shareState) ShareState.parse(w)!];
  List<ShareAccess> accesses(String to) =>
      [for (final (h, w) in sent) if (h == to && w[0] == OthersCommand.shareAccess) ShareAccess.parse(w)!];

  void watch(String key, [Set<int> classes = const {estim}, int have = 0]) =>
      host.onWatch(key, key, key, ShareWatch({for (final c in classes) c: have}), {vibe, estim});
  Uint8List set(int a, int b, int preset, int effect) =>
      Uint8List.fromList([OthersCommand.estimSet, a, b, preset, effect]);
}

void main() {
  shareRequestTests();
  test('messages round trip', () {
    final w = ShareWatch.parse(const ShareWatch({2: 7, 3: 0x01020304}).encode())!;
    expect(w.have, {2: 7, 3: 0x01020304});
    expect(ShareWatch.parse(const ShareWatch({}).encode())!.have, isEmpty);
    final s = ShareState.parse(ShareState(3, 9, Uint8List.fromList([1, 2, 3, 4]), snapshot: true).encode())!;
    expect((s.cls, s.rev, s.snapshot, s.echo), (3, 9, true, false));
    expect(s.body, [1, 2, 3, 4]);
    expect(ShareState.parse(ShareState(3, 9, Uint8List.fromList([1]), echo: true).encode())!.body, isEmpty);
    final a = ShareAccess.parse(ShareAccess(3, 9, Standing.locked, ['Alice', 'Bøb']).encode())!;
    expect(a.standing, Standing.locked);
    expect(a.holders, ['Alice', 'Bøb']);
    expect(ShareAccess.parse(ShareAccess(3, 1, Standing.open, ['x' * 40]).encode())!.holders.single.length, 15);
    expect(ShareState.parse(Uint8List.fromList([0x59, 3])), isNull);
  });

  test('revisions are counted round the 32 bits', () {
    expect(revNewer(5, 4), isTrue);
    expect(revNewer(4, 5), isFalse);
    expect(revNewer(5, 5), isFalse);
    expect(revNewer(1, 0xFFFFFFFF), isTrue);
  });

  test('a watch is answered with a snapshot and who holds what', () {
    final r = Rig();
    r.host.record(estim, ShareHost.estimBody(Uint8List(0), r.set(40, 10, 0x76, 128)));
    r.watch('bob');
    final s = r.states('bob').single;
    expect(s.snapshot, isTrue);
    expect(s.body, [40, 10, 0x76, 128]);
    expect(r.accesses('bob').single.standing, Standing.free);
  });

  test('a keepalive with the revision it has gets nothing; with another one, a snapshot', () {
    final r = Rig();
    r.watch('bob');
    final rev = r.states('bob').single.rev;
    r.sent.clear();
    r.now = 30000;
    r.watch('bob', {estim}, rev);
    expect(r.sent, isEmpty);
    r.watch('bob', {estim}, rev + 5);
    expect(r.states('bob').single.snapshot, isTrue);
  });

  test("a change goes to the other watchers, and the sender is only told it happened", () {
    final r = Rig();
    r.watch('bob');
    r.now = 100;
    r.watch('carol');
    r.sent.clear();
    r.now = 2000;
    r.arbiter.admit(estim, 'bob', 'bob', r.now);
    r.host.record(estim, ShareHost.estimBody(Uint8List(0), r.set(30, 30, 0x76, 128)), fromKey: 'bob');
    final c = r.states('carol').last;
    expect(c.echo, isFalse);
    expect(c.body, [30, 30, 0x76, 128]);
    expect(r.accesses('carol').last.standing, Standing.locked);
    expect(r.accesses('carol').last.holders, ['bob']);
    final b = r.states('bob').last;
    expect(b.echo, isTrue);
    expect(b.body, isEmpty);
    expect(r.accesses('bob').last.standing, Standing.yours);
    expect(b.rev, c.rev);
  });

  test('pushes to a watcher are held to about one a second, then the last one goes out', () {
    final r = Rig();
    r.watch('bob');
    r.sent.clear();
    r.now = 100;
    r.host.record(estim, Uint8List.fromList([10, 0, 1, 128]));
    r.now = 300;
    r.host.record(estim, Uint8List.fromList([20, 0, 1, 128]));
    r.now = 600;
    r.host.record(estim, Uint8List.fromList([30, 0, 1, 128]));
    expect(r.sent, isEmpty);
    r.now = 1000;
    r.host.tick();
    expect(r.states('bob').map((s) => s.body[0]), [30]);
    r.host.tick();
    expect(r.states('bob'), hasLength(1));
  });

  test('a turn running out is told to everyone watching', () {
    final r = Rig();
    r.watch('bob');
    r.watch('carol');
    r.arbiter.admit(estim, 'bob', 'bob', 0);
    r.host.record(estim, Uint8List.fromList([10, 0, 1, 128]), fromKey: 'bob');
    r.now = 1000;
    r.host.tick();
    expect(r.accesses('carol').last.standing, Standing.locked);
    r.sent.clear();
    r.now = 61000;
    r.watch('carol');
    r.host.tick();
    expect(r.accesses('carol').last.standing, Standing.free);
    expect(r.accesses('carol').last.holders, isEmpty);
  });

  test("the wearer's STOP is told as stopped, and allowing as free", () {
    final r = Rig();
    r.watch('bob');
    r.arbiter.stopByWearer();
    r.now = 1000;
    r.host.record(estim, Uint8List.fromList([0, 0, 1, 128]));
    expect(r.accesses('bob').last.standing, Standing.stopped);
    r.arbiter.allow();
    r.now = 2000;
    r.host.tick();
    expect(r.accesses('bob').last.standing, Standing.free);
  });

  test('a watcher who leaves, or stops keeping alive, is forgotten and their turn ends', () {
    final r = Rig();
    r.rules.own(estim)
      ..mode = TurnMode.leave
      ..senders = 1;
    r.watch('bob');
    r.arbiter.admit(estim, 'bob', 'bob', 0);
    expect(r.arbiter.holds('bob'), isTrue);
    r.host.onWatch('bob', 'bob', 'bob', const ShareWatch({}), {estim});
    expect(r.host.isWatching('bob'), isFalse);
    expect(r.arbiter.holds('bob'), isFalse);
    r.watch('carol');
    r.now = 100000;
    r.host.tick();
    expect(r.host.isWatching('carol'), isFalse);
  });

  test('only the classes they may have are watched', () {
    final r = Rig();
    r.host.onWatch('bob', 'bob', 'bob', const ShareWatch({estim: 0, vibe: 0}), {vibe});
    expect(r.states('bob').map((s) => s.cls), [vibe]);
  });

  test('E-stim body keeps the preset when a set says 0, and a stop zeroes the levels', () {
    final first = ShareHost.estimBody(Uint8List(0), Uint8List.fromList([OthersCommand.estimSet, 50, 20, 0x76, 100]));
    final keep = ShareHost.estimBody(first, Uint8List.fromList([OthersCommand.estimSet, 10, 20, 0, 90]));
    expect(keep, [10, 20, 0x76, 90]);
    expect(ShareHost.estimBody(keep, Uint8List.fromList([OthersCommand.estimStop])), [0, 0, 0x76, 90]);
  });

  test('Vibe body keeps sets for channels not since replaced, and a stop empties it', () {
    Uint8List setOf(int mask, int level) => OthersCommand.setVibe(mask, [level, level, level, level, level, level]).what;
    var b = ShareHost.vibeBody(Uint8List(0), setOf(0x03, 5));
    b = ShareHost.vibeBody(b, setOf(0x0C, 8));
    expect(ShareHost.vibeSets(b), hasLength(2));
    b = ShareHost.vibeBody(b, setOf(0x0F, 2));
    expect(ShareHost.vibeSets(b), hasLength(1));
    b = ShareHost.vibeBody(b, setOf(0x01, 9));
    expect(ShareHost.vibeSets(b).map((s) => s[1]), [0x0F, 0x01]);
    expect(ShareHost.vibeBody(b, Uint8List.fromList([OthersCommand.vibeStop])), isEmpty);
  });
}

void shareRequestTests() {
  group('asking for permission', () {
    test('the message round trips, and a request is kept until the denial is lifted', () {
      expect(ShareRequest.parse(const ShareRequest(Capabilities.estim).encode())?.cls, Capabilities.estim);
      expect(ShareRequest.parse(Uint8List.fromList([OthersCommand.shareWatch, 3])), isNull);
      final sent = <ShareRequest>[];
      final v = ShareView(wearerKey: 'aa', send: (_) {}, sendRequest: sent.add);
      v.onAccess(const ShareAccess(Capabilities.estim, 0, Standing.denied, []));
      expect(v.locked(Capabilities.estim), isTrue);
      v.requestAccess(Capabilities.estim);
      expect(sent.single.cls, Capabilities.estim);
      expect(v.requested, {Capabilities.estim});
      v.onAccess(const ShareAccess(Capabilities.estim, 1, Standing.free, []));
      expect(v.requested, isEmpty);
      expect(v.locked(Capabilities.estim), isFalse);
      v.dispose();
    });
  });
}
