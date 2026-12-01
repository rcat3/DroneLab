import 'dart:convert';
import 'dart:typed_data';

import 'package:dronelab/comm/hivesight_preview_state.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/ui/guide/timeline_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// a 1x1 PNG
final _png = Uint8List.fromList(
  base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='),
);

Widget _view(TimelineDoc d, double t) => MaterialApp(
  home: SizedBox(
    width: 320,
    height: 180,
    child: PreviewView(st: previewAt(d, t), bytes: (_) async => _png),
  ),
);

void main() {
  testWidgets('at the end of a dissolve the picture that stays is the same pane, not the one that went (no flash of the old picture)', (t) async {
    final d = TimelineDoc.parse(
      '{"events":[{"t":0,"type":"picture","source":{"kind":"image","file":"media/a.png"}},'
      '{"t":5,"type":"picture","source":{"kind":"image","file":"media/b.png"},"transition":{"effect":"dissolve","s":2}},'
      '{"t":10,"type":"end"}]}',
    );
    final a = find.byKey(const ValueKey('image:media/a.png#0'));
    final b = find.byKey(const ValueKey('image:media/b.png#0'));
    await t.pumpWidget(_view(d, 6));
    expect(a, findsOneWidget);
    expect(b, findsOneWidget);
    final during = t.element(b);
    await t.pumpWidget(_view(d, 7.2)); // the dissolve is over
    expect(a, findsNothing);
    expect(b, findsOneWidget);
    expect(identical(t.element(b), during), isTrue, reason: 'the pane keeps its state, so it never shows the old picture');
  });
}
