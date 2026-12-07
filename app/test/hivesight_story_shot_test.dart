// Draws the story map to a PNG so its layout can be looked at:
//   STORY_SHOT=/path/to/folder flutter test test/hivesight_story_shot_test.dart
// Does nothing without STORY_SHOT (it needs the SDK's Roboto and Material icon fonts, found next to `flutter`).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dronelab/comm/comm_controller.dart';
import 'package:dronelab/comm/hivesight_guide.dart';
import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_story_edit.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/comm/hivesight_preview_state.dart';
import 'package:dronelab/ui/guide/story_editor.dart';
import 'package:dronelab/ui/guide/timeline_preview.dart';
import 'package:dronelab/ui/guide/timeline_editor.dart';
import 'package:dronelab/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

StoryAction go(String s, {Object? at, bool cut = false}) => StoryAction('goto', scene: s, at: at, cut: cut);

Future<void> loadFonts(String sdkFonts) async {
  Future<void> load(String family, List<String> files) async {
    final l = FontLoader(family);
    for (final f in files) {
      l.addFont(File('$sdkFonts/$f').readAsBytes().then((b) => ByteData.sublistView(b)));
    }
    await l.load();
  }

  await load('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']);
  await load('MaterialIcons', ['MaterialIcons-Regular.otf']);
}

void main() {
  final out = Platform.environment['STORY_SHOT'];
  testWidgets('story map picture', (t) async {
    await t.runAsync(() async {
      final flutterBin = (await Process.run('which', ['flutter'])).stdout.toString().trim();
      final bin = File(flutterBin).resolveSymbolicLinksSync().replaceAll(RegExp(r'/flutter$'), '');
      await loadFonts('$bin/cache/artifacts/material_fonts');
    });
    final d = StoryDraft('intro', {'score': 0}, {});
    d.addScene(
      id: 'intro',
      doc: scene(12, [
        StoryDraft.markerCue(2, 'start'),
        StoryDraft.setVarCue(4, 'score', add: 2),
        StoryDraft.choiceCue(10, go('plain'), options: [
          ('toy_count >= 2 and score > 1', go('toys')),
          ('battery < 20', const StoryAction('end', name: 'low battery')),
        ]),
      ]),
    );
    d.addScene(id: 'toys', doc: scene(25, [StoryDraft.markerCue(5, 'peak')]), next: go('finish', at: 'low'));
    d.addScene(id: 'plain', doc: scene(18), next: const StoryAction('loop', scene: 'plain', count: 3, then: StoryAction('goto', scene: 'finish', cut: true)));
    d.addScene(id: 'finish', doc: scene(9, [StoryDraft.markerCue(1, 'low')]), next: const StoryAction('end', name: 'done'));
    d.addScene(id: 'bonus', doc: scene(8));
    await t.binding.setSurfaceSize(const Size(1500, 950));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(theme: Kc.theme(), home: StoryEditorPage(g: _Guide(), source: null, draft: d, files: const [])),
      ),
    );
    await t.pump();
    // choose intro and open the choice, then simulate
    await t.tap(find.text('intro').first);
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.textContaining('choice ('));
    await t.pumpAndSettle();
    await t.tap(find.text('Simulate'));
    await t.pumpAndSettle();
    await t.tap(find.text('Run to the end'));
    await t.pumpAndSettle();
    await t.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$out/story-map.png').writeAsBytes(bytes.buffer.asUint8List());
    });
    // a scene in the timeline editor, with a story cue chosen
    final key2 = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key2,
        child: MaterialApp(
          theme: Kc.theme(),
          home: TimelineEditorPage(g: _Guide(), source: null, doc: d.scenes['intro']!.doc.copy(), scene: SceneEditing(d, 'intro')),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Story'));
    await t.pump();
    await t.tap(find.textContaining('choice ('));
    await t.pumpAndSettle();
    await t.runAsync(() async {
      final boundary = key2.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$out/scene-editor.png').writeAsBytes(bytes.buffer.asUint8List());
    });
    // an asked choice's form
    final d2 = StoryDraft('intro', {}, {});
    d2.addScene(
      id: 'intro',
      doc: scene(30, [
        StoryDraft.choiceCue(
          20,
          go('stay'),
          options: [('true', go('left')), ('toy_count >= 1', go('right'))],
          ask: {'window': 10, 'layout': 'row'},
        )..['options'][0].addAll({'label': 'Go left', 'icon': 'left'})..['options'][1].addAll({'label': 'Go right', 'icon': 'door'}),
      ]),
    );
    d2.addScene(id: 'left', doc: scene(10));
    d2.addScene(id: 'right', doc: scene(10));
    d2.addScene(id: 'stay', doc: scene(10));
    final key3 = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key3,
        child: MaterialApp(
          theme: Kc.theme(),
          home: TimelineEditorPage(g: _Guide(), source: null, doc: d2.scenes['intro']!.doc.copy(), scene: SceneEditing(d2, 'intro')),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Story'));
    await t.pump();
    await t.tap(find.textContaining('choice ('));
    await t.pumpAndSettle();
    await t.runAsync(() async {
      final boundary = key3.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$out/ask-form.png').writeAsBytes(bytes.buffer.asUint8List());
    });
    // the simulator, with the viewer's answer to the asked choice set
    final key4 = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key4,
        child: MaterialApp(theme: Kc.theme(), home: StoryEditorPage(g: _Guide(), source: null, draft: d2, files: const [])),
      ),
    );
    await t.pump();
    await t.tap(find.text('Simulate'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Picks the first'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Looks at "Go right"').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Run to the end'));
    await t.pumpAndSettle();
    await t.runAsync(() async {
      final boundary = key4.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$out/ask-sim.png').writeAsBytes(bytes.buffer.asUint8List());
    });
    // the asked options in the timeline preview
    final doc3 = d2.scenes['intro']!.doc;
    final key5 = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key5,
        child: MaterialApp(
          theme: Kc.theme(),
          home: Center(
            child: SizedBox(
              width: 640,
              height: 360,
              child: PreviewView(st: previewAt(doc3, 22), bytes: (_) async => Uint8List(0), asks: askingAt(doc3.events, 22, doc3.length)),
            ),
          ),
        ),
      ),
    );
    await t.pump();
    await t.runAsync(() async {
      final boundary = key5.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$out/ask-preview.png').writeAsBytes(bytes.buffer.asUint8List());
    });
    expect(askingAt(doc3.events, 19, doc3.length), isEmpty);
    expect(askingAt(doc3.events, 22, doc3.length), hasLength(1));
    expect(askingAt(doc3.events, 29.9, doc3.length), hasLength(1));
    expect(askingAt(doc3.events, 30, doc3.length), isEmpty, reason: 'the window (10 s from 20 s) ends with the scene');
  }, skip: out == null);
}
