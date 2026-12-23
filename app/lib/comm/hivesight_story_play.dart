/// Plays a story on a clock the caller drives: the Guide's preview of an interactive recording, and the
/// dry run that tells an author where a story can go. It follows the Vessel's player (hivesight/Player.kt):
/// a scene's `set_var`, `jump` and `choice` cues run as time reaches them, a scene played to its end takes
/// its `next`, and a jump goes to the scene at `at`. What a scene shows at a moment is the existing
/// [previewAt] of [doc] at [t]; a carry-on jump is shown as a cut here (the preview draws a scene from its
/// own cues, so what the last scene left playing is not carried over; the phone does carry it).
///
/// Facts and variables can be overridden to test a path: `StoryPlayback(g, facts: {'toy_count': 2},
/// vars: {'score': 5})`.
library;

import 'hivesight_condition.dart';
import 'hivesight_story.dart';
import 'hivesight_timeline.dart';

/// One thing that happened.
class StoryEvent {
  /// Seconds since the story began, adding up every scene's time.
  final double at;

  /// What the runner decided: [Go], [Ended] or [Stopped] ([Stay] is not logged: nothing changed).
  final StoryStep step;
  const StoryEvent(this.at, this.step);
  @override
  String toString() => '${at.toStringAsFixed(1)} s: $step';
}

/// A line for the simulate panel: what a cue did (a variable set, which option a choice took).
class StoryNote {
  final double at;
  final String scene;
  final String text;
  const StoryNote(this.at, this.scene, this.text);
  @override
  String toString() => '${at.toStringAsFixed(1)} s, $scene: $text';
}

class StoryPlayback {
  final StoryGraph graph;
  final StoryRunner runner;

  /// Seconds into the scene playing.
  double t = 0;

  /// Seconds since the story began.
  double clock = 0;

  /// The story is over (an End, or a scene with nowhere to go).
  bool over = false;

  /// The End it reached, if it reached one.
  String? endName;

  /// Where it has been, from the entry scene on.
  final List<StoryEvent> log = [];

  /// What the cues did on the way, in words: `set_var`s and which way each `choice` or `jump` went.
  final List<StoryNote> notes = [];

  /// What the viewer does when a choice is put to them: the option's `index` they pick, or null to say nothing (the
  /// window runs out and the default is taken). The simulator answers the moment the choice is put, whatever its window;
  /// with none given, the first option on offer is picked.
  final int? Function(Asking asking)? viewer;

  int _next = 0;

  /// [facts] are what conditions see from the Vessel's phone (see [storyFacts]); [vars] override the story's
  /// starting variables; [visits] are how many times scenes count as entered before the story begins, to test a
  /// later-visit path directly (the entry scene's own first visit is added to it).
  StoryPlayback(
    this.graph, {
    Map<String, Object?> facts = const {},
    Map<String, Object?> vars = const {},
    Map<String, int> visits = const {},
    this.viewer,
  }) : runner = StoryRunner(graph, facts: facts) {
    runner.vars.addAll(vars);
    runner.visits.addAll(visits);
    _enter(runner.begin());
  }

  String get scene => runner.scene;
  TimelineDoc get doc => graph.scenes[runner.scene]!.doc;

  /// Changes what the conditions see (a fact that changed, say) from now on.
  set facts(Map<String, Object?> f) => runner.facts = f;

  void _enter(Go g) {
    log.add(StoryEvent(clock, g));
    t = g.at;
    // A jump into a scene has the state cues before it caught up, so only the ones after run now
    _next = 0;
    if (g.at > 0) {
      final ev = doc.events;
      while (_next < ev.length && TimelineDoc.timeOf(ev[_next]) <= g.at) {
        _next++;
      }
    }
  }

  void _finish(StoryStep s) {
    log.add(StoryEvent(clock, s));
    over = true;
    if (s is Ended) endName = s.name;
  }

  void _take(StoryStep s) {
    switch (s) {
      case Go():
        _enter(s);
      case Stay():
        break; // keep playing the scene as it is
      default:
        _finish(s);
    }
  }

  /// Moves on [seconds], running the cues and scene changes on the way. A story that loops without taking
  /// any time stops after [maxSteps] changes.
  void advance(double seconds, {int maxSteps = 1000}) {
    var left = seconds;
    var steps = 0;
    while (left > 0 && !over) {
      if (steps++ > maxSteps) {
        _finish(const Stopped());
        return;
      }
      final ev = doc.events;
      final end = doc.length;
      if (_next < ev.length) {
        final at = TimelineDoc.timeOf(ev[_next]);
        if (at <= t + left) {
          final d = at > t ? at - t : 0.0;
          left -= d;
          clock += d;
          t = at > t ? at : t;
          _run(ev[_next++]);
          continue;
        }
      } else if (end <= t + left) {
        final d = end > t ? end - t : 0.0;
        left -= d;
        clock += d;
        t = end > t ? end : t;
        _take(runner.sceneEnded());
        continue;
      }
      t += left;
      clock += left;
      left = 0;
    }
  }

  void _run(Map<String, dynamic> e) {
    switch (e['type']) {
      case 'set_var':
        runner.setVar(e);
        notes.add(StoryNote(clock, scene, '${e['name']} is now ${runner.vars[e['name']]}'));
      case 'jump' || 'choice':
        final from = scene;
        // what the options said is worked out before the cue is run: going to a scene counts a visit
        var took = '';
        if (e['type'] == 'choice' && e['ask'] is! Map) {
          final v = runner.values;
          final opts = (e['options'] as List? ?? const []);
          final i = opts.indexWhere((o) => Cond.parse('${(o as Map)['when']}').holds(v));
          took = i < 0 ? 'choice: nothing held, took the default' : 'choice: took "${(opts[i] as Map)['when']}"';
        }
        var step = runner.cue(e);
        if (step is Asking) {
          final pick = viewer == null ? step.options.first.index : viewer!(step);
          final opts = (e['options'] as List);
          if (pick == null) {
            took = 'choice put to the viewer: no answer, took the default';
            step = runner.timeout(step);
          } else {
            final o = opts[pick] as Map;
            took = 'choice put to the viewer: picked "${o['label'] ?? o['icon']}"';
            step = runner.answer(step, pick);
          }
        } else if (e['type'] == 'choice' && e['ask'] is Map) {
          took = 'choice put to the viewer: no option held, took the default';
        }
        final keeps = step is Stay;
        if (took.isNotEmpty) {
          notes.add(StoryNote(clock, from, keeps ? '$took, kept playing' : took));
        } else if (keeps) {
          notes.add(StoryNote(clock, from, 'jump: kept playing'));
        }
        _take(step);
    }
  }

  /// Plays on until the next scene change or the end, or [limit] seconds pass. For stepping through a story.
  void step({double limit = 3600, double slice = 0.25}) {
    final before = log.length;
    for (var spent = 0.0; !over && log.length == before && spent < limit; spent += slice) {
      advance(slice);
    }
  }

  /// Plays on until it's over or [seconds] have passed, and returns what happened. For checking where a
  /// story goes; an endless story stops at the time limit.
  List<StoryEvent> run({double seconds = 3600, double step = 0.5}) {
    for (var spent = 0.0; !over && spent < seconds; spent += step) {
      advance(step);
    }
    return log;
  }
}
