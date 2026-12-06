import 'dart:convert';

import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_story_edit.dart';
import 'package:dronelab/comm/hivesight_story_explore.dart';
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

Map<String, dynamic> choice(double t, List<(String, Map<String, Object?>)> options, Map<String, Object?> otherwise) => {
  't': t,
  'type': 'choice',
  'options': [
    for (final o in options) {'when': o.$1, 'do': o.$2},
  ],
  'default': otherwise,
};

Map<String, Object?> go(String s, {Object? at}) => {'do': 'goto', 'scene': s, 'at': ?at};
Map<String, Object?> end(String n) => {'do': 'end', 'name': n};

void main() {
  // a fork: with two toys it goes to the cave and the End "Home"; otherwise to the gate and the End "Out"
  final fork = story({
    'a': {
      'events': [
        words(1),
        choice(2, [('toy_count >= 2', go('cave'))], go('gate')),
      ],
    },
    'cave': {'next': end('Home')},
    'gate': {'next': end('Out')},
  });

  test('every End a choice can lead to is found, with the route and what it needs', () {
    final x = exploreStory(fork, facts: {'toy_count': 2});
    expect(x.outcomes.map((o) => '${o.kind}:${o.name}'), ['end:Home', 'end:Out']);
    final home = x.end('Home')!, out = x.end('Out')!;
    expect(home.natural!.text, 'a → cave (if toy_count >= 2) → The End: Home');
    expect(home.natural!.needs, ['toy_count >= 2']);
    expect(out.natural, isNull, reason: 'with two toys the default is never taken');
    expect(out.any!.text, 'a → gate (otherwise) → The End: Out');
    expect(x.reached, {'a', 'cave', 'gate'});
    expect(x.reachedNaturally, {'a', 'cave'});
    expect(x.truncated, isFalse);
  });

  test('changing the facts changes which route is natural', () {
    final x = exploreStory(fork, facts: {'toy_count': 0});
    expect(x.end('Home')!.natural, isNull);
    expect(x.end('Out')!.natural, isNotNull);
  });

  test('the route carries the arrows to light', () {
    final x = exploreStory(fork, facts: {'toy_count': 2});
    expect(x.end('Home')!.natural!.edges, {('a', 1, 0), ('cave', null, null)});
    expect(x.end('Home')!.natural!.scenes, {'a', 'cave'});
  });

  test('an End nothing can reach is not found', () {
    final g = story({
      'a': {'next': end('Real')},
      'b': {'next': end('Lost')},
    });
    final x = exploreStory(g);
    expect(x.end('Real'), isNotNull);
    expect(x.end('Lost'), isNull);
    expect(x.reached, {'a'});
  });

  test('variables set on the way decide later options, and a counted loop is followed to the end', () {
    final g = story(
      {
        'a': {
          'events': [
            {'t': 1, 'type': 'set_var', 'name': 'n', 'add': 1},
            choice(2, [('n >= 3', go('b'))], const {'do': 'continue'}),
          ],
          'next': {'do': 'loop', 'count': 3, 'then': end('Looped')},
        },
        'b': {'next': end('Early')},
      },
      vars: {'n': 0},
    );
    final x = exploreStory(g);
    // pass 1: n=1 keeps playing, pass 2: n=2, pass 3: n=3 goes to b; with n < 3 it would have looped on
    expect(x.end('Early')!.natural, isNotNull);
    expect(x.end('Early')!.natural!.text, contains('b (if n >= 3)'));
    expect(x.end('Looped'), isNotNull);
  });

  test('visits start where the simulator says', () {
    final g = story({
      'a': {
        'events': [
          choice(1, [('visits.a >= 3', go('b'))], const {'do': 'stop'}),
        ],
      },
      'b': {'next': end('Late')},
    });
    expect(exploreStory(g).end('Late')!.natural, isNull);
    expect(exploreStory(g, visits: {'a': 2}).end('Late')!.natural, isNotNull);
    final p = StoryPlayback(g, visits: {'a': 2})..run();
    expect(p.endName, 'Late');
  });

  test('a story that goes round for ever is reported, not looped over', () {
    final g = story({
      'a': {'next': const {'do': 'loop'}},
    });
    final x = exploreStory(g);
    expect(x.endless.map((o) => o.name), ['a']);
    expect(x.truncated, isFalse);
  });

  test('a scene with no way out is a place the story waits', () {
    final g = story({
      'a': {
        'events': [
          choice(1, [('battery > 50', go('b'))], const {'do': 'stop'}),
        ],
        'next': end('x'),
      },
      'b': const {},
    });
    final x = exploreStory(g);
    expect(x.waits.map((o) => o.name), ['a', 'b']);
  });

  test('a call that returns carries on after it', () {
    final g = story({
      'a': {
        'events': [
          {
            't': 1,
            'type': 'jump',
            'do': {'do': 'gosub', 'scene': 'sub'},
          },
        ],
        'next': end('Back'),
      },
      'sub': {'next': const {'do': 'return'}},
    });
    final x = exploreStory(g);
    expect(x.end('Back'), isNotNull);
    expect(x.end('Back')!.natural!.scenes, {'a', 'sub'});
  });

  test('the static route follows the arrows without playing the story', () {
    final d = StoryDraft.fromGraph(fork);
    final r = staticRouteToEnd(d.entry, d.edges, 'Home')!;
    expect(r.scenes, {'a', 'cave'});
    expect(staticRouteToEnd(d.entry, d.edges, 'Nope'), isNull);
  });
}
