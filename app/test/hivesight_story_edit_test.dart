import 'dart:io';

import 'package:dronelab/comm/hivesight_recording.dart';
import 'package:dronelab/comm/hivesight_recording_writer.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/comm/hivesight_story.dart';
import 'package:dronelab/comm/hivesight_story_edit.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

TimelineDoc scene(double length, [List<Map<String, dynamic>> more = const []]) => TimelineDoc({}, [
  {'t': 0.0, 'type': 'words', 'text': 'x'},
  ...more,
  {'t': length, 'type': 'end'},
]);

const end = StoryAction('end');
StoryAction go(String s, {Object? at, bool cut = false}) => StoryAction('goto', scene: s, at: at, cut: cut);

/// intro -> (choice: toys -> toys, else plain) -> both -> finish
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
  summaries();
  group('scenes', () {
    test('the first scene is the entry; ids are made free', () {
      final d = StoryDraft('', {}, {});
      expect(d.addScene(), 'scene');
      expect(d.entry, 'scene');
      expect(d.addScene(), 'scene-2');
      expect(d.addScene(id: 'scene'), 'scene-3');
      expect(d.entry, 'scene');
      expect(d.addScene(id: 'bad id!'), 'scene-4');
    });

    test('rename changes every reference, and visits conditions, and keeps the order', () {
      final d = sample();
      d.scenes['plain']!.next = const StoryAction('gosub', scene: 'toys', then: StoryAction('goto', scene: 'toys'));
      (d.scenes['intro']!.doc.events[2]['options'] as List)[0]['when'] = 'visits.toys == 0 and name == "visits.toys"';
      expect(d.renameScene('toys', 'heat'), isNull);
      expect(d.scenes.keys, ['intro', 'heat', 'plain', 'finish']);
      expect(d.scenes['heat']!.id, 'heat');
      expect(d.scenes['heat']!.file, 'scenes/heat.json');
      final choice = d.scenes['intro']!.doc.events[2];
      expect((choice['options'] as List)[0]['do']['scene'], 'heat');
      expect((choice['options'] as List)[0]['when'], 'visits.heat == 0 and name == "visits.toys"');
      final n = d.scenes['plain']!.next!;
      expect(n.scene, 'heat');
      expect(n.then!.scene, 'heat');
      expect(d.review().errors, isEmpty);
      // the entry follows its rename
      expect(d.renameScene('intro', 'start'), isNull);
      expect(d.entry, 'start');
    });

    test('rename refuses a taken or bad name', () {
      final d = sample();
      expect(d.renameScene('toys', 'plain'), contains('already'));
      expect(d.renameScene('toys', 'a b'), isNotNull);
      expect(d.renameScene('toys', ''), isNotNull);
      expect(d.renameScene('nope', 'x'), isNotNull);
      expect(d.scenes.keys, contains('toys'));
    });

    test('deleting leaves the actions that went there as errors, and moves the entry', () {
      final d = sample();
      expect(d.leadingTo('plain'), hasLength(1)); // the choice's default
      d.deleteScene('plain');
      var errs = d.review().errors;
      expect(errs.single.scene, 'intro');
      expect(errs.single.message, contains('"plain"'));
      expect(d.review().canSave, isFalse);
      d.deleteScene('intro');
      expect(d.entry, 'toys');
      errs = d.review().errors;
      expect(errs, isEmpty); // toys -> finish are still there
    });

    test('moving a scene changes the order', () {
      final d = sample()..moveScene('finish', 0);
      expect(d.scenes.keys, ['finish', 'intro', 'toys', 'plain']);
      d.moveScene('finish', 99);
      expect(d.scenes.keys.last, 'finish');
    });

    test('a copy is its own scene', () {
      final d = sample();
      final c = d.duplicateScene('toys');
      expect(c, 'toys-copy');
      d.scenes[c]!.doc.events.clear();
      expect(d.scenes['toys']!.doc.events, isNotEmpty);
    });

    test('markers are listed by time', () {
      final d = sample();
      d.addCue('toys', StoryDraft.markerCue(0.5, 'first'));
      expect(d.scenes['toys']!.markers.map((m) => m.key), ['first', 'peak']);
      expect(d.freeMarker('toys', 'peak'), 'peak 2');
      expect(d.freeMarker('toys', 'new'), 'new');
    });
  });

  group('edges and layout', () {
    test('every way out is an edge', () {
      final d = sample();
      final e = d.edges.map((x) => x.toString());
      expect(e, contains('intro -goto-> toys [if toy_count >= 2 and score > 1]'));
      expect(e, contains('intro -goto-> plain [otherwise]'));
      expect(e, contains('toys -goto-> finish [at the end · → low]'));
      expect(e, contains('finish -end-> done [at the end]'));
      final choiceEdges = d.edges.where((x) => x.cue != null).toList();
      expect(choiceEdges.map((x) => x.option), [0, -1]);
    });

    test('loops, calls and what follows them', () {
      final d = sample();
      d.setExit('plain', const StoryAction('loop', count: 3, then: StoryAction('goto', scene: 'finish', cut: true)));
      d.setExit('toys', const StoryAction('gosub', scene: 'plain', then: StoryAction('stop')));
      final e = d.edges;
      expect(e.where((x) => x.from == 'plain').map((x) => x.toString()), [
        'plain -loop-> plain [at the end · ×3]',
        'plain -goto-> finish [after the loop · cut]',
      ]);
      expect(e.where((x) => x.from == 'plain').last.follows, isTrue);
      expect(e.where((x) => x.from == 'toys').map((x) => x.kind), ['gosub', 'stop']);
    });

    test('layers are steps from the entry, loose scenes last', () {
      final d = sample();
      d.addScene(id: 'lost');
      expect(d.layers, [
        ['intro'],
        ['toys', 'plain'],
        ['finish'],
        ['lost'],
      ]);
    });
  });

  group('checks', () {
    test('a sound story has no errors; an unreachable scene and a missing End are warnings', () {
      final d = sample();
      expect(d.review().issues, isEmpty);
      d.addScene(id: 'lost');
      final r = d.review();
      expect(r.errors, isEmpty);
      expect(r.about('lost').single.message, contains('Nothing leads here'));
      d.setExit('finish', null);
      expect(d.review().about(null).single.message, contains('No scene reaches an End'));
      d.setExit('finish', const StoryAction('loop'));
      expect(d.review().about(null), isEmpty); // forever is a way to not end
    });

    test('errors: bad marker, bad condition, empty condition, no default', () {
      final d = sample();
      d.setExit('plain', go('finish', at: 'nowhere'));
      expect(d.review().errors.single.message, contains('marker "nowhere"'));
      d.setExit('plain', go('finish'));
      final choice = d.scenes['intro']!.doc.events[2];
      (choice['options'] as List)[0]['when'] = 'toy_count >=';
      expect(d.review().errors.single.message, contains('Choice at'));
      (choice['options'] as List)[0]['when'] = '  ';
      expect(d.review().errors.map((e) => e.message).join(), contains('no condition'));
      (choice['options'] as List)[0]['when'] = 'score > 1';
      choice.remove('default');
      expect(d.review().errors.single.message, contains('no default'));
      expect(d.review().canSave, isFalse);
    });

    test('an empty story and an entry that is missing', () {
      expect(StoryDraft('', {}, {}).review().canSave, isFalse);
      final d = sample()..entry = 'gone';
      expect(d.review().errors.single.message, contains('entry'));
    });

    test('conditions: errors and names', () {
      expect(conditionError('toy_count >= 2'), isNull);
      expect(conditionError('toy_count >='), isNotNull);
      final d = sample();
      expect(d.conditionNames, containsAll(['toy_count', 'battery', 'score', 'visits.intro', 'visits.finish']));
      expect(d.unknownNames('score > 1 and mood == 2 and visits.nowhere'), {'mood', 'visits.nowhere'});
      expect(d.unknownNames('(((',), isEmpty);
    });

    test('an option can set a variable: it counts as a variable, follows a rename, and is checked', () {
      final d = sample();
      final opt = ((d.scenes['intro']!.doc.events[2]['options']) as List)[0] as Map;
      opt['set'] = {'name': 'chose', 'add': 1};
      expect(d.variables, contains('chose'));
      expect(d.review().issues.where((i) => i.error), isEmpty);
      expect(d.renameVar('chose', 'picked'), isNull);
      expect(opt['set']['name'], 'picked');
      opt['set'] = {'name': 'battery', 'add': 1};
      expect(d.review().issues.where((i) => i.error), isNotEmpty);
      opt['set'] = {'name': 'ok'};
      expect(d.review().issues.where((i) => i.error), isNotEmpty);
    });

    test('variables: names, renaming', () {
      expect(varNameError('score'), isNull);
      expect(varNameError('battery'), isNotNull);
      expect(varNameError('1x'), isNotNull);
      expect(sceneIdError('ok-1'), isNull);
      expect(sceneIdError('-no'), isNotNull);
      final d = sample();
      expect(d.renameVar('score', 'toy_count'), isNotNull);
      expect(d.renameVar('score', 'points'), isNull);
      expect(d.vars.keys, ['points']);
      expect(d.scenes['intro']!.doc.events[1]['name'], 'points');
      expect(((d.scenes['intro']!.doc.events[2]['options']) as List)[0]['when'], 'toy_count >= 2 and points > 1');
      expect(d.review().issues, isEmpty);
      expect(renameInCondition('x == "x" and y', 'x', 'z'), 'z == "x" and y');
      expect(renameInCondition('xx > x.y', 'x', 'z'), 'xx > x.y');
    });
  });

  group('promote', () {
    test('a linear recording becomes a scene that ends the story', () {
      final doc = scene(6)..events.insert(1, {'t': 2.0, 'type': 'toys', 'v': 'QQE='});
      final d = StoryDraft.promote(doc);
      expect(d.entry, 'main');
      expect(d.scenes['main']!.next!.kind, 'end');
      expect(d.review().issues, isEmpty);
      expect(d.scenes['main']!.doc.events, hasLength(3));
      doc.events.clear(); // a copy
      expect(d.scenes['main']!.doc.events, hasLength(3));
    });

    test('one that loops becomes a scene that loops for ever', () {
      final doc = scene(6)..onEnd = 'loop';
      final d = StoryDraft.promote(doc, id: 'loop');
      expect(d.scenes['loop']!.doc.onEnd, 'stop');
      expect(d.scenes['loop']!.next!.kind, 'loop');
      expect(d.scenes['loop']!.next!.count, isNull);
      expect(d.review().errors, isEmpty);
    });

    test('it plays as it did', () {
      final p = runSimulation(StoryDraft.promote(scene(6)));
      expect(p.path, ['main']);
      expect(p.endName, 'end');
      expect(p.seconds, closeTo(6, 0.5));
    });
  });

  group('writing and reading back', () {
    test('graph text and scene texts read back as the same story', () {
      final d = sample();
      d.scenes['toys']!.x = 100;
      d.scenes['toys']!.y = 40;
      final texts = d.sceneTexts();
      final g = StoryGraph.parse(d.graphText(), (f) => texts[f]!);
      expect(g.entry, 'intro');
      expect(g.vars, {'score': 0});
      expect(g.scenes.keys, ['intro', 'toys', 'plain', 'finish']);
      expect(g.validate(), isEmpty);
      final again = StoryDraft.fromGraph(g);
      expect(again.graphText(), d.graphText());
      expect(again.sceneTexts(), texts);
    });

    test('the graph is a copy: editing the draft later does not change it', () {
      final d = sample();
      final g = d.toGraph();
      d.scenes['plain']!.doc.events.clear();
      expect(g.scenes['plain']!.doc.events, isNotEmpty);
    });
  });

  group('saving', () {
    test('a draft is written as a signed story, opens again with its positions, and a broken one opens for editing', () async {
      final dir = await Directory.systemTemp.createTemp('story-edit');
      final me = await Identity.fromSeed(List.filled(32, 5));
      final d = sample();
      d.scenes['toys']!.x = 300;
      d.scenes['toys']!.y = 120;
      final path = '${dir.path}/tale.hivesight';
      Future<void> write(StoryDraft x) => writeStoryRecording(
        path,
        me: me,
        authorName: 'Guide',
        title: 'Tale',
        description: '',
        graphText: x.graphText(),
        sceneTexts: x.sceneTexts(),
      );
      await write(d);
      final r = await Recording.open(path);
      await r.verifyFiles();
      expect(r.isStory, isTrue);
      expect(r.length, 14); // 4 + 5 + 3 + 2
      final back = StoryDraft.fromGraph(await r.storyGraph());
      expect(back.positions, {'toys': (300.0, 120.0)});
      expect(back.review().issues, isEmpty);
      expect(back.graphText(), d.graphText());
      // a story with a mistake: refused to play, opened to be put right
      d.deleteScene('plain');
      await write(d);
      final broken = await Recording.open(path);
      await expectLater(broken.storyGraph(), throwsA(isA<RecordingException>()));
      final fix = StoryDraft.fromGraph(await broken.storyGraph(lenient: true));
      expect(fix.review().canSave, isFalse);
      fix.connect('toys', 'finish');
      fix.setExit('intro', null);
      for (final e in fix.scenes['intro']!.doc.events) {
        if (e['type'] == 'choice') e['default'] = {'do': 'end'};
      }
      expect(fix.review().canSave, isTrue);
    });
  });

  group('forms', () {
    test('an action form builds what it says, and only what the kind takes', () {
      expect(ActionForm('goto', scene: 'a', at: 'm', cut: true).build().toJson(), {'do': 'goto', 'scene': 'a', 'at': 'm', 'cut': true});
      expect(ActionForm('end', name: ' fin ', scene: 'a').build().toJson(), {'do': 'end', 'name': 'fin'});
      expect(ActionForm('end').build().toJson(), {'do': 'end'});
      expect(ActionForm('return', scene: 'a', count: 3).build().toJson(), {'do': 'return'});
      final loop = ActionForm('loop', scene: 'a', count: 3, then: ActionForm('end', name: 'x'));
      expect(loop.build().toJson(), {
        'do': 'loop',
        'scene': 'a',
        'count': 3,
        'then': {'do': 'end', 'name': 'x'},
      });
      expect(ActionForm.from(loop.build()).build().toJson(), loop.build().toJson());
      expect(ActionForm('goto', scene: 'a', count: 2, then: ActionForm('stop')).build().toJson(), {'do': 'goto', 'scene': 'a'});
    });
  });

  group('simulate', () {
    test('the facts decide the path, the notes say why', () {
      final d = sample();
      final toys = runSimulation(d, facts: {'toy_count': 2});
      expect(toys.path, ['intro', 'toys', 'finish']);
      expect(toys.endName, 'done');
      expect(toys.vars['score'], 2);
      final none = runSimulation(d, facts: {'toy_count': 0});
      expect(none.path, ['intro', 'plain', 'finish']);
      final p = d.simulate(facts: {'toy_count': 0})..run();
      expect(p.notes.map((n) => n.text), ['score is now 2', 'choice: nothing held, took the default']);
      final q = d.simulate(facts: {'toy_count': 3})..run();
      expect(q.notes.last.text, 'choice: took "toy_count >= 2 and score > 1"');
    });

    test('variables can be set to test a branch', () {
      final d = sample();
      final r = runSimulation(d, facts: {'toy_count': 2}, vars: {'score': -10});
      // the override replaces the start value: the cue adds 2 to -10, -8 is not > 1, so the default is taken
      expect(r.path, ['intro', 'plain', 'finish']);
      expect(r.vars['score'], -8);
    });

    test('an endless story stops at the limit; a scene with no way out stops', () {
      final d = sample()..setExit('finish', const StoryAction('loop', scene: 'intro'));
      final r = runSimulation(d, facts: {'toy_count': 2}, limit: 120);
      expect(r.timedOut, isTrue);
      expect(r.endName, isNull);
      final e = sample()..setExit('finish', null);
      final s = runSimulation(e);
      expect(s.stopped, isTrue);
      expect(s.timedOut, isFalse);
    });

    test('a choice put to the viewer is listed, and the simulator answers it as told', () {
      final d = StoryDraft('a', {}, {});
      TimelineDoc scene(List<Map<String, dynamic>> more) => TimelineDoc({}, [
        {'t': 0.0, 'type': 'words', 'text': 'x'},
        ...more,
        {'t': 20.0, 'type': 'end'},
      ]);
      final ask = StoryDraft.choiceCue(
        5,
        const StoryAction('goto', scene: 'stay'),
        options: [('true', const StoryAction('goto', scene: 'left')), ('true', const StoryAction('goto', scene: 'right'))],
        ask: {'window': 4},
      );
      (ask['options'] as List)[0]['label'] = 'Left';
      (ask['options'] as List)[1]['label'] = 'Right';
      d.addScene(id: 'a', doc: scene([ask]));
      for (final id in ['left', 'right', 'stay']) {
        d.addScene(id: id, doc: scene([]), next: const StoryAction('end'));
      }
      expect(d.askedChoices.map((c) => (c.$1, c.$2)), [('a', 5.0)]);
      expect((d.simulate()..run()).log.map((e) => '${e.step}').join(), contains('left'));
      final r = d.simulate(viewer: (a) => a.options.last.index)..run();
      expect(r.notes.map((n) => n.text), contains('choice put to the viewer: picked "Right"'));
      final n = d.simulate(viewer: (a) => null)..run();
      expect(n.notes.map((x) => x.text), contains('choice put to the viewer: no answer, took the default'));
    });

    test('stepping goes one scene at a time', () {
      final p = sample().simulate(facts: {'toy_count': 2});
      expect(p.scene, 'intro');
      p.step();
      expect(p.scene, 'toys');
      p.step();
      expect(p.scene, 'finish');
      p.step();
      expect(p.over, isTrue);
      expect(p.endName, 'done');
    });
  });
}

void summaries() {
  test('story cues in one line', () {
    expect(storyCueSummary(StoryDraft.markerCue(1, 'low')), 'marker low');
    expect(storyCueSummary(StoryDraft.setVarCue(1, 'x', add: 2)), 'x += 2');
    expect(storyCueSummary(StoryDraft.setVarCue(1, 'x', value: 'hi')), 'x = "hi"');
    expect(storyCueSummary(StoryDraft.jumpCue(1, go('b', at: 'm', cut: true))), 'go to b at m (cut)');
    expect(storyCueSummary(StoryDraft.choiceCue(1, end, options: [('a', end)])), 'choice (1 option)');
    expect(storyCueSummary({'type': 'jump', 'do': {'do': 'goto'}}), contains('can\'t be read'));
    expect(actionSummary(const StoryAction('loop', count: 3, then: StoryAction('end', name: 'x'))), 'loop 3×, then The End: x');
    expect(
      actionSummary(const StoryAction('goto', scene: 'b', transition: StoryTransition('dissolve', 1.5))),
      'go to b (dissolve 1.5 s)',
    );
    expect(actionSummary(const StoryAction('goto', scene: 'b', transition: StoryTransition('cut', 0))), 'go to b');
    // the form keeps the transition for a jump to a scene, and drops it from anything else
    final f = ActionForm.from(const StoryAction('goto', scene: 'b', transition: StoryTransition('fade', 2)));
    expect(f.build().toJson(), {'do': 'goto', 'scene': 'b', 'transition': {'effect': 'fade', 's': 2.0}});
    f.kind = 'end';
    expect(f.build().toJson(), {'do': 'end'});
  });
}
