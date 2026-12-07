import 'dart:convert';

import 'package:dronelab/comm/hivesight_condition.dart';
import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

TimelineDoc tl(List<Map<String, dynamic>> events) => TimelineDoc({}, events);

Map<String, dynamic> words(double t) => {'t': t, 'type': 'words', 'text': 'x'};

StoryGraph story(Map<String, Object?> scenes, {String entry = 'a', Map<String, Object?> vars = const {}}) {
  final files = <String, String>{};
  final g = <String, Object?>{};
  scenes.forEach((id, v) {
    final m = Map<String, Object?>.from(v as Map);
    final events = (m.remove('events') as List?) ?? [words(10)];
    files['$id.json'] = tl([for (final e in events) Map<String, dynamic>.from(e as Map)]).toText();
    g[id] = {'timeline': '$id.json', ...m};
  });
  return StoryGraph.parse(jsonEncode({'format': 1, 'entry': entry, 'vars': vars, 'scenes': g}), (f) => files[f]!);
}

void main() {
  group('conditions', () {
    bool holds(String c, [Map<String, Object?> v = const {}]) => Cond.parse(c).holds(v);

    test('numbers, text, logic', () {
      final v = {'toy_count': 2, 'battery': 15, 'name': 'Alex', 'charging': false};
      expect(holds('toy_count >= 2', v), isTrue);
      expect(holds('toy_count > 2', v), isFalse);
      expect(holds('toy_count == 2 and battery < 20', v), isTrue);
      expect(holds('toy_count == 3 or battery < 20', v), isTrue);
      expect(holds('not charging', v), isTrue);
      expect(holds('!charging && battery != 15', v), isFalse);
      expect(holds('name == "alex"', v), isTrue); // case doesn't matter
      expect(holds("name contains 'LE'", v), isTrue);
      expect(holds('(toy_count == 1 or toy_count == 2) and not (battery > 50)', v), isTrue);
      expect(holds('2 < 10'), isTrue); // numbers by value
      expect(holds('true'), isTrue);
      expect(holds('1.5 <= 1.5'), isTrue);
    });

    test('a missing value never takes a branch by accident', () {
      expect(holds('battery > 10'), isFalse);
      expect(holds('battery < 10'), isFalse);
      expect(holds('battery == 10'), isFalse);
      expect(holds('battery != 10'), isTrue);
      expect(holds('name contains "a"'), isFalse);
      expect(holds('battery == null'), isTrue);
    });

    test('names starting with a word are names', () {
      expect(holds('order > 1 and notable == 2', {'order': 3, 'notable': 2}), isTrue);
      expect(holds('visits.intro-1 == 0', {'visits.intro-1': 0}), isTrue);
      expect(Cond.parse('a > 1 and visits.b == 2').names, {'a', 'visits.b'});
    });

    test('mistakes say where', () {
      for (final bad in ['', 'toy_count >=', '(a', 'a b', '"open', 'a & b']) {
        expect(() => Cond.parse(bad), throwsFormatException, reason: bad);
      }
    });
  });

  group('running', () {
    test('goto carries on by default and cut is asked for; markers and offsets', () {
      final g = story({
        'a': {
          'next': {'do': 'goto', 'scene': 'b', 'at': 'drop'},
        },
        'b': {
          'events': [
            {'t': 4, 'type': 'marker', 'name': 'drop'},
            words(10),
          ],
          'next': {'do': 'goto', 'scene': 'a', 'at': 2.5, 'cut': true},
        },
      });
      final r = StoryRunner(g);
      expect(r.begin().toString(), 'Go(a, 0.0, cut)');
      expect(r.sceneEnded().toString(), 'Go(b, 4.0)');
      expect(r.sceneEnded().toString(), 'Go(a, 2.5, cut)');
      expect(r.visits, {'a': 2, 'b': 1});
    });

    test('a scene with no exit stops', () {
      final r = StoryRunner(story({'a': {}}))..begin();
      expect(r.sceneEnded(), isA<Stopped>());
    });

    test('end names, several ends', () {
      final g = story({
        'a': {
          'events': [
            {
              't': 1,
              'type': 'choice',
              'options': [
                {'when': 'toy_count > 0', 'do': {'do': 'end', 'name': 'toys'}},
              ],
              'default': {'do': 'end', 'name': 'plain'},
            },
          ],
        },
      });
      expect(g.ends, {'toys', 'plain'});
      final cue = g.scenes['a']!.doc.events.first;
      var r = StoryRunner(g, facts: {'toy_count': 1})..begin();
      expect((r.cue(cue) as Ended).name, 'toys');
      r = StoryRunner(g, facts: {'toy_count': 0})..begin();
      expect((r.cue(cue) as Ended).name, 'plain');
    });

    test('variables and visits steer a choice', () {
      final g = story(
        {
          'a': {
            'events': [
              {'t': 1, 'type': 'set_var', 'name': 'score', 'add': 2},
              {
                't': 2,
                'type': 'choice',
                'options': [
                  {'when': 'score >= 4', 'do': {'do': 'goto', 'scene': 'win'}},
                  {'when': 'visits.a > 1', 'do': {'do': 'goto', 'scene': 'again'}},
                ],
                'default': {'do': 'goto', 'scene': 'a', 'cut': true},
              },
            ],
          },
          'win': {},
          'again': {},
        },
        vars: {'score': 0},
      );
      final ev = g.scenes['a']!.doc.events;
      final r = StoryRunner(g)..begin();
      r.setVar(ev[0]);
      expect(r.cue(ev[1]).toString(), 'Go(a, 0.0, cut)'); // score 2, first visit: the default
      r.setVar(ev[0]);
      expect(r.cue(ev[1]).toString(), 'Go(win, 0.0)'); // score 4
    });

    test('gosub comes back to where it was called, or to its then', () {
      final g = story({
        'a': {
          'events': [
            {'t': 3, 'type': 'jump', 'do': {'do': 'gosub', 'scene': 's'}},
            words(10),
          ],
          'next': {'do': 'gosub', 'scene': 's', 'then': {'do': 'end', 'name': 'done'}},
        },
        's': {},
      });
      final r = StoryRunner(g)..begin();
      expect(r.cue(g.scenes['a']!.doc.events[0]).toString(), 'Go(s, 0.0)');
      expect(r.depth, 1);
      expect(r.sceneEnded().toString(), 'Go(a, 3.0)'); // s has no exit: it returns
      expect(r.depth, 0);
      expect(r.scene, 'a');
      r.sceneEnded(); // a's exit: gosub s then end
      expect(r.sceneEnded().toString(), 'Ended(done)');
    });

    test('calls can not nest for ever', () {
      final g = story({
        'a': {'next': {'do': 'gosub', 'scene': 'a', 'then': {'do': 'stop'}}},
      });
      final r = StoryRunner(g)..begin();
      var step = r.sceneEnded();
      var n = 0;
      while (step is Go && n++ < 100) {
        step = r.sceneEnded();
      }
      expect(step, isA<Stopped>());
      expect(n, storyMaxDepth);
    });

    test('loop N times, then carry on', () {
      final g = story({
        'a': {
          'next': {'do': 'loop', 'count': 3, 'then': {'do': 'goto', 'scene': 'b'}},
        },
        'b': {},
      });
      final r = StoryRunner(g)..begin();
      expect(r.sceneEnded().toString(), 'Go(a, 0.0)'); // second play
      expect(r.sceneEnded().toString(), 'Go(a, 0.0)'); // third
      expect(r.sceneEnded().toString(), 'Go(b, 0.0)'); // done
      expect(r.visits['a'], 3);
    });

    test('a loop counts again the next time round', () {
      final g = story({
        'a': {'next': {'do': 'loop', 'count': 2, 'then': {'do': 'goto', 'scene': 'b'}}},
        'b': {'next': {'do': 'goto', 'scene': 'a'}},
      });
      final r = StoryRunner(g)..begin();
      expect(r.sceneEnded().toString(), 'Go(a, 0.0)');
      expect(r.sceneEnded().toString(), 'Go(b, 0.0)');
      r.sceneEnded(); // back to a
      expect(r.sceneEnded().toString(), 'Go(a, 0.0)');
    });

    test('a loop with no count never ends, and goes back to the scene it names', () {
      final g = story({
        'a': {},
        'b': {'next': {'do': 'loop', 'scene': 'a'}},
        'c': {},
      }, entry: 'b');
      expect(g.hasEndlessLoop, isTrue);
      final r = StoryRunner(g)..begin();
      for (var i = 0; i < 50; i++) {
        expect(r.sceneEnded().toString(), 'Go(a, 0.0)');
        r.scene = 'b';
      }
    });
  });

  group('transitions and peeking', () {
    test('a jump says how its picture arrives, and the Go carries it', () {
      final g = story({
        'a': {
          'next': {
            'do': 'goto',
            'scene': 'b',
            'transition': {'effect': 'dissolve', 's': 1.5},
          },
        },
        'b': {
          'next': {
            'do': 'goto',
            'scene': 'a',
            'cut': true,
            'transition': {'effect': 'fade', 's': 2},
          },
        },
      });
      final r = StoryRunner(g)..begin();
      expect(r.sceneEnded().toString(), 'Go(b, 0.0, dissolve 1.5 s)');
      expect(r.sceneEnded().toString(), 'Go(a, 0.0, cut, fade 2 s)');
    });

    test('a transition is read and checked', () {
      expect(StoryAction.fromJson({'do': 'goto', 'scene': 'b', 'transition': {'effect': 'cut'}}).transition.toString(), 'cut');
      expect(StoryAction.fromJson({'do': 'loop', 'transition': {'effect': 'fade'}}).transition.toString(), 'fade 0 s');
      for (final bad in [
        {'do': 'goto', 'scene': 'b', 'transition': {'effect': 'wipe', 's': 1}},
        {'do': 'goto', 'scene': 'b', 'transition': {'effect': 'fade', 's': -1}},
        {'do': 'goto', 'scene': 'b', 'transition': {'effect': 'fade', 's': 61}},
        {'do': 'goto', 'scene': 'b', 'transition': 'fade'},
        {'do': 'end', 'transition': {'effect': 'fade', 's': 1}},
        {'do': 'continue', 'transition': {'effect': 'fade', 's': 1}},
      ]) {
        expect(() => StoryAction.fromJson(bad), throwsFormatException, reason: '$bad');
      }
    });

    test('graph.json keeps a transition', () {
      final g = story({
        'a': {
          'next': {
            'do': 'goto',
            'scene': 'a',
            'transition': {'effect': 'dissolve', 's': 1.0},
          },
        },
      });
      final files = {'a.json': g.scenes['a']!.doc.toText()};
      final again = StoryGraph.parse(g.toText(), (f) => files[f]!);
      expect(again.scenes['a']!.next!.transition.toString(), 'dissolve 1 s');
    });

    test('peeking says where it would go and changes nothing', () {
      final g = story({
        'a': {
          'events': [
            {
              't': 2,
              'type': 'choice',
              'options': [
                {'when': 'toy_count >= 1', 'do': {'do': 'goto', 'scene': 'b', 'transition': {'effect': 'fade', 's': 1}}},
              ],
              'default': {'do': 'continue'},
            },
          ],
          'next': {'do': 'loop', 'scene': 'c', 'count': 2, 'then': {'do': 'end', 'name': 'x'}},
        },
        'b': {},
        'c': {'next': {'do': 'return'}},
      });
      final r = StoryRunner(g, facts: {'toy_count': 1})..begin();
      final cue = g.scenes['a']!.doc.events.first;
      expect(r.peekCue(cue).toString(), 'Go(b, 0.0, fade 1 s)');
      r.facts = {'toy_count': 0};
      expect(r.peekCue(cue), isNull); // keeps playing: no scene change
      // the loop's first pass goes round to c, the second would end; peeking doesn't count a pass or a visit
      expect(r.peekEnd().toString(), 'Go(c, 0.0)');
      expect(r.peekEnd().toString(), 'Go(c, 0.0)');
      expect(r.visits, {'a': 1});
      expect(r.depth, 0);
      expect(r.sceneEnded().toString(), 'Go(c, 0.0)');
      r.scene = 'a';
      expect(r.peekEnd(), isNull); // the second time round is the last: then `end`, which is no scene change
      expect(r.sceneEnded(), isA<Ended>());
    });

    test('peeking through a call and a return', () {
      final g = story({
        'a': {'next': {'do': 'gosub', 'scene': 'b', 'then': {'do': 'goto', 'scene': 'c'}}},
        'b': {'next': {'do': 'return'}},
        'c': {},
      });
      final r = StoryRunner(g)..begin();
      expect(r.peekEnd().toString(), 'Go(b, 0.0)');
      expect(r.depth, 0);
      r.sceneEnded(); // now in b, called from a
      expect(r.depth, 1);
      expect(r.peekEnd().toString(), 'Go(c, 0.0)'); // the call's then
      expect(r.depth, 1);
      expect(r.sceneEnded().toString(), 'Go(c, 0.0)');
    });
  });

  group('checking', () {
    List<String> problems(StoryGraph g) => [for (final i in g.validate()) '$i'];

    test('a good story has nothing to say', () {
      final g = story({
        'a': {'next': {'do': 'goto', 'scene': 'b'}},
        'b': {'next': {'do': 'end'}},
      });
      expect(problems(g), isEmpty);
    });

    test('a choice put to the viewer: its ask, labels, icons and places are checked', () {
      List<String> asked(Map<String, Object?> choice) {
        final g = story({
          'a': {
            'events': [
              {'t': 1, 'type': 'choice', 'default': {'do': 'continue'}, ...choice},
              words(5),
            ],
          },
        });
        return [for (final i in g.validate()) if (i.error) i.message];
      }

      Map<String, Object?> opt([Map<String, Object?> more = const {'label': 'Go'}]) => {
        'when': 'true',
        'do': {'do': 'end'},
        ...more,
      };

      expect(asked({'ask': {}, 'options': [opt(), opt({'icon': 'door'})]}), isEmpty);
      expect(asked({'ask': {'window': 12, 'dwell': 3, 'layout': 'stack'}, 'options': [opt({'label': 'A', 'yaw': -20, 'pitch': 5})]}), isEmpty);
      expect(asked({'ask': {}, 'options': <Object>[]}).join(), contains('needs options'));
      expect(asked({'ask': {}, 'options': [for (var i = 0; i < 5; i++) opt()]}).join(), contains('at most 4'));
      expect(asked({'ask': {}, 'options': [opt({})]}).join(), contains('label or an icon'));
      expect(asked({'ask': {}, 'options': [opt({'icon': 'banana'})]}).join(), contains('Unknown icon'));
      expect(asked({'ask': {}, 'options': [opt({'label': 'x' * 33})]}).join(), contains('up to 32'));
      expect(asked({'ask': {}, 'options': [opt({'label': 'A', 'yaw': 90})]}).join(), contains('yaw'));
      expect(asked({'ask': {'window': 0}, 'options': [opt()]}).join(), contains('window'));
      expect(asked({'ask': {'dwell': 0.1}, 'options': [opt()]}).join(), contains('dwell'));
      expect(asked({'ask': {'layout': 'ring'}, 'options': [opt()]}).join(), contains('layout'));
      expect(asked({'ask': {'speed': 1}, 'options': [opt()]}).join(), contains('no field "speed"'));
      expect(asked({'ask': 'yes', 'options': [opt()]}).join(), contains('"ask" is an object'));
    });

    test('missing scenes, markers and defaults', () {
      final g = story({
        'a': {
          'events': [
            {
              't': 1,
              'type': 'choice',
              'options': [
                {'when': 'toy_count >', 'do': {'do': 'goto', 'scene': 'nowhere'}},
                {'when': 'ghost > 1', 'do': {'do': 'goto', 'scene': 'b', 'at': 'nope'}},
              ],
            },
            words(5),
          ],
        },
        'b': {},
        'orphan': {},
      });
      final p = problems(g).join('\n');
      expect(p, contains('has no default'));
      expect(p, contains('Choice at 1 s'));
      expect(p, contains('marker "nope"'));
      expect(p, contains('"ghost", which nothing sets'));
      expect(p, contains('Warning in orphan: Nothing leads here'));
    });

    test('a call from a scene end needs a then; variables may not hide a fact', () {
      final g = story({
        'a': {'next': {'do': 'gosub', 'scene': 'b'}},
        'b': {
          'events': [
            {'t': 0, 'type': 'set_var', 'name': 'battery', 'value': 1},
            words(1),
          ],
        },
      });
      final p = problems(g).join('\n');
      expect(p, contains('needs a "then"'));
      expect(p, contains('"battery" is a value the player knows'));
    });

    test('calls that can call themselves are warned about', () {
      final g = story({
        'a': {'next': {'do': 'gosub', 'scene': 'b', 'then': {'do': 'stop'}}},
        'b': {'next': {'do': 'goto', 'scene': 'a'}},
      });
      expect(problems(g).join('\n'), contains('May call'));
    });

    test('markers: names must be there and different', () {
      final g = story({
        'a': {
          'events': [
            {'t': 1, 'type': 'marker', 'name': 'x'},
            {'t': 2, 'type': 'marker', 'name': 'x'},
            {'t': 3, 'type': 'marker'},
          ],
        },
      });
      final p = problems(g).join('\n');
      expect(p, contains('Two markers are called "x"'));
      expect(p, contains('A marker needs a name'));
    });

    test('graph.json round-trips', () {
      final g = story({
        'a': {'next': {'do': 'loop', 'count': 2, 'then': {'do': 'end', 'name': 'x'}}},
      });
      final files = {'a.json': g.scenes['a']!.doc.toText()};
      final again = StoryGraph.parse(g.toText(), (f) => files[f]!);
      expect(again.toText(), g.toText());
    });
  });
}
