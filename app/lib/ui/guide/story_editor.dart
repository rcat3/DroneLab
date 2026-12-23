/// The story map editor (Guide, on a computer): an interactive HiveSight recording drawn as a map of its scenes.
/// Scenes are boxes, the ways between them are arrows, and what is chosen goes in the inspector on the right;
/// each scene opens in the timeline editor, and a simulate panel plays the story without a Vessel. All the rules
/// and edits are in comm/hivesight_story_edit.dart; the format is in docs/development/hivesight-interactive.md.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../comm/hivesight_guide.dart';
import '../../comm/hivesight_recording.dart';
import '../../comm/hivesight_recording_writer.dart';
import '../../comm/hivesight_story.dart';
import '../../comm/hivesight_story_edit.dart';
import '../../comm/hivesight_story_explore.dart';
import '../../comm/hivesight_story_play.dart';
import '../../comm/hivesight_trim.dart';
import '../../comm/hivesight_timeline.dart';
import '../theme.dart';
import 'progress_dialog.dart';
import 'save_recording.dart' show recordingsFolder;
import 'story_forms.dart';
import 'timeline_editor.dart' show SceneEdit, SceneEditing, TimelineEditorPage, mediaKindOf;
import 'timeline_util.dart' show clock, formatBytes, titleWithoutEdited;

const _nodeW = 168.0, _nodeH = 78.0;
const _pillW = 104.0, _pillH = 24.0;

/// Opens the story map on a new story of one scene.
Future<void> startNewStory(BuildContext context, HiveSightGuide g) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => StoryEditorPage(
      g: g,
      source: null,
      draft: StoryDraft.promote(StoryDraft.newSceneDoc(), id: 'intro'),
      files: const [],
      title: 'New story',
      startDirty: true,
    ),
  ),
);

class StoryEditorPage extends StatefulWidget {
  final HiveSightGuide g;

  /// The recording being edited (null: a new one, or a linear recording being made interactive).
  final Recording? source;
  final StoryDraft draft;

  /// The files the recording holds.
  final List<EditedMedia> files;
  final String? title;
  final String about;

  /// A story not kept anywhere yet starts with changes to keep.
  final bool startDirty;
  const StoryEditorPage({
    super.key,
    required this.g,
    required this.source,
    required this.draft,
    required this.files,
    this.title,
    this.about = '',
    this.startDirty = false,
  });

  @override
  State<StoryEditorPage> createState() => _StoryEditorPageState();
}

/// An arrow's place in the story, so the map can say which one is chosen.
typedef _EdgeKey = (String from, int? cue, int? option);

class _StoryEditorPageState extends State<StoryEditorPage> {
  late StoryDraft draft = widget.draft;
  late Recording? _source = widget.source;
  late final Map<String, EditedMedia> _files = {for (final m in widget.files) m.name: m};
  late bool _dirty = widget.startDirty;
  bool _saving = false;

  final _undo = <String>[];
  final _redo = <String>[];
  DateTime? _lastEdit;
  String? _lastMerge;

  String? _sel;

  /// The cue chosen in the inspector (an element of the chosen scene's events).
  Map<String, dynamic>? _selCue;

  /// What the map draws as chosen: the arrow of a cue, or the scene's exit.
  _EdgeKey? _selEdge;

  /// The map is zoomed and panned by this (mouse wheel zooms, dragging empty space pans).
  final _view = TransformationController();
  final _canvasKey = GlobalKey();
  Size _viewport = Size.zero, _content = const Size(800, 520);

  double get _zoom => _view.value.getMaxScaleOnAxis();

  // dragging a scene, and drawing a new arrow
  String? _connectFrom;
  Offset? _connectAt;

  // simulate
  bool _simOpen = false;
  final _facts = defaultSimulationFacts();
  final _simVars = <String, Object?>{};
  final _simVisits = <String, int>{};

  /// What the simulated viewer does at each choice put to them, by "scene@seconds": absent = the first option on
  /// offer, -1 = nobody answers (the default is taken), n = the cue's option n (the default if it isn't on offer).
  final _simAnswers = <String, int>{};
  StoryPlayback? _play;

  /// What "Explore every path" found (with the facts and variables as they were), and the route lit on the map.
  StoryExploration? _explored;
  StoryRoute? _route;
  String? _routeOf;

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  // ----------------------------------------------------------------------------- edits
  String _snapshot() => jsonEncode({'g': draft.graphText(), 's': draft.sceneTexts()});

  /// Run [change] as one step that can be undone. Changes with the same [merge] close together (typing) are one step.
  void _edit(void Function() change, {String? merge}) {
    final now = DateTime.now();
    final joins =
        merge != null &&
        merge == _lastMerge &&
        _lastEdit != null &&
        now.difference(_lastEdit!) < const Duration(seconds: 1) &&
        _undo.isNotEmpty;
    _lastEdit = now;
    _lastMerge = merge;
    if (!joins) {
      _undo.add(_snapshot());
      if (_undo.length > 100) _undo.removeAt(0);
      _redo.clear();
    }
    setState(() {
      change();
      _dirty = true;
      _play = null;
      _explored = null;
      _route = null;
    });
  }

  void _restore(String text) {
    final m = jsonDecode(text) as Map;
    final texts = Map<String, String>.from(m['s'] as Map);
    final g = StoryGraph.parse(m['g'] as String, (f) => texts[f]!);
    draft = StoryDraft.fromGraph(g);
    _sel = draft.scenes.containsKey(_sel) ? _sel : null;
    _selCue = null;
    _selEdge = null;
    _play = null;
    _explored = null;
    _route = null;
    _dirty = true;
  }

  void _step(List<String> from, List<String> to) {
    if (from.isEmpty) return;
    to.add(_snapshot());
    final text = from.removeLast();
    _lastMerge = null;
    setState(() => _restore(text));
  }

  /// Fixes where every scene is drawn, so moving one doesn't move the ones the editor laid out.
  void _freezeLayout() {
    final auto = _autoLayout();
    for (final s in draft.scenes.values) {
      s.x ??= auto[s.id]!.dx;
      s.y ??= auto[s.id]!.dy;
    }
  }

  Map<String, Offset> _autoLayout() {
    final out = <String, Offset>{};
    final cols = draft.layers;
    for (var c = 0; c < cols.length; c++) {
      for (var r = 0; r < cols[c].length; r++) {
        out[cols[c][r]] = Offset(48.0 + c * 340, 48.0 + r * 150);
      }
    }
    return out;
  }

  Rect _rect(String id, Map<String, Offset> auto) {
    final s = draft.scenes[id]!;
    final o = Offset(s.x ?? auto[id]!.dx, s.y ?? auto[id]!.dy);
    return Rect.fromLTWH(o.dx, o.dy, _nodeW, _nodeH);
  }

  void _select(String? id, {Map<String, dynamic>? cue, _EdgeKey? edge}) => setState(() {
    _sel = id;
    _selCue = cue;
    _selEdge = edge;
    _route = null;
    _routeOf = null;
  });

  // ---------------------------------------------------------------------------- scenes
  void _addScene({Offset? at, String? connectFrom}) {
    late String id;
    _edit(() {
      _freezeLayout();
      id = draft.addScene(id: 'scene');
      if (at != null) {
        draft.scenes[id]!
          ..x = math.max(0, at.dx - _nodeW / 2)
          ..y = math.max(0, at.dy - _nodeH / 2);
      } else {
        final auto = _autoLayout();
        var right = 48.0, top = 48.0;
        for (final s in draft.scenes.values) {
          if (s.id == id) continue;
          right = math.max(right, (s.x ?? auto[s.id]!.dx) + _nodeW + 60);
          top = s.y ?? auto[s.id]!.dy;
        }
        draft.scenes[id]!
          ..x = right
          ..y = top;
      }
      if (connectFrom != null) draft.connect(connectFrom, id);
    });
    _select(id);
  }

  Future<void> _deleteScene(String id) async {
    final into = draft.leadingTo(id);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Delete scene "$id"?'),
        content: Text(
          into.isEmpty
              ? 'Its timeline goes with it.'
              : '${into.length} ${into.length == 1 ? 'place leads' : 'places lead'} here. They are left as they are, '
                    'and shown as errors until they are pointed somewhere else.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _edit(() => draft.deleteScene(id));
    _select(null);
  }

  Future<void> _openScene(String id) async {
    final s = draft.scenes[id]!;
    final res = await Navigator.of(context).push<SceneEdit>(
      MaterialPageRoute(
        builder: (_) => TimelineEditorPage(
          g: widget.g,
          source: null,
          doc: s.doc.copy(),
          initialFiles: _files.values.toList(),
          scene: SceneEditing(draft, id),
        ),
      ),
    );
    if (res == null || !mounted) return;
    final changed = res.doc.toText() != s.doc.toText() || res.files.length != _files.length;
    if (!changed) return;
    _edit(() {
      s.doc = res.doc;
      for (final f in res.files) {
        _files[f.name] = f;
      }
    });
  }

  void _connectDrop(String from, Offset at) {
    final auto = _autoLayout();
    String? hit;
    for (final id in draft.scenes.keys) {
      if (_rect(id, auto).inflate(6).contains(at)) hit = id;
    }
    if (hit == from) return;
    if (hit == null) {
      _addScene(at: at, connectFrom: from);
    } else {
      _edit(() => draft.connect(from, hit!));
      _select(from, edge: (from, null, null));
    }
  }

  // ------------------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    final review = draft.review(media: _files.keys.toSet());
    final edges = draft.edges;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && await _leave() && context.mounted) Navigator.of(context).pop();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () => _step(_undo, _redo),
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): () => _step(_redo, _undo),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              title: Text(
                _source != null ? 'Story: ${_source!.title.isEmpty ? 'Untitled' : _source!.title}' : (widget.title ?? 'New story'),
              ),
              actions: [
                IconButton(
                  tooltip: 'Undo (Ctrl+Z)',
                  icon: const Icon(Icons.undo),
                  onPressed: _undo.isEmpty ? null : () => _step(_undo, _redo),
                ),
                IconButton(
                  tooltip: 'Redo (Ctrl+Shift+Z)',
                  icon: const Icon(Icons.redo),
                  onPressed: _redo.isEmpty ? null : () => _step(_redo, _undo),
                ),
                const SizedBox(width: 8),
                _checksButton(review),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () => _addScene(),
                  icon: const Icon(Icons.add),
                  label: const Text('Scene'),
                ),
                TextButton.icon(
                  onPressed: () => setState(() => _simOpen = !_simOpen),
                  icon: Icon(_simOpen ? Icons.keyboard_arrow_down : Icons.play_arrow),
                  label: const Text('Simulate'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _saving || !review.canSave || widget.g.comm.identity == null ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(_saving ? 'Saving…' : 'Save as…'),
                ),
                const SizedBox(width: 12),
              ],
            ),
            body: Column(
              children: [
                if (!review.canSave)
                  Container(
                    width: double.infinity,
                    color: Kc.raised,
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      '${review.errors.length == 1 ? 'A mistake' : '${review.errors.length} mistakes'} to put right '
                      'before it can be saved: ${review.errors.first}',
                      style: const TextStyle(color: Kc.softRed),
                    ),
                  ),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: _canvas(review, edges)),
                      const VerticalDivider(width: 1, color: Kc.line),
                      SizedBox(width: 400, child: _inspector(review, edges)),
                    ],
                  ),
                ),
                if (_simOpen) ...[
                  const Divider(height: 1, color: Kc.line),
                  SizedBox(height: 280, child: _simPanel(review)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _checksButton(StoryReview r) {
    final e = r.errors.length, w = r.warnings.length;
    return TextButton.icon(
      onPressed: r.issues.isEmpty ? null : () => _showChecks(r),
      icon: Icon(
        e > 0 ? Icons.error_outline : (w > 0 ? Icons.warning_amber : Icons.check_circle_outline),
        color: e > 0 ? Kc.softRed : (w > 0 ? Kc.warn : Kc.green),
      ),
      label: Text(
        r.issues.isEmpty
            ? 'No problems'
            : [if (e > 0) '$e ${e == 1 ? 'error' : 'errors'}', if (w > 0) '$w ${w == 1 ? 'warning' : 'warnings'}'].join(', '),
      ),
    );
  }

  Future<void> _showChecks(StoryReview r) => showDialog<void>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('What the checks found'),
      content: SizedBox(
        width: 520,
        child: ListView(shrinkWrap: true, children: [for (final i in r.issues) _issueTile(i, onDone: () => Navigator.pop(d))]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Close'))],
    ),
  );

  Widget _issueTile(StoryIssue i, {VoidCallback? onDone}) => ListTile(
    dense: true,
    leading: Icon(i.error ? Icons.error_outline : Icons.warning_amber, color: i.error ? Kc.softRed : Kc.warn, size: 20),
    title: Text(i.message),
    subtitle: i.scene == null ? null : Text('Scene ${i.scene}'),
    onTap: i.scene != null && draft.scenes.containsKey(i.scene)
        ? () {
            _select(i.scene);
            onDone?.call();
          }
        : null,
  );

  // ------------------------------------------------------------------------ canvas
  Widget _canvas(StoryReview review, List<StoryEdge> edges) {
    final auto = _autoLayout();
    final rects = {for (final id in draft.scenes.keys) id: _rect(id, auto)};
    // an end, stop or return is a small pill under the scene it leaves
    final pills = <(StoryEdge, Rect)>[];
    final perScene = <String, int>{};
    bool leadsOn(StoryEdge e) => e.to != null && rects.containsKey(e.to);
    for (final e in edges.where((e) => !leadsOn(e))) {
      final k = perScene[e.from] = (perScene[e.from] ?? -1) + 1;
      final r = rects[e.from]!;
      pills.add((e, Rect.fromLTWH(r.left + k * (_pillW + 8), r.bottom + 20, _pillW, _pillH)));
    }
    // arrows between scenes: the ones between the same two share the space
    final pairs = <String, List<StoryEdge>>{};
    for (final e in edges.where((e) => leadsOn(e) && e.to != e.from)) {
      (pairs[([e.from, e.to!]..sort()).join('\u0000')] ??= []).add(e);
    }
    final loops = <String, int>{};
    final arrows = <_Arrow>[];
    for (final group in pairs.values) {
      for (var i = 0; i < group.length; i++) {
        final e = group[i];
        final lo = e.from.compareTo(e.to!) <= 0 ? e.from : e.to!;
        final hi = lo == e.from ? e.to! : e.from;
        final geo = _Geo.between(rects[lo]!, rects[hi]!, i - (group.length - 1) / 2, reversed: e.from != lo);
        arrows.add(_Arrow(e, geo));
      }
    }
    for (final e in edges.where((e) => leadsOn(e) && e.to == e.from)) {
      final k = loops[e.from] = (loops[e.from] ?? -1) + 1;
      arrows.add(_Arrow(e, _Geo.loop(rects[e.from]!, k)));
    }
    for (final (e, p) in pills) {
      arrows.add(_Arrow(e, _Geo.straight(rects[e.from]!.bottomLeft + Offset(p.left - rects[e.from]!.left + _pillW / 2, 0), p.topCenter)));
    }
    var w = 800.0, h = 520.0;
    for (final r in [...rects.values, for (final p in pills) p.$2]) {
      w = math.max(w, r.right + 260);
      h = math.max(h, r.bottom + 200);
    }
    final playing = _play?.over == false ? _play!.scene : null;
    _content = Size(w, h);
    return LayoutBuilder(
      builder: (context, box) {
        _viewport = Size(box.maxWidth, box.maxHeight);
        return Stack(
          children: [
            Positioned.fill(
              child: ClipRect(
                child: InteractiveViewer(
                  transformationController: _view,
                  constrained: false,
                  minScale: 0.2,
                  maxScale: 2.5,
                  boundaryMargin: const EdgeInsets.all(600),
                  child: SizedBox(
                    key: _canvasKey,
                    width: w,
                    height: h,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _select(null),
                            child: CustomPaint(
                              painter: _MapPainter(
                                arrows: arrows,
                                selected: _selEdge,
                                route: _route?.edges ?? const {},
                                routeColor: _route?.natural == false ? Kc.warn : Kc.green,
                                connect: _connectFrom == null || _connectAt == null
                                    ? null
                                    : (rects[_connectFrom!]!.centerRight, _connectAt!),
                              ),
                            ),
                          ),
                        ),
                        for (final id in draft.scenes.keys) _node(id, rects[id]!, review, playing == id, _route?.scenes.contains(id) == true),
                        for (final (e, r) in pills) _pill(e, r),
                        for (final a in arrows)
                          if (leadsOn(a.edge)) _arrowLabel(a),
                        if (draft.scenes.isEmpty)
                          const Center(child: Text('No scenes. Add one with + Scene.', style: TextStyle(color: Kc.muted))),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 12,
              bottom: 12,
              child: Material(
                color: Kc.raised,
                borderRadius: BorderRadius.circular(8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(tooltip: 'Zoom out', icon: const Icon(Icons.remove), onPressed: () => _zoomBy(1 / 1.25)),
                    ListenableBuilder(
                      listenable: _view,
                      builder: (_, _) => Tooltip(
                        message: 'Back to 100%',
                        child: InkWell(
                          onTap: () => _setZoom(1),
                          child: SizedBox(width: 48, child: Center(child: Text('${(_zoom * 100).round()}%'))),
                        ),
                      ),
                    ),
                    IconButton(tooltip: 'Zoom in', icon: const Icon(Icons.add), onPressed: () => _zoomBy(1.25)),
                    IconButton(tooltip: 'Fit the whole map', icon: const Icon(Icons.fit_screen), onPressed: _fit),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Zoom around the middle of what is showing.
  void _setZoom(double z) {
    z = z.clamp(0.2, 2.5);
    final m = _view.value, old = _zoom;
    final centre = Offset(_viewport.width / 2, _viewport.height / 2);
    // the point of the map under the centre stays there
    final mapPoint = (centre - Offset(m.getTranslation().x, m.getTranslation().y)) / old;
    final t = centre - mapPoint * z;
    _view.value = Matrix4.identity()
      ..translateByDouble(t.dx, t.dy, 0, 1)
      ..scaleByDouble(z, z, 1, 1);
  }

  void _zoomBy(double f) => _setZoom(_zoom * f);

  void _fit() {
    if (_viewport.isEmpty) return;
    final z = math.min(_viewport.width / _content.width, _viewport.height / _content.height).clamp(0.2, 1.0);
    _view.value = Matrix4.identity()..scaleByDouble(z, z, 1, 1);
  }

  Widget _node(String id, Rect r, StoryReview review, bool playing, bool onRoute) {
    final s = draft.scenes[id]!;
    final issues = review.about(id);
    final bad = issues.any((i) => i.error), warn = issues.isNotEmpty && !bad;
    final sel = _sel == id;
    int count(String type) => s.doc.events.where((e) => e['type'] == type).length;
    final chips = [
      (Icons.flag_outlined, count('marker')),
      (Icons.data_object, count('set_var')),
      (Icons.subdirectory_arrow_right, count('jump')),
      (Icons.call_split, count('choice')),
    ];
    return Positioned(
      left: r.left,
      top: r.top,
      width: r.width,
      height: r.height,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _select(id), // not onTap: that waits to see whether it is a double tap
        onDoubleTap: () => _openScene(id),
        onSecondaryTapUp: (d) => _nodeMenu(id, d.globalPosition),
        onPanStart: (_) {
          _undo.add(_snapshot());
          _redo.clear();
          _lastMerge = null;
          _freezeLayout();
          _select(id);
        },
        onPanUpdate: (d) => setState(() {
          s.x = math.max(0, s.x! + d.delta.dx / _zoom);
          s.y = math.max(0, s.y! + d.delta.dy / _zoom);
          _dirty = true;
        }),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
                decoration: BoxDecoration(
                  color: playing ? const Color(0xFF2B1B33) : Kc.panel,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: bad
                        ? Kc.softRed
                        : (sel ? Kc.pink : (playing ? Kc.green : (onRoute ? (_route!.natural ? Kc.green : Kc.warn) : (warn ? Kc.warn : Kc.line)))),
                    width: sel || playing || bad || onRoute ? 2 : 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (draft.entry == id)
                          const Padding(
                            padding: EdgeInsets.only(right: 4),
                            child: Tooltip(message: 'The scene the story starts with', child: Icon(Icons.home_outlined, size: 16, color: Kc.green)),
                          ),
                        Expanded(
                          child: Text(id, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                        if (bad || warn)
                          Icon(bad ? Icons.error_outline : Icons.warning_amber, size: 15, color: bad ? Kc.softRed : Kc.warn),
                      ],
                    ),
                    Text('${clock(s.length)} long', style: const TextStyle(color: Kc.muted, fontSize: 12)),
                    const Spacer(),
                    Row(
                      children: [
                        for (final (icon, n) in chips)
                          if (n > 0)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Row(
                                children: [
                                  Icon(icon, size: 13, color: Kc.pink),
                                  const SizedBox(width: 2),
                                  Text('$n', style: const TextStyle(fontSize: 11, color: Kc.muted)),
                                ],
                              ),
                            ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            // drag from here to another scene to make this scene go there
            Positioned(
              right: -11,
              top: r.height / 2 - 11,
              child: Tooltip(
                message: 'Drag to a scene to go there, or onto empty space for a new scene',
                child: MouseRegion(
                  cursor: SystemMouseCursors.precise,
                  child: GestureDetector(
                    onPanStart: (d) => setState(() => _connectFrom = id),
                    onPanUpdate: (d) => setState(() => _connectAt = _canvasPoint(d.globalPosition)),
                    onPanEnd: (_) {
                      final from = _connectFrom, at = _connectAt;
                      setState(() {
                        _connectFrom = null;
                        _connectAt = null;
                      });
                      if (from != null && at != null) _connectDrop(from, at);
                    },
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: Kc.raised,
                        shape: BoxShape.circle,
                        border: Border.all(color: Kc.pink),
                      ),
                      child: const Icon(Icons.arrow_forward, size: 13, color: Kc.pink),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Offset _canvasPoint(Offset global) {
    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    return box == null ? global : box.globalToLocal(global);
  }

  Future<void> _nodeMenu(String id, Offset at) async {
    final pick = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: const [
        PopupMenuItem(value: 'open', child: Text('Open the timeline')),
        PopupMenuItem(value: 'entry', child: Text('Start the story here')),
        PopupMenuItem(value: 'dup', child: Text('Duplicate')),
        PopupMenuItem(value: 'del', child: Text('Delete…')),
      ],
    );
    if (!mounted) return;
    switch (pick) {
      case 'open':
        await _openScene(id);
      case 'entry':
        _edit(() => draft.entry = id);
      case 'dup':
        late String c;
        _edit(() => c = draft.duplicateScene(id));
        _select(c);
      case 'del':
        await _deleteScene(id);
    }
  }

  Widget _pill(StoryEdge e, Rect r) {
    final sel = _selEdge == (e.from, e.cue, e.option);
    final missing = e.to != null;
    final color = missing ? Kc.softRed : actionColor(e.kind);
    final text = switch (e.kind) {
      _ when missing => 'No scene "${e.to}"',
      'end' => 'The End: ${e.endName}',
      'return' => 'Return',
      'continue' => 'Keep playing',
      _ => 'Wait',
    };
    return Positioned.fromRect(
      rect: r,
      child: Tooltip(
        message: e.label,
        child: GestureDetector(
          onTap: () => _selectEdge(e),
          child: Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: sel ? color.withValues(alpha: 0.35) : Kc.raised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: color, width: sel ? 2 : 1),
            ),
            child: Text(text, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: color)),
          ),
        ),
      ),
    );
  }

  Widget _arrowLabel(_Arrow a) {
    final e = a.edge;
    final sel = _selEdge == (e.from, e.cue, e.option);
    final text = e.label.length > 30 ? '${e.label.substring(0, 29)}…' : e.label;
    final mid = a.geo.mid;
    return Positioned(
      left: mid.dx - 70,
      top: mid.dy - 10,
      width: 140,
      height: 20,
      child: Center(
        child: Tooltip(
          message: '${e.from} → ${e.to}: ${e.label}',
          child: GestureDetector(
            onTap: () => _selectEdge(e),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: sel ? actionColor(e.kind).withValues(alpha: 0.35) : Kc.bg.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: actionColor(e.kind).withValues(alpha: sel ? 1 : 0.5)),
              ),
              child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Kc.text)),
            ),
          ),
        ),
      ),
    );
  }

  void _selectEdge(StoryEdge e) {
    final cue = e.cue == null ? null : draft.scenes[e.from]!.doc.events[e.cue!];
    _select(e.from, cue: cue, edge: (e.from, e.cue, e.option));
  }

  // --------------------------------------------------------------------- inspector
  Widget _inspector(StoryReview review, List<StoryEdge> edges) {
    final s = _sel == null ? null : draft.scenes[_sel];
    if (s == null) return _storyPanel(review);
    return _scenePanel(s, review);
  }

  Widget _storyPanel(StoryReview review) {
    final varNames = draft.variables.toList()..sort();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('The story', style: TextStyle(fontSize: 18)),
        const SizedBox(height: 4),
        const Text(
          'Click a scene to change it, or drag its round handle to another scene to make it go there. '
          'Double-click a scene to open its timeline. Dashed arrows come from cues inside a scene; solid ones from how it ends.',
          style: TextStyle(color: Kc.dim, fontSize: 12),
        ),
        const SizedBox(height: 16),
        if (draft.scenes.isNotEmpty)
          DropdownButtonFormField<String>(
            key: ValueKey('entry-${draft.entry}'),
            initialValue: draft.scenes.containsKey(draft.entry) ? draft.entry : null,
            isDense: true,
            decoration: const InputDecoration(labelText: 'The story starts in', isDense: true),
            items: [for (final id in draft.scenes.keys) DropdownMenuItem(value: id, child: Text(id))],
            onChanged: (v) => _edit(() => draft.entry = v ?? draft.entry),
          ),
        const SizedBox(height: 20),
        Row(
          children: [
            const Expanded(child: Text('Variables', style: TextStyle(fontSize: 16))),
            TextButton.icon(onPressed: _addVariable, icon: const Icon(Icons.add, size: 16), label: const Text('Add')),
          ],
        ),
        const Text(
          'Numbers, text or true/false that cues change and conditions read. The value here is what it starts as.',
          style: TextStyle(color: Kc.dim, fontSize: 12),
        ),
        if (varNames.isEmpty)
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('None yet.', style: TextStyle(color: Kc.muted))),
        for (final n in varNames) _varRow(n),
        const SizedBox(height: 20),
        _endsSection(review),
        const SizedBox(height: 20),
        const Text('Checks', style: TextStyle(fontSize: 16)),
        if (review.issues.isEmpty)
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Nothing to see to.', style: TextStyle(color: Kc.muted))),
        for (final i in review.issues) _issueTile(i),
        const SizedBox(height: 20),
        OutlinedButton.icon(
          onPressed: () => setState(() {
            _simOpen = true;
          }),
          icon: const Icon(Icons.play_arrow),
          label: const Text('Try the story'),
        ),
      ],
    );
  }

  void _explore() {
    final g = draft.toGraph();
    setState(() {
      _explored = exploreStory(g, facts: Map.of(_facts), vars: Map.of(_simVars), visits: Map.of(_simVisits));
      _route = null;
      _routeOf = null;
    });
  }

  /// Lights a route on the map (again to put it out).
  void _showRoute(String id, StoryRoute? route) => setState(() {
    final off = _routeOf == id;
    _routeOf = off ? null : id;
    _route = off ? null : route;
  });

  /// Every End the story writes, which scenes lead to it and by what route, and (once explored) whether it can be reached.
  Widget _endsSection(StoryReview review) {
    final edges = draft.edges;
    final byEnd = <String, List<StoryEdge>>{};
    for (final e in edges) {
      if (e.kind == 'end') (byEnd[e.endName ?? 'end'] ??= []).add(e);
    }
    final names = byEnd.keys.toList()..sort();
    final x = _explored;
    Widget tile(String id, String title, String? status, Color color, String detail, StoryRoute? route) {
      final open = _routeOf == id;
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: route == null ? null : () => _showRoute(id, route),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Kc.panel,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: open ? color : Kc.line, width: open ? 2 : 1),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
                    if (status != null) Text(status, style: TextStyle(color: color, fontSize: 12)),
                  ],
                ),
                if (detail.isNotEmpty) Text(detail, style: const TextStyle(color: Kc.muted, fontSize: 12)),
                if (open && route != null) ...[
                  const SizedBox(height: 6),
                  Text(route.text, style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
                  if (route.needs.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text('Needs: ${route.needs.join(' and ')}', style: const TextStyle(color: Kc.warn, fontSize: 12)),
                  ],
                ],
              ],
            ),
          ),
        ),
      );
    }

    final rows = <Widget>[];
    for (final n in names) {
      final from = [for (final e in byEnd[n]!) '${e.from} (${e.label})'].join(', ');
      final o = x?.end(n);
      final StoryRoute? route;
      final String? status;
      final Color color;
      if (x == null) {
        route = staticRouteToEnd(draft.entry, edges, n);
        status = route == null ? 'No scene that can be entered leads here' : null;
        color = route == null ? Kc.softRed : Kc.green;
      } else if (o?.natural != null) {
        route = o!.natural;
        status = 'Reached with the phone facts';
        color = Kc.green;
      } else if (o?.any != null) {
        route = o!.any;
        status = 'Only if the facts change';
        color = Kc.warn;
      } else {
        route = null;
        status = 'No path gets here';
        color = Kc.softRed;
      }
      rows.add(tile('end:$n', 'The End: $n', status, color, 'from $from', route));
    }
    if (x != null) {
      for (final o in x.waits) {
        rows.add(
          tile('wait:${o.name}', 'Waits in ${o.name}', o.natural != null ? 'Reached with the phone facts' : 'Only if the facts change',
              o.natural != null ? Kc.warn : Kc.muted, 'Nothing leads out of it, so the story stops there', o.natural ?? o.any),
        );
      }
      for (final o in x.endless) {
        rows.add(
          tile('forever:${o.name}', 'Goes on for ever in ${o.name}', o.natural != null ? 'Reached with the phone facts' : 'Only if the facts change',
              o.natural != null ? Kc.warn : Kc.muted, 'It goes round without reaching an End; the Vessel leaves when they want', o.natural ?? o.any),
        );
      }
    }
    final never = x == null ? const <String>[] : [for (final id in draft.scenes.keys) if (!x.reached.contains(id)) id];
    final onlyIf = x == null ? const <String>[] : [for (final id in draft.scenes.keys) if (x.reached.contains(id) && !x.reachedNaturally.contains(id)) id];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(child: Text('Ends', style: TextStyle(fontSize: 16))),
            TextButton.icon(
              onPressed: review.canSave ? _explore : null,
              icon: const Icon(Icons.account_tree_outlined, size: 16),
              label: const Text('Explore every path'),
            ),
          ],
        ),
        Text(
          x == null
              ? 'Click an End to light a route to it on the map. Explore every path follows each option of each choice, whatever its condition, '
                    'and says which Ends can be reached, with the phone facts and variables set under Simulate or only if they change.'
              : 'Followed ${x.states} states. Green: the phone facts you set under Simulate would really get there. Amber: it needs other facts (click for the conditions). '
                    'Change a fact and explore again.',
          style: const TextStyle(color: Kc.dim, fontSize: 12),
        ),
        if (names.isEmpty && (x == null || (x.waits.isEmpty && x.endless.isEmpty)))
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('No scene says The End.', style: TextStyle(color: Kc.muted))),
        ...rows,
        if (x != null && x.truncated)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('The story is so big that exploring stopped early; something may be missing.', style: TextStyle(color: Kc.warn, fontSize: 12)),
          ),
        if (never.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('No path enters: ${never.join(', ')}', style: const TextStyle(color: Kc.softRed, fontSize: 12)),
          ),
        if (onlyIf.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Only entered if the facts change: ${onlyIf.join(', ')}', style: const TextStyle(color: Kc.warn, fontSize: 12)),
          ),
      ],
    );
  }

  Widget _varRow(String n) {
    final start = draft.vars[n];
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Tooltip(
              message: 'Click to rename',
              child: InkWell(onTap: () => _renameVariable(n), child: Text(n, overflow: TextOverflow.ellipsis)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: StoryField(
              label: 'Starts as',
              value: start == null ? '0' : (start is num && start == start.roundToDouble() ? '${start.round()}' : '$start'),
              onChanged: (v) => _edit(() {
                final x = v.trim();
                draft.setVar(n, num.tryParse(x) ?? (x == 'true' ? true : (x == 'false' ? false : v)));
              }, merge: 'var-$n'),
            ),
          ),
          IconButton(
            tooltip: 'Rename',
            icon: const Icon(Icons.edit_outlined, size: 18),
            onPressed: () => _renameVariable(n),
          ),
          IconButton(
            tooltip: 'Take out its start value (cues that use it keep working: it starts as nothing)',
            icon: const Icon(Icons.delete_outline, size: 18),
            onPressed: draft.vars.containsKey(n) ? () => _edit(() => draft.vars.remove(n)) : null,
          ),
        ],
      ),
    );
  }

  Future<String?> _ask(String title, String label, {String initial = '', String? Function(String)? check}) async {
    final c = TextEditingController(text: initial);
    String? err;
    final out = await showDialog<String>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 340,
            child: TextField(
              controller: c,
              autofocus: true,
              decoration: InputDecoration(labelText: label, errorText: err),
              onSubmitted: (_) {
                final why = check?.call(c.text.trim());
                if (why != null) {
                  setState(() => err = why);
                } else {
                  Navigator.pop(d, c.text.trim());
                }
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final why = check?.call(c.text.trim());
                if (why != null) {
                  setState(() => err = why);
                } else {
                  Navigator.pop(d, c.text.trim());
                }
              },
              child: const Text('OK'),
            ),
          ],
        ),
      ),
    );
    c.dispose();
    return out;
  }

  Future<void> _addVariable() async {
    final n = await _ask(
      'A new variable',
      'Name',
      check: (v) => varNameError(v) ?? (draft.variables.contains(v) ? '"$v" is a variable already' : null),
    );
    if (n == null || !mounted) return;
    _edit(() => draft.setVar(n, 0));
  }

  Future<void> _renameVariable(String from) async {
    final n = await _ask('Rename "$from"', 'New name', initial: from, check: (v) => v == from ? null : varNameError(v) ?? (draft.names.contains(v) ? '"$v" is used already' : null));
    if (n == null || n == from || !mounted) return;
    _edit(() => draft.renameVar(from, n));
  }

  Widget _scenePanel(DraftScene s, StoryReview review) {
    final issues = review.about(s.id);
    final exit = ActionForm.from(s.next ?? const StoryAction('stop'));
    final events = s.doc.events;
    final cues = [for (final e in events) if (isStoryCue(e)) e];
    return ListView(
      key: ValueKey('scene-${s.id}'),
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(child: Text('Scene ${s.id}', style: const TextStyle(fontSize: 18), overflow: TextOverflow.ellipsis)),
            IconButton(
              tooltip: 'Rename',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () async {
                final n = await _ask('Rename "${s.id}"', 'New name', initial: s.id, check: (v) => v == s.id ? null : sceneIdError(v) ?? (draft.scenes.containsKey(v) ? 'There is a scene called "$v" already' : null));
                if (n == null || n == s.id || !mounted) return;
                _edit(() => draft.renameScene(s.id, n));
                _select(n);
              },
            ),
          ],
        ),
        Text('${clock(s.length)} long', style: const TextStyle(color: Kc.muted)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton.icon(onPressed: () => _openScene(s.id), icon: const Icon(Icons.movie_edit, size: 18), label: const Text('Open the timeline')),
            if (draft.entry != s.id)
              OutlinedButton.icon(
                onPressed: () => _edit(() => draft.entry = s.id),
                icon: const Icon(Icons.home_outlined, size: 18),
                label: const Text('Start here'),
              ),
            OutlinedButton.icon(
              onPressed: () {
                late String c;
                _edit(() => c = draft.duplicateScene(s.id));
                _select(c);
              },
              icon: const Icon(Icons.copy, size: 18),
              label: const Text('Duplicate'),
            ),
            OutlinedButton.icon(
              onPressed: () => _deleteScene(s.id),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('Delete'),
            ),
            IconButton(
              tooltip: 'Earlier in the list (the map lists scenes in this order)',
              icon: const Icon(Icons.arrow_back),
              onPressed: draft.scenes.keys.first == s.id
                  ? null
                  : () => _edit(() => draft.moveScene(s.id, draft.scenes.keys.toList().indexOf(s.id) - 1)),
            ),
            IconButton(
              tooltip: 'Later in the list',
              icon: const Icon(Icons.arrow_forward),
              onPressed: draft.scenes.keys.last == s.id
                  ? null
                  : () => _edit(() => draft.moveScene(s.id, draft.scenes.keys.toList().indexOf(s.id) + 1)),
            ),
          ],
        ),
        for (final i in issues) _issueTile(i),
        const SizedBox(height: 16),
        Text('When it plays to its end', style: TextStyle(fontSize: 16, color: _selEdge == (s.id, null, null) ? Kc.pink : Kc.text)),
        ActionEditor(
          draft: draft,
          from: s.id,
          form: exit,
          onChanged: () => _edit(() {
            final a = exit.build();
            s.next = a.kind == 'stop' ? null : a;
          }, merge: 'exit-${s.id}'),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            const Expanded(child: Text('Story cues in this scene', style: TextStyle(fontSize: 16))),
            PopupMenuButton<String>(
              tooltip: 'Add a cue',
              icon: const Icon(Icons.add_circle_outline),
              onSelected: (type) {
                final t = type == 'marker' || type == 'set_var' ? 0.0 : double.parse(s.length.toStringAsFixed(2));
                final cue = newStoryCue(draft, s.id, type, t);
                _edit(() => draft.addCue(s.id, cue));
                setState(() => _selCue = cue);
              },
              itemBuilder: (_) => [
                for (final (type, label) in const [
                  ('marker', 'Marker'),
                  ('set_var', 'Set a variable'),
                  ('jump', 'Jump'),
                  ('choice', 'Choice'),
                ])
                  PopupMenuItem(value: type, child: Row(children: [Icon(storyCueIcon(type), size: 18), const SizedBox(width: 8), Text(label)])),
              ],
            ),
          ],
        ),
        const Text(
          'Markers are places others can jump to. Place them exactly in the timeline editor, which shows these cues as flags on its ruler.',
          style: TextStyle(color: Kc.dim, fontSize: 12),
        ),
        if (cues.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('None.', style: TextStyle(color: Kc.muted))),
        for (final c in cues) _cueTile(s, c),
      ],
    );
  }

  Widget _cueTile(DraftScene s, Map<String, dynamic> c) {
    final open = identical(c, _selCue);
    return Card(
      color: open ? Kc.raised : Kc.panel,
      margin: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            dense: true,
            leading: Icon(storyCueIcon('${c['type']}'), color: Kc.pink),
            title: Text(storyCueSummary(c), overflow: TextOverflow.ellipsis),
            subtitle: Text('at ${clock(TimelineDoc.timeOf(c))}'),
            trailing: IconButton(
              tooltip: 'Remove this cue',
              icon: const Icon(Icons.delete_outline, size: 18),
              onPressed: () {
                _edit(() => s.doc.events.removeWhere((e) => identical(e, c)));
                if (open) setState(() => _selCue = null);
              },
            ),
            onTap: () => setState(() {
              _selCue = open ? null : c;
              _selEdge = null;
            }),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: StoryCueEditor(
                draft: draft,
                scene: s.id,
                cue: c,
                edit: (fn) => _edit(fn, merge: 'cue'),
                onTime: (t) => _edit(() {
                  final i = s.doc.events.indexWhere((e) => identical(e, c));
                  if (i >= 0) s.doc.move(i, t);
                }, merge: 'cue-time'),
              ),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------- simulate
  void _simStart() {
    final graph = draft.review(media: _files.keys.toSet());
    if (!graph.canSave) return;
    setState(() {
      late final StoryPlayback p;
      p = draft.simulate(
        facts: Map.of(_facts),
        vars: Map.of(_simVars),
        visits: Map.of(_simVisits),
        viewer: (a) {
          final answer = _simAnswers['${p.scene}@${TimelineDoc.timeOf(a.cue)}'];
          if (answer == null) return a.options.first.index;
          if (answer < 0) return null;
          return a.options.any((o) => o.index == answer) ? answer : null;
        },
      );
      _play = p;
    });
  }

  void _simStep() {
    if (_play == null || _play!.over) _simStart();
    setState(() => _play?.step());
  }

  void _simRun() {
    if (_play == null || _play!.over) _simStart();
    setState(() => _play?.run());
  }

  /// One choice put to the viewer, and what the simulated viewer does at it.
  Widget _viewerPicker(String scene, double t, Map<String, dynamic> cue) {
    final key = '$scene@$t';
    final opts = [for (final o in (cue['options'] as List? ?? const [])) o as Map];
    String name(int i) {
      final o = opts[i];
      final l = '${o['label'] ?? ''}'.trim();
      return l.isNotEmpty ? l : '${o['icon'] ?? 'Option ${i + 1}'}';
    }

    final cur = _simAnswers[key];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DropdownButtonFormField<int?>(
        key: ValueKey('$key/$cur'),
        initialValue: cur != null && cur < opts.length ? cur : null,
        isDense: true,
        isExpanded: true,
        decoration: InputDecoration(labelText: '$scene, at ${t.toStringAsFixed(t == t.roundToDouble() ? 0 : 1)} s', isDense: true),
        items: [
          const DropdownMenuItem<int?>(value: null, child: Text('Picks the first option on offer')),
          const DropdownMenuItem<int?>(value: -1, child: Text('Says nothing (the Otherwise is taken)')),
          for (var i = 0; i < opts.length; i++) DropdownMenuItem<int?>(value: i, child: Text('Looks at "${name(i)}"')),
        ],
        onChanged: (v) => setState(() {
          if (v == null) {
            _simAnswers.remove(key);
          } else {
            _simAnswers[key] = v;
          }
          _play = null;
        }),
      ),
    );
  }

  Widget _counter(String name, String value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: Kc.panel, borderRadius: BorderRadius.circular(6), border: Border.all(color: Kc.line)),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '$name ', style: const TextStyle(color: Kc.muted)),
          TextSpan(text: value, style: const TextStyle(color: Kc.text)),
        ],
      ),
      style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
    ),
  );

  Widget _simPanel(StoryReview review) {
    final p = _play;
    final visited = {for (final e in p?.log ?? const <StoryEvent>[]) if (e.step is Go) (e.step as Go).scene};
    final lines = <(double, String)>[];
    if (p != null) {
      for (final e in p.log) {
        final s = e.step;
        lines.add((e.at, switch (s) {
          Go() =>
            'Go to ${s.scene}${s.at > 0 ? ' at ${s.at.toStringAsFixed(1)} s' : ''}${s.cut ? ' (cut)' : ''}'
                '${s.transition == null || s.transition!.isPlain ? '' : ', ${s.transition}'}',
          Ended() => 'The End: ${s.name}',
          _ => 'Waits here',
        }));
      }
      for (final n in p.notes) {
        lines.add((n.at, '  ${n.scene}: ${n.text}'));
      }
      lines.sort((a, b) => a.$1.compareTo(b.$1));
    }
    final result = p == null
        ? null
        : p.endName != null
        ? 'Reached the End "${p.endName}" after ${clock(p.clock)}.'
        : p.over
        ? 'Stopped in "${p.scene}" after ${clock(p.clock)}: nothing leads out of it.'
        : 'Still going after ${clock(p.clock)}, in "${p.scene}".';
    final unvisited = p == null ? const <String>[] : [for (final id in draft.scenes.keys) if (!visited.contains(id)) id];
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 460,
            child: ListView(
              children: [
                const Text('What the phone says', style: TextStyle(color: Kc.muted)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final k in const ['toy_count', 'vibe_count', 'estim_count', 'toy_level', 'battery', 'hour', 'minute', 'weekday', 'session_s'])
                      SizedBox(
                        width: 100,
                        child: StoryField(
                          label: k,
                          value: _facts[k] == null ? '' : '${_facts[k]}',
                          onChanged: (v) => setState(() {
                            _facts[k] = v.trim().isEmpty ? null : num.tryParse(v.trim());
                            // has_vibe / has_estim follow their counts, so the two never disagree
                            if (k == 'vibe_count' || k == 'estim_count') {
                              _facts['has_${k.substring(0, k.indexOf('_'))}'] = ((_facts[k] as num?) ?? 0) > 0;
                            }
                            _play = null;
                            _explored = null;
                          }),
                        ),
                      ),
                    SizedBox(
                      width: 100,
                      child: StoryField(
                        label: 'name',
                        value: '${_facts['name'] ?? ''}',
                        onChanged: (v) => setState(() {
                          _facts['name'] = v.isEmpty ? null : v;
                          _play = null;
                          _explored = null;
                        }),
                      ),
                    ),
                    FilterChip(
                      label: const Text('charging'),
                      selected: _facts['charging'] == true,
                      onSelected: (v) => setState(() {
                        _facts['charging'] = v;
                        _play = null;
                        _explored = null;
                      }),
                    ),
                  ],
                ),
                if (draft.variables.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  const Text('Variables, starting as', style: TextStyle(color: Kc.muted)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final n in (draft.variables.toList()..sort()))
                        SizedBox(
                          width: 100,
                          child: StoryField(
                            label: n,
                            value: '${_simVars[n] ?? draft.vars[n] ?? 0}',
                            onChanged: (v) => setState(() {
                              final x = v.trim();
                              _simVars[n] = num.tryParse(x) ?? (x == 'true' ? true : (x == 'false' ? false : v));
                              _play = null;
                              _explored = null;
                            }),
                          ),
                        ),
                    ],
                  ),
                ],
                if (draft.askedChoices.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  const Text('The viewer, when asked', style: TextStyle(color: Kc.muted)),
                  const SizedBox(height: 6),
                  for (final c in draft.askedChoices) _viewerPicker(c.$1, c.$2, c.$3),
                ],
                if (draft.scenes.isNotEmpty)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    dense: true,
                    shape: const Border(),
                    collapsedShape: const Border(),
                    title: const Text('Visits, starting as', style: TextStyle(color: Kc.muted, fontSize: 14)),
                    subtitle: const Text(
                      'How many times a scene counts as visited before the story begins (visits.<scene>), to test a later visit.',
                      style: TextStyle(color: Kc.dim, fontSize: 11),
                    ),
                    childrenPadding: const EdgeInsets.only(bottom: 8),
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final id in draft.scenes.keys)
                              SizedBox(
                                width: 100,
                                child: StoryField(
                                  label: 'visits.$id',
                                  value: '${_simVisits[id] ?? 0}',
                                  onChanged: (v) => setState(() {
                                    final n = int.tryParse(v.trim());
                                    if (n == null || n <= 0) {
                                      _simVisits.remove(id);
                                    } else {
                                      _simVisits[id] = n;
                                    }
                                    _play = null;
                                    _explored = null;
                                  }),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                if (p != null) ...[
                  const SizedBox(height: 6),
                  const Text('Now', style: TextStyle(color: Kc.muted)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final n in (draft.variables.toList()..sort())) _counter(n, '${p.runner.vars[n] ?? '–'}'),
                      for (final id in draft.scenes.keys)
                        if ((p.runner.visits[id] ?? 0) > 0) _counter('visits.$id', '${p.runner.visits[id]}'),
                      for (final e in p.runner.loopPasses.entries) _counter('loops in ${e.key}', '${e.value}'),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const VerticalDivider(width: 24, color: Kc.line),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: review.canSave ? _simStep : null,
                      icon: const Icon(Icons.skip_next),
                      label: const Text('Step'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: review.canSave ? _simRun : null,
                      icon: const Icon(Icons.fast_forward),
                      label: const Text('Run to the end'),
                    ),
                    const SizedBox(width: 8),
                    TextButton(onPressed: p == null ? null : () => setState(() => _play = null), child: const Text('Reset')),
                    const Spacer(),
                    if (!review.canSave) const Text('Put the errors right first', style: TextStyle(color: Kc.softRed)),
                  ],
                ),
                const SizedBox(height: 6),
                if (result != null) Text(result, style: TextStyle(color: p!.endName != null ? Kc.green : Kc.warn)),
                if (p != null && unvisited.isNotEmpty)
                  Text('Not visited: ${unvisited.join(', ')}', style: const TextStyle(color: Kc.muted, fontSize: 12)),
                const SizedBox(height: 6),
                Expanded(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: Kc.panel, borderRadius: BorderRadius.circular(8)),
                    child: p == null
                        ? const Text(
                            'Step plays on to the next scene; Run plays to the end (a story that loops for ever stops after an hour of story). '
                            'The scene it is in is lit on the map. The log shows each scene change, variable set and choice.',
                            style: TextStyle(color: Kc.dim, fontSize: 12),
                          )
                        : ListView(
                            children: [
                              for (final l in lines)
                                Text('${clock(l.$1)}  ${l.$2}', style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------------- saving
  Future<bool> _leave() async {
    if (!_dirty) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Save your changes?'),
        content: const Text('This story has changes that have not been saved. If you leave now they are lost.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, 'cancel'), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(d, 'discard'), child: const Text('Leave without saving')),
          FilledButton(onPressed: () => Navigator.pop(d, 'save'), child: const Text('Save…')),
        ],
      ),
    );
    if (choice == 'discard') return true;
    if (choice == 'save') {
      await _save();
      return !_dirty;
    }
    return false;
  }

  Future<void> _save() async {
    final me = widget.g.comm.identity;
    if (me == null) return;
    final src = _source;
    final mine = src != null && listEquals(me.publicKey, src.authorKey);
    final plain = src == null ? (widget.title ?? 'New story') : titleWithoutEdited(src.title);
    final title = TextEditingController(text: src == null ? plain : '$plain (edited)');
    var titleTyped = false;
    final about = TextEditingController(text: src?.description ?? widget.about);
    final folder = await recordingsFolder();
    if (!mounted) return;
    var over = false, trim = false;
    final hasVideo = _files.keys.any((n) => mediaKindOf(n) == 'video');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setState) => AlertDialog(
          title: const Text('Save the story'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: title,
                    decoration: const InputDecoration(labelText: 'Title'),
                    maxLength: 80,
                    onChanged: (_) => titleTyped = true,
                  ),
                  TextField(
                    controller: about,
                    decoration: const InputDecoration(labelText: 'Description'),
                    minLines: 2,
                    maxLines: 5,
                    maxLength: maxRecordingDescription,
                  ),
                  if (src != null)
                    RadioGroup<bool>(
                      groupValue: over,
                      onChanged: (v) => setState(() {
                        over = v ?? over;
                        if (!titleTyped) title.text = over ? plain : '$plain (edited)';
                      }),
                      child: Column(
                        children: [
                          const RadioListTile<bool>(
                            value: false,
                            title: Text('Save as a new file'),
                            subtitle: Text('The original stays as it is.'),
                          ),
                          RadioListTile<bool>(
                            value: true,
                            enabled: mine,
                            title: const Text('Save over the original'),
                            subtitle: Text(
                              mine ? 'The original is replaced.' : "It's someone else's recording: it can only be saved as yours, as a new file.",
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (hasVideo && canTrimVideos)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: trim,
                      onChanged: (v) => setState(() => trim = v ?? trim),
                      title: const Text('Cut each video down to the part used'),
                      subtitle: const Text(
                        "Makes the file much smaller, without re-encoding. The videos can't be made longer afterwards.",
                      ),
                    ),
                  Text('Signed with your key, so it will say it is yours. It goes in $folder.', style: const TextStyle(color: Kc.muted)),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    final t = title.text.trim(), a = about.text.trim();
    title.dispose();
    about.dispose();
    if (ok != true || t.isEmpty || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    TrimOutcome? cut;
    try {
      var graphText = draft.graphText();
      var sceneTexts = draft.sceneTexts();
      var files = _files.values.toList();
      if (trim) {
        cut = await runWithProgress(
          context,
          'Trimming',
          (report) => trimVideos(sceneTexts: sceneTexts, graphText: graphText, files: files, progress: report),
        );
        if (cut == null) {
          messenger.showSnackBar(
            const SnackBar(content: Text('Nothing to trim: the videos are mostly used, or loop. Saved whole.')),
          );
        } else {
          sceneTexts = cut.scenes;
          files = cut.files;
        }
      }
      final String path;
      if (over && mine) {
        path = src.path;
      } else {
        final base = t.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
        var candidate = '$folder${Platform.pathSeparator}$base.hivesight', n = 2;
        while (await File(candidate).exists()) {
          candidate = '$folder${Platform.pathSeparator}$base $n.hivesight';
          n++;
        }
        path = candidate;
      }
      if (!mounted) return;
      final length = await runWithProgress(context, 'Saving', (report) async {
        report('Writing the story', null);
        return writeStoryRecording(
          path,
          me: me,
          authorName: widget.g.comm.server.username,
          title: t,
          description: a,
          graphText: graphText,
          sceneTexts: sceneTexts,
          media: files,
          origin: src?.origin ?? 'hand',
          progress: (done, total) => report('Writing the story', done / total),
        );
      });
      final r = await Recording.open(path);
      if (!mounted) return;
      setState(() {
        _source = r;
        _dirty = false;
        if (cut != null) {
          // the scenes now point into the cut videos
          final texts = sceneTexts;
          draft = StoryDraft.fromGraph(StoryGraph.parse(graphText, (f) => texts[f]!));
          _sel = draft.scenes.containsKey(_sel) ? _sel : null;
          _selCue = null;
          _selEdge = null;
          _play = null;
          _explored = null;
          _route = null;
          _undo.clear();
          _redo.clear();
        }
        // what the editor reads its files from is the file just kept
        _files
          ..clear()
          ..addEntries([for (final m in r.mediaFiles) MapEntry(m.name, m)]);
      });
      final saved = cut == null ? '' : 'Trimmed videos from ${formatBytes(cut.before)} to ${formatBytes(cut.after)}. ';
      messenger.showSnackBar(SnackBar(content: Text('${saved}Kept ${clock(length)} of scenes as $path')));
    } on FileSystemException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text("Couldn't save it: ${e.osError?.message ?? e.message}")));
    } on RecordingException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text("Couldn't save it: $e")));
    } finally {
      await cut?.dispose();
      if (mounted) setState(() => _saving = false);
    }
  }
}

// ------------------------------------------------------------------------- drawing

/// How an arrow runs: from [a] to [b] bending through [c]; [mid] is where its label goes.
class _Geo {
  final Offset a, b, c;
  final bool loop;
  const _Geo(this.a, this.b, this.c, {this.loop = false});

  Offset get mid => loop ? Offset((a.dx + b.dx) / 2, a.dy - 46) : a * 0.25 + c * 0.5 + b * 0.25;

  static Offset _edge(Rect r, Offset toward) {
    final d = toward - r.center;
    if (d == Offset.zero) return r.center;
    final sx = d.dx == 0 ? double.infinity : (r.width / 2) / d.dx.abs();
    final sy = d.dy == 0 ? double.infinity : (r.height / 2) / d.dy.abs();
    return r.center + d * math.min(sx, sy);
  }

  /// Between two scenes; [lane] spreads arrows between the same two (0 is the middle); [reversed] when the arrow
  /// goes the other way to the order the lanes were counted in.
  factory _Geo.between(Rect from, Rect to, double lane, {bool reversed = false}) {
    // [from] and [to] here are the pair in a fixed order; the arrow's own direction is [reversed]
    final d = to.center - from.center;
    final len = math.max(d.distance, 1.0);
    final normal = Offset(-d.dy, d.dx) / len;
    final off = normal * (lane * 26);
    final a0 = _edge(from, to.center + off), b0 = _edge(to, from.center + off);
    final c = (a0 + b0) / 2 + off * 1.2;
    return reversed ? _Geo(b0, a0, c) : _Geo(a0, b0, c);
  }

  /// A small loop over the scene's top corner; [k] puts later ones further in.
  factory _Geo.loop(Rect r, int k) {
    final x = r.right - 34 - k * 34;
    return _Geo(Offset(x, r.top), Offset(x + 22, r.top), Offset(x + 11, r.top - 58), loop: true);
  }

  factory _Geo.straight(Offset a, Offset b) => _Geo(a, b, (a + b) / 2);
}

class _Arrow {
  final StoryEdge edge;
  final _Geo geo;
  const _Arrow(this.edge, this.geo);
}

class _MapPainter extends CustomPainter {
  final List<_Arrow> arrows;
  final _EdgeKey? selected;
  final Set<_EdgeKey> route;
  final Color routeColor;
  final (Offset, Offset)? connect;
  _MapPainter({required this.arrows, required this.selected, required this.connect, this.route = const {}, this.routeColor = Kc.green});

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = Kc.line.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 48) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = 0.0; y < size.height; y += 48) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    for (final a in arrows) {
      final e = a.edge, g = a.geo;
      final sel = selected == (e.from, e.cue, e.option);
      final onRoute = route.contains((e.from, e.cue, e.option));
      final color = onRoute ? routeColor : actionColor(e.kind);
      final p = Paint()
        ..color = sel || onRoute ? color : color.withValues(alpha: 0.75)
        ..style = PaintingStyle.stroke
        ..strokeWidth = sel || onRoute ? 3.4 : 1.7;
      final path = Path()..moveTo(g.a.dx, g.a.dy);
      if (g.loop) {
        path.cubicTo(g.a.dx - 6, g.a.dy - 62, g.b.dx + 6, g.b.dy - 62, g.b.dx, g.b.dy);
      } else {
        path.quadraticBezierTo(g.c.dx, g.c.dy, g.b.dx, g.b.dy);
      }
      // a jump that carries on (what the scene left running flows into the next) has a soft band under it
      final jump = e.to != null && !e.cut;
      if (jump) {
        canvas.drawPath(
          path,
          Paint()
            ..color = color.withValues(alpha: sel || onRoute ? 0.32 : 0.2)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 9
            ..strokeCap = StrokeCap.round,
        );
      }
      // what a cue does is dashed; how a scene ends is solid
      canvas.drawPath(e.cue != null ? _dash(path) : path, p);
      if (e.cut && e.to != null) {
        // a cut: a short bar across the line just after it leaves the scene
        final m = path.computeMetrics().first;
        final tan = m.getTangentForOffset(math.min(26, m.length / 2));
        if (tan != null) {
          final n = Offset(-tan.vector.dy, tan.vector.dx);
          canvas.drawLine(tan.position - n * 7, tan.position + n * 7, Paint()..color = p.color..strokeWidth = 3.2);
        }
      }
      final tip = g.b;
      final from = g.loop ? Offset(g.b.dx + 6, g.b.dy - 22) : g.c;
      final dir = (tip - from);
      if (dir != Offset.zero) {
        final u = dir / dir.distance;
        final n = Offset(-u.dy, u.dx);
        final head = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(tip.dx - u.dx * 11 + n.dx * 5, tip.dy - u.dy * 11 + n.dy * 5)
          ..lineTo(tip.dx - u.dx * 11 - n.dx * 5, tip.dy - u.dy * 11 - n.dy * 5)
          ..close();
        canvas.drawPath(head, Paint()..color = p.color);
      }
    }
    if (connect != null) {
      final line = Paint()
        ..color = Kc.pink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      canvas.drawPath(_dash(Path()..moveTo(connect!.$1.dx, connect!.$1.dy)..lineTo(connect!.$2.dx, connect!.$2.dy)), line);
    }
  }

  static Path _dash(Path source) {
    final out = Path();
    for (final m in source.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 12) {
        out.addPath(m.extractPath(d, math.min(d + 7, m.length)), Offset.zero);
      }
    }
    return out;
  }

  @override
  bool shouldRepaint(_MapPainter old) => true;
}
