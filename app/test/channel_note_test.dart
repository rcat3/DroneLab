import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/toys/channel_state.dart';
import 'package:dronelab/ui/channel_note.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> show(WidgetTester t, ChannelStates s, int cls) => t.pumpWidget(MaterialApp(
      home: Scaffold(body: ChannelNote(states: s, channelKey: 'c', cls: cls))));

  testWidgets('before anything is heard: not known yet', (t) async {
    await show(t, ChannelStates(), Capabilities.vibe);
    expect(find.textContaining('Not known yet'), findsOneWidget);
    expect(find.textContaining('E-stim ignores'), findsNothing);
  });

  testWidgets('after: who and when, and that it is what was sent; E-stim says it is ignored by default', (t) async {
    final s = ChannelStates();
    s.record('c', Capabilities.estim, Uint8List.fromList(OthersCommand.setEstim(levelA: 5, levelB: 6, preset: 0x7A).what),
        'Alice', DateTime.now().millisecondsSinceEpoch);
    await show(t, s, Capabilities.estim);
    expect(find.textContaining('Last commanded by Alice, just now'), findsOneWidget);
    expect(find.textContaining('not what each person'), findsOneWidget);
    expect(find.textContaining("E-stim ignores"), findsOneWidget);
    await show(t, s, Capabilities.vibe);
    expect(find.textContaining('Not known yet'), findsOneWidget, reason: 'each class on its own');
  });
}
