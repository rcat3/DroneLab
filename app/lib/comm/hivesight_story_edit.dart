/// The story map editor's model: a story being edited, as scenes (each a timeline) and the ways between them.
/// Everything the editor does to the graph is here, with no widgets, so it can be tested: adding, renaming,
/// deleting, connecting and reordering scenes, the cues that run a story (`marker`, `set_var`, `jump`,
/// `choice`), the checks shown live, promoting a linear recording, and a dry run for the simulate panel.
/// The rules are those of [StoryGraph] (hivesight_story.dart); this only changes what they are checked on.
/// Nothing here can get past a toy or light limit: a scene is still a timeline whose cues go through the
/// same checks as any recording's (and the player's own permission checks when it plays).
library;

import 'hivesight_condition.dart';
import 'hivesight_story.dart';
import 'hivesight_story_play.dart';
import 'hivesight_timeline.dart';

/// What a scene's id may be: it names the scene's file and goes after `visits.` in conditions.
final _sceneId = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_\-]{0,39}$');

/// A variable's name.
final _varName = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

/// Why [id] can't be a scene's id (null: it can).
String? sceneIdError(String id) =>
    _sceneId.hasMatch(id) ? null : 'A scene\'s name is letters, digits, - and _ (up to 40), starting with a letter or digit';

/// Why [name] can't be a variable's (null: it can).
String? varNameError(String name) {
  if (!_varName.hasMatch(name)) return 'A variable\'s name is letters, digits and _, not starting with a digit';
  if (storyFactNames.contains(name) || name == 'visits') return '"$name" is a value the player knows; name the variable something else';
  return null;
}

/// Why [text] isn't a condition (null: it is). An empty one never holds, so it's not an error here: the
/// editor asks for one.
String? conditionError(String text) {
  try {
    Cond.parse(text);
    return null;
  } on FormatException catch (e) {
    return e.message;
  }
}

/// [text] with the name [from] (a variable, or `visits.<scene>`) changed to [to] where it's used as a name:
/// text between quotes is left alone.
String renameInCondition(String text, String from, String to) => text.replaceAllMapped(
  RegExp(r'''"[^"]*"|'[^']*'|[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z0-9_\-]+)*'''),
  (m) => m[0] == from ? to : m[0]!,
);

/// The cues that run a story.
const storyCueTypes = ['marker', 'set_var', 'jump', 'choice'];

bool isStoryCue(Map<String, dynamic> e) => storyCueTypes.contains(e['type']);

String _arrival(StoryAction a) => a.transition == null || a.transition!.isPlain ? '' : ' (${a.transition})';

/// Words for [a], short: "go to toys", "call intro (then end)", "loop 3×", "The End: fin".
String actionSummary(StoryAction a) {
  final at = a.at == null ? '' : (a.at is String ? ' at ${a.at}' : ' at ${a.at} s');
  final base = switch (a.kind) {
    'goto' => 'go to ${a.scene}$at${a.cut ? ' (cut)' : ''}${_arrival(a)}',
    'gosub' => 'call ${a.scene}$at${a.cut ? ' (cut)' : ''}${_arrival(a)}',
    'loop' => '${a.scene == null ? 'loop' : 'go round to ${a.scene}'}${a.count == null ? ' for ever' : ' ${a.count}×'}',
    'return' => 'return',
    'continue' => 'keep playing',
    'end' => 'The End${a.name == null ? '' : ': ${a.name}'}',
    _ => 'wait',
  };
  return a.then == null ? base : '$base, then ${actionSummary(a.then!)}';
}

/// A story cue in one line, for lists and the ruler: "marker low", "score += 2", "go to toys", "choice (2 options)".
String storyCueSummary(Map<String, dynamic> e) {
  try {
    switch (e['type']) {
      case 'marker':
        return 'marker ${e['name'] ?? ''}';
      case 'set_var':
        final v = e['value'];
        return e['add'] != null ? '${e['name']} += ${e['add']}' : '${e['name']} = ${v is String ? '"$v"' : v}';
      case 'jump':
        return actionSummary(StoryAction.fromJson(e['do']));
      case 'choice':
        final n = (e['options'] as List? ?? const []).length;
        return 'choice ($n ${n == 1 ? 'option' : 'options'})';
    }
  } on FormatException {
    return '${e['type']} (can\'t be read)';
  }
  return '${e['type']}';
}

/// How one action is being edited: the form the inspector fills in, which becomes a [StoryAction].
class ActionForm {
  /// goto, gosub, return, loop, end or stop.
  String kind;
  String? scene;

  /// A marker's name, or seconds; null: the scene's start.
  Object? at;
  bool cut;

  /// How the picture changes on arrival (null: the arriving picture cue's own).
  StoryTransition? transition;

  /// For end: its name (empty: "end").
  String name;

  /// For loop: how many times the body plays (null: for ever).
  int? count;

  /// What follows a loop's last time, or a gosub's return.
  ActionForm? then;

  ActionForm(this.kind, {this.scene, this.at, this.cut = false, this.transition, this.name = '', this.count, this.then});

  factory ActionForm.from(StoryAction a) => ActionForm(
    a.kind,
    scene: a.scene,
    at: a.at,
    cut: a.cut,
    transition: a.transition,
    name: a.name ?? '',
    count: a.count,
    then: a.then == null ? null : ActionForm.from(a.then!),
  );

  /// The form for the action in a cue's JSON, or null if it can't be read.
  static ActionForm? fromJson(Object? j) {
    try {
      return ActionForm.from(StoryAction.fromJson(j));
    } on FormatException {
      return null;
    }
  }

  /// What kinds of action take a scene to go to.
  static bool takesScene(String kind) => kind == 'goto' || kind == 'gosub' || kind == 'loop';

  StoryAction build() => StoryAction(
    kind,
    scene: takesScene(kind) ? scene : null,
    at: takesScene(kind) ? at : null,
    cut: takesScene(kind) && cut,
    transition: takesScene(kind) ? transition : null,
    name: kind == 'end' && name.trim().isNotEmpty ? name.trim() : null,
    count: kind == 'loop' ? count : null,
    then: (kind == 'loop' || kind == 'gosub') ? then?.build() : null,
  );
}

/// One way out of a scene, for drawing the map and listing it.
class StoryEdge {
  final String from;

  /// The scene it leads to; null for an End, a Stop or a Return (which go nowhere on the map).
  final String? to;

  /// goto, gosub, loop, return, end or stop.
  final String kind;

  /// Short words for the arrow: "at the end", "12.5 s", "if toy_count >= 2", "×3", "cut".
  final String label;

  /// Where it is written: the scene's exit ([cue] null) or the cue (an index into the scene's events).
  final int? cue;

  /// For a choice's option: its index; -1 for its default; null for anything else.
  final int? option;

  /// The End's name, for an end.
  final String? endName;

  /// It is the `then` of another action (what happens after a loop, or when a call returns).
  final bool follows;

  /// A jump that cuts (stops what the scene left running); any other jump to a scene carries on.
  final bool cut;

  const StoryEdge(this.from, this.to, this.kind, this.label, {this.cue, this.option, this.endName, this.follows = false, this.cut = false});

  @override
  String toString() => '$from -$kind-> ${to ?? endName ?? '.'} [$label]';
}

/// A scene in a story being edited.
class DraftScene {
  String id;
  TimelineDoc doc;

  /// How it is left when it plays to its end (null: it waits there).
  StoryAction? next;

  /// Where it is drawn on the map (null: the editor lays it out).
  double? x, y;

  DraftScene(this.id, this.doc, this.next, {this.x, this.y});

  /// The file it is written to in the recording.
  String get file => 'scenes/$id.json';

  /// The markers its timeline has, by time.
  List<MapEntry<String, double>> get markers {
    final out = [
      for (final e in doc.events)
        if (e['type'] == 'marker' && e['name'] is String && (e['name'] as String).isNotEmpty)
          MapEntry(e['name'] as String, TimelineDoc.timeOf(e)),
    ];
    out.sort((a, b) => a.value.compareTo(b.value));
    return out;
  }

  double get length => doc.length;
}

/// What a sound in the review is about, for the editor's list.
class StoryReview {
  final List<StoryIssue> issues;
  const StoryReview(this.issues);
  List<StoryIssue> get errors => [for (final i in issues) if (i.error) i];
  List<StoryIssue> get warnings => [for (final i in issues) if (!i.error) i];

  /// A story with an error is not saved.
  bool get canSave => errors.isEmpty;

  /// Messages about one scene (null: about the story as a whole).
  List<StoryIssue> about(String? scene) => [for (final i in issues) if (i.scene == scene) i];
}

/// A story being edited. Scenes keep the order they are listed in (it is the order the map lists them and graph.json
/// writes them).
class StoryDraft {
  String entry;
  final Map<String, Object?> vars;
  final Map<String, DraftScene> scenes;

  StoryDraft(this.entry, this.vars, this.scenes);

  /// A copy of [g] to change.
  factory StoryDraft.fromGraph(StoryGraph g) => StoryDraft(
    g.entry,
    Map.of(g.vars),
    {
      for (final s in g.scenes.values)
        s.id: DraftScene(
          s.id,
          s.doc.copy(),
          s.next,
          x: g.layout[s.id]?.$1,
          y: g.layout[s.id]?.$2,
        ),
    },
  );

  /// A linear recording made interactive: its timeline is the entry scene. A recording that loops
  /// (`on_end: loop`) becomes a scene that loops for ever, and one that stops becomes a scene that ends the
  /// story, so it plays as it did.
  factory StoryDraft.promote(TimelineDoc doc, {String id = 'main'}) {
    final d = doc.copy();
    final loops = d.onEnd == 'loop';
    d.onEnd = 'stop';
    return StoryDraft(id, {}, {id: DraftScene(id, d, loops ? const StoryAction('loop') : const StoryAction('end'))});
  }

  /// This story with [doc] in place of [scene]'s timeline (the others are shared, not copied): what the timeline editor
  /// asks about names while a scene is open and not yet handed back.
  StoryDraft withSceneDoc(String scene, TimelineDoc doc) => StoryDraft(entry, vars, {
    for (final e in scenes.entries) e.key: e.key == scene ? DraftScene(scene, doc, e.value.next) : e.value,
  });

  /// A scene to point a new `goto` at: another scene if there is one, else [from] itself.
  String defaultTarget(String from) => scenes.keys.firstWhere((k) => k != from, orElse: () => from);

  /// The story as the checks and the playback read it (copies: later changes don't reach it).
  StoryGraph toGraph() => StoryGraph(
    entry,
    Map.of(vars),
    {for (final s in scenes.values) s.id: StoryScene(s.id, s.file, s.doc.copy(), s.next)},
    layout: positions,
  );

  /// graph.json's text.
  String graphText() => toGraph().toText();

  /// The scenes' timelines, by file name in the recording, as they'll be written.
  Map<String, String> sceneTexts() => {for (final s in scenes.values) s.file: s.doc.toText()};

  /// Where the map draws a scene, if the author placed it ("layout" in graph.json is for the editor; players don't read it).
  Map<String, (double, double)> get positions => {
    for (final s in scenes.values)
      if (s.x != null && s.y != null) s.id: (s.x!, s.y!),
  };

  // ---------------------------------------------------------------------- scenes

  /// A scene id that isn't taken, starting from [base].
  String freeId(String base) {
    final b = _sceneId.hasMatch(base) ? base : 'scene';
    if (!scenes.containsKey(b)) return b;
    for (var n = 2;; n++) {
      final id = '$b-$n';
      if (!scenes.containsKey(id)) return id;
    }
  }

  /// A new scene (an empty one unless [doc] is given); the first scene is the entry. Returns its id.
  String addScene({String? id, TimelineDoc? doc, StoryAction? next}) {
    final name = freeId(id ?? 'scene');
    scenes[name] = DraftScene(name, doc ?? newSceneDoc(), next);
    if (scenes.length == 1) entry = name;
    return name;
  }

  /// The timeline a new scene starts as: a black picture for 10 seconds.
  static TimelineDoc newSceneDoc() => TimelineDoc({}, [
    {
      't': 0.0,
      'type': 'picture',
      'source': {'kind': 'black'},
      'transition': {'effect': 'cut', 's': 0},
    },
    {'t': 10.0, 'type': 'end'},
  ]);

  /// A copy of [id] as a new scene. Returns its id.
  String duplicateScene(String id) {
    final s = scenes[id]!;
    final name = freeId('$id-copy');
    scenes[name] = DraftScene(name, s.doc.copy(), s.next, x: s.x == null ? null : s.x! + 40, y: s.y == null ? null : s.y! + 40);
    return name;
  }

  /// Gives [id] the name [to], changing every action, and condition on `visits.<id>`, that mentions it. Returns why
  /// not (null: done).
  String? renameScene(String id, String to) {
    if (id == to) return null;
    final bad = sceneIdError(to);
    if (bad != null) return bad;
    if (scenes.containsKey(to)) return 'There is a scene called "$to" already';
    final s = scenes[id];
    if (s == null) return 'There is no scene called "$id"';
    // keep the order: rebuild the map
    final old = Map.of(scenes);
    scenes.clear();
    for (final e in old.entries) {
      if (e.key == id) s.id = to;
      scenes[e.key == id ? to : e.key] = e.value;
    }
    if (entry == id) entry = to;
    for (final sc in scenes.values) {
      if (sc.next != null) sc.next = StoryAction.fromJson(_renameIn(sc.next!.toJson(), id, to));
      for (final e in sc.doc.events) {
        if (e['type'] == 'jump' && e['do'] != null) e['do'] = _renameIn(e['do'], id, to);
        if (e['type'] == 'choice') {
          for (final o in (e['options'] as List? ?? const [])) {
            final m = o as Map;
            m['do'] = _renameIn(m['do'], id, to);
            m['when'] = renameInCondition('${m['when']}', 'visits.$id', 'visits.$to');
          }
          if (e['default'] != null) e['default'] = _renameIn(e['default'], id, to);
        }
      }
    }
    return null;
  }

  static Map<String, dynamic> _renameIn(Object? action, String from, String to) {
    final m = Map<String, dynamic>.from(action as Map);
    if (m['scene'] == from) m['scene'] = to;
    if (m['then'] != null) m['then'] = _renameIn(m['then'], from, to);
    return m;
  }

  /// Takes [id] out. Actions that went to it are left as they are, so the checks show where (an error to put right);
  /// the entry moves to the first scene left.
  void deleteScene(String id) {
    scenes.remove(id);
    if (entry == id) entry = scenes.isEmpty ? '' : scenes.keys.first;
  }

  /// Every place that leads to [id]: a scene's exit or a cue in it.
  List<StoryEdge> leadingTo(String id) => [
    for (final e in edges)
      if (e.to == id && e.from != id) e,
  ];

  /// Moves scene [id] to place [index] in the list.
  void moveScene(String id, int index) {
    final keys = scenes.keys.toList();
    final from = keys.indexOf(id);
    if (from < 0) return;
    keys.removeAt(from);
    keys.insert(index.clamp(0, keys.length), id);
    final old = Map.of(scenes);
    scenes
      ..clear()
      ..addEntries([for (final k in keys) MapEntry(k, old[k]!)]);
  }

  // ----------------------------------------------------------------------- flow

  /// Sets how [from] is left when it plays to its end (null: it waits).
  void setExit(String from, StoryAction? a) => scenes[from]!.next = a;

  /// Makes [from]'s exit a `goto` to [to] (carrying on, from the start). What the exit was is replaced.
  void connect(String from, String to) => setExit(from, StoryAction('goto', scene: to));

  /// Sets the story's variable [name] to start as [value] (a number, text or true/false); null takes it out.
  void setVar(String name, Object? value) {
    if (value == null) {
      vars.remove(name);
    } else {
      vars[name] = value;
    }
  }

  /// Changes a variable's name everywhere: its start value, its `set_var` cues and the conditions that read it.
  String? renameVar(String from, String to) {
    final bad = varNameError(to);
    if (bad != null) return bad;
    if (names.contains(to)) return '"$to" is a name used already';
    if (vars.containsKey(from)) {
      final old = Map.of(vars);
      vars
        ..clear()
        ..addEntries([for (final e in old.entries) MapEntry(e.key == from ? to : e.key, e.value)]);
    }
    for (final s in scenes.values) {
      for (final e in s.doc.events) {
        if (e['type'] == 'set_var' && e['name'] == from) e['name'] = to;
        if (e['type'] == 'choice') {
          for (final o in (e['options'] as List? ?? const [])) {
            (o as Map)['when'] = renameInCondition('${o['when']}', from, to);
            if (o['set'] is Map && (o['set'] as Map)['name'] == from) (o['set'] as Map)['name'] = to;
          }
        }
      }
    }
    return null;
  }

  /// The story's variables: those with a start value and those a `set_var` cue or a choice option sets.
  Set<String> get variables => {
    ...vars.keys,
    for (final s in scenes.values)
      for (final e in s.doc.events)
        if (e['type'] == 'set_var' && e['name'] is String)
          e['name'] as String
        else if (e['type'] == 'choice')
          for (final o in (e['options'] as List? ?? const []))
            if (o is Map && o['set'] is Map && (o['set'] as Map)['name'] is String) (o['set'] as Map)['name'] as String,
  };

  /// Names a condition may use: what the phone knows, the story's variables and `visits.<scene>`, so the editor
  /// can offer them.
  List<String> get conditionNames => [
    ...storyFactNames,
    ...(variables.toList()..sort()),
    for (final id in scenes.keys) 'visits.$id',
  ];

  Set<String> get names => {...storyFactNames, ...variables, 'visits'};

  /// The names a condition uses that nothing sets (it would never hold, or always miss).
  Set<String> unknownNames(String condition) {
    try {
      return {
        for (final n in Cond.parse(condition).names)
          if (!conditionNames.contains(n)) n,
      };
    } on FormatException {
      return const {};
    }
  }

  // ------------------------------------------------------------------------ cues

  /// The cue [type] ('marker', 'set_var', 'jump', 'choice') on [scene] at [t] seconds, in its place in time.
  /// Returns its index.
  int addCue(String scene, Map<String, dynamic> cue) => scenes[scene]!.doc.add(cue);

  static Map<String, dynamic> markerCue(double t, String name) => {'t': t, 'type': 'marker', 'name': name};

  static Map<String, dynamic> setVarCue(double t, String name, {Object? value, num? add}) => {
    't': t,
    'type': 'set_var',
    'name': name,
    if (add != null) 'add': add else 'value': value ?? 0,
  };

  static Map<String, dynamic> jumpCue(double t, StoryAction to) => {'t': t, 'type': 'jump', 'do': to.toJson()};

  /// A choice: [options] are (condition, action) pairs, tried in order; [otherwise] is the default a choice must have.
  /// [ask] (`{window, dwell, layout}`) puts it to the viewer instead.
  static Map<String, dynamic> choiceCue(
    double t,
    StoryAction otherwise, {
    List<(String, StoryAction)> options = const [],
    Map<String, dynamic>? ask,
  }) => {
    't': t,
    'type': 'choice',
    'ask': ?ask,
    'options': [
      for (final o in options) {'when': o.$1, 'do': o.$2.toJson()},
    ],
    'default': otherwise.toJson(),
  };

  /// A marker name not used in [scene] yet.
  String freeMarker(String scene, [String base = 'marker']) {
    final taken = {for (final m in scenes[scene]!.markers) m.key};
    if (!taken.contains(base)) return base;
    for (var n = 2;; n++) {
      if (!taken.contains('$base $n')) return '$base $n';
    }
  }

  // ----------------------------------------------------------------------- edges

  /// Every way out of every scene (its exit, and its `jump` and `choice` cues), for the map.
  List<StoryEdge> get edges {
    final out = <StoryEdge>[];
    for (final s in scenes.values) {
      void tryEdges(Object? action, String when, {int? cue, int? option}) {
        try {
          _edges(out, s.id, StoryAction.fromJson(action), when, cue: cue, option: option);
        } on FormatException {
          // a cue the editor can't read is shown by the checks, not drawn
        }
      }

      if (s.next != null) _edges(out, s.id, s.next!, 'at the end');
      for (var i = 0; i < s.doc.events.length; i++) {
        final e = s.doc.events[i];
        final at = '${_sec(TimelineDoc.timeOf(e))} s';
        if (e['type'] == 'jump' && e['do'] != null) {
          tryEdges(e['do'], at, cue: i);
        } else if (e['type'] == 'choice') {
          final opts = (e['options'] as List? ?? const []);
          for (var o = 0; o < opts.length; o++) {
            final m = opts[o] as Map;
            tryEdges(m['do'], 'if ${m['when']}', cue: i, option: o);
          }
          if (e['default'] != null) tryEdges(e['default'], 'otherwise', cue: i, option: -1);
        }
      }
    }
    return out;
  }

  void _edges(List<StoryEdge> out, String from, StoryAction a, String when, {int? cue, int? option, bool follows = false}) {
    final tags = [
      when,
      if (a.cut) 'cut',
      if (a.transition != null && !a.transition!.isPlain) '${a.transition}',
      if (a.at is String) '→ ${a.at}' else if (a.at is num) '→ ${_sec((a.at as num).toDouble())} s',
      if (a.kind == 'loop') a.count == null ? 'for ever' : '×${a.count}',
    ];
    final label = tags.join(' · ');
    switch (a.kind) {
      case 'goto' || 'gosub' || 'loop':
        out.add(StoryEdge(from, a.scene ?? from, a.kind, label, cue: cue, option: option, follows: follows, cut: a.cut));
      case 'end':
        out.add(StoryEdge(from, null, 'end', label, cue: cue, option: option, endName: a.name ?? 'end', follows: follows));
      default:
        out.add(StoryEdge(from, null, a.kind, label, cue: cue, option: option, follows: follows));
    }
    if (a.then != null) {
      _edges(out, from, a.then!, a.kind == 'gosub' ? 'when it returns' : 'after the loop', cue: cue, option: option, follows: true);
    }
  }

  static String _sec(double s) => s == s.roundToDouble() ? s.toInt().toString() : s.toStringAsFixed(1);

  /// Scenes by column for drawing: how many steps each is from the entry (a call or a loop counts as a step), with
  /// the ones nothing leads to in a column of their own at the end. The order within a column is the scenes' order.
  List<List<String>> get layers {
    final depth = <String, int>{};
    if (scenes.containsKey(entry)) {
      depth[entry] = 0;
      final todo = [entry];
      final out = <String, List<String>>{};
      for (final e in edges) {
        if (e.to != null && e.to != e.from) (out[e.from] ??= []).add(e.to!);
      }
      for (var i = 0; i < todo.length; i++) {
        for (final t in out[todo[i]] ?? const <String>[]) {
          if (scenes.containsKey(t) && !depth.containsKey(t)) {
            depth[t] = depth[todo[i]]! + 1;
            todo.add(t);
          }
        }
      }
    }
    final cols = <List<String>>[];
    for (final id in scenes.keys) {
      final d = depth[id];
      if (d == null) continue;
      while (cols.length <= d) {
        cols.add([]);
      }
      cols[d].add(id);
    }
    final loose = [for (final id in scenes.keys) if (!depth.containsKey(id)) id];
    if (loose.isNotEmpty) cols.add(loose);
    return cols;
  }

  // ----------------------------------------------------------------------- checks

  /// What's wrong, live: the story's own checks, and what to look at besides (no End; a choice with an empty
  /// condition). [media] is the files the recording holds (null: not checked).
  StoryReview review({Set<String>? media}) {
    final issues = <StoryIssue>[];
    if (scenes.isEmpty) {
      issues.add(const StoryIssue(true, null, 'The story has no scenes'));
      return StoryReview(issues);
    }
    final g = toGraph();
    issues.addAll(g.validate(media: media));
    if (g.ends.isEmpty && !g.hasEndlessLoop) {
      issues.add(const StoryIssue(false, null, 'No scene reaches an End, so the story only stops where it runs out'));
    }
    for (final s in scenes.values) {
      for (final e in s.doc.events) {
        if (e['type'] == 'choice') {
          for (final o in (e['options'] as List? ?? const [])) {
            if ('${(o as Map)['when']}'.trim().isEmpty) {
              issues.add(StoryIssue(true, s.id, 'A choice at ${_sec(TimelineDoc.timeOf(e))} s has an option with no condition'));
            }
          }
        }
      }
    }
    issues.sort((a, b) => (a.error ? 0 : 1) - (b.error ? 0 : 1));
    return StoryReview(issues);
  }

  // ---------------------------------------------------------------------- simulate

  /// Plays the story on a clock, without a Vessel: [facts] and [vars] override what conditions see.
  StoryPlayback simulate({
    Map<String, Object?> facts = const {},
    Map<String, Object?> vars = const {},
    Map<String, int> visits = const {},
    int? Function(Asking asking)? viewer,
  }) => StoryPlayback(toGraph(), facts: facts, vars: vars, visits: visits, viewer: viewer);

  /// The choices put to the viewer, as (scene, time, cue) in story order, for the simulator to answer.
  List<(String, double, Map<String, dynamic>)> get askedChoices => [
    for (final s in scenes.values)
      for (final e in s.doc.events)
        if (e['type'] == 'choice' && e['ask'] is Map) (s.id, TimelineDoc.timeOf(e), e),
  ];
}

/// The values the simulate panel starts with (what a phone with two toys and a half-full battery might say).
Map<String, Object?> defaultSimulationFacts() => {
  'name': 'Alex',
  'toy_count': 2,
  'toy_level': 0,
  'vibe_count': 2,
  'estim_count': 0,
  'has_vibe': true,
  'has_estim': false,
  'battery': 80,
  'charging': false,
  'hour': 21,
  'minute': 30,
  'weekday': 5,
  'session_s': 0,
};

/// What came of a dry run.
class SimulationResult {
  /// The scenes it went through, in order (a scene entered twice is listed twice).
  final List<String> path;

  /// The End it reached (null: it didn't reach one).
  final String? endName;

  /// It waited somewhere (a scene with no way out, a call with nowhere to return).
  final bool stopped;

  /// It was still going when the time ran out (an endless story, or a very long one).
  final bool timedOut;
  final double seconds;
  final Map<String, Object?> vars;
  const SimulationResult(this.path, this.endName, this.stopped, this.timedOut, this.seconds, this.vars);
}

/// Runs [draft] to its end (or [limit] seconds of story) with [facts] and [vars] and says where it went.
SimulationResult runSimulation(
  StoryDraft draft, {
  Map<String, Object?> facts = const {},
  Map<String, Object?> vars = const {},
  double limit = 3600,
}) {
  final p = draft.simulate(facts: facts, vars: vars)..run(seconds: limit);
  return SimulationResult(
    [for (final e in p.log) if (e.step is Go) (e.step as Go).scene],
    p.endName,
    p.over && p.endName == null,
    !p.over,
    p.clock,
    Map.of(p.runner.vars),
  );
}
