
import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/ui/estim_control.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("someone else's change is shown and never sent", () {
    final sent = <List<int>>[];
    final s = EstimSender(make: (c) => c, send: (cmd, {bool log = true}) => sent.add(cmd.what.toList()));
    expect(s.applyRemote([40, 25, 0x7A, 90]), isTrue);
    expect((s.levels[0], s.levels[1], s.preset, s.effect), (40.0, 25.0, 0x7A, 90.0));
    expect(s.stopped, isFalse);
    expect(s.applyRemote([0, 0, 0, 90]), isTrue);
    expect(s.preset, 0x7A, reason: 'a preset of 0 keeps the one shown');
    expect(s.stopped, isTrue);
    expect(sent, isEmpty);
    s.dispose();
  });

  test('not applied while a slider is being dragged and its send is held back', () {
    final sent = <List<int>>[];
    final s = EstimSender(make: (c) => c, send: (cmd, {bool log = true}) => sent.add(cmd.what.toList()));
    s.levels[0] = 10;
    s.changed(done: false);       // sent now
    s.levels[0] = 12;
    s.changed(done: false);       // held back: a timer's waiting
    expect(s.applyRemote([50, 0, 0x7A, 128]), isFalse);
    expect(s.levels[0], 12);
    s.dispose();
    expect(OthersCommand.estimSet, 0x51);
  });
}
