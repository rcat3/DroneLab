import 'package:dronelab/comm/comm_controller.dart';
import 'package:dronelab/comm/hivesight_guide.dart';
import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_story_edit.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/ui/guide/story_editor.dart';
import 'package:dronelab/ui/guide/timeline_editor.dart';
import 'package:flutter/material.dart';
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
    expect(find.text('The End: done'), findsOneWidget);
    expect(find.text('otherwise'), findsOneWidget);
    expect(find.textContaining('toy_count >= 2'), findsWidgets);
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
}
