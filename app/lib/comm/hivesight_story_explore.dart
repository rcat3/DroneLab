/// Works out where a story can go, for the author: which Ends can be reached, by what routes and under which
/// conditions. It is for designing a story; nothing on the Vessel's side uses it.
///
/// [exploreStory] plays the story like the Vessel's player does (the same [StoryRunner]), except that at a `choice`
/// it follows every option and the default, whatever their conditions say, and keeps the route to each place it
/// ends up. Time does not matter to it, only the order of the cues. Each branch says whether the phone facts it was
/// given would really take it (`natural`): an End with a natural route is reached with those facts, one with only
/// other routes needs the facts to change (the conditions on the route say how).
library;

import 'hivesight_condition.dart';
import 'hivesight_story.dart';
import 'hivesight_story_edit.dart' show StoryEdge;
import 'hivesight_timeline.dart';

/// Which exit or cue is meant: (scene, cue index or null for the scene's own exit, option index, -1 for a default).
/// The same triple the editor's map draws arrows by.
typedef EdgeKey = (String from, int? cue, int? option);

/// One step of a route.
class RouteHop {
  /// What was entered: a scene's name, or for the last hop the outcome ("The End: Home").
  final String label;

  /// Whether it is a scene (it can be lit on the map).
  final String? scene;

  /// How it came about: "start", "at the end", "jump at 5 s", "if toy_count >= 2", "otherwise", "keeps playing".
  final String via;

  /// The exit or cue that did it (null for the first scene).
  final EdgeKey? edge;

  /// The facts it was given would take this step (a choice's option that really is the first to hold).
  final bool natural;

  /// For a choice's option: its condition.
  final String? condition;

  const RouteHop(this.label, this.via, {this.scene, this.edge, this.natural = true, this.condition});
}

/// How a story gets from its start to somewhere.
class StoryRoute {
  final List<RouteHop> hops;
  const StoryRoute(this.hops);

  /// Every step is one the given facts would take.
  bool get natural => hops.every((h) => h.natural);

  /// The conditions the choices on the way were taken by, in order.
  List<String> get needs => [for (final h in hops) if (h.condition != null) h.condition!];

  /// The arrows to light on the map.
  Set<EdgeKey> get edges => {for (final h in hops) if (h.edge != null) h.edge!};

  /// The scenes to light on the map.
  Set<String> get scenes => {for (final h in hops) if (h.scene != null) h.scene!};

  /// "intro → fork (if toy_count >= 2) → cave".
  String get text {
    final b = StringBuffer();
    for (var i = 0; i < hops.length; i++) {
      final h = hops[i];
      final note = h.via == 'start' || h.via == 'at the end' ? '' : ' (${h.via})';
      if (i > 0) b.write(h.via == 'keeps playing' ? ' ' : ' → ');
      b.write(h.via == 'keeps playing' ? '(${h.via}${h.condition == null ? '' : ', if ${h.condition}'})' : '${h.label}$note');
    }
    return b.toString();
  }
}

/// Somewhere the story can finish up.
class StoryOutcome {
  /// `end` (The End), `wait` (a scene with no way out) or `forever` (it goes round without end).
  final String kind;

  /// The End's name, or the scene it waits or goes on in.
  final String name;

  /// The shortest route the given facts would really take, if there is one.
  final StoryRoute? natural;

  /// The shortest route at all (it may be the natural one).
  final StoryRoute? any;
  const StoryOutcome(this.kind, this.name, this.natural, this.any);
}

class StoryExploration {
  final List<StoryOutcome> outcomes;

  /// Scenes some route enters, and scenes the given facts would really enter.
  final Set<String> reached, reachedNaturally;

  /// It gave up before looking everywhere (a very big story): what it says may be missing something.
  final bool truncated;

  /// How many states it looked at.
  final int states;
  const StoryExploration(this.outcomes, this.reached, this.reachedNaturally, this.truncated, this.states);

  StoryOutcome? end(String name) {
    for (final o in outcomes) {
      if (o.kind == 'end' && o.name == name) return o;
    }
    return null;
  }

  List<StoryOutcome> get waits => [for (final o in outcomes) if (o.kind == 'wait') o];
  List<StoryOutcome> get endless => [for (final o in outcomes) if (o.kind == 'forever') o];
}

class _Node {
  final StoryRunner r;
  final int idx;
  final _Node? parent;
  final RouteHop hop;
  final int depth;
  final bool natural;

  /// The state it was entered in, as [StoryRunner.stateKey] says it.
  final String key;
  _Node(this.r, this.idx, this.parent, this.hop, this.depth, int cap)
    : natural = (parent?.natural ?? true) && hop.natural,
      key = '$idx|${r.stateKey(cap)}';

  /// This state came up before on the way here: the story is going round.
  bool repeatsOnTheWay() {
    for (_Node? n = parent; n != null; n = n.parent) {
      if (n.key == key) return true;
    }
    return false;
  }

  StoryRoute route([RouteHop? last]) {
    final hops = <RouteHop>[];
    for (_Node? n = this; n != null; n = n.parent) {
      hops.add(n.hop);
    }
    return StoryRoute([...hops.reversed, ?last]);
  }
}

class _Found {
  StoryRoute? natural, any;
}

/// Explores [g]. [facts], [vars] and [visits] are what the phone says and where the variables and visit counts start
/// (what the simulator uses); they decide which branches are `natural`. A story with more than [maxStates] states, or
/// a route longer than [maxScenes] scenes, is cut short (the latter counts as going on for ever).
StoryExploration exploreStory(
  StoryGraph g, {
  Map<String, Object?> facts = const {},
  Map<String, Object?> vars = const {},
  Map<String, int> visits = const {},
  int maxStates = 20000,
  int maxScenes = 120,
}) {
  var cap = 2;
  void number(String s) {
    for (final m in RegExp(r'\d+').allMatches(s)) {
      final n = int.tryParse(m.group(0)!) ?? 0;
      if (n + 1 > cap) cap = n + 1;
    }
  }

  for (final s in g.scenes.values) {
    for (final a in s.actions) {
      for (StoryAction? x = a; x != null; x = x.then) {
        if (x.count != null && x.count! + 1 > cap) cap = x.count! + 1;
      }
    }
    for (final e in s.doc.events) {
      if (e['type'] == 'choice') {
        for (final o in (e['options'] as List? ?? const [])) {
          number('${(o as Map)['when']}');
        }
      }
    }
  }

  final found = <String, _Found>{};
  final names = <String, (String, String)>{};
  final reached = <String>{}, reachedNaturally = <String>{};
  final seen = <String>{};
  final queue = <_Node>[];
  var head = 0;
  var truncated = false;

  void record(String kind, String name, _Node n, RouteHop last) {
    final key = '$kind:$name';
    names[key] = (kind, name);
    final f = found.putIfAbsent(key, _Found.new);
    final nat = n.natural && last.natural;
    if (nat && f.natural == null) f.natural = n.route(last);
    f.any ??= n.route(last);
  }

  int skip(StoryRunner r, double at) {
    final ev = g.scenes[r.scene]!.doc.events;
    var i = 0;
    if (at > 0) {
      while (i < ev.length && TimelineDoc.timeOf(ev[i]) <= at) {
        i++;
      }
    }
    return i;
  }

  void enter(_Node from, StoryRunner r, StoryStep s, String via, EdgeKey? edge, bool natural, String? cond, int cueAt) {
    switch (s) {
      case Go():
        final n = _Node(r, skip(r, s.at), from, RouteHop(s.scene, via, scene: s.scene, edge: edge, natural: natural, condition: cond), from.depth + 1, cap);
        if (n.depth > maxScenes || (n.natural && n.repeatsOnTheWay())) {
          // going round and round (or a route too long to follow): the story doesn't end on its own here
          record('forever', s.scene, from, RouteHop('Goes on for ever', via, edge: edge, natural: natural, condition: cond));
        } else if (seen.add(n.key)) {
          if (queue.length >= maxStates) {
            truncated = true;
          } else {
            queue.add(n);
          }
        }
      case Stay():
        final n = _Node(r, cueAt + 1, from, RouteHop(from.r.scene, 'keeps playing', scene: from.r.scene, edge: edge, natural: natural, condition: cond), from.depth, cap);
        if (seen.add(n.key)) {
          if (queue.length >= maxStates) {
            truncated = true;
          } else {
            queue.add(n);
          }
        }
      case Ended():
        record('end', s.name, from, RouteHop('The End: ${s.name}', via, edge: edge, natural: natural, condition: cond));
      case Asking():
        // act() never asks (only StoryRunner.cue does), so there is nothing to follow here
        break;
      case Stopped():
        record('wait', from.r.scene, from, RouteHop('Waits in ${from.r.scene}', via, edge: edge, natural: natural, condition: cond));
    }
  }

  void expand(_Node n) {
    final sc = g.scenes[n.r.scene]!;
    final ev = sc.doc.events;
    for (var i = n.idx; i < ev.length; i++) {
      final e = ev[i];
      final at = TimelineDoc.timeOf(e);
      final secs = '${at == at.roundToDouble() ? at.toInt() : at.toStringAsFixed(1)} s';
      switch (e['type']) {
        case 'set_var':
          // the node's runner belongs to this walk (a child gets a copy), so it can change
          n.r.setVar(e);
        case 'jump':
          final r = n.r.copy();
          enter(n, r, r.act(StoryAction.fromJson(e['do']), t: at), 'jump at $secs', (sc.id, i, null), true, null, i);
          return;
        case 'choice':
          final opts = (e['options'] as List? ?? const []);
          final v = n.r.values;
          var first = -1;
          final holds = <int>{};
          for (var o = 0; o < opts.length; o++) {
            try {
              if (Cond.parse('${(opts[o] as Map)['when']}').holds(v)) {
                holds.add(o);
                if (first < 0) first = o;
              }
            } on FormatException {
              // an unreadable condition never holds
            }
          }
          // A choice put to the viewer: any option on offer is one they can pick, and silence takes the default
          final asked = e['ask'] is Map;
          for (var o = -1; o < opts.length; o++) {
            final r = n.r.copy();
            final action = StoryAction.fromJson(o < 0 ? e['default'] : (opts[o] as Map)['do']);
            final when = o < 0 ? null : '${(opts[o] as Map)['when']}';
            enter(n, r, r.act(action, t: at), o < 0 ? 'otherwise' : 'if $when', (sc.id, i, o), asked ? (o < 0 || holds.contains(o)) : (o == first || (o < 0 && first < 0)), when, i);
          }
          return;
      }
    }
    final r = n.r.copy();
    enter(n, r, r.sceneEnded(), 'at the end', sc.next == null ? null : (sc.id, null, null), true, null, ev.length);
  }

  final r0 = StoryRunner(g, facts: facts);
  r0.vars.addAll(vars);
  r0.visits.addAll(visits);
  final first = r0.begin();
  final root = _Node(r0, skip(r0, first.at), null, RouteHop(first.scene, 'start', scene: first.scene), 1, cap);
  seen.add(root.key);
  queue.add(root);
  while (head < queue.length) {
    final n = queue[head++];
    reached.add(n.r.scene);
    if (n.natural) reachedNaturally.add(n.r.scene);
    expand(n);
  }

  final out = [
    for (final e in found.entries) StoryOutcome(names[e.key]!.$1, names[e.key]!.$2, e.value.natural, e.value.any),
  ];
  out.sort((a, b) => a.kind == b.kind ? a.name.compareTo(b.name) : a.kind.compareTo(b.kind));
  return StoryExploration(out, reached, reachedNaturally, truncated, queue.length);
}

/// A route to the End called [name] that looks only at which scene leads to which (the map's arrows), for a story that has
/// not been explored: the first one found from the entry. Null if no scene that can be entered writes that End.
StoryRoute? staticRouteToEnd(String entry, List<StoryEdge> edges, String name) {
  final from = <String, List<StoryEdge>>{};
  for (final e in edges) {
    (from[e.from] ??= []).add(e);
  }
  final prev = <String, (String, StoryEdge)?>{entry: null};
  final todo = [entry];
  for (var i = 0; i < todo.length; i++) {
    final id = todo[i];
    for (final e in from[id] ?? const <StoryEdge>[]) {
      if (e.kind == 'end' && e.endName == name) {
        final hops = <RouteHop>[];
        String? at = id;
        while (at != null) {
          final p = prev[at];
          hops.add(RouteHop(at, p == null ? 'start' : p.$2.label, scene: at, edge: p == null ? null : (p.$2.from, p.$2.cue, p.$2.option)));
          at = p?.$1;
        }
        return StoryRoute([...hops.reversed, RouteHop('The End: $name', e.label, edge: (e.from, e.cue, e.option))]);
      }
      final t = e.to;
      if (t != null && !prev.containsKey(t) && from.containsKey(t)) {
        prev[t] = (id, e);
        todo.add(t);
      }
    }
  }
  return null;
}
