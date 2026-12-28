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
/// happens), `set_var {name, value | add}`, `jump {do}`, and `choice {options: [{when, do, label?, icon?, yaw?, pitch?}],
/// default, ask?}`: at its time the first option whose condition holds is taken, otherwise the default, which a
/// choice must have.
///
/// A choice with an `ask {window?, dwell?, layout?, yaw?, pitch?, size?}` block is put to the viewer instead: every option whose condition
/// holds is shown (its `label` and/or `icon`, laid out as a `row`, a `stack` or a two-across `grid` in front of the viewer; the
/// block's `yaw`/`pitch` degrees move the whole group and `size` scales it, and an option's own `yaw`/`pitch` move it) and the viewer picks one by looking at it for `dwell` seconds (or a button). The scene
/// plays on meanwhile; when `window` seconds pass (or the scene ends first) the default is taken. [StoryRunner.cue]
/// gives an [Asking] for such a choice, and the player tells the runner [StoryRunner.answer] or [StoryRunner.timeout].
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
  'vibe_count',
  'estim_count',
  'has_vibe',
  'has_estim',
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
  'vibe_count': f.vibeCount,
  'estim_count': f.estimCount,
  'has_vibe': f.vibeCount > 0,
  'has_estim': f.estimCount > 0,
  'battery': f.battery < 0 ? null : f.battery,
  'charging': f.charging,
  'hour': f.now.hour,
  'minute': f.now.minute,
  'weekday': f.now.weekday, // 1 Monday .. 7 Sunday
  'session_s': f.sessionSeconds.floor(),
  'elapsed': f.elapsed,
  'remaining': f.remaining,
};

/// The icons an asked choice's options can show (the phone draws each as a small shape of its own).
const storyIcons = ['yes', 'no', 'left', 'right', 'up', 'down', 'door', 'heart', 'star', 'stop', 'play', 'question'];

/// How an asked choice's options are arranged in front of the viewer.
const askLayouts = ['row', 'stack', 'grid'];

/// How far an asked choice's whole group may be moved (degrees, either way) and how big it may be drawn.
const askGroupYawMax = 90.0, askGroupPitchMax = 45.0, askSizeMin = 0.5, askSizeMax = 1.5;

/// An asked choice's defaults: how long the options stay up, and how long the viewer must look to pick one.
const askWindowDefault = 8.0;
const askDwellDefault = 2.0;

/// The most options an asked choice can show.
const askMaxOptions = 4;

/// The longest an option's label can be.
const askMaxLabel = 32;

/// The longest the question shown above the options can be.
const askMaxQuestion = 200;

/// How the picture changes when a jump arrives in a scene: the shape of a picture cue's `transition`.
class StoryTransition {
  /// cut, fade (out through black and in) or dissolve (the new picture over the old); `scene` leaves the picture to the
  /// scene's own cue (the transition is only for [sound] and [toys]).
  final String effect;

  /// How long it takes, 0 to [maxSeconds].
  final double s;

  /// How long the sound and the toys take to change over, 0 (the scene's own cues say) to [maxSeconds]: the music
  /// crosses over to the arriving scene's, and the toys glide from what they were doing to what the arriving scene
  /// says. On a cut, the old sound and toys fade out over it instead of stopping at once.
  final double sound, toys;
  const StoryTransition(this.effect, this.s, {this.sound = 0, this.toys = 0});

  static const effects = ['cut', 'fade', 'dissolve', 'scene'];
  static const maxSeconds = 60.0;

  factory StoryTransition.fromJson(Object? j) {
    if (j is! Map) throw const FormatException('A transition is an object');
    final effect = j['effect'] ?? 'cut';
    if (effect is! String || !effects.contains(effect)) throw FormatException('Unknown transition "$effect"');
    final s = j['s'] ?? 0;
    if (s is! num || s < 0 || s > maxSeconds) throw const FormatException('A transition\'s "s" is seconds, 0 to 60');
    final sound = j['sound_s'] ?? 0, toys = j['toys_s'] ?? 0;
    if (sound is! num || sound < 0 || sound > maxSeconds) throw const FormatException('A transition\'s "sound_s" is seconds, 0 to 60');
    if (toys is! num || toys < 0 || toys > maxSeconds) throw const FormatException('A transition\'s "toys_s" is seconds, 0 to 60');
    return StoryTransition(effect, s.toDouble(), sound: sound.toDouble(), toys: toys.toDouble());
  }

  Map<String, dynamic> toJson() => {'effect': effect, 's': s, if (sound > 0) 'sound_s': sound, if (toys > 0) 'toys_s': toys};

  /// Whether it says nothing worth showing: no picture effect, and no time for sound or toys.
  bool get isPlain => (effect == 'cut' || effect == 'scene') && sound == 0 && toys == 0;

  static String _n(double v) => '${v == v.roundToDouble() ? v.round() : v}';

  /// Short words: "dissolve 1 s", "dissolve 1 s, sound 2 s, toys 3 s".
  @override
  String toString() {
    final parts = [
      if (effect != 'cut' && effect != 'scene') '$effect ${_n(s)} s',
      if (sound > 0) 'sound ${_n(sound)} s',
      if (toys > 0) 'toys ${_n(toys)} s',
    ];
    return parts.isEmpty ? 'cut' : parts.join(', ');
  }

  @override
  bool operator ==(Object other) =>
      other is StoryTransition && other.effect == effect && other.s == s && other.sound == sound && other.toys == toys;
  @override
  int get hashCode => Object.hash(effect, s, sound, toys);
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
        if (e['type'] == 'choice') {
          for (final o in (e['options'] as List?) ?? const []) {
            final w = o is Map ? o['set'] : null;
            if (w is Map && w['name'] is String) set.add(w['name'] as String);
          }
        }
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
              if (o['set'] != null) {
                final w = o['set'];
                final n = w is Map ? w['name'] : null;
                if (n is! String || !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(n)) {
                  err(s.id, 'Choice at ${e['t']} s: an option\'s variable name is letters, digits and _');
                } else if (storyFactNames.contains(n) || n == 'visits') {
                  err(s.id, 'Choice at ${e['t']} s: "$n" is a value the player knows; name the variable something else');
                }
                if (w is Map && (w['value'] == null) == (w['add'] == null)) {
                  err(s.id, 'Choice at ${e['t']} s: an option\'s set has either a value or an add');
                }
              }
            }
            if (e['ask'] != null) _checkAsk(e, opts, (m) => err(s.id, 'Choice at ${e['t']} s: $m'));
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

  /// The mistakes in a choice's `ask` block and its options' labels, icons and places, as messages.
  static void _checkAsk(Map e, List opts, void Function(String) bad) {
    final ask = e['ask'];
    if (ask is! Map) return bad('"ask" is an object');
    for (final k in ask.keys) {
      if (!const {'window', 'dwell', 'layout', 'yaw', 'pitch', 'size', 'question'}.contains(k)) bad('"ask" has no field "$k"');
    }
    final q = ask['question'];
    if (q != null && (q is! String || q.length > askMaxQuestion)) bad('The question is text of up to $askMaxQuestion letters');
    final w = ask['window'], d = ask['dwell'], l = ask['layout'];
    if (w != null && (w is! num || w <= 0 || w > 600)) bad('The window is a number of seconds, up to 600');
    if (d != null && (d is! num || d < 0.5 || d > 10)) bad('The dwell is a number of seconds, 0.5 to 10');
    if (l != null && !askLayouts.contains(l)) bad('The layout is ${askLayouts.join(' or ')}');
    for (final (k, lim) in [('yaw', askGroupYawMax), ('pitch', askGroupPitchMax)]) {
      final x = ask[k];
      if (x != null && (x is! num || x.abs() > lim)) bad('The group\'s $k is degrees, up to ${lim.round()} either way');
    }
    final sz = ask['size'];
    if (sz != null && (sz is! num || sz < askSizeMin || sz > askSizeMax)) bad('The size is a number from $askSizeMin to $askSizeMax');
    if (opts.isEmpty) bad('A choice put to the viewer needs options');
    if (opts.length > askMaxOptions) bad('A choice put to the viewer has at most $askMaxOptions options');
    for (final o in opts) {
      final m = o as Map;
      final label = m['label'], icon = m['icon'];
      if (label != null && (label is! String || label.length > askMaxLabel)) bad('A label is text of up to $askMaxLabel letters');
      if (icon != null && !storyIcons.contains(icon)) bad('Unknown icon "$icon" (${storyIcons.join(', ')})');
      if ((label is! String || label.trim().isEmpty) && icon == null) bad('Each option needs a label or an icon');
      for (final k in const ['yaw', 'pitch']) {
        final x = m[k];
        final lim = k == 'yaw' ? 60 : 40;
        if (x != null && (x is! num || x.abs() > lim)) bad('An option\'s $k is degrees, up to $lim either way');
      }
    }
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

/// An option of an asked choice that is on offer: [index] is its place in the cue's `options`.
class AskedOption {
  final int index;
  final String label;
  final String? icon;

  /// Degrees to move it from its place in the layout (right, up); null: where the layout puts it.
  final double? yaw, pitch;
  const AskedOption(this.index, this.label, this.icon, this.yaw, this.pitch);
  @override
  String toString() => '$index:${label.isEmpty ? '-' : label}${icon == null ? '' : ':$icon'}';
}

/// A choice put to the viewer: [options] are on offer from the cue's time [t] until [closes] (scene seconds: the
/// window's end, or the scene's if that comes first). The player shows them, and calls [StoryRunner.answer] with
/// the one picked, or [StoryRunner.timeout] when nothing is by [closes] or the scene ends.
class Asking extends StoryStep {
  final double t;
  final double closes;
  final double dwell;
  final String layout;
  final List<AskedOption> options;
  final Map<String, dynamic> cue;
  /// The whole group moved [yaw] degrees right and [pitch] up from where the layout puts it, drawn [size] times as big.
  final double yaw, pitch, size;
  const Asking(this.t, this.closes, this.dwell, this.layout, this.options, this.cue, {this.yaw = 0, this.pitch = 0, this.size = 1});

  /// The seconds the options stay up for.
  double get window => closes - t;

  @override
  String toString() => 'ask ${_g(closes)} dwell=${_g(dwell)} $layout ${options.join(' ')}';

  static String _g(double x) => x == x.roundToDouble() ? x.round().toString() : x.toString();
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
    final opts = (cue['options'] as List? ?? const []);
    if (cue['ask'] is Map) {
      final shown = <AskedOption>[
        for (var i = 0; i < opts.length; i++)
          if (Cond.parse('${(opts[i] as Map)['when']}').holds(v)) _asked(i, opts[i] as Map),
      ];
      if (shown.isNotEmpty) {
        final ask = cue['ask'] as Map;
        final window = (ask['window'] as num?)?.toDouble() ?? askWindowDefault;
        final end = graph.scenes[scene]!.length;
        final closes = t + window < end ? t + window : (end > t ? end : t);
        return Asking(
          t,
          closes,
          (ask['dwell'] as num?)?.toDouble() ?? askDwellDefault,
          ask['layout'] as String? ?? askLayouts.first,
          shown,
          cue,
          yaw: (ask['yaw'] as num?)?.toDouble() ?? 0,
          pitch: (ask['pitch'] as num?)?.toDouble() ?? 0,
          size: (ask['size'] as num?)?.toDouble() ?? 1,
        );
      }
      return act(StoryAction.fromJson(cue['default']), t: t);
    }
    for (final o in opts) {
      final m = o as Map;
      if (Cond.parse('${m['when']}').holds(v)) return _take(m, t);
    }
    return act(StoryAction.fromJson(cue['default']), t: t);
  }

  /// Takes the option [o]: its `set` (a variable, as a `set_var` cue has it) is done, then its action.
  StoryStep _take(Map o, double t) {
    if (o['set'] is Map) setVar(Map<String, dynamic>.from(o['set'] as Map));
    return act(StoryAction.fromJson(o['do']), t: t);
  }

  static AskedOption _asked(int i, Map o) => AskedOption(
    i,
    (o['label'] as String?) ?? '',
    o['icon'] as String?,
    (o['yaw'] as num?)?.toDouble(),
    (o['pitch'] as num?)?.toDouble(),
  );

  /// The viewer picked [option] (its `index` in the cue's options) of the [asking] choice; [t] is how far into the
  /// scene playing it is (default: when the choice was put).
  StoryStep answer(Asking asking, int option, {double? t}) {
    if (!asking.options.any((o) => o.index == option)) throw ArgumentError('Option $option was not on offer');
    final o = (asking.cue['options'] as List)[option] as Map;
    return _take(o, t ?? asking.t);
  }

  /// Nothing was picked by [Asking.closes], or the scene ended first ([atEnd]): the default is taken. If the default
  /// is to keep playing and the scene has ended, its exit is taken after all.
  StoryStep timeout(Asking asking, {double? t, bool atEnd = false}) {
    final at = t ?? (atEnd ? graph.scenes[scene]!.length : asking.t);
    final step = act(StoryAction.fromJson(asking.cue['default']), t: at, fromExit: atEnd);
    return atEnd && step is Stay ? sceneEnded() : step;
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
    // An asked choice can't know what the viewer will pick: the guess is what silence does
    for (final o in (cue['ask'] is Map ? const [] : (cue['options'] as List? ?? const []))) {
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
