import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/toys/channel_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Uint8List vibe(int mask, int level) => Uint8List.fromList(
      OthersCommand.setVibe(mask, List.filled(OthersCommand.vibeChannels, level)).what);

  test('nothing is known until something is heard', () {
    final s = ChannelStates();
    expect(s.of('c1', Capabilities.vibe).known, false);
    expect(s.of('c1', Capabilities.estim).known, false);
  });

  test('what was last commanded is kept per channel and class, by whom and when', () {
    final s = ChannelStates();
    s.record('c1', Capabilities.vibe, vibe(1, 40), 'Alice', 1000);
    s.record('c1', Capabilities.vibe, vibe(1, 70), 'Bob', 2000);
    final v = s.of('c1', Capabilities.vibe);
    expect(v.known, true);
    expect(v.by, 'Bob');
    expect(v.atMs, 2000);
    expect(v.count, 2);
    expect(s.of('c2', Capabilities.vibe).known, false, reason: 'another channel');
    expect(s.of('c1', Capabilities.estim).known, false, reason: 'another class');
  });

  test('later commands go over earlier ones, and a stop clears the state but is still known', () {
    final s = ChannelStates();
    s.record('c1', Capabilities.vibe, vibe(1, 40), 'Alice', 1000);
    s.record('c1', Capabilities.vibe, vibe(2, 90), 'Bob', 2000);
    expect(s.of('c1', Capabilities.vibe).body.isNotEmpty, true);
    s.record('c1', Capabilities.vibe, Uint8List.fromList(OthersCommand.stopAll().what), 'Alice', 3000);
    final v = s.of('c1', Capabilities.vibe);
    expect(v.body, isEmpty);
    expect(v.known, true);
  });

  test('a stop of either class stops both', () {
    final s = ChannelStates();
    s.record('c1', Capabilities.estim, Uint8List.fromList(OthersCommand.setEstim(levelA: 30, levelB: 40, preset: 0x7A).what), 'Alice', 1);
    s.record('c1', Capabilities.vibe, vibe(1, 40), 'Alice', 1);
    s.record('c1', Capabilities.vibe, Uint8List.fromList(OthersCommand.stopAll().what), 'Bob', 2);
    expect(s.of('c1', Capabilities.estim).body.sublist(0, 2), [0, 0]);
    expect(s.of('c1', Capabilities.vibe).body, isEmpty);
    expect(s.of('c1', Capabilities.estim).by, 'Bob');
    s.record('c1', Capabilities.estim, Uint8List.fromList(OthersCommand.setEstim(levelA: 30, levelB: 40, preset: 0x7A).what), 'Alice', 3);
    s.record('c1', Capabilities.estim, Uint8List.fromList(OthersCommand.stopEstim().what), 'Bob', 4);
    expect(s.of('c1', Capabilities.estim).body.sublist(0, 2), [0, 0]);
  });

  test('our own commands are told apart', () {
    final s = ChannelStates();
    s.record('c1', Capabilities.estim, Uint8List.fromList(OthersCommand.setEstim(levelA: 5, levelB: 6, preset: 0x7A).what), 'x', 5,
        mine: true);
    final e = s.of('c1', Capabilities.estim);
    expect(e.mine, true);
    expect(e.by, 'You');
    expect(e.body.sublist(0, 2), [5, 6]);
  });

  test('display and sounds have no state and are not kept', () {
    final s = ChannelStates();
    s.record('c1', Capabilities.display, Uint8List.fromList([1, 2]), 'Alice', 1);
    expect(s.of('c1', Capabilities.display).known, false);
  });
}
