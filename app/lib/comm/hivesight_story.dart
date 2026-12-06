/// An interactive HiveSight recording: a graph of scenes, as in a choose-your-own-adventure book.
///
/// Each scene is an ordinary timeline (hivesight_timeline.dart). `graph.json` says which scene starts,
/// and how each one is left. A recording with no graph is a story of one scene. The format is described
/// in docs/development/hivesight-interactive.md; the Vessel's player (hivesight/Story.kt, later) does the
/// same as [StoryRunner], and both are tested against the same cases.
///
/// ```
/// {"format": 1, "entry": "intro", "vars": {"score": 0},
///  "scenes": {"intro": {"timeline": "scenes/intro.json", "next": {"do": "goto", "scene": "b"}}, ...}}
/// ```
///
/// Ways out of a scene, an [StoryAction] in the scene's `next` (when it plays to its end) or in a cue in
/// the scene's events (when it gets to the cue):
/// - `goto {scene, at?, cut?, transition?}`: carry on in another scene. `at` is seconds or a marker's name. By default
///   a jump carries on: sound, toys and settings go on from where they were, and the new scene's own cues
///   change what they say. `cut: true` stops them and sets the target up as if it had been playing from the start.
///   `transition {effect: cut|fade|dissolve, s}` is how the picture changes on arrival (it replaces the transition of
///   the picture cue the target scene shows there; none: that cue's own).
/// - `gosub {scene, at?, cut?, then?}`: play another scene and come back. Back is where the call was made, or,
///   if there's a `then` (a call from a scene's end needs one), that action.
/// - `return`: leave a scene played by `gosub`.
/// - `loop {scene?, count?, then?}`: a scene's exit that goes round again: back to `scene` (this scene, by default)
///   until this exit has been reached `count` times (3: the body plays three times), then `then`. No `count`:
///   for ever, and the story doesn't end; the Vessel leaves when they want to.
/// - `end {name?}`: The End. A story can have several, named.
/// - `stop`: wait where it is (what a scene with no `next` does).
///
/// Cues the player runs in a scene, besides the timeline's own: `marker {name}` (a place to jump to, nothing
/// happens), `set_var {name, value | add}`, `jump {do}`, and `choice {window?, options: [{when, do}], default}`:
/// at its time (plus the window, once there are inputs to wait for), the first option whose condition holds
/// is taken, otherwise the default, which a choice must have.
library;

import 'dart:convert';

import 'hivesight_condition.dart';
import 'hivesight_timeline.dart';
import 'hivesight_vars.dart';

/// What a recording that has a story needs a player that can follow one, in the manifest's `requires`.
const storyRequirement = 'branching';

/// A story can't call itself deeper than this.
const storyMaxDepth = 16;

/// The values a condition can read from the Vessel's phone; a story's own variables may not use these names.
const storyFactNames = [
  'name',
  'toy_count',
  'toy_level',
  'battery',
  'charging',
  'hour',
  'minute',
  'weekday',
  'session_s',
  'elapsed',
  'remaining',
];

/// [f] as the values conditions see. A fact the Vessel has none of is null (so a condition on it fails).
Map<String, Object?> storyFacts(VarsFacts f) => {
  'name': f.name.trim().isEmpty ? null : f.name,
  'toy_count': f.toys.length,
  'toy_level': f.toyLevel < 0 ? null : f.toyLevel,
  'battery': f.battery < 0 ? null : f.battery,
  'charging': f.charging,
  'hour': f.now.hour,
  'minute': f.now.minute,
  'weekday': f.now.weekday, // 1 Monday .. 7 Sunday
  'session_s': f.sessionSeconds.floor(),
  'elapsed': f.elapsed,
  'remaining': f.remaining,
};

/// How the picture changes when a jump arrives in a scene: the shape of a picture cue's `transition`.
class StoryTransition {
  /// cut, fade (out through black and in) or dissolve (the new picture over the old).
  final String effect;

  /// How long it takes, 0 to [maxSeconds].
  final double s;
  const StoryTransition(this.effect, this.s);

  static const effects = ['cut', 'fade', 'dissolve'];
  static const maxSeconds = 60.0;

  factory StoryTransition.fromJson(Object? j) {
    if (j is! Map) throw const FormatException('A transition is an object');
    final effect = j['effect'] ?? 'cut';
    if (effect is! String || !effects.contains(effect)) throw FormatException('Unknown transition "$effect"');
    final s = j['s'] ?? 0;
    if (s is! num || s < 0 || s > maxSeconds) throw const FormatException('A transition\'s "s" is seconds, 0 to 60');
    return StoryTransition(effect, s.toDouble());
  }

  Map<String, dynamic> toJson() => {'effect': effect, 's': s};

  /// Short words: "dissolve 1 s".
  @override
  String toString() => effect == 'cut' ? 'cut' : '$effect ${s == s.roundToDouble() ? s.round() : s} s';

  @override
  bool operator ==(Object other) => other is StoryTransition && other.effect == effect && other.s == s;
  @override
  int get hashCode => Object.hash(effect, s);
}

class StoryAction {
  /// goto, gosub, return, loop, end or stop.
  final String kind;
  final String? scene;

  /// Seconds (num) or a marker's name (String); null: the start.
  final Object? at;
  final bool cut;

  /// How the picture changes on arrival (goto, gosub, loop); null: the arriving picture cue's own.
  final StoryTransition? transition;

  /// For end.
  final String? name;

  /// For loop (null: for ever).
  final int? count;

  /// What to do after a loop's last time, or when a gosub's scene returns.
  final StoryAction? then;

  const StoryAction(
    this.kind, {
    this.scene,
    this.at,
    this.cut = false,
    this.transition,
    this.name,
    this.count,
    this.then,
  });

  static const kinds = ['goto', 'gosub', 'return', 'loop', 'end', 'stop', 'continue'];

  factory StoryAction.fromJson(Object? j) {
    if (j is! Map) throw const FormatException('An action is an object');
    final kind = j['do'];
    if (kind is! String || !kinds.contains(kind)) throw FormatException('Unknown action "$kind"');
    final at = j['at'];
    if (at != null && at is! num && at is! String) throw const FormatException('"at" is seconds or a marker name');
    final count = j['count'];
    if (count != null && (count is! int || count < 1)) throw const FormatException('"count" is a whole number from 1');
    if ((kind == 'goto' || kind == 'gosub') && j['scene'] is! String) {
      throw FormatException('$kind needs a scene');
    }
    if (j['transition'] != null && kind != 'goto' && kind != 'gosub' && kind != 'loop') {
      throw FormatException('$kind has no transition: only a jump to a scene has one');
    }
    return StoryAction(
      kind,
      scene: j['scene'] as String?,
      at: at,
      cut: j['cut'] == true,
      transition: j['transition'] == null ? null : StoryTransition.fromJson(j['transition']),
      name: j['name'] as String?,
      count: count as int?,
      then: j['then'] == null ? null : StoryAction.fromJson(j['then']),
    );
  }

  Map<String, dynamic> toJson() => {
    'do': kind,
    if (scene != null) 'scene': scene,
    if (at != null) 'at': at,
    if (cut) 'cut': true,
    if (transition != null) 'transition': transition!.toJson(),
    if (name != null) 'name': name,
    if (count != null) 'count': count,
    if (then != null) 'then': then!.toJson(),
  };

  /// The scenes this action can lead to ([self] is the scene it's in, for a loop with no scene named).
  Iterable<String> targets(String self) sync* {
    if (scene != null) yield scene!;
    if (kind == 'loop' && scene == null) yield self;
    if (then != null) yield* then!.targets(self);
  }
}

class StoryScene {
  final String id;

  /// The timeline file in the recording.
  final String file;
  final TimelineDoc doc;
  final StoryAction? next;

  /// Marker name to seconds.
  final Map<String, double> markers;

  StoryScene(this.id, this.file, this.doc, this.next)
    : markers = {
        for (final e in doc.events)
          if (e['type'] == 'marker' && e['name'] is String) e['name'] as String: TimelineDoc.timeOf(e),
      };

  double get length => doc.length;

  /// Every action in the scene: its exit and its cues'.
  Iterable<StoryAction> get actions sync* {
    if (next != null) yield next!;
    for (final e in doc.events) {
      yield* actionsOf(e);
    }
  }

  static Iterable<StoryAction> actionsOf(Map<String, dynamic> e) sync* {
    if (e['type'] == 'jump' && e['do'] != null) yield StoryAction.fromJson(e['do']);
    if (e['type'] == 'choice') {
      for (final o in (e['options'] as List? ?? const [])) {
        yield StoryAction.fromJson((o as Map)['do']);
      }
      if (e['default'] != null) yield StoryAction.fromJson(e['default']);
    }
  }
}

class StoryIssue {
  final bool error;
  final String? scene;
  final String message;
  const StoryIssue(this.error, this.scene, this.message);
  @override
  String toString() => '${error ? 'Error' : 'Warning'}${scene == null ? '' : ' in $scene'}: $message';
}

class StoryGraph {
  final String entry;
  final Map<String, Object?> vars;
  final Map<String, StoryScene> scenes;

  /// Where the story map editor draws each scene (x, y). Only the editor reads it; players ignore it.
  final Map<String, (double, double)> layout;

  StoryGraph(this.entry, this.vars, this.scenes, {this.layout = const {}});

  /// One scene, played as it is.
  factory StoryGraph.single(TimelineDoc doc, {String file = 'timeline.json'}) =>
      StoryGraph('main', const {}, {'main': StoryScene('main', file, doc, null)});

  /// Reads graph.json's [text]; [readTimeline] gives the text of a scene's timeline file.
  /// Throws [FormatException] if something isn't a story.
  factory StoryGraph.parse(String text, String Function(String file) readTimeline) {
    final m = jsonDecode(text);
    if (m is! Map || m['scenes'] is! Map) throw const FormatException('Not a story');
    final scenes = <String, StoryScene>{};
    for (final e in (m['scenes'] as Map).entries) {
      final id = '${e.key}', s = e.value;
      if (s is! Map || s['timeline'] is! String) throw FormatException('Scene $id needs a timeline');
      final file = s['timeline'] as String;
      scenes[id] = StoryScene(
        id,
        file,
        TimelineDoc.parse(readTimeline(file)),
        s['next'] == null ? null : StoryAction.fromJson(s['next']),
      );
    }
    final entry = m['entry'];
    if (entry is! String) throw const FormatException('A story needs an entry scene');
    final layout = <String, (double, double)>{};
    final lay = m['layout'];
    if (lay is Map) {
      for (final e in lay.entries) {
        final v = e.value;
        if (scenes.containsKey('${e.key}') && v is List && v.length == 2 && v[0] is num && v[1] is num) {
          layout['${e.key}'] = ((v[0] as num).toDouble(), (v[1] as num).toDouble());
        }
      }
    }
    return StoryGraph(entry, Map<String, Object?>.from((m['vars'] as Map?) ?? const {}), scenes, layout: layout);
  }

  /// graph.json's text (the timelines are their own files).
  String toText() => jsonEncode({
    'format': 1,
    'entry': entry,
    if (vars.isNotEmpty) 'vars': vars,
    'scenes': {
      for (final s in scenes.values)
        s.id: {'timeline': s.file, if (s.next != null) 'next': s.next!.toJson()},
    },
    if (layout.isNotEmpty) 'layout': {for (final e in layout.entries) e.key: [e.value.$1, e.value.$2]},
  });

  /// The names of the Ends, in no particular order.
  Set<String> get ends => {
    for (final s in scenes.values)
      for (final a in s.actions) ..._ends(a),
  };

  static Iterable<String> _ends(StoryAction a) sync* {
    if (a.kind == 'end') yield a.name ?? 'end';
    if (a.then != null) yield* _ends(a.then!);
  }

  /// Whether the story goes round for ever somewhere, so it has no end of its own.
  bool get hasEndlessLoop => scenes.values.any((s) => s.actions.any(_endless));
  static bool _endless(StoryAction a) => (a.kind == 'loop' && a.count == null) || (a.then != null && _endless(a.then!));

  /// What's wrong with it, errors first. [media] is the files the recording holds (null: not checked).
  List<StoryIssue> validate({Set<String>? media}) {
    final out = <StoryIssue>[];
    void err(String? s, String m) => out.add(StoryIssue(true, s, m));
    void warn(String? s, String m) => out.add(StoryIssue(false, s, m));

    if (!scenes.containsKey(entry)) err(null, 'The entry scene "$entry" doesn\'t exist');
    for (final v in vars.keys) {
      if (storyFactNames.contains(v) || v.startsWith('visits')) err(null, '"$v" is a value the player knows; name the variable something else');
    }
    final set = <String>{...vars.keys};
    for (final s in scenes.values) {
      for (final e in s.doc.events) {
        if (e['type'] == 'set_var' && e['name'] is String) set.add(e['name'] as String);
      }
    }

    void checkAction(StoryScene s, StoryAction a, {required bool fromExit}) {
      void target(StoryAction x) {
        if (x.scene != null) {
          final t = scenes[x.scene];
          if (t == null) {
            err(s.id, 'Goes to scene "${x.scene}", which doesn\'t exist');
          } else if (x.at is String && !t.markers.containsKey(x.at)) {
            err(s.id, 'Goes to marker "${x.at}", which "${t.id}" doesn\'t have');
          } else if (x.at is num && (x.at as num) > t.length + 0.001) {
            warn(s.id, 'Goes to ${x.at} s in "${t.id}", which is only ${t.length.toStringAsFixed(1)} s long');
          }
        }
        if (x.kind == 'gosub' && fromExit && x.then == null) {
          err(s.id, 'A scene that calls another at its end needs a "then" to say where it goes after');
        }
        if (x.kind == 'loop' && x.count == null && x.then != null) {
          warn(s.id, 'A loop with no count goes on for ever; its "then" is never reached');
        }
        if (x.kind == 'loop' && fromExit == false && x.scene == null) {
          err(s.id, 'A loop in a cue needs the scene it goes back to');
        }
        if (x.kind == 'continue' && fromExit) {
          err(s.id, '"Keep playing" is for a choice or a jump in a scene; at the scene\'s end there is nothing left to play');
        }
        if (x.then != null) {
          if (x.then!.kind == 'continue') err(s.id, '"Keep playing" can\'t come after a loop or a call, only in a choice or a jump');
          target(x.then!);
        }
      }

      target(a);
    }

    final used = <String>{};
    for (final s in scenes.values) {
      if (s.next != null) checkAction(s, s.next!, fromExit: true);
      for (final p in s.doc.problems(media ?? s.doc.mediaUsed)) {
        err(s.id, p);
      }
      final seen = <String>{};
      for (final e in s.doc.events) {
        final type = e['type'];
        try {
          if (type == 'marker') {
            final n = e['name'];
            if (n is! String || n.isEmpty) {
              err(s.id, 'A marker needs a name');
            } else if (!seen.add(n)) {
              err(s.id, 'Two markers are called "$n"');
            }
          } else if (type == 'set_var') {
            final n = e['name'];
            if (n is! String || !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(n)) {
              err(s.id, 'A variable\'s name is letters, digits and _');
            } else if (storyFactNames.contains(n) || n == 'visits') {
              err(s.id, '"$n" is a value the player knows; name the variable something else');
            }
            if ((e['value'] == null) == (e['add'] == null)) err(s.id, 'set_var has either a value or an add');
          } else if (type == 'jump') {
            checkAction(s, StoryAction.fromJson(e['do']), fromExit: false);
          } else if (type == 'choice') {
            final opts = (e['options'] as List?) ?? const [];
            if (e['default'] == null) err(s.id, 'A choice at ${TimelineDoc.timeOf(e)} s has no default, so silence would stall it');
            if (e['default'] != null) checkAction(s, StoryAction.fromJson(e['default']), fromExit: false);
            for (final o in opts) {
              try {
                used.addAll(Cond.parse('${(o as Map)['when']}').names);
              } on FormatException catch (x) {
                err(s.id, 'Choice at ${e['t']} s: ${x.message}');
              }
              checkAction(s, StoryAction.fromJson((o as Map)['do']), fromExit: false);
            }
            final w = e['window'];
            if (w != null && (w is! num || w < 0)) err(s.id, 'A choice\'s window is a number of seconds');
          }
        } on FormatException catch (x) {
          err(s.id, '${type == 'choice' ? 'Choice' : 'Cue'} at ${e['t']} s: ${x.message}');
        }
      }
    }
    for (final n in used) {
      if (storyFactNames.contains(n)) continue;
      if (n.startsWith('visits.')) {
        if (!scenes.containsKey(n.substring(7))) err(null, '"$n" counts visits to a scene that doesn\'t exist');
        continue;
      }
      if (!set.contains(n)) warn(null, 'A condition uses "$n", which nothing sets');
    }

    if (scenes.containsKey(entry)) {
      final reach = _reach(entry, gosub: true);
      for (final id in scenes.keys) {
        if (!reach.contains(id)) warn(id, 'Nothing leads here');
      }
      for (final s in scenes.values) {
        for (final a in s.actions) {
          _walk(a, (x) {
            if (x.kind == 'gosub' && x.scene != null && scenes.containsKey(x.scene) && _reach(x.scene!, gosub: true).contains(s.id)) {
              warn(s.id, 'May call "${x.scene}" from inside itself, and go on calling');
            }
            if (x.kind == 'loop' && x.count == null && s.length < 0.5) {
              warn(s.id, 'Loops for ever but is under half a second long');
            }
          });
        }
      }
    }
    out.sort((a, b) => (a.error ? 0 : 1) - (b.error ? 0 : 1));
    return out;
  }

  static void _walk(StoryAction a, void Function(StoryAction) f) {
    f(a);
    if (a.then != null) _walk(a.then!, f);
  }

  /// The scenes that can be got to from [from] (itself included).
  Set<String> _reach(String from, {required bool gosub}) {
    final seen = <String>{};
    final todo = [from];
    while (todo.isNotEmpty) {
      final id = todo.removeLast();
      final s = scenes[id];
      if (s == null || !seen.add(id)) continue;
      for (final a in s.actions) {
        _walk(a, (x) {
          if (x.kind == 'gosub' && !gosub) return;
          todo.addAll(x.targets(id).where(scenes.containsKey));
        });
      }
    }
    return seen;
  }
}

/// Where the player goes next.
sealed class StoryStep {
  const StoryStep();
}

/// Play [scene] from [at] seconds. [cut]: stop what's playing and set it up as if from the start; otherwise carry on.
class Go extends StoryStep {
  final String scene;
  final double at;
  final bool cut;

  /// How the picture changes on arrival, if the jump says (null: the picture cue's own).
  final StoryTransition? transition;
  const Go(this.scene, this.at, this.cut, [this.transition]);
  @override
  String toString() => 'Go($scene, $at${cut ? ', cut' : ''}${transition == null ? '' : ', $transition'})';
}

/// The story is over, at an End called [name].
class Ended extends StoryStep {
  final String name;
  const Ended(this.name);
  @override
  String toString() => 'Ended($name)';
}

/// A `choice` or `jump` said to keep playing: the scene goes on as it was, with nothing swapped.
class Stay extends StoryStep {
  const Stay();
  @override
  String toString() => 'Stay';
}

/// Nothing more to do: wait where it is.
class Stopped extends StoryStep {
  const Stopped();
  @override
  String toString() => 'Stopped';
}

class _Frame {
  final String scene;
  final double at;
  final StoryAction? then;
  _Frame(this.scene, this.at, this.then);
}

/// Follows a story: which scene is playing, the calls waiting to return, the story's variables, how many
/// times each scene has been entered and each loop gone round. The player tells it what happened (a scene
/// ended, a cue was reached) and plays what it says.
class StoryRunner {
  final StoryGraph graph;

  /// What the Vessel's phone knows, as [storyFacts] has it; the player updates it as it changes.
  Map<String, Object?> facts;
  final Map<String, Object?> vars;
  final Map<String, int> visits = {};
  final Map<String, int> _loopPasses = {};
  final List<_Frame> _stack = [];

  /// The scene playing.
  late String scene;

  StoryRunner(this.graph, {this.facts = const {}}) : vars = Map.of(graph.vars);

  int get depth => _stack.length;

  /// How many times each loop exit has gone round so far, by the scene it is in (what the Guide's simulator shows).
  Map<String, int> get loopPasses => Map.unmodifiable(_loopPasses);

  /// A copy that goes on on its own from here. The Guide's path explorer branches with it; the player has no use for it.
  StoryRunner copy() {
    final c = StoryRunner(graph, facts: facts);
    c.vars
      ..clear()
      ..addAll(vars);
    c.visits.addAll(visits);
    c._loopPasses.addAll(_loopPasses);
    c._stack.addAll(_stack);
    c.scene = scene;
    return c;
  }

  /// Text that is the same for two runners in the same state: the explorer tells repeated states apart with it.
  /// Counts that only go up (visits, loop passes) stop mattering once they pass [cap] (the biggest number any
  /// condition or loop looks at), so a story that goes round for ever has a finite number of states.
  String stateKey(int cap) {
    int c(int n) => n > cap ? cap : n;
    final v = vars.keys.toList()..sort();
    final vs = visits.keys.toList()..sort();
    final ls = _loopPasses.keys.toList()..sort();
    return [
      scene,
      for (final k in v) '$k=${vars[k]}',
      '|',
      for (final k in vs) '$k:${c(visits[k]!)}',
      '|',
      for (final k in ls) '$k:${c(_loopPasses[k]!)}',
      '|',
      for (final f in _stack) '${f.scene}@${f.at}>${f.then == null ? '' : jsonEncode(f.then!.toJson())}',
    ].join(',');
  }

  /// What conditions see.
  Map<String, Object?> get values => {
    ...vars,
    ...facts,
    for (final id in graph.scenes.keys) 'visits.$id': visits[id] ?? 0,
  };

  /// Starts the story: the entry scene, from the start.
  Go begin() => _enter(graph.entry, 0, true, null);

  Go _enter(String id, double at, bool cut, StoryTransition? transition) {
    scene = id;
    visits[id] = (visits[id] ?? 0) + 1;
    return Go(id, at, cut, transition);
  }

  /// The scene played to its end.
  StoryStep sceneEnded() {
    final a = graph.scenes[scene]!.next;
    if (a == null) return _stack.isNotEmpty ? act(const StoryAction('return'), t: 0) : const Stopped();
    return _over(act(a, t: graph.scenes[scene]!.length, fromExit: true));
  }

  /// Where nothing is left playing, "keep playing" has nothing to keep: the story waits.
  static StoryStep _over(StoryStep s) => s is Stay ? const Stopped() : s;

  /// A `set_var` cue.
  void setVar(Map<String, dynamic> cue) {
    final n = cue['name'] as String;
    if (cue['add'] is num) {
      final cur = vars[n];
      vars[n] = (cur is num ? cur : 0) + (cue['add'] as num);
    } else {
      vars[n] = cue['value'];
    }
  }

  /// A `jump` or `choice` cue; [t] is the time it was reached.
  StoryStep cue(Map<String, dynamic> cue) {
    final t = TimelineDoc.timeOf(cue);
    if (cue['type'] == 'jump') return act(StoryAction.fromJson(cue['do']), t: t);
    final v = values;
    for (final o in (cue['options'] as List? ?? const [])) {
      final m = o as Map;
      if (Cond.parse('${m['when']}').holds(v)) return act(StoryAction.fromJson(m['do']), t: t);
    }
    return act(StoryAction.fromJson(cue['default']), t: t);
  }

  /// Does [a]; [t] is how far into the scene playing it is (where a call comes back to).
  StoryStep act(StoryAction a, {required double t, bool fromExit = false}) {
    switch (a.kind) {
      case 'stop':
        return const Stopped();
      case 'continue':
        return const Stay();
      case 'end':
        _stack.clear();
        return Ended(a.name ?? 'end');
      case 'goto':
        return _enter(a.scene!, _at(a), a.cut, a.transition);
      case 'gosub':
        if (_stack.length >= storyMaxDepth) return const Stopped();
        _stack.add(_Frame(scene, t, a.then));
        return _enter(a.scene!, _at(a), a.cut, a.transition);
      case 'return':
        if (_stack.isEmpty) return const Stopped();
        final f = _stack.removeLast();
        if (f.then != null) {
          scene = f.scene;
          return _over(act(f.then!, t: f.at, fromExit: true));
        }
        scene = f.scene;
        return Go(f.scene, f.at, false);
      case 'loop':
        final key = scene;
        final passes = (_loopPasses[key] ?? 0) + 1;
        if (a.count == null || passes < a.count!) {
          _loopPasses[key] = passes;
          return _enter(a.scene ?? scene, _at(a), a.cut, a.transition);
        }
        _loopPasses.remove(key);
        return a.then == null ? const Stopped() : _over(act(a.then!, t: t, fromExit: fromExit));
    }
    return const Stopped();
  }

  /// Where the scene played to its end would go, worked out without doing anything (no visit counted, no call
  /// pushed, no loop gone round): null when it wouldn't change scene. The player uses it to get the next scene's
  /// first picture ready; if the story then goes elsewhere (a variable changed meanwhile) the guess is dropped.
  Go? peekEnd() {
    final a = graph.scenes[scene]!.next;
    if (a == null) return _stack.isNotEmpty ? _peek(const StoryAction('return'), 0) : null;
    return _peek(a, graph.scenes[scene]!.length);
  }

  /// Where a `jump` or `choice` cue would go now, without doing it (see [peekEnd]).
  Go? peekCue(Map<String, dynamic> cue) {
    final t = TimelineDoc.timeOf(cue);
    if (cue['type'] == 'jump') return _peek(StoryAction.fromJson(cue['do']), t);
    final v = values;
    for (final o in (cue['options'] as List? ?? const [])) {
      final m = o as Map;
      if (Cond.parse('${m['when']}').holds(v)) return _peek(StoryAction.fromJson(m['do']), t);
    }
    return _peek(StoryAction.fromJson(cue['default']), t);
  }

  Go? _peek(StoryAction a, double t) {
    switch (a.kind) {
      case 'goto':
        return Go(a.scene!, _at(a), a.cut, a.transition);
      case 'gosub':
        return _stack.length >= storyMaxDepth ? null : Go(a.scene!, _at(a), a.cut, a.transition);
      case 'return':
        if (_stack.isEmpty) return null;
        final f = _stack.last;
        return f.then != null ? _peek(f.then!, f.at) : Go(f.scene, f.at, false);
      case 'loop':
        final passes = (_loopPasses[scene] ?? 0) + 1;
        if (a.count == null || passes < a.count!) return Go(a.scene ?? scene, _at(a), a.cut, a.transition);
        return a.then == null ? null : _peek(a.then!, t);
    }
    return null;
  }

  double _at(StoryAction a) {
    final s = graph.scenes[a.scene ?? scene]!;
    final at = a.at;
    if (at is num) return at.toDouble();
    if (at is String) return s.markers[at] ?? 0;
    return 0;
  }
}
