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
