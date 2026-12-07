// Runs test/story_cases.json, the cases the phone's Story.kt and the authoring tools' story.py run too.
import 'dart:convert';
import 'dart:io';

import 'package:dronelab/comm/hivesight_condition.dart';
import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

String g(num x) => x == x.roundToDouble() ? x.round().toString() : x.toString();

String say(StoryStep? s) => switch (s) {
  null => 'none',
  Go() =>
    'go ${s.scene} ${g(s.at)}${s.cut ? ' cut' : ''}${s.transition == null ? '' : ' tr=${s.transition!.effect}:${g(s.transition!.s)}${s.transition!.sound > 0 ? ' snd:${g(s.transition!.sound)}' : ''}${s.transition!.toys > 0 ? ' toys:${g(s.transition!.toys)}' : ''}'}',
  Ended() => 'end ${s.name}',
  Stay() => 'stay',
  Stopped() => 'stop',
  Asking() => s.toString(),
};

StoryGraph graphOf(Map c) {
  final files = <String, String>{};
  final scenes = <String, Object?>{};
  (c['scenes'] as Map).forEach((id, v) {
    final m = v as Map;
    final events = (m['events'] as List?) ?? const [{'t': 10, 'type': 'words', 'text': 'x'}];
    files['$id.json'] = TimelineDoc({}, [for (final e in events) Map<String, dynamic>.from(e as Map)]).toText();
    scenes[id as String] = {'timeline': '$id.json', if (m['next'] != null) 'next': m['next']};
  });
  return StoryGraph.parse(
    jsonEncode({'format': 1, 'entry': c['entry'], 'vars': c['vars'] ?? {}, 'scenes': scenes}),
    (f) => files[f]!,
  );
}

void main() {
  final cases = jsonDecode(File('test/story_cases.json').readAsStringSync()) as Map;

  test('conditions', () {
    for (final c in cases['conditions'] as List) {
      expect(Cond.parse(c['cond']).holds(Map<String, Object?>.from(c['values'])), c['holds'], reason: '${c['cond']}');
    }
    for (final c in cases['names'] as List) {
      expect(Cond.parse(c['cond']).names, Set<String>.from(c['names']));
    }
    for (final b in cases['bad_conditions'] as List) {
      expect(() => Cond.parse(b), throwsFormatException, reason: '$b');
    }
  });

  test('icons', () => expect(storyIcons, List<String>.from(cases['icons'])));

  test('choices put to the viewer are checked as the others check them', () {
    for (final c in cases['ask_checks'] as List) {
      final cue = {
        't': 1,
        'type': 'choice',
        'ask': c['ask'],
        'options': [
          for (final o in c['options'] as List) {'when': 'true', 'do': {'do': 'end'}, ...Map<String, dynamic>.from(o as Map)},
        ],
        'default': {'do': 'end'},
      };
      final g = graphOf({'entry': 'a', 'scenes': {'a': {'events': [cue, {'t': 10, 'type': 'words', 'text': 'x'}]}}});
      final errors = [for (final i in g.validate()) if (i.error) i.message];
      expect(errors.isEmpty, c['valid'], reason: '${c['name']}: $errors');
    }
  });

  for (final c in cases['runs'] as List) {
    test('${c['name']}', () {
      final r = StoryRunner(graphOf(c), facts: Map<String, Object?>.from(c['facts'] ?? {}));
      var n = 0;
      Asking? asked;
      for (final op in c['ops'] as List) {
        for (var i = 0; i < (op['repeat'] ?? 1); i++) {
          final cue = op['cue'] == null ? null : Map<String, dynamic>.from(op['cue']);
          StoryStep? got;
          switch (op['op']) {
            case 'setVar':
              r.setVar(cue!);
              continue;
            case 'begin':
              got = r.begin();
            case 'sceneEnded':
              got = r.sceneEnded();
            case 'cue':
              got = r.cue(cue!);
              if (got is Asking) asked = got;
            case 'answer':
              got = r.answer(asked!, op['option'] as int);
            case 'timeout':
              got = r.timeout(asked!, atEnd: op['atEnd'] == true);
            case 'peekEnd':
              got = r.peekEnd();
            default:
              got = r.peekCue(cue!);
          }
          expect(say(got), op['expect'], reason: 'op $n (${op['op']})');
        }
        n++;
      }
      final after = (c['after'] ?? {}) as Map;
      if (after['vars'] != null) {
        (after['vars'] as Map).forEach((k, v) => expect(r.vars[k], v, reason: 'var $k'));
      }
      if (after['visits'] != null) expect(r.visits, Map<String, int>.from(after['visits']));
    });
  }
}
