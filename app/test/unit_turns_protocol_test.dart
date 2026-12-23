import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("a sender's STATE or ACCESS from the unit comes with who it's for", () {
    final key = List<int>.generate(32, (i) => i + 1);
    final m = parseBoardMessage(Uint8List.fromList([0x21, ...key, 0x5A, 2, 1, 0, 0, 0, 2, 0]));
    expect(m, isA<UnitShare>());
    m as UnitShare;
    expect(m.key, key);
    expect(m.what, [0x5A, 2, 1, 0, 0, 0, 2, 0]);
  });

  test("the unit's STOP is on or off", () {
    expect((parseBoardMessage(Uint8List.fromList([0x22, 1])) as UnitStop).locked, isTrue);
    expect((parseBoardMessage(Uint8List.fromList([0x22, 0])) as UnitStop).locked, isFalse);
  });

  test("who holds turns goes in pieces of four, and comes back whole", () {
    final holders = [for (var i = 0; i < 6; i++) TurnHolder(Uint8List.fromList(List.filled(32, i + 1)), 'sender $i')];
    final pieces = unitTurnsMessages(holders);
    expect(pieces, hasLength(2));
    final got = <TurnHolder>[];
    for (var i = 0; i < pieces.length; i++) {
      final p = parseBoardMessage(pieces[i]) as UnitTurns;
      expect(p.first, i == 0);
      expect(p.last, i == pieces.length - 1);
      got.addAll(p.holders);
    }
    expect([for (final h in got) h.name], [for (final h in holders) h.name]);
    expect(got[5].key, holders[5].key);
  });

  test('nobody holds a turn is still said, once', () {
    final p = parseBoardMessage(unitTurnsMessages(const []).single) as UnitTurns;
    expect(p.first && p.last, isTrue);
    expect(p.holders, isEmpty);
  });

  test("the wearer's STOP, allowing and ending a turn go to the unit", () {
    expect(unitStopMessage(), [0x22, 1, 1]);
    expect(unitAllowMessage(), [0x22, 2]);
    expect(unitEndTurnMessage(List.filled(32, 7)), [0x22, 3, ...List.filled(32, 7)]);
  });
}
