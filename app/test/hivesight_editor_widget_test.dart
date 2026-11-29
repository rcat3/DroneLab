// ignore_for_file: depend_on_referenced_packages
import 'package:dronelab/comm/hivesight_preview_state.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/ui/guide/timeline_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cue summaries read as words', () {
    expect(
      cueSummary({'type': 'ramp', 'path': 'spiral.amount', 'to': 0.8, 's': 4.0}),
      'spiral.amount to 0.80 over 4 s',
    );
    expect(
      cueSummary({
        'type': 'picture',
        'source': {'kind': 'black'},
      }),
      'Black',
    );
    expect(cueSummary({'type': 'video', 'paused': true}), 'Video: pause');
  });

  testWidgets('the preview draws the words of the moment', (t) async {
    final doc = TimelineDoc.parse(
      '{"events":[{"t":0,"type":"picture","source":{"kind":"color","rgb":255},"transition":{"effect":"cut","s":0}},'
      '{"t":0,"type":"words","layer":0,"text":"Breathe","fade":0},{"t":0,"type":"ramp","path":"spiral.amount","to":1,"s":1}]}',
    );
    await t.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 225,
          child: PreviewView(st: previewAt(doc, 0.5), bytes: (_) async => throw StateError('none')),
        ),
      ),
    );
    expect(find.text('Breathe'), findsOneWidget);
  });
}
