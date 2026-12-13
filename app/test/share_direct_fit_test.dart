import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/toys/arbiter.dart';
import 'package:dronelab/toys/share_messages.dart';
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
}
