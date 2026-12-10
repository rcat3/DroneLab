// The test story the Python tools make (tools/hivesight-sender/make_test_recordings.py, story-tour.hivesight) read back by the app:
// it must pass the app's checks, use every action and a transition of each kind, and play to each of its Ends.
//   STORY_FIXTURE=/path/to/story-tour.hivesight flutter test test/hivesight_story_fixture_test.dart
// Without STORY_FIXTURE it makes the file itself with python3 (and skips if it can't: python3 with `cryptography` is needed).
import 'dart:io';

import 'package:dronelab/comm/hivesight_recording.dart';
import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_story_explore.dart';
import 'package:dronelab/comm/hivesight_story_play.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('story-tour.hivesight passes the checks and plays to each End', () async {
    var path = Platform.environment['STORY_FIXTURE'];
    if (path == null) {
      final dir = Directory.systemTemp.createTempSync('story_fixture');
      final r = await Process.run('python3', ['../tools/hivesight-sender/make_test_recordings.py', dir.path]);
      if (r.exitCode != 0) {
        markTestSkipped('python3 could not make the fixture: ${r.stderr}');
        return;
      }
      path = '${dir.path}/story-tour.hivesight';
    }
    final rec = await Recording.open(path);
    final g = await rec.storyGraph();
    expect(g.validate(media: rec.mediaInfo.keys.toSet()), isEmpty, reason: 'no errors and no warnings');

    final kinds = <String>{};
    final seen = <String>{};
    for (final s in g.scenes.values) {
      for (final top in s.actions) {
        for (StoryAction? a = top; a != null; a = a.then) {
          kinds.add(a.kind);
          if (a.transition != null) seen.add('${a.kind}:${a.transition!.effect}');
        }
      }
    }
    expect(kinds, StoryAction.kinds.toSet());
    for (final k in ['goto', 'gosub', 'loop']) {
      for (final e in StoryTransition.effects) {
        // "scene" (the picture is left to the scene's own cue) is only used on a goto, as in story_test.py
        if (e == 'scene' && k != 'goto') continue;
        expect(seen, contains('$k:$e'));
      }
    }
    expect(g.ends, {'plain', 'with toys'});
    expect(g.hasEndlessLoop, isTrue);

    for (final c in [(0, 'plain'), (1, 'with toys')]) {
      final p = StoryPlayback(g, facts: {'toy_count': c.$1, 'battery': 80})..run();
      expect(p.endName, c.$2, reason: '${c.$1} toys');
    }
    final x = exploreStory(g, facts: {'toy_count': 0, 'battery': 80});
    expect(x.truncated, isFalse);
    expect(x.reached, g.scenes.keys.toSet(), reason: 'every scene has a way in');
    expect(x.end('plain'), isNotNull);
    expect(x.end('with toys'), isNotNull);
  });
}
