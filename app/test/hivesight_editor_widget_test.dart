import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/hivesight_recording_writer.dart';
import 'package:dronelab/ui/guide/timeline_inspector.dart';
import 'package:dronelab/ui/guide/timeline_source.dart';
// ignore_for_file: depend_on_referenced_packages
import 'package:dronelab/comm/comm_controller.dart';
import 'package:dronelab/comm/hivesight_clips.dart';
import 'package:dronelab/comm/hivesight_effects.dart';
import 'package:dronelab/comm/hivesight_guide.dart';
import 'package:dronelab/comm/hivesight_media_probe.dart';
import 'package:dronelab/comm/hivesight_synth.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/comm/hivesight_preview_state.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/ui/guide/timeline_editor.dart';
import 'package:dronelab/ui/guide/timeline_view.dart';

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:dronelab/comm/recorder.dart' show wavHeader;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

class _Comm extends Fake implements CommController {
  @override
  Identity? get identity => null;
}

class _Guide extends Fake implements HiveSightGuide {
  @override
  CommController get comm => _Comm();
}

class _Dirs extends Fake with MockPlatformInterfaceMixin implements PathProviderPlatform {
  final String dir;
  _Dirs(this.dir);
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
}

void main() {
  setUp(Inspector.forgetPanels);

  /// Scrolls the Cues list with the mouse wheel (a drag on a cue would pick it up) until [label] shows.
  Future<Finder> revealCue(WidgetTester t, String label) async {
    final cue = find.widgetWithText(ListTile, label);
    final at = t.getCenter(find.widgetWithText(ListTile, 'Spiral'));
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(mouse.hover(at));
    for (var i = 0; i < 20 && cue.evaluate().isEmpty; i++) {
      await t.sendEventToBinding(mouse.scroll(const Offset(0, 150)));
      await t.pump();
    }
    return cue;
  }

  find.ancestor(of: find.widgetWithText(ListTile, 'Spiral'), matching: find.byType(Scrollable)).first;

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

  test('"(edited)" is not piled up on a title', () {
    expect(titleWithoutEdited('Trailer'), 'Trailer');
    expect(titleWithoutEdited('Trailer (edited)'), 'Trailer');
    expect(titleWithoutEdited('Trailer (edited) (edited) (Edited)'), 'Trailer');
    expect(titleWithoutEdited('My (edited) cut'), 'My (edited) cut');
  });

  test('a Dim that goes to black is called what it does', () {
    Clip dim(double left, {double inFade = 0, double fadeOut = 0}) => Clip(
      ClipKind.effect,
      0,
      0,
      4,
      {
        'type': 'effect',
        'effect': 'dim',
        'params': {'fx.fade': left},
      },
      inFade: inFade,
      fadeOut: fadeOut,
    );
    expect(clipSummary(dim(0, fadeOut: 1.8)), 'Fade in from black (1.8 s)');
    expect(clipSummary(dim(0, inFade: 2)), 'Fade out to black (2 s)');
    expect(clipSummary(dim(0, inFade: 1, fadeOut: 1)), 'Dip to black (1 s in, 1 s out)');
    expect(clipSummary(dim(0)), 'Black');
    expect(clipSummary(dim(0.5, fadeOut: 1)), 'Dim to 50 %');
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

  testWidgets('typed words appear a letter at a time with a cursor that stays put as it blinks', (t) async {
    final doc = TimelineDoc.parse(
      '{"events":[{"t":0,"type":"words","layer":0,"text":"Hello","fade":0,"typing":true,"type_speed":10,"cursor":true}]}',
    );
    Future<void> at(double s) => t.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 225,
          child: PreviewView(st: previewAt(doc, s), bytes: (_) async => throw StateError('none')),
        ),
      ),
    );
    // what is typed, whether the cursor shows, and how big the whole is
    (String, bool, Size) look() {
      final span = t.widget<Text>(find.byType(Text).first).textSpan! as TextSpan;
      final parts = span.children!.cast<TextSpan>();
      return (parts.first.text!, parts[1].style == null, t.getSize(find.byType(Text).first));
    }

    await at(0.35); // three letters, and the cursor is solid while it types
    final typing = look();
    expect(typing.$1, 'Hel');
    expect(typing.$2, isTrue);
    await at(0.45);
    expect(look().$1, 'Hell');
    await at(0.7); // all of it: the cursor blinks from here, on for the first half second of each second
    final off = look(); // 0.7 s is in the second half: off
    expect(off.$1, 'Hello');
    expect(off.$2, isFalse);
    await at(1.2);
    final on = look();
    expect(on.$2, isTrue);
    // the words didn't move or change size as the cursor went on and off, or as they were typed
    expect(on.$3, off.$3);
    expect(typing.$3, off.$3);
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
              onSelect: (i, _) => picked = i,
              onSeek: (s) => seeked = s,
              onDragStart: (_, _) {},
              onDrag: (_, _, _, _) {},
              onDragEnd: () {},
              onZoom: (_, _) {},
              onSelectTransition: (_) {},
              onTransitionMenu: (_, _) {},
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

  group('the editor page', () {
    const events =
        '{"events":[{"t":0,"type":"picture","source":{"kind":"color","rgb":255},"transition":{"effect":"cut","s":0}},'
        '{"t":2,"type":"words","layer":0,"text":"Breathe","fade":1},{"t":6,"type":"words_clear","fade":0},'
        '{"t":10,"type":"end"}]}';

    // the words clip's label on the timeline (the inspector says the same in a bigger size)
    Finder wordsBar() =>
        find.byWidgetPredicate((w) => w is Text && w.data == 'Words: "Breathe"' && w.style?.fontSize == 11);

    Future<void> open(WidgetTester t) async {
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(g: _Guide(), source: null, doc: TimelineDoc.parse(events)),
        ),
      );
      await t.pump();
    }

    Future<void> leave(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
    }

    testWidgets('a Record file is added from the file list, on the voice track', (t) async {
      final dir = Directory.systemTemp.createTempSync('voice-add');
      addTearDown(() => dir.deleteSync(recursive: true));
      PathProviderPlatform.instance = _Dirs(dir.path);
      Directory('${dir.path}/Recordings').createSync();
      File('${dir.path}/Recordings/My take.wav').writeAsBytesSync([...wavHeader(96000), ...Uint8List(96000)]);
      VideoPane.enabled = false; // no player library in a test
      addTearDown(() => VideoPane.enabled = true);
      final probe = MediaProbe();
      // known already: the real clock is not the test's
      await t.runAsync(() => probe.info('media/My_take.wav', '${dir.path}/Recordings/My take.wav'));
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(g: _Guide(), source: null, doc: TimelineDoc.parse(events), probe: probe),
        ),
      );
      await t.pump();
      await t.tap(find.text('Add a voice recording…'));
      // reading the files is real IO, each step of it needing a turn outside the test's clock
      Future<void> settle(Finder until) async {
        for (var i = 0; i < 100 && until.evaluate().isEmpty; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump(const Duration(milliseconds: 100));
        }
      }

      await settle(find.text('My take'));
      await t.tap(find.text('My take'));
      await settle(find.text('On the voice track'));
      expect(find.text('My_take.wav'), findsWidgets); // in the file list, and on the clip
      expect(find.text('On the voice track'), findsOneWidget);
      // a second one, later than the first has finished, goes on the same track (the files are a second long)
      await t.tap(find.byTooltip('Go to the end'));
      await t.pump();
      await t.tap(find.text('Add a voice recording…'));
      await settle(find.byType(SimpleDialog));
      await settle(find.text('My take'));
      await t.tap(find.descendant(of: find.byType(SimpleDialog), matching: find.text('My take')));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Voice'), findsWidgets);
      expect(find.text('Voice 2'), findsNothing);
      await leave(t);
    });

    testWidgets('a line typed on to words later is on the clip (a tick, in its label) and is edited in More lines', (t) async {
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(
            g: _Guide(),
            source: null,
            doc: TimelineDoc.parse(
              '{"events":[{"t":0,"type":"picture","source":{"kind":"color","rgb":255},"transition":{"effect":"cut","s":0}},'
              '{"t":1,"type":"words","layer":0,"text":"UNIT 3928 ONLINE.","fade":0},'
              '{"t":2.5,"type":"words_append","layer":0,"text":"GOOD EVENING.","pause":0,"newline":true},'
              '{"t":8,"type":"words_clear","fade":0},{"t":10,"type":"end"}]}',
            ),
          ),
        ),
      );
      await t.pump();
      // the bar says all of its lines, and has a tick for the second
      final bar = find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').contains('UNIT 3928 ONLINE. / GOOD EVENING.'));
      expect(bar, findsOneWidget);
      expect(find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').contains('More words: "GOOD EVENING."')), findsOneWidget);
      // select the clip: its words panel has the first line, and a panel for the rest
      await t.tap(bar);
      await t.pump();
      expect(find.text('UNIT 3928 ONLINE.'), findsWidgets);
      expect(find.text('More lines (1)'), findsOneWidget);
      await t.tap(find.text('More lines (1)'));
      await t.pump();
      expect(find.text('GOOD EVENING.'), findsOneWidget);
      expect(find.textContaining('At 1.5 s into the clip'), findsOneWidget);
      // add another, and take it off again
      await t.tap(find.text('Add a line'));
      await t.pump();
      expect(find.text('More lines (2)'), findsOneWidget);
      await t.tap(find.byTooltip('Remove this line').last);
      await t.pump();
      expect(find.text('More lines (1)'), findsOneWidget);
      await leave(t);
    });

    testWidgets('leaving after a change asks whether to save, and Keep editing stays', (t) async {
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(c).push(
                  MaterialPageRoute<void>(
                    builder: (_) => TimelineEditorPage(g: _Guide(), source: null, doc: TimelineDoc.parse(events)),
                  ),
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      await t.drag(wordsBar(), const Offset(80, 0));
      await t.pump();
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      expect(find.text('Save your changes?'), findsOneWidget);
      expect(find.text('Save…'), findsOneWidget);
      // keep editing stays; leaving without saving goes
      await t.tap(find.text('Keep editing'));
      await t.pumpAndSettle();
      expect(find.byType(TimelineEditorPage), findsOneWidget);
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      await t.tap(find.text('Leave without saving'));
      await t.pumpAndSettle();
      expect(find.byType(TimelineEditorPage), findsNothing);
    });

    testWidgets('dragging a clip moves it, one step to undo, and the keys delete and undo', (t) async {
      await open(t);
      final words = wordsBar();
      final before = t.getTopLeft(words).dx;
      await t.drag(words, const Offset(80, 0)); // 40 px a second: 2 s
      await t.pump();
      expect(t.getTopLeft(words).dx - before, closeTo(80, 1.5));
      await t.tap(words);
      await t.pump();
      expect(find.text('What to show'), findsOneWidget); // a words clip opens on its words
      await t.tap(find.text('Timing'));
      await t.pump();
      expect(find.text('Start (seconds)'), findsOneWidget);
      // one undo puts it back
      await t.tap(find.byTooltip('Undo'));
      await t.pump();
      expect(t.getTopLeft(words).dx, closeTo(before, 0.5));
      // Delete takes the selected clip away; nothing is selected after an undo, so select it first
      await t.tap(words);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pump();
      expect(words, findsNothing);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(words, findsOneWidget);
      await leave(t);
    });

    testWidgets('the edge of a clip changes its length, and space plays', (t) async {
      await open(t);
      final words = wordsBar();
      final bar = find.ancestor(of: words, matching: find.byType(Container)).first;
      final w = t.getSize(bar).width; // 4 s
      expect(w, closeTo(160, 1));
      await t.tap(words);
      await t.pump();
      final right = t.getTopRight(bar);
      await t.dragFrom(right - const Offset(3, -15), const Offset(40, 0)); // an edge, 1 s longer
      await t.pump();
      expect(t.getSize(find.ancestor(of: words, matching: find.byType(Container)).first).width, closeTo(200, 2));
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pump();
      expect(find.byIcon(Icons.pause), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pump();
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      await leave(t);
    });

    testWidgets('S cuts the selected clip at the playhead in two', (t) async {
      await open(t);
      await t.tap(wordsBar());
      await t.pump();
      await t.tapAt(t.getTopLeft(find.byType(TimelineView)) + const Offset(timelineLabelWidth + 4 * 40, 10)); // 4 s
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.keyS);
      await t.pump();
      expect(wordsBar(), findsNWidgets(2));
      await leave(t);
    });

    Future<void> openPictures(WidgetTester t, String effect) async {
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(
            g: _Guide(),
            source: null,
            doc: TimelineDoc.parse(
              '{"events":[{"t":0,"type":"picture","source":{"kind":"color","rgb":255},"transition":{"effect":"cut","s":0}},'
              '{"t":5,"type":"picture","source":{"kind":"color","rgb":65280},"transition":{"effect":"$effect","s":${effect == 'cut' ? 0 : 2}}},'
              '{"t":10,"type":"end"}]}',
            ),
          ),
        ),
      );
      await t.pump();
    }

    Finder transition() =>
        find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith(RegExp('Dissolve|Fade')));

    testWidgets('an overlap of two pictures is a transition you can click, change and remove', (t) async {
      await openPictures(t, 'dissolve');
      expect(transition(), findsOneWidget);
      expect(t.getSize(transition()).width, closeTo(80, 1)); // 2 s at 40 px
      await t.tap(transition());
      await t.pump();
      expect(find.text('Remove the transition'), findsOneWidget);
      expect(find.text('Lasts (seconds)'), findsOneWidget);
      await t.tap(find.text('Remove the transition'));
      await t.pump();
      expect(transition(), findsNothing);
      await leave(t);
    });

    testWidgets('pushing one picture into the next makes a transition, with undo', (t) async {
      await openPictures(t, 'cut');
      expect(transition(), findsNothing);
      // the second picture is the one starting at 5 s; take it by its body and push it 1 s back into the first
      final second = find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith('0:05.0'));
      expect(second, findsOneWidget);
      await t.drag(second, const Offset(-40, 0));
      await t.pump();
      expect(transition(), findsOneWidget);
      expect(t.getSize(transition()).width, closeTo(40, 1));
      await t.tap(find.byTooltip('Undo'));
      await t.pump();
      expect(transition(), findsNothing);
      await leave(t);
    });

    testWidgets('a cue dragged from the Cues list lands on a track at the time it was dropped', (t) async {
      await open(t);
      await t.tap(find.text('Cues'));
      await t.pump();
      expect(wordsBar(), findsOneWidget); // the recording's own words
      final words = await revealCue(t, 'Words'); // (the list's, not the track's name)
      final g = await t.startGesture(t.getCenter(words));
      await g.moveBy(const Offset(30, 0));
      await g.moveBy(const Offset(30, 0));
      // over the words track (the third row) at 8 s: a left edge of 8 * 40 px
      final lane = t.getTopLeft(find.byType(TimelineView)) + const Offset(timelineLabelWidth, 0);
      await g.moveTo(lane + const Offset(8 * 40, timelineRulerHeight + 1 * timelineRowHeight + 18));
      await t.pump();
      await g.up();
      await t.pump();
      final added = find.byWidgetPredicate(
        (w) => w is Tooltip && (w.message ?? '').contains('New words') && (w.message ?? '').startsWith('0:08'),
      );
      expect(added, findsOneWidget);
      // the same row as the recording's own words, which are 2 to 6 s: they don't overlap
      expect(
        t.getTopLeft(added).dy,
        closeTo(
          t.getTopLeft(find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').contains('Breathe'))).dy,
          1,
        ),
      );
      await leave(t);
    });

    testWidgets('a file picked in the media panel takes over the preview, and Timeline brings the timeline back', (
      t,
    ) async {
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final dir = Directory.systemTemp.createTempSync('source');
      addTearDown(() => dir.deleteSync(recursive: true));
      final png = File('${dir.path}/p.png')
        ..writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
          ),
        );
      final media = await t.runAsync(() => EditedMedia.fromFile('media/p.png', png.path));
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(g: _Guide(), source: null, doc: TimelineDoc.parse(events), initialFiles: [media!]),
        ),
      );
      await t.pump();
      expect(find.byType(SourceView), findsNothing);
      await t.tap(find.text('p.png'));
      await t.pump();
      expect(find.byType(SourceView), findsOneWidget);
      expect(find.text('Source: p.png'), findsOneWidget);
      expect(find.textContaining('Add at 0:0'), findsOneWidget);
      // Add it from the monitor: a picture clip at the playhead
      await t.tap(find.textContaining('Add at 0:0'));
      await t.pump();
      expect(
        find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').contains('Picture media/p.png')),
        findsOneWidget,
      );
      await t.tap(find.text('Timeline'));
      await t.pump();
      expect(find.byType(SourceView), findsNothing);
      await leave(t);
    });

    testWidgets('a clip put past the end carries the recording on', (t) async {
      await open(t);
      expect(find.text('0:10.0 long'), findsOneWidget);
      // the playhead to 12 s, then a Words cue at it: 4 s long
      await t.tapAt(t.getTopLeft(find.byType(TimelineView)) + const Offset(timelineLabelWidth + 12 * 40, 10));
      await t.pump();
      await t.tap(find.text('Cues'));
      await t.pump();
      final words = await revealCue(t, 'Words');
      await t.tap(words);
      await t.pump();
      expect(find.text('0:16.0 long'), findsOneWidget);
      // and it plays to there
      await t.tap(find.byTooltip('Undo'));
      await t.pump();
      expect(find.text('0:10.0 long'), findsOneWidget);
      await leave(t);
    });

    testWidgets('the progress bar seeks, and a time can be typed in', (t) async {
      await open(t);
      final bar = find.byType(Slider);
      expect(bar, findsWidgets);
      await t.tap(find.text('0:00.0').first); // the time: click to type
      await t.pump();
      await t.enterText(find.descendant(of: find.byType(TimeField), matching: find.byType(TextField)), '0:04.5');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(find.text('0:04.5'), findsWidgets);
      // the slider is at 4.5 of 10
      final slider = t.widget<Slider>(find.descendant(of: find.byType(MarkedSlider), matching: find.byType(Slider)));
      expect(slider.value, closeTo(4.5, 0.01));
      expect(slider.max, 10);
      await leave(t);
    });

    testWidgets('a clip can be flipped to its source, the marks changed with [ and ], and put back on the clip', (
      t,
    ) async {
      VideoPane.enabled = false; // there is no video library in a test
      addTearDown(() => VideoPane.enabled = true);
      final dir = Directory.systemTemp.createTempSync('marks');
      addTearDown(() => dir.deleteSync(recursive: true));
      final v = '${dir.path}/v.mp4';
      final made = await t.runAsync(
        () => Process.run('ffmpeg', [
          '-v',
          'error',
          '-y',
          '-f',
          'lavfi',
          '-i',
          'testsrc=d=8:s=64x36:r=10',
          '-pix_fmt',
          'yuv420p',
          v,
        ]),
      );
      if (made == null || made.exitCode != 0) return;
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final media = await t.runAsync(() => EditedMedia.fromFile('media/v.mp4', v));
      final probe = MediaProbe();
      await t.runAsync(() => probe.info('media/v.mp4', v)); // known already: the real clock is not the test's
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(
            g: _Guide(),
            source: null,
            doc: TimelineDoc.parse(events),
            initialFiles: [media!],
            probe: probe,
          ),
        ),
      );
      await t.pump();
      Future<void> typeTime(String text) async {
        await t.tap(find.byTooltip('Click to type a time'));
        await t.pump();
        await t.enterText(find.descendant(of: find.byType(TimeField), matching: find.byType(TextField)), text);
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pump();
      }

      await t.tap(find.text('v.mp4'));
      await t.pump();
      expect(find.byType(SourceView), findsOneWidget);
      expect(find.textContaining('/ 0:08'), findsOneWidget); // the whole file, not a segment
      await typeTime('0:02');
      // a frame of this 10-a-second video is a tenth of a second
      await t.tap(find.byTooltip('Forward one frame (.)'));
      await t.pump();
      expect(find.text('0:02.1'), findsOneWidget);
      await t.tap(find.byTooltip('Back one frame (,)'));
      await t.pump();
      expect(find.text('0:02.0'), findsWidgets);
      await t.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      await typeTime('0:05');
      await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await t.pump();
      expect(find.text('Marked: 0:02.0 for 0:03.0'), findsOneWidget);
      // add the marked part at the playhead (0): a video clip 3 s long
      await t.tap(find.textContaining('Add at 0:0'));
      await t.pump();
      final clip = find.byWidgetPredicate(
        (w) => w is Tooltip && (w.message ?? '').startsWith('0:00.0 for 0:03.0') && (w.message ?? '').contains('Video'),
      );
      expect(clip, findsOneWidget);
      // back to the timeline, select the clip, flip to its source: all of the file, the clip's part marked
      await t.tap(find.text('Timeline'));
      await t.pump();
      await t.tap(clip);
      await t.pump();
      await t.tap(find.text('Source'));
      await t.pump();
      expect(find.byType(SourceView), findsOneWidget);
      expect(find.text('Marked: 0:02.0 for 0:03.0'), findsOneWidget);
      expect(find.textContaining('/ 0:08'), findsOneWidget);
      // move the out mark to 7 and use that part in the clip
      await typeTime('0:07');
      await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await t.pump();
      expect(find.text('Marked: 0:02.0 for 0:05.0'), findsOneWidget);
      await t.tap(find.text('Use this part in the clip'));
      await t.pump();
      await t.tap(find.text('Timeline'));
      await t.pump();
      expect(
        find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith('0:00.0 for 0:05.0')),
        findsOneWidget,
      );
      await leave(t);
    });

    testWidgets('clicking another clip while looking at a clip\'s source moves the source to it', (t) async {
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final dir = Directory.systemTemp.createTempSync('follow');
      addTearDown(() => dir.deleteSync(recursive: true));
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      final files = <EditedMedia>[];
      for (final n in ['a', 'b']) {
        final f = File('${dir.path}/$n.png')..writeAsBytesSync(bytes);
        files.add((await t.runAsync(() => EditedMedia.fromFile('media/$n.png', f.path)))!);
      }
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(
            g: _Guide(),
            source: null,
            initialFiles: files,
            doc: TimelineDoc.parse(
              '{"events":[{"t":0,"type":"picture","source":{"kind":"image","file":"media/a.png","layout":"mono"},"transition":{"effect":"cut","s":0}},'
              '{"t":3,"type":"words","layer":0,"text":"No file here","fade":0},'
              '{"t":6,"type":"picture","source":{"kind":"image","file":"media/b.png","layout":"mono"},"transition":{"effect":"cut","s":0}},'
              '{"t":10,"type":"end"}]}',
            ),
          ),
        ),
      );
      await t.pump();
      Finder clipAt(String start) => find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith(start));
      await t.tap(clipAt('0:00.0'));
      await t.pump();
      await t.tap(find.text('Source'));
      await t.pump();
      expect(find.text('Source: a.png'), findsOneWidget);
      await t.tap(clipAt('0:06.0'));
      await t.pump();
      expect(find.text('Source: b.png'), findsOneWidget);
      // a clip with no file leaves the source where it was
      await t.tap(clipAt('0:03.0'));
      await t.pump();
      expect(find.text('Source: b.png'), findsOneWidget);
      await leave(t);
    });

    testWidgets('the transport is centred under the preview, and the time is off to the side', (t) async {
      await open(t);
      final preview = t.getRect(find.byType(SegmentedButton<bool>).last);
      final play = t.getCenter(find.byIcon(Icons.play_arrow));
      expect(play.dx, closeTo(preview.center.dx, 1));
      expect(t.getCenter(find.byType(TimeField)).dx, lessThan(preview.left + preview.width / 3));
      await leave(t);
    });

    // three clips on separate tracks: a picture, and two words one after the other
    Future<void> openThree(WidgetTester t) async {
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(
            g: _Guide(),
            source: null,
            doc: TimelineDoc.parse(
              '{"events":[{"t":0,"type":"picture","source":{"kind":"color","rgb":255},"transition":{"effect":"cut","s":0}},'
              '{"t":2,"type":"words","layer":0,"text":"One","fade":1,"size":0.12},{"t":4,"type":"words_clear","fade":0},'
              '{"t":6,"type":"words","layer":0,"text":"Two","fade":1},{"t":8,"type":"words_clear","fade":0},'
              '{"t":10,"type":"end"}]}',
            ),
          ),
        ),
      );
      await t.pump();
    }

    Finder wordsClip(String text) =>
        find.byWidgetPredicate((w) => w is Text && w.data == 'Words: "$text"' && w.style?.fontSize == 11);

    testWidgets('Shift-click adds to the selection, and Delete takes them all away; one undo brings them back', (
      t,
    ) async {
      await openThree(t);
      await t.tap(wordsClip('One'));
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.tap(wordsClip('Two'));
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
      expect(find.text('2 clips selected'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pump();
      expect(wordsClip('One'), findsNothing);
      expect(wordsClip('Two'), findsNothing);
      await t.tap(find.byTooltip('Undo'));
      await t.pump();
      expect(wordsClip('One'), findsOneWidget);
      expect(wordsClip('Two'), findsOneWidget);
      await leave(t);
    });

    testWidgets('a box drawn on empty space picks the clips it touches, and they move together', (t) async {
      await openThree(t);
      final view = t.getTopLeft(find.byType(TimelineView));
      final lane = view + const Offset(timelineLabelWidth, 0);
      // from below-left of the first words clip (2 s) to the right of the second (8 s), across the words row (row 2)
      final y = timelineRulerHeight + 1 * timelineRowHeight;
      final g = await t.startGesture(lane + Offset(1.5 * 40, y + 38));
      await g.moveBy(const Offset(30, -10));
      await g.moveTo(lane + Offset(8.5 * 40, y + 4));
      await g.up();
      await t.pump();
      expect(find.text('2 clips selected'), findsOneWidget);
      final before = [t.getTopLeft(wordsClip('One')).dx, t.getTopLeft(wordsClip('Two')).dx];
      await t.drag(wordsClip('One'), const Offset(80, 0)); // 2 s
      await t.pump();
      expect(t.getTopLeft(wordsClip('One')).dx - before[0], closeTo(80, 2));
      expect(t.getTopLeft(wordsClip('Two')).dx - before[1], closeTo(80, 2));
      await leave(t);
    });

    testWidgets('M puts a marker at the playhead and again takes it away; Ctrl+D duplicates', (t) async {
      await openThree(t);
      Finder marker() => find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith('Marker at'));
      await t.tapAt(t.getTopLeft(find.byType(TimelineView)) + const Offset(timelineLabelWidth + 5 * 40, 10));
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await t.pump();
      expect(marker(), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await t.pump();
      expect(marker(), findsNothing);
      await t.tap(wordsClip('One'));
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyD);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(wordsClip('One'), findsNWidgets(2));
      await leave(t);
    });

    testWidgets('a words clip has real controls, and dragging a slider is one step to undo', (t) async {
      await openThree(t);
      await t.tap(wordsClip('One'));
      await t.pump();
      expect(find.text('What to show'), findsOneWidget);
      await t.tap(find.text('Look'));
      await t.pump();
      expect(find.text('Font'), findsOneWidget);
      expect(find.text('Size'), findsOneWidget);
      expect(find.text('12 %'), findsOneWidget);
      final size = find.byWidgetPredicate((w) => w is Slider && w.min == 0.02 && w.max == 0.4);
      await t.ensureVisible(size); // the inspector scrolls
      await t.pump();
      await t.drag(size, const Offset(60, 0));
      await t.pump();
      expect(find.text('12 %'), findsNothing);
      await t.tap(find.byTooltip('Undo')); // the whole drag is one step
      await t.pump();
      await t.tap(wordsClip('One')); // undo lets go of the selection
      await t.pump();
      await t.scrollUntilVisible(
        size,
        100,
        scrollable: find.descendant(of: find.byType(Inspector), matching: find.byType(Scrollable)).first,
      );
      expect(t.widget<Slider>(size).value, closeTo(0.12, 1e-6));
      await leave(t);
    });

    testWidgets('a setting has a list to choose it from and a slider for its value', (t) async {
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(
            g: _Guide(),
            source: null,
            doc: TimelineDoc.parse(
              '{"events":[{"t":1,"type":"ramp","path":"spiral.amount","to":0.5,"s":3},{"t":10,"type":"end"}]}',
            ),
          ),
        ),
      );
      await t.pump();
      await t.tap(
        find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').startsWith('spiral.amount to') && w.style?.fontSize == 11,
        ),
      );
      await t.pump();
      expect(find.text('Setting'), findsNWidgets(2)); // the panel's name, and the list's
      expect(find.text('Goes to'), findsOneWidget);
      expect(find.text('0.50'), findsOneWidget);
      await leave(t);
    });

    testWidgets('the transport steps one frame at a time, by the keys too, and stays on the frames', (t) async {
      await open(t);
      double at() =>
          t.widget<Slider>(find.descendant(of: find.byType(MarkedSlider), matching: find.byType(Slider))).value;
      await t.tap(find.byTooltip('Forward one frame (.)'));
      await t.pump();
      expect(at(), closeTo(1 / 30, 1e-6)); // nothing with a frame rate is showing: thirty a second
      await t.sendKeyEvent(LogicalKeyboardKey.period);
      await t.pump();
      expect(at(), closeTo(2 / 30, 1e-6));
      await t.sendKeyEvent(LogicalKeyboardKey.comma);
      await t.pump();
      await t.tap(find.byTooltip('Back one frame (,)'));
      await t.pump();
      expect(at(), 0); // and not before the start
      await leave(t);
    });

    testWidgets('an effect is dropped from the Cues list onto the effects track and has settings of its own', (
      t,
    ) async {
      await open(t);
      await t.tap(find.text('Cues'));
      await t.pump();
      final spiral = find.widgetWithText(ListTile, 'Spiral');
      final g = await t.startGesture(t.getCenter(spiral));
      await g.moveBy(const Offset(30, 0));
      await g.moveBy(const Offset(30, 0));
      // the Effects track is the third row (picture, words, effects)
      final lane = t.getTopLeft(find.byType(TimelineView)) + const Offset(timelineLabelWidth, 0);
      await g.moveTo(lane + const Offset(3 * 40, timelineRulerHeight + 2 * timelineRowHeight + 18));
      await t.pump();
      await g.up();
      await t.pump();
      final clip = find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').contains('Spiral (60 %)'));
      expect(clip, findsOneWidget);
      expect(find.text('Effects'), findsWidgets); // the track's name
      await t.tap(clip);
      await t.pump();
      expect(find.text('Strength'), findsOneWidget);
      expect(find.text('Speed'), findsOneWidget);
      await t.tap(find.text('Timing'));
      await t.pump();
      expect(find.text('Fades in over'), findsOneWidget);
      expect(find.text('Fades out over'), findsOneWidget);
      await leave(t);
    });

    testWidgets('words have a panel for each part of how they look, and terminal text is one button', (t) async {
      await openThree(t);
      await t.tap(wordsClip('One'));
      await t.pump();
      for (final panel in ['Text', 'Look', 'Position', 'Motion', 'Effects', 'Typing', 'Timing']) {
        expect(find.widgetWithText(ChoiceChip, panel), findsOneWidget, reason: panel);
      }
      await t.tap(find.text('Make it terminal text'));
      await t.pump();
      await t.tap(find.widgetWithText(ChoiceChip, 'Typing'));
      await t.pump();
      expect(t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Blinking cursor')).value, isTrue);
      expect(
        t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Types itself out, letter by letter')).value,
        isTrue,
      );
      expect(find.widgetWithText(ChoiceChip, 'Data tick'), findsOneWidget); // and it types with a sound
      expect(t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Data tick')).selected, isTrue);
      await t.tap(find.widgetWithText(ChoiceChip, 'Effects'));
      await t.pump();
      expect(
        t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Terminal glow (glow and scanlines)')).value,
        isTrue,
      );
      expect(find.text('Distortion'), findsOneWidget);
      await leave(t);
    });

    testWidgets('a toys clip fades in as well as out', (t) async {
      await open(t);
      await t.tap(find.text('Cues'));
      await t.pump();
      await t.tap(await revealCue(t, 'Toys: levels'));
      await t.pump();
      await t.tap(find.widgetWithText(ChoiceChip, 'Timing'));
      await t.pump();
      expect(find.textContaining('Fades in over'), findsOneWidget);
      expect(find.textContaining('Fades out over'), findsOneWidget);
      await leave(t);
    });

    testWidgets('the source plays a sound as loud as the timeline will, and says the preview is an approximation', (
      t,
    ) async {
      VideoPane.enabled = false; // there is no player library in a test
      addTearDown(() => VideoPane.enabled = true);
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final dir = Directory.systemTemp.createTempSync('gain');
      addTearDown(() => dir.deleteSync(recursive: true));
      final wav = File('${dir.path}/m.wav')..writeAsBytesSync(wavOf(Int16List(24000), synthRate));
      final media = await t.runAsync(() => EditedMedia.fromFile('media/m.wav', wav.path));
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(
            g: _Guide(),
            source: null,
            initialFiles: [media!],
            doc: TimelineDoc.parse(
              '{"events":[{"t":0,"type":"audio","track":"music","file":"media/m.wav","from_s":0,"gain":0.3,"fade_s":0},{"t":10,"type":"end"}]}',
            ),
          ),
        ),
      );
      await t.pump();
      expect(find.textContaining('approximation'), findsOneWidget);
      double volume() => t.widget<SourceView>(find.byType(SourceView)).volume;
      // from the media panel: what a sound is given when it is put on the timeline
      await t.tap(find.text('m.wav'));
      await t.pump();
      expect(volume(), 0.5);
      expect(find.textContaining('approximation'), findsOneWidget);
      // from the clip: as loud as the clip plays it
      await t.tap(find.text('Timeline'));
      await t.pump();
      await t.tap(find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith('0:00.0')));
      await t.pump();
      await t.tap(find.text('Source'));
      await t.pump();
      expect(volume(), closeTo(0.3, 1e-9));
      await leave(t);
    });

    testWidgets('a colour picture has a colour picker in the inspector, and its bar is that colour', (t) async {
      await open(t); // the recording starts on a blue picture
      Finder bar(int rgb) => find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            ((w.decoration as BoxDecoration).color?.toARGB32() ?? 0) & 0xFFFFFF ==
                rgb && // (the bar is a little see-through)
            (w.decoration as BoxDecoration).borderRadius != null,
      );
      expect(bar(0x0000FF), findsWidgets);
      await t.tap(find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith('0:00.0')));
      await t.pump();
      // the swatch opens the Guide's colour picker
      await t.tap(
        find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).color == const Color(0xFF0000FF) &&
              w.constraints?.maxWidth == 72,
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await t.enterText(
        find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)).first,
        'ff0000',
      );
      await t.pump();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect(bar(0xFF0000), findsWidgets);
      await t.tap(find.byTooltip('Undo'));
      await t.pump();
      expect(bar(0x0000FF), findsWidgets);
      await leave(t);
    });

    testWidgets('playing a recording with binaural beats and typing sounds hands both to the sound players', (t) async {
      VideoPane.enabled = false; // there is no player library in a test
      addTearDown(() => VideoPane.enabled = true);
      await t.binding.setSurfaceSize(const Size(1500, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final c = ClipDoc.fromTimeline(
        TimelineDoc.parse(
          '{"events":[{"t":0,"type":"picture","source":{"kind":"black"},"transition":{"effect":"cut","s":0}},'
          '{"t":1,"type":"words","layer":0,"text":"Hello there","fade":0,"typing":true,"type_speed":10,"type_sound":"blip"},'
          '{"t":20,"type":"end"}]}',
        ),
      );
      c.clips.add(
        Clip(ClipKind.effect, c.tracksOf(ClipKind.effect).first, 2, 10, {
          'type': 'effect',
          'effect': 'beats',
          'params': effectDef('beats')!.starts,
        }),
      );
      await t.pumpWidget(
        MaterialApp(
          home: TimelineEditorPage(g: _Guide(), source: null, doc: c.toTimeline()),
        ),
      );
      await t.pump();
      Set<String> ids() => t.widget<SoundBank>(find.byType(SoundBank)).sounds.map((s) => s.id).toSet();
      expect(ids(), isEmpty); // nothing plays until the timeline does
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      // they are made on another isolate, on the real clock: give them time, a little at a time
      for (var i = 0; i < 40 && ids().length < 2; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await t.pump(const Duration(milliseconds: 40));
      }
      expect(ids(), {'synth:beats', 'synth:typing'});
      // and not when the sound is switched off in the preview
      await t.tap(find.byTooltip('Sound on in the preview'));
      await t.pump();
      expect(ids(), isEmpty);
      await t.sendKeyEvent(LogicalKeyboardKey.space); // pause
      await t.pump();
      await leave(t);
    });
  });
}
