import 'dart:convert';

import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_story_play.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> words(double t) => {'t': t, 'type': 'words', 'text': 'x'};

StoryGraph story(Map<String, Object?> scenes, {String entry = 'a', Map<String, Object?> vars = const {}}) {
  final files = <String, String>{};
  final g = <String, Object?>{};
  scenes.forEach((id, v) {
    final m = Map<String, Object?>.from(v as Map);
    final events = (m.remove('events') as List?) ?? [words(10)];
    files['$id.json'] = TimelineDoc({}, [for (final e in events) Map<String, dynamic>.from(e as Map)]).toText();
    g[id] = {'timeline': '$id.json', ...m};
  });
  return StoryGraph.parse(jsonEncode({'format': 1, 'entry': entry, 'vars': vars, 'scenes': g}), (f) => files[f]!);
}

List<String> trace(StoryPlayback p) => [for (final e in p.log) '${e.at.toStringAsFixed(1)} ${e.step}'];

void main() {
  test('scenes play one after another, a jump to a marker starts there', () {
    final g = story({
      'a': {
        'events': [words(4)],
        'next': {'do': 'goto', 'scene': 'b', 'at': 'drop'},
      },
      'b': {
        'events': [
          {'t': 3, 'type': 'marker', 'name': 'drop'},
          words(5),
        ],
        'next': {'do': 'end', 'name': 'done'},
      },
    });
    final p = StoryPlayback(g)..run();
    expect(trace(p), ['0.0 Go(a, 0.0, cut)', '4.0 Go(b, 3.0)', '6.0 Ended(done)']);
    expect(p.endName, 'done');
    expect(p.over, isTrue);
  });

  test('a jump to a place does not run the cues before it again', () {
    final g = story({
      'a': {
        'events': [words(1)],
        'next': {'do': 'goto', 'scene': 'b', 'at': 5},
      },
      'b': {
        'events': [
          {'t': 2, 'type': 'set_var', 'name': 'early', 'value': 1}, // before the place: state cues only are brought up
          {'t': 6, 'type': 'set_var', 'name': 'late', 'value': 1},
          words(8),
        ],
      },
    });
    final p = StoryPlayback(g)..run();
    expect(p.runner.vars.containsKey('early'), isFalse);
    expect(p.runner.vars['late'], 1);
  });

  test('a choice follows the facts, and the facts can be changed to test a path', () {
    StoryGraph g() => story({
      'a': {
        'events': [
          {
            't': 2,
            'type': 'choice',
            'options': [
              {'when': 'toy_count >= 1', 'do': {'do': 'goto', 'scene': 'toys'}},
            ],
            'default': {'do': 'goto', 'scene': 'plain'},
          },
        ],
      },
      'toys': {'next': {'do': 'end', 'name': 'with toys'}},
      'plain': {'next': {'do': 'end', 'name': 'plain'}},
    });
    expect((StoryPlayback(g())..run()).endName, 'plain');
    expect((StoryPlayback(g(), facts: {'toy_count': 2})..run()).endName, 'with toys');
    // overriding a variable the story set up
    final h = story({
      'a': {
        'events': [
          {
            't': 1,
            'type': 'choice',
            'options': [
              {'when': 'score > 3', 'do': {'do': 'end', 'name': 'high'}},
            ],
            'default': {'do': 'end', 'name': 'low'},
          },
        ],
      },
    }, vars: {'score': 0});
    expect((StoryPlayback(h)..run()).endName, 'low');
    expect((StoryPlayback(h, vars: {'score': 9})..run()).endName, 'high');
  });

  test('a loop goes round its count and then on; time adds up', () {
    final g = story({
      'a': {
        'events': [words(2)],
        'next': {'do': 'loop', 'count': 3, 'then': {'do': 'goto', 'scene': 'b'}},
      },
      'b': {
        'events': [words(1)],
        'next': {'do': 'end', 'name': 'x'},
      },
    });
    final p = StoryPlayback(g)..run();
    expect(trace(p), ['0.0 Go(a, 0.0, cut)', '2.0 Go(a, 0.0)', '4.0 Go(a, 0.0)', '6.0 Go(b, 0.0)', '7.0 Ended(x)']);
    expect(p.runner.visits['a'], 3);
  });

  test('a story that goes on for ever is cut off by the time limit, and one with no length by the step limit', () {
    final g = story({
      'a': {
        'events': [words(2)],
        'next': {'do': 'loop'},
      },
    });
    final p = StoryPlayback(g)..run(seconds: 9);
    expect(p.over, isFalse);
    expect(p.runner.visits['a'], 5);
    final z = story({
      'a': {
        'events': <Object?>[],
        'next': {'do': 'loop'},
      },
    });
    final q = StoryPlayback(z)..advance(1);
    expect(q.over, isTrue);
    expect(q.log.last.step, isA<Stopped>());
  });

  test('a call comes back to where it was made', () {
    final g = story({
      'a': {
        'events': [
          {'t': 3, 'type': 'jump', 'do': {'do': 'gosub', 'scene': 's'}},
          words(5),
        ],
        'next': {'do': 'end'},
      },
      's': {
        'events': [words(1)],
      },
    });
    final p = StoryPlayback(g)..run();
    expect(trace(p), ['0.0 Go(a, 0.0, cut)', '3.0 Go(s, 0.0)', '4.0 Go(a, 3.0)', '6.0 Ended(end)']);
  });

  group('keep playing', () {
    StoryGraph guarded() => story({
      'a': {
        'events': [
          words(1),
          {
            't': 2,
            'type': 'choice',
            'options': [
              {'when': 'toy_count == 0', 'do': {'do': 'continue'}},
            ],
            'default': {'do': 'goto', 'scene': 'b'},
          },
          {'t': 3, 'type': 'set_var', 'name': 'seen', 'value': 1},
          words(5),
        ],
        'next': {'do': 'end', 'name': 'plain'},
      },
      'b': {
        'events': [words(2)],
        'next': {'do': 'end', 'name': 'toys'},
      },
    });

    test('a choice option can leave the scene playing as it was', () {
      final p = StoryPlayback(guarded(), facts: {'toy_count': 0})..run();
      expect(trace(p), ['0.0 Go(a, 0.0, cut)', '5.0 Ended(plain)']);
      expect(p.notes.map((n) => n.text), contains('choice: took "toy_count == 0", kept playing'));
      // the cues after the choice still ran
      expect(p.runner.vars['seen'], 1);
    });

    test('and the default still takes the other way when it does not hold', () {
      final p = StoryPlayback(guarded(), facts: {'toy_count': 2})..run();
      expect(trace(p), ['0.0 Go(a, 0.0, cut)', '2.0 Go(b, 0.0)', '4.0 Ended(toys)']);
    });

    test('the default itself can be to keep playing', () {
      final g = story({
        'a': {
          'events': [
            words(1),
            {
              't': 2,
              'type': 'choice',
              'options': [
                {'when': 'toy_count > 1', 'do': {'do': 'goto', 'scene': 'b'}},
              ],
              'default': {'do': 'continue'},
            },
            words(4),
          ],
          'next': {'do': 'end', 'name': 'plain'},
        },
        'b': {
          'events': [words(2)],
          'next': {'do': 'end', 'name': 'toys'},
        },
      });
      expect(trace(StoryPlayback(g, facts: {'toy_count': 0})..run()), ['0.0 Go(a, 0.0, cut)', '4.0 Ended(plain)']);
      expect(trace(StoryPlayback(g, facts: {'toy_count': 3})..run()), ['0.0 Go(a, 0.0, cut)', '2.0 Go(b, 0.0)', '4.0 Ended(toys)']);
    });

    test('where nothing is left playing it waits, and the checks say so', () {
      final g = story({
        'a': {
          'events': [words(2)],
          'next': {'do': 'continue'},
        },
      });
      expect(g.validate().where((i) => i.error).map((i) => i.message), anyElement(contains('Keep playing')));
      final p = StoryPlayback(g)..run();
      expect(p.log.last.step, isA<Stopped>());
      final after = story({
        'a': {
          'events': [words(2)],
          'next': {
            'do': 'loop',
            'scene': 'a',
            'count': 2,
            'then': {'do': 'continue'},
          },
        },
      });
      expect(after.validate().where((i) => i.error).map((i) => i.message), anyElement(contains('Keep playing')));
      expect(StoryPlayback(after).run().last.step, isA<Stopped>());
    });

    test('in a choice it is fine, and survives a write and a read', () {
      final g = guarded();
      expect(g.validate().where((i) => i.error), isEmpty);
      final a = StoryAction.fromJson({'do': 'continue'});
      expect(a.toJson(), {'do': 'continue'});
    });
  });

  group('a choice put to the viewer', () {
    StoryGraph asked() => story({
      'a': {
        'events': [
          {
            't': 2,
            'type': 'choice',
            'ask': {'window': 4},
            'options': [
              {'when': 'true', 'label': 'Left', 'do': {'do': 'goto', 'scene': 'l'}},
              {'when': 'true', 'label': 'Right', 'do': {'do': 'goto', 'scene': 'r'}},
            ],
            'default': {'do': 'goto', 'scene': 'd'},
          },
          words(10),
        ],
      },
      'l': {},
      'r': {},
      'd': {},
    });

    test('the simulator picks the first option unless told what the viewer does', () {
      final p = StoryPlayback(asked())..run();
      expect(trace(p).take(2), ['0.0 Go(a, 0.0, cut)', '2.0 Go(l, 0.0)']);
      expect(p.notes.map((n) => n.text), contains('choice put to the viewer: picked "Left"'));
    });

    test('a viewer can pick another, or say nothing', () {
      final r = StoryPlayback(asked(), viewer: (a) => a.options.last.index)..run();
      expect(trace(r)[1], '2.0 Go(r, 0.0)');
      final n = StoryPlayback(asked(), viewer: (a) => null)..run();
      expect(trace(n)[1], '2.0 Go(d, 0.0)');
      expect(n.notes.map((x) => x.text), contains('choice put to the viewer: no answer, took the default'));
    });
  });
}
