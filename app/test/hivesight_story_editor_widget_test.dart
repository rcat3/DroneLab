import 'package:dronelab/comm/comm_controller.dart';
import 'package:dronelab/comm/hivesight_guide.dart';
import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_story_edit.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/ui/guide/story_editor.dart';
import 'package:dronelab/ui/guide/timeline_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Comm extends Fake implements CommController {
  @override
  Identity? get identity => null;
}

class _Guide extends Fake implements HiveSightGuide {
  @override
  CommController get comm => _Comm();
}

TimelineDoc scene(double length, [List<Map<String, dynamic>> more = const []]) => TimelineDoc({}, [
  {'t': 0.0, 'type': 'words', 'text': 'x'},
  ...more,
  {'t': length, 'type': 'end'},
]);

StoryAction go(String s, {Object? at}) => StoryAction('goto', scene: s, at: at);

StoryDraft sample() {
  final d = StoryDraft('intro', {'score': 0}, {});
  d.addScene(
    id: 'intro',
    doc: scene(4, [
      StoryDraft.setVarCue(1, 'score', add: 2),
      StoryDraft.choiceCue(3, go('plain'), options: [('toy_count >= 2 and score > 1', go('toys'))]),
    ]),
  );
  d.addScene(id: 'toys', doc: scene(5, [StoryDraft.markerCue(2, 'peak')]), next: go('finish', at: 'low'));
  d.addScene(id: 'plain', doc: scene(3), next: go('finish'));
  d.addScene(id: 'finish', doc: scene(2, [StoryDraft.markerCue(1, 'low')]), next: const StoryAction('end', name: 'done'));
  return d;
}

void main() {
  Future<void> open(WidgetTester t, StoryDraft d) async {
    await t.binding.setSurfaceSize(const Size(1500, 950));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(home: StoryEditorPage(g: _Guide(), source: null, draft: d, files: const [])));
    await t.pump();
  }

  /// A click on a scene: it is chosen once the double-click time has passed.
  Future<void> pick(WidgetTester t, String id) async {
    await t.tap(find.text(id).first);
    await t.pump(const Duration(milliseconds: 400));
  }

  testWidgets('the map shows every scene, its arrows and that nothing is wrong', (t) async {
    await open(t, sample());
    for (final id in ['intro', 'toys', 'plain', 'finish']) {
      expect(find.text(id), findsWidgets);
    }
    expect(find.text('No problems'), findsOneWidget);
    expect(find.text('The End: done'), findsNWidgets(2)); // the pill on the map, and the story panel's list of Ends
    expect(find.text('otherwise'), findsOneWidget);
    expect(find.textContaining('toy_count >= 2'), findsWidgets);
  });

  testWidgets('the story panel lists the Ends, explores every path and lights a route', (t) async {
    await open(t, sample());
    expect(find.text('Ends'), findsOneWidget);
    expect(find.text('from finish (at the end)'), findsOneWidget);
    await t.tap(find.text('Explore every path'));
    await t.pump();
    // two toys and score 2: done is reached through the toys scene
    expect(find.text('Reached with the phone facts'), findsOneWidget);
    expect(find.textContaining('No path enters'), findsNothing);
    await t.tap(find.text('from finish (at the end)'));
    await t.pump();
    expect(find.textContaining('intro → toys (if toy_count >= 2 and score > 1)'), findsOneWidget);
    expect(find.textContaining('Needs: toy_count >= 2 and score > 1'), findsOneWidget);
    // the facts change under Simulate: what was found is forgotten
    await t.tap(find.text('Simulate'));
    await t.pump();
    await t.enterText(find.widgetWithText(TextField, 'toy_count'), '0');
    await t.pump();
    expect(find.text('Reached with the phone facts'), findsNothing);
    await t.tap(find.text('Explore every path'));
    await t.pump();
    expect(find.text('Reached with the phone facts'), findsOneWidget); // by plain, the default
    expect(find.textContaining('Only entered if the facts change: toys'), findsOneWidget);
  });

  testWidgets('choosing a scene shows it; a scene can be added, and a deleted one is an error', (t) async {
    final d = sample();
    await open(t, d);
    await pick(t, 'plain');
    expect(find.text('Scene plain'), findsOneWidget);
    expect(find.text('When it plays to its end'), findsOneWidget);
    await t.tap(find.widgetWithText(TextButton, 'Scene')); // the + Scene button
    await t.pump();
    expect(d.scenes.keys, contains('scene'));
    expect(find.text('Scene scene'), findsWidgets); // its heading, and the warning that nothing leads to it
    // delete "plain": the choice that defaults to it is now a mistake that blocks saving
    await pick(t, 'plain');
    await t.tap(find.text('Delete').first);
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(d.scenes.keys, isNot(contains('plain')));
    expect(find.textContaining('to put right before it can be saved'), findsOneWidget);
    // undo brings it back
    await t.tap(find.byTooltip('Undo (Ctrl+Z)'));
    await t.pump();
    expect(find.textContaining('to put right before it can be saved'), findsNothing);
  });

  testWidgets('a choice is edited in the inspector, with its condition checked as it is typed', (t) async {
    final d = sample();
    await open(t, d);
    await pick(t, 'intro');
    await t.tap(find.text('choice (1 option)'));
    await t.pumpAndSettle();
    expect(find.text('Otherwise (always needed)'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'toy_count >= 2 and score > 1'), 'toy_count >=');
    await t.pump();
    expect(find.textContaining('ends too soon'), findsWidgets); // the field and the banner
    expect(find.textContaining('to put right before it can be saved'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'toy_count >='), 'toy_count >= 1');
    await t.pump();
    expect(find.textContaining('to put right before it can be saved'), findsNothing);
    expect(d.review().errors, isEmpty);
    // an action of a choice can be to keep playing the scene as it is (not offered for a scene's own exit)
    // (the scene's own exit is the first of these, and doesn't offer it; the choice's \"otherwise\" is the last)
    await t.tap(find.text('Go to a scene').first);
    await t.pumpAndSettle();
    expect(find.text('Keep playing this scene'), findsNothing);
    await t.tapAt(const Offset(5, 5)); // closes the list
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Go to a scene').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Go to a scene').last);
    await t.pumpAndSettle();
    expect(find.text('Keep playing this scene'), findsWidgets);
    await t.tap(find.text('Keep playing this scene').last);
    await t.pumpAndSettle();
    final cue = d.scenes['intro']!.doc.events.firstWhere((e) => e['type'] == 'choice');
    expect(cue['default'], {'do': 'continue'}); // the last of them is the "otherwise"
    expect(d.review().errors, isEmpty);
  });

  testWidgets('simulating plays the story with the facts it is given', (t) async {
    await open(t, sample());
    await t.tap(find.text('Simulate'));
    await t.pumpAndSettle();
    await t.tap(find.text('Run to the end'));
    await t.pumpAndSettle();
    expect(find.textContaining('Reached the End "done"'), findsOneWidget);
    expect(find.textContaining('Go to toys'), findsOneWidget);
    expect(find.textContaining('Not visited: plain'), findsOneWidget);
    // with no toys the other way is taken
    await t.enterText(find.widgetWithText(TextField, 'toy_count'), '0');
    await t.pump();
    await t.tap(find.text('Run to the end'));
    await t.pumpAndSettle();
    expect(find.textContaining('Go to plain'), findsOneWidget);
    expect(find.textContaining('Not visited: toys'), findsOneWidget);
  });

  testWidgets('a scene opens in the timeline editor with story cues, and hands them back', (t) async {
    final d = sample();
    await t.binding.setSurfaceSize(const Size(1500, 950));
    addTearDown(() => t.binding.setSurfaceSize(null));
    SceneEdit? got;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async => got = await Navigator.of(c).push<SceneEdit>(
              MaterialPageRoute(
                builder: (_) => TimelineEditorPage(
                  g: _Guide(),
                  source: null,
                  doc: d.scenes['toys']!.doc.copy(),
                  scene: SceneEditing(d, 'toys'),
                ),
              ),
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    expect(find.text('Scene toys'), findsOneWidget);
    expect(find.text('Make interactive…'), findsNothing);
    expect(find.text('Save as…'), findsNothing);
    // the scene's marker is a flag on the ruler
    expect(find.byIcon(Icons.flag_outlined), findsWidgets);
    await t.tap(find.text('Story'));
    await t.pump();
    expect(find.text('marker peak'), findsOneWidget);
    await t.tap(find.text('Jump to another scene'));
    await t.pumpAndSettle();
    expect(find.text('Jump'), findsOneWidget); // its inspector
    expect(find.text('What happens'), findsOneWidget);
    await t.tap(find.text('Back to the story map'));
    await t.pumpAndSettle();
    expect(got, isNotNull);
    final types = got!.doc.events.map((e) => e['type']).toList();
    expect(types, containsAll(['marker', 'jump', 'end']));
    expect(got!.doc.onEnd, 'stop');
  });

  /// Opens the scene 'toys' (one marker, at 2 s) in the timeline editor; [got] has what it handed back.
  Future<SceneEdit? Function()> openToys(WidgetTester t) async {
    final d = sample();
    await t.binding.setSurfaceSize(const Size(1500, 950));
    addTearDown(() => t.binding.setSurfaceSize(null));
    SceneEdit? got;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async => got = await Navigator.of(c).push<SceneEdit>(
              MaterialPageRoute(
                builder: (_) => TimelineEditorPage(
                  g: _Guide(),
                  source: null,
                  doc: d.scenes['toys']!.doc.copy(),
                  scene: SceneEditing(d, 'toys'),
                ),
              ),
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    return () => got;
  }

  List<double> markersOf(SceneEdit? e) => [
    for (final x in e?.doc.events ?? const <Map<String, dynamic>>[])
      if (x['type'] == 'marker') TimelineDoc.timeOf(x),
  ]..sort();

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(k);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
  }

  Future<void> leave(WidgetTester t) async {
    await t.tap(find.text('Back to the story map'));
    await t.pumpAndSettle();
  }

  testWidgets('a story cue is dragged along the ruler in one step, and undone', (t) async {
    final got = await openToys(t);
    await t.drag(find.byIcon(Icons.flag_outlined).first, const Offset(80, 0));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Undo'));
    await t.pumpAndSettle();
    await leave(t);
    expect(markersOf(got()), [2.0]); // one undo put it back
    final again = await openToys(t);
    await t.drag(find.byIcon(Icons.flag_outlined).first, const Offset(80, 0));
    await t.pumpAndSettle();
    await leave(t);
    final m = markersOf(again()).single;
    expect(m, greaterThan(3.0));
    expect(m, lessThanOrEqualTo(5.0));
  });

  testWidgets('a story cue is copied and pasted at the playhead, and cut', (t) async {
    final got = await openToys(t);
    await t.tap(find.byIcon(Icons.flag_outlined).first);
    await t.pump();
    await ctrl(t, LogicalKeyboardKey.keyC);
    await ctrl(t, LogicalKeyboardKey.keyV);
    await ctrl(t, LogicalKeyboardKey.keyV);
    await leave(t);
    expect(markersOf(got()), [0.0, 0.0, 2.0]); // the playhead was at the start
    final cut = await openToys(t);
    await t.tap(find.byIcon(Icons.flag_outlined).first);
    await t.pump();
    await ctrl(t, LogicalKeyboardKey.keyX);
    await leave(t);
    expect(markersOf(cut()), isEmpty);
    // and what was cut comes back with paste, in another opening of the scene
    final other = await openToys(t);
    // right-clicking the flag: its menu has Paste
    await t.tap(find.byIcon(Icons.flag_outlined).first, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    expect(find.text('Cut (Ctrl+X)'), findsOneWidget);
    expect(find.text('Copy (Ctrl+C)'), findsOneWidget);
    await t.tap(find.text('Paste at the playhead (Ctrl+V)'));
    await t.pumpAndSettle();
    await leave(t);
    expect(markersOf(other()), [0.0, 2.0]);
    // and on empty space on the tracks, a menu with Paste alone
    final blank = await openToys(t);
    final flag = t.getCenter(find.byIcon(Icons.flag_outlined).first); // on the ruler, at 2 s
    await t.tapAt(flag + const Offset(320, 40), buttons: kSecondaryButton); // along the first track, past the clips
    await t.pumpAndSettle();
    expect(find.text('Paste at the playhead (Ctrl+V)'), findsOneWidget);
    expect(find.text('Cut (Ctrl+X)'), findsNothing);
    await t.tap(find.text('Paste at the playhead (Ctrl+V)'));
    await t.pumpAndSettle();
    await leave(t);
    expect(markersOf(blank()), [0.0, 2.0]);
    // Paste here puts it where the right click was (about 2 s along from the flag at 2 s, at 40 px a second)
    final here = await openToys(t);
    final at = t.getCenter(find.byIcon(Icons.flag_outlined).first);
    await t.tapAt(at + const Offset(80, 40), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    expect(find.text('Paste here'), findsOneWidget);
    await t.tap(find.text('Paste here'));
    await t.pumpAndSettle();
    await leave(t);
    final m = markersOf(here());
    expect(m.length, 2);
    expect(m.first, 2.0);
    expect(m.last, inInclusiveRange(3.5, 4.5));
  });
}
