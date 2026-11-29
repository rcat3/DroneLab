// ignore_for_file: depend_on_referenced_packages
import 'package:dronelab/comm/hivesight_clips.dart';
import 'package:dronelab/comm/hivesight_preview_state.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/ui/guide/timeline_editor.dart';
import 'package:dronelab/ui/guide/timeline_view.dart';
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

  testWidgets('the timeline shows a bar as long as the clip, selects it on a tap and scrubs on the ruler', (t) async {
    final doc = ClipDoc.fromTimeline(
      TimelineDoc.parse(
        '{"events":[{"t":0,"type":"picture","source":{"kind":"color","rgb":255},"transition":{"effect":"cut","s":0}},'
        '{"t":2,"type":"words","layer":0,"text":"Breathe","fade":0},{"t":6,"type":"words_clear","fade":0},'
        '{"t":10,"type":"end"}]}',
      ),
    );
    int? picked;
    double? seeked;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 400,
            child: TimelineView(
              doc: doc,
              selected: null,
              t: 0,
              zoom: 50,
              scroll: ScrollController(),
              onSelect: (i) => picked = i,
              onSeek: (s) => seeked = s,
            ),
          ),
        ),
      ),
    );
    final words = find.text('Words: "Breathe"');
    expect(words, findsOneWidget);
    // 4 s at 50 px a second
    expect(t.getSize(find.ancestor(of: words, matching: find.byType(Container)).first).width, 200);
    await t.tap(words);
    expect(picked, 1);
    await t.tapAt(t.getTopLeft(find.byType(TimelineView)) + const Offset(timelineLabelWidth + 100, 10));
    expect(seeked, closeTo(2, 0.05));
    expect(find.text('Picture'), findsOneWidget);
    expect(find.text('Words'), findsOneWidget);
  });
}
