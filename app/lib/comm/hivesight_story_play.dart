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

import 'hivesight_story.dart';
import 'hivesight_timeline.dart';

/// One thing that happened.
class StoryEvent {
  /// Seconds since the story began, adding up every scene's time.
  final double at;

  /// What the runner decided: [Go], [Ended] or [Stopped].
  final StoryStep step;
  const StoryEvent(this.at, this.step);
  @override
  String toString() => '${at.toStringAsFixed(1)} s: $step';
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

  int _next = 0;

  /// [facts] are what conditions see from the Vessel's phone (see [storyFacts]); [vars] override the story's
  /// starting variables.
  StoryPlayback(this.graph, {Map<String, Object?> facts = const {}, Map<String, Object?> vars = const {}})
    : runner = StoryRunner(graph, facts: facts) {
    runner.vars.addAll(vars);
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
      case 'jump' || 'choice':
        _take(runner.cue(e));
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
