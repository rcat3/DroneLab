import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/toys/arbiter.dart';
import 'package:dronelab/toys/share_messages.dart';
import 'package:dronelab/toys/share_view.dart';
import 'package:flutter_test/flutter_test.dart';

// What a direct command has room for (OthersCommand.whatMax), as _shareToPerson fits a sharing message to it.
void main() {
  const room = OthersCommand.whatMax - 1;

  test('an access with many long names is cut to the holders that fit', () {
    final names = [for (var i = 0; i < 8; i++) 'Holder number $i'];
    final access = ShareAccess(1, 5, Standing.locked, names).encode();
    expect(access.length, greaterThan(room));
    final fit = fitting(access, room)!;
    expect(fit.length, lessThanOrEqualTo(room));
    final back = ShareAccess.parse(fit)!;
    expect(back.rev, 5);
    expect(back.standing, Standing.locked);
    expect(back.holders, names.take(back.holders.length).toList());
    expect(back.holders, isNotEmpty);
  });

  test('a message that fits goes as it is', () {
    final a = ShareAccess(1, 5, Standing.open, const ['A']).encode();
    expect(identical(fitting(a, room), a), isTrue);
  });

  test('a state too long is not sent', () {
    final s = ShareState(1, 3, Uint8List(room)).encode();
    expect(fitting(s, room), isNull);
  });

  test('a state at its largest Vibe body fits', () {
    final s = ShareState(1, 3, Uint8List(100), snapshot: true).encode();
    expect(fitting(s, room), isNotNull);
  });

  answerTests();
  bothTests();
}

void answerTests() {
  test('an old snapshot arriving just after a newer state does not put the toys back', () {
    final v = ShareView(wearerKey: 'ab', send: (_) {}, classes: const [1]);
    final bodies = <Uint8List>[];
    v.onBody = (c, b) => bodies.add(b);
    v.onState(ShareState(1, 5, Uint8List.fromList([50, 50, 1, 128])));
    v.onState(ShareState(1, 6, Uint8List.fromList([0, 0, 1, 128])));
    v.onState(ShareState(1, 5, Uint8List.fromList([50, 50, 1, 128]), snapshot: true));
    expect(bodies.length, 2);
    expect(bodies.last[0], 0);
    v.dispose();
  });

  test('a page that hears something over a lossy way says so soon, once', () async {
    final watches = <ShareWatch>[];
    final v = ShareView(
        wearerKey: 'ab',
        send: watches.add,
        classes: const [1],
        answerAfter: () => const Duration(milliseconds: 20),
        answerGap: Duration.zero);
    v.start(keepalive: false);
    expect(watches.length, 1);
    v.onState(ShareState(1, 4, Uint8List(4)));
    v.onAccess(ShareAccess(1, 4, Standing.free, const []));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(watches.length, 2, reason: 'one answer for both');
    expect(watches.last.have[1], 4);
    v.dispose();
  });

  test('no answer on the server', () async {
    final watches = <ShareWatch>[];
    final v = ShareView(wearerKey: 'ab', send: watches.add, classes: const [1], answerAfter: () => null);
    v.start(keepalive: false);
    v.onState(ShareState(1, 4, Uint8List(4)));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(watches.length, 1);
    v.dispose();
  });
}

void bothTests() {
  const room = OthersCommand.whatMax - 1;

  test('a state and its access go as one message and come apart as they were', () {
    final s = ShareState(2, 9, Uint8List.fromList([40, 25, 0x7A, 90]), snapshot: true).encode();
    final a = ShareAccess(2, 9, Standing.locked, const ['Alice', 'Bob']).encode();
    final one = ShareBoth.combine(s, a, room)!;
    expect(one.length, lessThan(s.length + a.length));
    final (st, ac) = ShareBoth.split(one)!;
    expect((st.cls, st.rev, st.snapshot, st.echo), (2, 9, true, false));
    expect(st.body, [40, 25, 0x7A, 90]);
    expect((ac.cls, ac.rev, ac.standing), (2, 9, Standing.locked));
    expect(ac.holders, ['Alice', 'Bob']);
  });

  test('an echo carries no body', () {
    final s = ShareState(2, 9, Uint8List(0), echo: true).encode();
    final a = ShareAccess(2, 9, Standing.yours, const []).encode();
    final (st, ac) = ShareBoth.split(ShareBoth.combine(s, a, room)!)!;
    expect(st.echo, isTrue);
    expect(st.body, isEmpty);
    expect(ac.standing, Standing.yours);
  });

  test('holders are cut to fit beside a large body, and a body that fills the room is not combined', () {
    final names = [for (var i = 0; i < 8; i++) 'Holder number $i'];
    final a = ShareAccess(1, 3, Standing.locked, names).encode();
    final s = ShareState(1, 3, Uint8List(90)).encode();
    final one = ShareBoth.combine(s, a, room)!;
    expect(one.length, lessThanOrEqualTo(room));
    expect(ShareBoth.split(one)!.$2.holders.length, lessThan(8));
    expect(ShareBoth.combine(ShareState(1, 3, Uint8List(room)).encode(), a, room), isNull);
  });

  test('a state and an access of different revisions or classes are not a pair', () {
    final s = ShareState(1, 3, Uint8List(2)).encode();
    expect(ShareBoth.combine(s, ShareAccess(1, 4, Standing.free, const []).encode(), room), isNull);
    expect(ShareBoth.combine(s, ShareAccess(2, 3, Standing.free, const []).encode(), room), isNull);
  });

  test('a short or broken message is not taken', () {
    expect(ShareBoth.split(Uint8List.fromList([OthersCommand.shareBoth, 1, 0, 0, 0, 0, 0])), isNull);
    expect(ShareBoth.split(Uint8List.fromList([OthersCommand.shareBoth, 1, 0, 0, 0, 0, 0, 99, 0])), isNull);
  });
}
