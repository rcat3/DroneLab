/// The timeline editor (Guide, on a computer): opens a recording, shows its cues on a time line,
/// lets them be moved, changed, added, removed, trimmed and cut, and keeps the result as a new
/// recording signed by the Guide's key. See docs/development/hivesight-recordings.md.
library;

import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';

import '../../comm/board_protocol.dart' show OthersCommand;
import '../../comm/hivesight_clips.dart';
import '../../comm/hivesight_effects.dart';
import '../../comm/hivesight_guide.dart';
import '../../comm/hivesight_media_server.dart';
import '../../comm/hivesight_media_probe.dart';
import '../../comm/hivesight_preview_state.dart';
import '../../comm/hivesight_recording.dart';
import '../../comm/hivesight_story_edit.dart';
import '../../comm/hivesight_synth.dart';
import '../../comm/hivesight_recording_writer.dart';
import '../../comm/hivesight_timeline.dart';
import '../../comm/hivesight_toy_cue.dart';
import '../../comm/hivesight_trim.dart';
import '../../comm/hivesight_vars.dart' show storyWordsVariables;
import '../../comm/recorder.dart' as voice;
import '../pick_big_files.dart';
import '../theme.dart';
import 'drag_divider.dart';
import 'progress_dialog.dart';
import 'save_recording.dart' show recordingsFolder;
import 'eye_box.dart';
import 'story_editor.dart';
import 'story_forms.dart';
import 'timeline_inspector.dart';
import 'timeline_view.dart';
import 'timeline_preview.dart';
import 'timeline_source.dart';
import 'timeline_util.dart';

export 'timeline_preview.dart' show PreviewView, VideoPane, SoundBank, PreRoll;
export 'timeline_util.dart' show mediaKindOf, cueSummary, clipSummary, titleWithoutEdited;

/// A scene of a story being edited here: the editor hands the timeline back (and any files added) instead of saving.
class SceneEditing {
  final StoryDraft draft;
  final String id;
  const SceneEditing(this.draft, this.id);
}

/// What the editor hands back for a scene: its timeline and every file the story's recording holds now.
class SceneEdit {
  final TimelineDoc doc;
  final List<EditedMedia> files;
  const SceneEdit(this.doc, this.files);
}

/// The editor's start: a recording to open, or a new one from nothing.
Future<void> startEditor(BuildContext context, HiveSightGuide g, {required bool create}) async {
  final nav = Navigator.of(context);
  if (create) {
    final doc = TimelineDoc({}, [
      {
        't': 0.0,
        'type': 'picture',
        'source': {'kind': 'black'},
        'transition': {'effect': 'cut', 's': 0},
      },
      {'t': 10.0, 'type': 'end'},
    ]);
    await nav.push(
      MaterialPageRoute<void>(
        builder: (_) => TimelineEditorPage(g: g, source: null, doc: doc),
      ),
    );
    return;
  }
  final folder = await recordingsFolder();
  final files = await pickBigFiles(
    initialDirectory: await Directory(folder).exists() ? folder : null,
    groups: const [
      XTypeGroup(label: 'HiveSight recordings', extensions: ['hivesight']),
    ],
  );
  if (files.isEmpty || !context.mounted) return;
  await openInEditor(context, g, files.first);
}

/// Opens the recording at [path] in the editor.
Future<void> openInEditor(BuildContext context, HiveSightGuide g, String path) async {
  final nav = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    final r = await Recording.open(path);
    if (r.isStory) {
      final graph = await r.storyGraph(lenient: true);
      await nav.push(
        MaterialPageRoute<void>(
          builder: (_) => StoryEditorPage(g: g, source: r, draft: StoryDraft.fromGraph(graph), files: r.mediaFiles),
        ),
      );
      return;
    }
    final doc = TimelineDoc.parse(await r.timelineText());
    await nav.push(
      MaterialPageRoute<void>(
        builder: (_) => TimelineEditorPage(g: g, source: r, doc: doc),
      ),
    );
  } on RecordingException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text("Can't open that: $e")));
  } on FormatException {
    messenger.showSnackBar(const SnackBar(content: Text("Can't open that: its timeline can't be read")));
  }
}

/// What is being dragged out of the media panel: a file (and how it will play: image, video, music or voice), or one
/// of the Cues.
class _DropItem {
  final String? file;
  final String? as;

  /// For a file taken from the source monitor: where in it the marked part starts and how long it is (null: the
  /// start, the whole of it).
  final double? from, length;

  /// For a file taken from the source monitor: how it is laid out for the two eyes (null: guess from its shape).
  final String? layout;
  final String? template;
  const _DropItem.media(this.file, this.as, {this.from, this.length, this.layout}) : template = null;
  const _DropItem.cue(this.template) : file = null, as = null, from = null, length = null, layout = null;
}

/// A kind of clip (or a cue for the clip that is playing) the Cues list offers.
class _Template {
  final IconData icon;

  /// The clip it makes (null: a cue for a video or music that's playing, see [_TimelineEditorState._addSub]).
  final ClipKind? kind;
  final Map<String, dynamic> cue;
  final double? length;
  final double fadeOut, inFade;

  /// Which heading it is listed under.
  final String group;
  const _Template(
    this.icon,
    this.kind,
    this.cue, [
    this.length,
    this.fadeOut = 0,
    this.inFade = 0,
    this.group = 'Pictures, words and toys',
  ]);
}

class TimelineEditorPage extends StatefulWidget {
  final HiveSightGuide g;

  /// The recording being edited (null: a new one).
  final Recording? source;
  final TimelineDoc doc;

  /// Files to start with in a recording that has none yet (a new one).
  final List<EditedMedia> initialFiles;

  /// What is known about the files already (null: a new one finds out as it goes).
  final MediaProbe? probe;

  /// Set when this is a scene of a story: Done hands the timeline back to the story map instead of saving a recording.
  final SceneEditing? scene;
  const TimelineEditorPage({
    super.key,
    required this.g,
    required this.source,
    required this.doc,
    this.initialFiles = const [],
    this.probe,
    this.scene,
  });

  @override
  State<TimelineEditorPage> createState() => _TimelineEditorPageState();
}

class _TimelineEditorPageState extends State<TimelineEditorPage> {
  /// What the editor works on: clips with a length, on tracks. [doc] is the cues they come to, which the preview
  /// plays and saving writes.
  late ClipDoc clips = ClipDoc.fromTimeline(widget.doc);
  late TimelineDoc doc = clips.toTimeline();

  /// The recording being edited: where it was last kept (saving over it, or trimming, moves what the editor reads from).
  late Recording? _source = widget.source;
  final _undo = <String>[];
  final _redo = <String>[];

  /// The selected clip (an index into [ClipDoc.clips]).
  int? _selRaw;
  int? get _sel => _selRaw;

  /// Choosing one clip (or none) leaves just that one selected; [_picked] holds all the selected ones when there are
  /// several (choosing with Shift or Ctrl, or a box drawn on the tracks).
  set _sel(int? v) {
    _selRaw = v;
    if (v != null) _storySel = null;
    _picked
      ..clear()
      ..addAll([?v]);
  }

  final _picked = <int>{};
  Set<int> _marqueeBase = {};

  /// Markers on the ruler, seconds. They are for finding your way about and are not kept in the recording.
  final _markers = <double>[];

  /// A slider in the inspector being dragged: the recording as it was.
  String? _liveBefore;

  /// The picture whose transition is selected (an index into [ClipDoc.clips]).
  int? _selT;
  double _zoom = 40; // pixels a second
  bool _dirty = false;
  bool _saving = false;
  // Panel sizes the pointer has set (null: the automatic size), and the preview taking the whole upper area
  double? _mediaW, _previewW, _timelineH;
  bool _bigPreview = false;
  /// The left panel: 0 media, 1 cues, 2 the story's (only in a scene).
  int _leftTab = 0;

  /// The story cue being edited (one of [ClipDoc.others]), in a scene.
  Map<String, dynamic>? _storySel;
  DateTime? _lastStoryEdit;
  bool _snap = true;

  // A drag in progress: the clip as it was and the whole recording as it was (for undo)
  Clip? _dragOrig;
  int? _dragIndex;
  Map<int, Clip>? _dragMulti;
  String? _dragBefore;
  final _scroll = ScrollController();

  /// What ffmpeg says about the files: how long they are, frames of the videos, the shape of the sounds.
  late final _probe = widget.probe ?? MediaProbe();

  /// The source monitor: a file picked in the media panel, shown in the preview's place.
  final _src = SourceMonitor();

  /// The clip (an index into [ClipDoc.clips]) the source was opened from, so the marks can be put back on it.
  int? _srcClip;

  /// Whether the eye layout of the file being looked at was picked by hand (so it is not guessed again).
  bool _layoutChosen = false;

  /// How loud the source plays: a sound as loud as the clip will make it (so what you hear is what the timeline plays).
  double _srcGain = 1;
  double? _endOrig;
  final _stills = <String, Uint8List>{};
  final _askedArt = <String>{};

  // Sounds the Vessel makes up (binaural beats, typing), made up here too while the timeline plays: the recording
  // they are made from, what they are called, and which are ready
  TimelineDoc? _synthFor;
  String? _beatsKey, _typingKey;
  final _synthReady = <String>{};
  final _synthFailed = <String>{};
  bool _synthBusy = false;
  Timer? _synthAhead;

  /// Changes when the inspector has to make its fields again (after an undo, say).
  int _version = 0;

  // The preview: where it is in the recording, and whether it's running
  double _t = 0;
  bool _playing = false;
  bool _sound = true;
  Timer? _timer;
  final _clockWatch = Stopwatch();
  double _playFrom = 0;
  final _images = <String, Future<Uint8List>>{};
  final _videos = <String, Future<String>>{};
  Directory? _videoDir;
  /// Serves the videos and sounds inside the recording to the players where they lie, with no copy.
  final _server = MediaServer();
  bool _spaceWarned = false;

  /// The files the recording holds or has been given, by name inside it.
  late final Map<String, EditedMedia> _files = {
    for (final m in _source?.mediaFiles ?? <EditedMedia>[]) m.name: m,
    for (final m in widget.initialFiles) m.name: m,
  };

  Clip? get _clip => _sel == null || _sel! >= clips.clips.length ? null : clips.clips[_sel!];

  /// Editors open now. The video copies in the temporary folder go when their editor closes; a crash leaves them
  /// behind (a story with a long video leaves gigabytes, in a folder that may be memory), so the first editor to open
  /// clears what a crashed one left.
  static int _open = 0;

  static Future<void> _clearStaleCopies() async {
    try {
      await for (final e in Directory.systemTemp.list()) {
        if (e is Directory && e.uri.pathSegments.where((s) => s.isNotEmpty).last.startsWith('hivesight-edit')) {
          await e.delete(recursive: true).catchError((_) => e);
        }
      }
    } catch (_) {}
  }

  @override
  void initState() {
    _exitGuard; // listens for the app being closed (see _exitGuard)
    super.initState();
    if (_open++ == 0) _clearStaleCopies();
    HardwareKeyboard.instance.addHandler(_onKey);
    _probe.addListener(_onProbe);
    _src.addListener(_onProbe);
  }

  void _onProbe() {
    final f = _src.file;
    if (f != null && _src.duration == null) {
      final d = _probe.infoNow(f)?.duration;
      if (d != null) {
        _src.setDuration(d); // tells us again
        return;
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _exitGuard.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    _probe.removeListener(_onProbe);
    _src.removeListener(_onProbe);
    _src.dispose();
    if (widget.probe == null) _probe.dispose();
    _timer?.cancel();
    _synthAhead?.cancel();
    _scroll.dispose();
    _videoDir?.delete(recursive: true).catchError((_) => _videoDir!);
    _server.close();
    _open--;
    super.dispose();
  }

  void _play() {
    if (_playing) return _pause();
    final end = doc.length;
    if (_t >= end) _t = 0;
    _playFrom = _t;
    _clockWatch
      ..reset()
      ..start();
    _timer = Timer.periodic(const Duration(milliseconds: 33), (_) {
      final at = _playFrom + _clockWatch.elapsedMilliseconds / 1000;
      if (at >= doc.length) {
        _pause();
        setState(() => _t = doc.length);
      } else {
        setState(() => _t = at);
        _follow();
      }
    });
    setState(() => _playing = true);
  }

  void _pause() {
    _timer?.cancel();
    _clockWatch.stop();
    if (mounted) setState(() => _playing = false);
  }

  /// Moves the playhead. Past the end of the recording only if [pastEnd] (the ruler and a typed time can put it there,
  /// to put a clip after the end).
  void _seek(double t, {bool pastEnd = false}) {
    final at = t.clamp(0.0, pastEnd ? doc.length + 3600 : doc.length).toDouble();
    setState(() => _t = at);
    if (_playing) {
      _playFrom = at;
      _clockWatch
        ..reset()
        ..start();
    }
  }

  /// A video copied out of the recording to a temporary file the player can open (once).
  Future<String> _videoFile(String name) => _videos.putIfAbsent(name, () async {
    final m = _files[name];
    if (m == null) throw StateError('no $name');
    if (m.offset == 0 && m.size == await File(m.path).length() && !m.path.endsWith('.hivesight')) return m.path;
    // The players read it where it lies, inside the recording
    try {
      return await _server.urlFor(name, m.path, m.offset, m.size);
    } catch (_) {
      // no server to be had: copy it out, if it fits
    }
    try {
      await requireSpace(Directory.systemTemp, m.size);
    } on NotEnoughSpace catch (e) {
      if (mounted && !_spaceWarned) {
        _spaceWarned = true;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('No preview of ${name.split('/').last}: $e')));
      }
      rethrow;
    }
    final dir = _videoDir ??= await Directory.systemTemp.createTemp('hivesight-edit');
    final out = File('${dir.path}${Platform.pathSeparator}${name.split('/').last}');
    final from = await File(m.path).open();
    final to = await out.open(mode: FileMode.write);
    try {
      await from.setPosition(m.offset);
      for (var left = m.size; left > 0;) {
        final b = await from.read(left < (1 << 20) ? left : (1 << 20));
        if (b.isEmpty) break;
        await to.writeFrom(b);
        left -= b.length;
      }
    } finally {
      await from.close();
      await to.close();
    }
    return out.path;
  });

  Future<Uint8List> _mediaBytes(String name) => _images.putIfAbsent(name, () async {
    final m = _files[name];
    if (m == null) throw StateError('no $name');
    final f = await File(m.path).open();
    try {
      await f.setPosition(m.offset);
      return await f.read(m.size);
    } finally {
      await f.close();
    }
  });

  Set<String> get _names => _files.keys.toSet();

  /// Run [change] as one step that can be undone.
  void _edit(void Function() change) {
    _undo.add(clips.toText());
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
    setState(() {
      change();
      clips.normalizeTransitions();
      doc = clips.toTimeline();
      _dirty = true;
      _picked.removeWhere((i) => i >= clips.clips.length);
      if (_selRaw != null && !_picked.contains(_selRaw)) _selRaw = _picked.lastOrNull;
      _keepTransition();
    });
  }

  void _step(List<String> from, List<String> to) {
    if (from.isEmpty) return;
    to.add(clips.toText());
    setState(() {
      clips = ClipDoc.parse(from.removeLast());
      doc = clips.toTimeline();
      _sel = null;
      _selT = null;
      _storySel = null;
      _version++;
      _dirty = true;
    });
  }

  /// Keeps the playhead in view while it plays.
  void _follow() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position, x = _t * _zoom;
    if (x > p.pixels + p.viewportDimension - 40 || x < p.pixels) {
      _scroll.jumpTo((x - 40).clamp(0.0, p.maxScrollExtent));
    }
  }

  void _skip(double by) => _seek(_t + by);

  /// What a drag from the media panel would make, and how long (null: it can't be dropped on the timeline).
  ({ClipKind kind, double length})? _dropInfo(Object d) {
    if (d is! _DropItem) return null;
    final t = d.template;
    if (t != null) {
      final tpl = _templates[t];
      return tpl?.kind == null ? null : (kind: tpl!.kind!, length: math.max(tpl.length ?? 5, 1.0));
    }
    final dur = _probe.infoNow(d.file!)?.duration;
    final len = d.length ?? (dur == null ? null : math.max(0.1, dur - (d.from ?? 0)));
    return switch (d.as) {
      'image' => (kind: ClipKind.visual, length: 5.0),
      'video' => (kind: ClipKind.visual, length: len ?? 10),
      'voice' => (kind: ClipKind.voice, length: len ?? 10),
      _ => (kind: ClipKind.music, length: len ?? 20),
    };
  }

  void _onDrop(Object d, double t, int row) {
    if (d is! _DropItem) return;
    final at = _snapTo(t, -1);
    if (d.template != null) {
      _addTemplate(d.template!, at: at, track: row);
    } else {
      _addMedia(d.file!, d.as!, at: at, track: row, from: d.from, length: d.length, layout: d.layout);
    }
  }

  // The transport (play, skip, go to the ends) works the source monitor while a file is being looked at, and the
  // timeline otherwise.
  bool get _inSource => _src.active;
  void _tPlay() => _inSource ? _src.play() : _play();
  void _tSeek(double t) => _inSource ? _src.seek(t) : _seek(t);
  void _tSkip(double by) => _inSource ? _src.skip(by) : _skip(by);
  bool get _tPlaying => _inSource ? _src.playing : _playing;

  /// How long a frame is where the preview is: the video that is showing, or the file being looked at (30 a second
  /// when it isn't a video).
  double _frameLength() {
    String? file;
    if (_inSource) {
      file = _src.kind == 'video' ? _src.file : null;
    } else {
      final src = previewAt(doc, _t).picture?.source;
      if (src != null && src['kind'] == 'file') file = '${src['file']}';
    }
    final fps = file == null ? null : _probe.infoNow(file)?.fps;
    return fps != null && fps > 1 ? 1 / fps : 1 / 30;
  }

  /// One frame back (-1) or forward (1), on the grid of the frames, with playing paused.
  void _frameStep(int direction) {
    final step = _frameLength();
    final to = (((_inSource ? _src.t : _t) / step).round() + direction) * step;
    if (_inSource) {
      _src.pause();
      _src.seek(to);
    } else {
      _pause();
      _seek(to);
    }
  }

  /// Looks at a file from the media panel in the preview's place.
  void _viewSource(String name, String kind) {
    _pause();
    _wantArt(name, kind);
    _srcClip = null;
    _layoutChosen = false;
    _srcGain = kind == 'sound' ? 0.5 : 1.0; // a sound is given 0.5 when it is put on the timeline
    final info = _probe.infoNow(name);
    _src.show(
      name,
      kind,
      kind == 'image' ? null : info?.duration,
      eyes: kind == 'video' && info != null ? guessLayout(info.aspect) : 'mono',
    );
    if (kind == 'image') {
      _mediaBytes(name).then(decodeStill).then((img) {
        if (mounted && _src.file == name && !_layoutChosen && _srcClip == null) {
          _src.setLayout(guessLayout(img.width / img.height));
        }
      }, onError: (_) {});
    }
  }

  /// Looks at the whole of the file the selected clip plays, with the marks where the clip takes its part.
  void _viewSourceOfClip() {
    final c = _clip;
    final f = c == null ? null : _fileOf(c);
    if (c == null || f == null) return;
    _pause();
    _wantArt(f.$1, f.$2);
    _srcClip = _sel;
    _layoutChosen = true;
    _srcGain = f.$2 == 'sound' ? ((c.cue['gain'] as num?) ?? 1).toDouble() : 1.0; // as loud as the clip plays it
    final from = _fromOf(c);
    final shown = c.cue['source'];
    _src.show(
      f.$1,
      f.$2,
      f.$2 == 'image' ? null : _probe.infoNow(f.$1)?.duration,
      at: f.$2 == 'image' ? 0 : from,
      start: f.$2 == 'image' || from <= 0 ? null : from,
      stop: f.$2 == 'image' || c.length == null ? null : from + c.length!,
      eyes: shown is Map ? '${shown['layout'] ?? 'mono'}' : 'mono',
    );
  }

  /// Whether the preview can be flipped to the source: something is being looked at, or the selected clip has a file.
  bool get _canViewSource {
    final c = _clip;
    return _inSource || (c != null && _fileOf(c) != null);
  }

  /// The clip the source was opened from, if it is still the one that plays this file.
  Clip? get _sourceClip {
    final i = _srcClip, f = _src.file;
    if (i == null || f == null || i >= clips.clips.length) return null;
    final c = clips.clips[i];
    return _fileOf(c)?.$1 == f ? c : null;
  }

  /// Puts the marked part back on the clip the source was opened from: where it starts in the file, and how long.
  void _applyMarks() {
    final c = _sourceClip;
    if (c == null) return;
    final part = _src.part;
    _edit(() {
      final src = c.cue['source'];
      if (src is Map) {
        c.cue['source'] = {...src, 'from_s': _round3(part.from), 'layout': _src.layout};
      } else {
        c.cue['from_s'] = _round3(part.from);
      }
      // a voice has no end of its own; the others last as long as the part
      if (c.kind != ClipKind.voice && part.length != null) c.length = _round3(part.length!);
      if (c.length != null && c.fadeOut > c.length!) c.fadeOut = c.length!;
    });
    setState(() => _version++);
  }

  /// Back to the timeline in the preview.
  void _viewTimeline() {
    _srcClip = null;
    _src.close();
  }

  /// The file being looked at, as a clip at the playhead: all of it, or the part between the marks.
  void _addFromSource() {
    final f = _src.file;
    if (f == null) return;
    final part = _src.part;
    final at = _t;
    _addMedia(
      f,
      _src.kind == 'sound' ? 'music' : _src.kind,
      at: at,
      from: part.from,
      length: part.length,
      layout: _src.layout,
    );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Added at ${clock(at)}'), duration: const Duration(seconds: 2)));
  }

  /// Whether it is all right to leave: nothing has changed, or the person saved or threw the changes away. Asks if there
  /// are changes that haven't been kept.
  Future<bool> _leave() async {
    if (!_dirty || widget.scene != null) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Save your changes?'),
        content: const Text('This recording has changes that have not been saved. If you leave now they are lost.'),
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
      return !_dirty; // saved (or the person backed out of the save box: stay)
    }
    return false;
  }

  /// Asks the same when the whole app is being closed with unsaved changes.
  late final AppLifecycleListener _exitGuard = AppLifecycleListener(
    onExitRequested: () async => await _leave() ? AppExitResponse.exit : AppExitResponse.cancel,
  );


  @override
  Widget build(BuildContext context) {
    final problems = doc.problems(_names);
    // words may use the story's variables ({{score}}): the checks and the preview need to know them
    final story = widget.scene == null ? null : _story;
    storyWordsVariables = story == null ? {} : {for (final n in story.variables) n: story.vars[n]};
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (widget.scene != null) {
          _done(); // the story keeps what has been done here, and its own checks say what is wrong
        } else if (await _leave() && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.scene != null
                ? 'Scene ${widget.scene!.id}'
                : _source == null
                ? 'New recording'
                : 'Edit: ${_source!.title.isEmpty ? 'Untitled' : _source!.title}',
          ),
          actions: [
            if (widget.scene != null)
              FilledButton.icon(
                onPressed: _done,
                icon: const Icon(Icons.account_tree_outlined),
                label: const Text('Back to the story map'),
              )
            else ...[
              TextButton.icon(
                onPressed: problems.isNotEmpty ? null : _makeInteractive,
                icon: const Icon(Icons.account_tree_outlined),
                label: const Text('Make interactive…'),
              ),
              const SizedBox(width: 8),
            ],
            IconButton(
              tooltip: _bigPreview ? 'Show the panels again' : 'Make the preview as big as the window allows',
              onPressed: () => setState(() => _bigPreview = !_bigPreview),
              icon: Icon(_bigPreview ? Icons.close_fullscreen : Icons.open_in_full),
            ),
            if (widget.scene == null)
            FilledButton.icon(
              onPressed: _saving || problems.isNotEmpty || widget.g.comm.identity == null ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(_saving ? 'Saving…' : 'Save as…'),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: Column(
          children: [
            if (problems.isNotEmpty)
              Container(
                width: double.infinity,
                color: Kc.raised,
                padding: const EdgeInsets.all(8),
                child: Text(problems.take(3).join('\n'), style: const TextStyle(color: Kc.softRed)),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final want = timelineRulerHeight + clips.tracks.length * timelineRowHeight + 52;
                  final low = math.min(200.0, box.maxHeight * 0.5);
                  final autoH = _bigPreview ? low : want.clamp(low, math.max(low, box.maxHeight * 0.55)).toDouble();
                  final timelineH = (_timelineH ?? autoH).clamp(110.0, math.max(110.0, box.maxHeight - 160)).toDouble();
                  final mediaW = (_mediaW ?? 290.0).clamp(180.0, math.max(180.0, box.maxWidth * 0.4)).toDouble();
                  final autoW = (box.maxWidth * 0.36).clamp(380.0, 560.0);
                  final previewW =
                      (_previewW ?? autoW).clamp(260.0, math.max(260.0, box.maxWidth - mediaW - 300)).toDouble();
                  return Column(
                    children: [
                      Expanded(
                        child: _bigPreview
                            ? _previewPanel()
                            : Row(
                                children: [
                                  SizedBox(width: mediaW, child: _mediaPanel()),
                                  DragDivider(
                                    vertical: true,
                                    onDrag: (d) => setState(() => _mediaW = mediaW + d),
                                    onReset: () => setState(() => _mediaW = null),
                                  ),
                                  Expanded(child: _inspectorPanel()),
                                  DragDivider(
                                    vertical: true,
                                    onDrag: (d) => setState(() => _previewW = previewW - d),
                                    onReset: () => setState(() => _previewW = null),
                                  ),
                                  SizedBox(width: previewW, child: _previewPanel()),
                                ],
                              ),
                      ),
                      DragDivider(
                        vertical: false,
                        onDrag: (d) => setState(() => _timelineH = timelineH - d),
                        onReset: () => setState(() => _timelineH = null),
                      ),
                      SizedBox(height: timelineH, child: _timelinePanel()),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _inspectorPanel() {
    if (_storySel != null && clips.others.any((c) => identical(c, _storySel))) return _storyInspector(_storySel!);
    if (_selT != null && _selT! < clips.clips.length) return _transitionInspector(_selT!);
    if (_picked.length > 1) return _multiInspector();
    final c = _clip;
    if (c == null) {
      return const Center(
        child: Text(
          'Click a clip to change it. Shift or Ctrl clicks add to the selection, and a box drawn on the tracks picks the clips it touches.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Kc.muted),
        ),
      );
    }
    return Inspector(
      key: ValueKey('${identityHashCode(c)}-$_version'),
      doc: clips,
      clip: c,
      media: _names,
      onEdit: _edit,
      live: _live,
      liveStart: _liveStart,
      liveEnd: _liveEnd,
    );
  }

  /// Several clips selected: what can be done to them all.
  Widget _multiInspector() {
    final chosen = [for (final i in _picked.toList()..sort()) clips.clips[i]];
    final first = chosen.map((c) => c.start).reduce(math.min);
    final last = chosen.map((c) => c.start + (c.length ?? 0)).reduce(math.max);
    return ListView(
      key: ValueKey('multi-${_picked.length}-$_version'),
      padding: const EdgeInsets.all(16),
      children: [
        Text('${chosen.length} clips selected', style: const TextStyle(fontSize: 16)),
        Text(
          'From ${clock(first)} to ${clock(last)}. Drag one to move them all.',
          style: const TextStyle(color: Kc.muted),
        ),
        const SizedBox(height: 12),
        TextFormField(
          initialValue: '0',
          decoration: const InputDecoration(labelText: 'Move them all by (seconds, earlier is less than 0)'),
          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
          onFieldSubmitted: (v) {
            final n = double.tryParse(v);
            if (n != null) _moveSelected(n);
          },
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _duplicate,
              icon: const Icon(Icons.copy_all_outlined, size: 18),
              label: const Text('Duplicate (Ctrl+D)'),
            ),
            OutlinedButton.icon(
              onPressed: _splitHere,
              icon: const Icon(Icons.content_cut, size: 18),
              label: const Text('Cut at the playhead (S)'),
            ),
            OutlinedButton.icon(
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('Delete'),
            ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ media and cues
  Widget _mediaPanel() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.all(8),
        child: SegmentedButton<int>(
          showSelectedIcon: false,
          segments: [
            const ButtonSegment(value: 0, label: Text('Media'), icon: Icon(Icons.perm_media_outlined, size: 16)),
            const ButtonSegment(value: 1, label: Text('Cues'), icon: Icon(Icons.add_box_outlined, size: 16)),
            if (widget.scene != null)
              const ButtonSegment(value: 2, label: Text('Story'), icon: Icon(Icons.account_tree_outlined, size: 16)),
          ],
          selected: {_leftTab},
          onSelectionChanged: (v) => setState(() => _leftTab = v.first),
        ),
      ),
      Expanded(
        child: switch (_leftTab) {
          0 => _mediaList(),
          1 => _cueList(),
          _ => _storyList(),
        },
      ),
    ],
  );

  Widget _mediaList() => ListView(
    children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: Text(
          'Click one to look at it. Drag it onto a track, or use + to put it at the playhead.',
          style: TextStyle(color: Kc.dim, fontSize: 12),
        ),
      ),
      for (final m in _files.values) _mediaTile(m),
      ListTile(
        dense: true,
        leading: const Icon(Icons.add),
        title: const Text('Add files…'),
        subtitle: const Text('Pictures, videos and sound'),
        onTap: () => _addFiles(),
      ),
      ListTile(
        dense: true,
        leading: const Icon(Icons.mic_none),
        title: const Text('Add a voice recording…'),
        subtitle: const Text('Made with Record'),
        onTap: _addRecorded,
      ),
      ListTile(
        dense: true,
        leading: const Icon(Icons.folder_open_outlined),
        title: const Text('Manage the files…'),
        onTap: _manageMedia,
      ),
      ListTile(
        dense: true,
        leading: const Icon(Icons.auto_awesome_outlined),
        title: const Text('Built-in logo…'),
        onTap: _addBuiltIn,
      ),
    ],
  );

  /// What is carried along under the pointer while something is dragged from the media panel.
  Widget _dragChip(IconData icon, String label) => Material(
    color: Colors.transparent,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Kc.raised,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Kc.pink),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: Kc.pink),
          const SizedBox(width: 6),
          Text(label),
        ],
      ),
    ),
  );

  /// One file in the media list: a frame or the picture, its name, how long it is. Click to look at it in the
  /// preview, drag it onto a track, or use + to put it at the playhead.
  Widget _mediaTile(EditedMedia m) {
    final kind = mediaKindOf(m.name)!;
    _wantArt(m.name, kind);
    final info = _probe.infoNow(m.name);
    final frame = kind == 'video' ? _probe.thumbnailsNow(m.name)?.files.firstOrNull : null;
    final still = kind == 'image' ? _stills[m.name] : null;
    final tile = SizedBox(
      width: 56,
      height: 32,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: ColoredBox(
          color: Kc.raised,
          child: still != null
              ? Image.memory(still, fit: BoxFit.cover, cacheHeight: 64, gaplessPlayback: true)
              : frame != null
              ? Image.file(File(frame), fit: BoxFit.cover, cacheHeight: 64, gaplessPlayback: true)
              : Icon(kind == 'sound' ? Icons.music_note : Icons.movie_outlined, size: 18, color: Kc.dim),
        ),
      ),
    );
    final d = info?.duration;
    final name = m.name.split('/').last;
    final as = kind == 'sound' ? 'music' : kind;
    return Draggable<_DropItem>(
      data: _DropItem.media(m.name, as),
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _dragChip(kind == 'sound' ? Icons.music_note : Icons.image_outlined, name),
      child: ListTile(
        dense: true,
        selected: _src.file == m.name,
        selectedTileColor: Kc.raised,
        leading: tile,
        title: Text(name, overflow: TextOverflow.ellipsis),
        subtitle: Text('${formatBytes(m.size)}${d == null || kind == 'image' ? '' : ' · ${clock(d)}'}'),
        onTap: () => _viewSource(m.name, kind),
        trailing: kind == 'sound'
            ? PopupMenuButton<String>(
                tooltip: 'Put it at the playhead as…',
                icon: const Icon(Icons.add_circle_outline),
                onSelected: (as) => _addMedia(m.name, as),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'music', child: Text('Music')),
                  PopupMenuItem(value: 'voice', child: Text('Voice')),
                ],
              )
            : IconButton(
                tooltip: 'Put it at the playhead',
                icon: const Icon(Icons.add_circle_outline),
                onPressed: () => _addMedia(m.name, as),
              ),
      ),
    );
  }

  Widget _cueList() => ListView(
    children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: Text(
          'Click one to put it at the playhead, or drag it onto a track.',
          style: TextStyle(color: Kc.dim, fontSize: 12),
        ),
      ),
      for (final (i, e) in _templates.entries.indexed) ...[
        if (i == 0 || _templates.entries.elementAt(i - 1).value.group != e.value.group)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
            child: Text(e.value.group, style: const TextStyle(color: Kc.muted, fontSize: 12)),
          ),
        if (e.value.kind == null)
          ListTile(dense: true, leading: Icon(e.value.icon), title: Text(e.key), onTap: () => _addTemplate(e.key))
        else
          Draggable<_DropItem>(
            data: _DropItem.cue(e.key),
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: _dragChip(e.value.icon, e.key),
            child: ListTile(
              dense: true,
              leading: Icon(e.value.icon),
              title: Text(e.key),
              subtitle: e.value.group == 'Effects' ? Text(effectDef('${e.value.cue['effect']}')!.blurb) : null,
              onTap: () => _addTemplate(e.key),
            ),
          ),
      ],
    ],
  );

  static const _effectIcons = <String, IconData>{
    'spiral': Icons.cyclone,
    'beats': Icons.graphic_eq,
    'noise': Icons.waves,
    'photic': Icons.flash_on,
    'screen': Icons.brightness_6,
    'dim': Icons.brightness_low,
    'levels': Icons.volume_up_outlined,
    'zoom': Icons.zoom_in,
  };

  static final _templates = <String, _Template>{
    // Effects: each lasts a while, with settings of its own, and fades in and out
    for (final d in effectDefs)
      d.label: _Template(
        _effectIcons[d.id] ?? Icons.auto_awesome,
        ClipKind.effect,
        {'type': 'effect', 'effect': d.id, 'params': d.starts},
        d.id == 'dim' ? 4 : 20,
        d.fades ? 2 : 0,
        d.fades ? 2 : 0,
        'Effects',
      ),
    'Words': _Template(
      Icons.text_fields,
      ClipKind.words,
      {'type': 'words', 'layer': 0, 'text': 'New words', 'size': 0.14, 'fade': 2.0},
      4,
      2,
    ),
    'Colour': _Template(Icons.palette_outlined, ClipKind.visual, {
      'type': 'picture',
      'source': {'kind': 'color', 'rgb': 0x802020},
      'transition': {'effect': 'fade', 's': 2.0},
    }, 5),
    'Black': _Template(Icons.rectangle, ClipKind.visual, {
      'type': 'picture',
      'source': {'kind': 'black'},
      'transition': {'effect': 'fade', 's': 2.0},
    }, 5),
    'Toys: levels': _Template(
      Icons.vibration,
      ClipKind.toys,
      {
        'type': 'toys',
        'v': ToyCue.set(1, [5]).encode(),
      },
      5,
      2,
      2,
    ),
    // gentle to begin with: 10 % of what the wearer accepts, the Waves preset (MK-312 mode 118)
    'E-stim': _Template(Icons.bolt, ClipKind.estim, {
      'type': 'toys',
      'v': base64Encode(OthersCommand.setEstim(levelA: 10, levelB: 10, preset: 118).what),
    }, 5),
    'Hold the video': _Template(
      Icons.pause_circle_outline,
      null,
      {'type': 'video', 'paused': true},
      null,
      0,
      0,
      'While a video or music plays',
    ),
    'Let the video go': _Template(
      Icons.play_circle_outline,
      null,
      {'type': 'video', 'paused': false},
      null,
      0,
      0,
      'While a video or music plays',
    ),
    'Jump the video to…': _Template(
      Icons.fast_forward_outlined,
      null,
      {'type': 'video', 'seek': 0.0},
      null,
      0,
      0,
      'While a video or music plays',
    ),
    'Hold the music': _Template(
      Icons.pause_circle_outline,
      null,
      {'type': 'audio_ctl', 'track': 'music', 'paused': true},
      null,
      0,
      0,
      'While a video or music plays',
    ),
    'Let the music go': _Template(
      Icons.play_circle_outline,
      null,
      {'type': 'audio_ctl', 'track': 'music', 'paused': false},
      null,
      0,
      0,
      'While a video or music plays',
    ),
    // a single setting, for anything the effects don't cover
    'A setting, at once': _Template(
      Icons.tune,
      ClipKind.look,
      {'type': 'set', 'path': 'fx.fade', 'value': 1.0},
      0,
      0,
      0,
      'Anything else',
    ),
    'A setting, gliding': _Template(
      Icons.show_chart,
      ClipKind.look,
      {'type': 'ramp', 'path': 'spiral.amount', 'to': 0.5, 's': 3.0},
      3,
      0,
      0,
      'Anything else',
    ),
  };

  void _addTemplate(String name, {double? at, int? track}) {
    final t = _templates[name]!;
    final cue = jsonDecode(jsonEncode(t.cue)) as Map<String, dynamic>;
    if (t.kind == null) return _addSub(cue);
    _addClip(t.kind!, cue, t.length, fadeOut: t.fadeOut, inFade: t.inFade, at: at, track: track);
  }

  /// A clip at the playhead.
  void _addClip(
    ClipKind kind,
    Map<String, dynamic> cue,
    double? length, {
    double fadeOut = 0,
    double inFade = 0,
    double? at,
    int? track,
  }) {
    _edit(() {
      final c = clips.place(kind, at ?? _t, length, cue, fadeOut: fadeOut, track: track)..inFade = inFade;
      _settle(c); // dropped on a clip: another track, or a transition
      _sel = clips.clips.indexOf(c);
      _selT = null;
    });
  }

  /// A video or music cue (held, let go, jumped) for the clip that is playing at the playhead.
  void _addSub(Map<String, dynamic> cue) {
    final video = cue['type'] == 'video';
    Clip? target;
    for (final c in clips.clips) {
      final src = c.cue['source'];
      final isVideo = c.kind == ClipKind.visual && src is Map && src['kind'] == 'file';
      final fits = video ? isVideo : c.kind == ClipKind.music;
      if (!fits || c.start > _t || (c.end != null && _t >= c.end!)) continue;
      if (target == null || (video ? c.track < target.track : c.start > target.start)) target = c;
    }
    final hit = target;
    if (hit == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('There is no ${video ? 'video' : 'music'} at the playhead to do that to')));
      return;
    }
    _edit(() {
      hit.subs
        ..add({...cue, 't': _t - hit.start})
        ..sort((a, b) => (a['t'] as num).compareTo(b['t'] as num));
      _sel = clips.clips.indexOf(hit);
    });
    setState(() => _version++);
  }

  /// A picture, video or sound from the recording's files, at the playhead. [as] is image, video, music or voice.
  /// A video or sound comes in as long as its file is, once that is known.
  Future<void> _addMedia(
    String name,
    String as, {
    double? at,
    int? track,
    double? from,
    double? length,
    String? layout,
  }) async {
    at ??= _t;
    final start = from ?? 0.0;
    double? whole;
    if (as != 'image' && length == null) {
      try {
        whole = (await _probe.info(name, await _videoFile(name)))?.duration;
      } catch (_) {
        whole = null;
      }
      if (!mounted) return;
    }
    // how it is laid out for the two eyes: as said, or guessed from the file's shape
    if (layout == null && as == 'video') {
      final info = _probe.infoNow(name);
      layout = info == null ? 'mono' : guessLayout(info.aspect);
    }
    if (layout == null && as == 'image') {
      try {
        final img = await decodeStill(await _mediaBytes(name));
        layout = guessLayout(img.width / img.height);
      } catch (_) {
        layout = 'mono';
      }
      if (!mounted) return;
    }
    // how long it lasts: the marked part, or what's left of the file
    final len = length ?? (whole == null ? null : math.max(0.1, whole - start));
    switch (as) {
      case 'image':
        _addClip(
          ClipKind.visual,
          {
            'type': 'picture',
            'source': {'kind': 'image', 'file': name, 'layout': layout ?? 'mono'},
            'transition': {'effect': 'fade', 's': 2.0},
          },
          5,
          at: at,
          track: track,
        );
      case 'video':
        _addClip(
          ClipKind.visual,
          {
            'type': 'picture',
            'source': {'kind': 'file', 'file': name, 'layout': layout ?? 'mono', 'from_s': _round3(start)},
            'transition': {'effect': 'fade', 's': 2.0},
          },
          len ?? 10,
          at: at,
          track: track,
        );
      default:
        final music = as != 'voice';
        _addClip(
          music ? ClipKind.music : ClipKind.voice,
          {
            'type': 'audio',
            'track': as,
            'file': name,
            'from_s': _round3(start),
            'gain': 0.5,
            'fade_s': music ? 2.0 : 0.0,
          },
          music ? (len ?? 20) : null,
          fadeOut: music ? math.min(2, (len ?? 20) / 2) : 0,
          at: at,
          track: track,
        );
    }
  }

  /// The sender's built-in videos (logos turning), found beside the Guide's sender.
  static List<({String label, String path})> builtInVideos() {
    final script = HiveSightGuide.script;
    // On Windows there is no Guide sender: the videos are in a folder beside the app
    final base = script != null
        ? File(script).parent.path
        : Platform.isWindows
            ? File(Platform.resolvedExecutable).parent.path
            : null;
    if (base == null) return const [];
    final dir = Directory('$base${Platform.pathSeparator}builtin');
    if (!dir.existsSync()) return const [];
    const labels = {'katcorp': 'KatCorp logo', 'dronelab': 'DroneLab logo', 'katmark': 'KatCorp mark'};
    final out = [
      for (final f in dir.listSync().whereType<File>())
        if (mediaKindOf(f.path) == 'video')
          (label: labels[f.uri.pathSegments.last.split('.').first] ?? f.uri.pathSegments.last, path: f.path),
    ]..sort((a, b) => a.label.compareTo(b.label));
    return out;
  }

  Future<void> _addBuiltIn() async {
    final all = builtInVideos();
    if (all.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text("This Guide hasn't got its built-in videos")));
      return;
    }
    final pick = await showDialog<({String label, String path})>(
      context: context,
      builder: (d) => SimpleDialog(
        title: const Text('Built in'),
        children: [for (final b in all) SimpleDialogOption(onPressed: () => Navigator.pop(d, b), child: Text(b.label))],
      ),
    );
    if (pick == null || !mounted) return;
    final base = pick.path.split(Platform.pathSeparator).last;
    final name = 'media/$base';
    setState(() => _saving = true);
    try {
      _files[name] ??= await EditedMedia.fromFile(name, pick.path);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    _addClip(ClipKind.visual, {
      'type': 'picture',
      'source': {'kind': 'file', 'file': name, 'layout': 'sbs', 'from_s': 0.0, 'loop': true},
      'transition': {'effect': 'fade', 's': 2.0},
    }, 10);
  }

  /// A name inside the recording for a file called [file], not one another file has.
  String _freeName(String file) {
    final base = file.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    var name = 'media/$base', n = 2;
    while (_files.containsKey(name)) {
      name = 'media/$n-$base';
      n++;
    }
    return name;
  }

  /// Picks one of this computer's Record files and puts it on the voice track at the playhead.
  Future<void> _addRecorded() async {
    final messenger = ScaffoldMessenger.of(context);
    final all = await voice.listRecordings();
    if (!mounted) return;
    if (all.isEmpty) {
      messenger.showSnackBar(const SnackBar(
          content: Text('No recordings on this computer yet. Make one with Record (Remote → Sound). '
              'For one made on a phone, share it to this computer and use Add files….')));
      return;
    }
    final pick = await showDialog<voice.Recording>(
      context: context,
      builder: (d) => SimpleDialog(
        title: const Text('Add a voice recording'),
        children: [
          for (final r in all)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(d, r),
              child: Row(
                children: [
                  Expanded(child: Text(r.name, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 12),
                  Text(clock(r.length.inMilliseconds / 1000), style: const TextStyle(color: Kc.muted)),
                ],
              ),
            ),
        ],
      ),
    );
    if (pick == null || !mounted) return;
    // already in this recording's files: used again, not added twice
    var name = _files.values.where((m) => m.path == pick.file.path).firstOrNull?.name;
    if (name == null) {
      name = _freeName('${pick.name}.wav');
      setState(() => _saving = true);
      try {
        _files[name] = await EditedMedia.fromFile(name, pick.file.path);
      } on FileSystemException catch (e) {
        messenger.showSnackBar(SnackBar(content: Text("Couldn't read it: ${e.osError?.message ?? e.message}")));
        return;
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    }
    if (mounted) await _addMedia(name, 'voice');
  }

  /// Asks for files and adds them to the recording. Returns their names inside it.
  Future<List<String>> _addFiles({String? only}) async {
    final kinds = {'image': 'Pictures', 'video': 'Videos', 'sound': 'Sound'};
    final picked = [
      for (final p in await pickBigFiles(
      multiple: true,
      groups: [
        XTypeGroup(
          label: only == null ? 'Pictures, videos and sound' : kinds[only]!,
          extensions: [
            for (final e in const [
              'png',
              'jpg',
              'jpeg',
              'webp',
              'gif',
              'bmp',
              'mp4',
              'm4v',
              'mov',
              'mkv',
              'webm',
              '3gp',
              'ogg',
              'opus',
              'mp3',
              'm4a',
              'aac',
              'wav',
              'flac',
            ])
              if (only == null || mediaKindOf('x.$e') == only) e,
          ],
        ),
      ],
    )) XFile(p),
    ];
    if (picked.isEmpty || !mounted) return const [];
    final messenger = ScaffoldMessenger.of(context);
    final names = <String>[];
    setState(() => _saving = true);
    // Reading a file to hash it takes a while for a big one: say so, with how far it has got
    final status = ValueNotifier<(String, double)>(('', 0));
    final nav = Navigator.of(context, rootNavigator: true);
    // Only a big file takes long enough to need it
    var big = false;
    for (final f in picked) {
      if (await f.length() > (100 << 20)) big = true;
    }
    if (big && mounted) {
      showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Adding files'),
          content: ValueListenableBuilder<(String, double)>(
            valueListenable: status,
            builder: (_, v, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Reading ${v.$1} so it can be signed…', maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 12),
                LinearProgressIndicator(value: v.$2),
              ],
            ),
          ),
        ),
      ),
    );
    }
    try {
      for (final f in picked) {
        if (mediaKindOf(f.name) == null) {
          messenger.showSnackBar(SnackBar(content: Text("${f.name} isn't a picture, video or sound the phone plays")));
          continue;
        }
        final name = _freeName(f.name);
        status.value = (f.name, 0);
        var last = 0.0;
        _files[name] = await EditedMedia.fromFile(name, f.path, onProgress: (d) {
          if (d - last >= 0.01) { last = d; status.value = (f.name, d); }
        });
        names.add(name);
      }
    } on FileSystemException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text("Couldn't read it: ${e.osError?.message ?? e.message}")));
    } finally {
      if (big) nav.pop();
      status.dispose();
      if (mounted) setState(() => _saving = false);
    }
    if (names.isNotEmpty) setState(() => _dirty = true);
    return names;
  }

  Future<void> _manageMedia() async {
    await showDialog<void>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setSheet) {
          final used = doc.mediaUsed;
          return AlertDialog(
            title: const Text('Pictures, videos and sound'),
            content: SizedBox(
              width: 460,
              child: _files.isEmpty
                  ? const Text('None yet. Add the pictures, videos and sound the cues will use.')
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final m in _files.values)
                          ListTile(
                            dense: true,
                            title: Text(m.name.split('/').last, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                              '${formatBytes(m.size)} · ${used.contains(m.name) ? 'used' : 'not used: left out when saved'}',
                            ),
                            trailing: used.contains(m.name)
                                ? null
                                : IconButton(
                                    tooltip: 'Take it out',
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () {
                                      setSheet(() => _files.remove(m.name));
                                      setState(() => _dirty = true);
                                    },
                                  ),
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  await _addFiles();
                  setSheet(() {});
                },
                child: const Text('Add files…'),
              ),
              FilledButton(onPressed: () => Navigator.pop(d), child: const Text('Done')),
            ],
          );
        },
      ),
    );
  }

  void _trimHere() => _edit(() => clips.trim(_t));

  void _delete() {
    final cue = _storySel;
    if (cue != null && clips.others.any((o) => identical(o, cue))) {
      _lastStoryEdit = null;
      _edit(() => clips.others.removeWhere((o) => identical(o, cue)));
      setState(() => _storySel = null);
      return;
    }
    if (_picked.isEmpty) return;
    final gone = _picked.toList()..sort();
    _edit(() {
      for (final i in gone.reversed) {
        clips.clips.removeAt(i);
      }
      _sel = null;
      clips.tidyTracks();
    });
  }

  /// What Copy or Cut took: clips as they were, or a story cue. It is kept for the whole app, so what was taken from one
  /// scene can be put in another.
  static _Clipboard? _clipboard;

  bool get _hasSelection => (_storySel != null && clips.others.any((o) => identical(o, _storySel))) || _picked.isNotEmpty;

  void _copy() {
    final cue = _storySel;
    if (cue != null && clips.others.any((o) => identical(o, cue))) {
      _clipboard = _Clipboard(const [], jsonDecode(jsonEncode(cue)) as Map<String, dynamic>);
    } else if (_picked.isNotEmpty) {
      _clipboard = _Clipboard([for (final i in _picked.toList()..sort()) clips.clips[i].copy()], null);
    } else {
      return;
    }
    setState(() {});
  }

  void _cut() {
    if (!_hasSelection) return;
    _copy();
    _delete();
  }

  /// What was copied, put at [at] seconds (the playhead if none): clips keep their places relative to each other.
  void _paste({double? at}) {
    final b = _clipboard;
    if (b == null) return;
    final cue = b.cue;
    if (cue != null) {
      if (widget.scene == null) return; // story cues are for a story's scenes
      final made = jsonDecode(jsonEncode(cue)) as Map<String, dynamic>;
      made['t'] = _round3((at ?? _t).clamp(0.0, math.max(doc.length, 0.0)).toDouble());
      _lastStoryEdit = null;
      _edit(() => clips.others.add(made));
      setState(() {
        _sel = null;
        _selT = null;
        _storySel = made;
        if (widget.scene != null) _leftTab = 2;
      });
      return;
    }
    if (b.clips.isEmpty) return;
    final missing = {
      for (final c in b.clips)
        if (_fileOf(c) case (final f, _) when !_files.containsKey(f)) f.split('/').last,
    };
    if (missing.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text("Can't paste here: this recording doesn't have ${missing.join(', ')}")),
      );
      return;
    }
    final by = (at ?? _t) - b.clips.map((c) => c.start).reduce(math.min);
    _edit(() {
      final made = <int>{};
      for (final c in b.clips) {
        final copy = c.copy()..start = _round3(math.max(0, c.start + by));
        clips.clips.add(copy);
        _settle(copy);
        made.add(clips.clips.length - 1);
      }
      _storySel = null;
      _picked
        ..clear()
        ..addAll(made);
      _selRaw = made.last;
    });
  }

  bool get _canPaste => _clipboard != null && (_clipboard!.cue == null || widget.scene != null);

  /// The right-click menu of empty space on the tracks: just Paste.
  Future<void> _emptyMenu(Offset at, double time) async {
    final pick = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(value: 'paste', enabled: _canPaste, child: const Text('Paste here')),
        PopupMenuItem(value: 'playhead', enabled: _canPaste, child: const Text('Paste at the playhead (Ctrl+V)')),
      ],
    );
    if (!mounted) return;
    if (pick == 'paste') _paste(at: _snapTo(time, -1));
    if (pick == 'playhead') _paste();
  }

  /// The right-click menu of the selected clips or cue.
  Future<void> _itemMenu(int? clip, Map<String, dynamic>? cue, Offset at, double time) async {
    setState(() {
      if (cue != null) {
        _sel = null;
        _selT = null;
        _storySel = cue;
      } else if (clip != null && !_picked.contains(clip)) {
        _sel = clip;
        _selT = null;
      }
    });
    final canPaste = _canPaste;
    final pick = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        const PopupMenuItem(value: 'cut', child: Text('Cut (Ctrl+X)')),
        const PopupMenuItem(value: 'copy', child: Text('Copy (Ctrl+C)')),
        PopupMenuItem(value: 'paste', enabled: canPaste, child: const Text('Paste here')),
        PopupMenuItem(value: 'playhead', enabled: canPaste, child: const Text('Paste at the playhead (Ctrl+V)')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
    );
    if (pick == null || !mounted) return;
    switch (pick) {
      case 'cut':
        _cut();
      case 'copy':
        _copy();
      case 'paste':
        _paste(at: _snapTo(time, -1));
      case 'playhead':
        _paste();
      case 'delete':
        _delete();
    }
  }

  bool _cueDragging = false;
  double _cueDragAt = 0;

  /// A story cue's flag dragged along the ruler: the whole drag is one step to undo.
  void _dragStoryCue(Map<String, dynamic> cue, double seconds) {
    if (!_cueDragging) {
      _cueDragging = true;
      _cueStepped = false;
      _cueDragAt = TimelineDoc.timeOf(cue);
      _lastStoryEdit = null;
    }
    _cueDragAt += seconds;
    final t = _round3(_snapTo(_cueDragAt, -1).clamp(0.0, math.max(doc.length, 0.0)).toDouble());
    if (t == TimelineDoc.timeOf(cue)) return;
    if (!_cueStepped) {
      _cueStepped = true;
      _edit(() {
        cue['t'] = t;
        _sel = null;
        _selT = null;
        _storySel = cue;
      });
    } else {
      setState(() {
        cue['t'] = t;
        doc = clips.toTimeline();
        _dirty = true;
      });
    }
  }

  /// This drag has made its step to undo.
  bool _cueStepped = false;

  /// The selected clips again, put after the last of them (or where the playhead is, if that is later).
  void _duplicate() {
    if (_picked.isEmpty) return;
    final chosen = [for (final i in _picked.toList()..sort()) clips.clips[i]];
    final first = chosen.map((c) => c.start).reduce(math.min);
    final last = chosen.map((c) => c.start + (c.length ?? 0)).reduce(math.max);
    final by = math.max(last - first, 0.5);
    _edit(() {
      final made = <int>{};
      for (final c in chosen) {
        final copy = c.copy()..start = _round3(c.start + by);
        clips.clips.add(copy);
        _settle(copy);
        made.add(clips.clips.length - 1);
      }
      _picked
        ..clear()
        ..addAll(made);
      _selRaw = made.last;
    });
  }

  void _selectAll() {
    setState(() {
      _selT = null;
      _picked
        ..clear()
        ..addAll([for (var i = 0; i < clips.clips.length; i++) i]);
      _selRaw = _picked.lastOrNull;
    });
  }

  /// The box drawn over the tracks covers these clips.
  void _marquee(Set<int> hits) {
    setState(() {
      _selT = null;
      _picked
        ..clear()
        ..addAll(_marqueeBase)
        ..addAll(hits);
      _selRaw = hits.isNotEmpty ? hits.last : _picked.lastOrNull;
    });
  }

  void _toggleMarker() {
    setState(() {
      final near = _markers.where((m) => (m - _t).abs() < 0.05).toList();
      if (near.isNotEmpty) {
        _markers.removeWhere(near.contains);
      } else {
        _markers
          ..add(_round3(_t))
          ..sort();
      }
    });
  }

  /// Moves all the selected clips by [by] seconds (not before 0).
  void _moveSelected(double by) {
    if (_picked.isEmpty || by == 0) return;
    final earliest = _picked.map((i) => clips.clips[i].start).reduce(math.min);
    final shift = math.max(by, -earliest);
    _edit(() {
      for (final i in _picked) {
        clips.clips[i].start = _round3(clips.clips[i].start + shift);
      }
      for (final i in _picked) {
        _settle(clips.clips[i]);
      }
    });
  }

  // The inspector's sliders: one step to undo for the whole drag
  void _liveStart() => _liveBefore = clips.toText();

  void _live(void Function() change) {
    setState(() {
      change();
      clips.normalizeTransitions();
      doc = clips.toTimeline();
      _dirty = true;
    });
  }

  void _liveEnd() {
    final before = _liveBefore;
    _liveBefore = null;
    if (before == null || clips.toText() == before) return;
    setState(() {
      _undo.add(before);
      if (_undo.length > 100) _undo.removeAt(0);
      _redo.clear();
    });
  }

  Future<List<double>?> _ask(String title, List<String> labels, List<double> initial, String ok) async {
    final cs = [for (final v in initial) TextEditingController(text: '$v')];
    final r = await showDialog<List<double>>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < labels.length; i++)
              TextField(
                controller: cs[i],
                decoration: InputDecoration(labelText: labels[i]),
                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final v = [for (final c in cs) double.tryParse(c.text.trim())];
              if (v.every((x) => x != null)) Navigator.pop(d, v.cast<double>());
            },
            child: Text(ok),
          ),
        ],
      ),
    );
    for (final c in cs) {
      c.dispose();
    }
    return r;
  }

  Future<void> _cutOut() async {
    final r = await _ask('Cut out a stretch', ['From (seconds)', 'To (seconds)'], [_t, _t + 5], 'Cut it out');
    if (r != null && r[1] > r[0]) _edit(() => clips.cut(r[0], r[1]));
  }

  Future<void> _shift() async {
    final r = await _ask(
      'Make room',
      ['From (seconds)', 'Move later by (seconds, or less than 0 for earlier)'],
      [_t, 5],
      'Move them',
    );
    if (r != null && r[1] != 0) _edit(() => clips.shiftFrom(r[0], r[1]));
  }

  // --------------------------------------------------------------- made-up sounds
  /// Names what the beats and the typing in the recording are made of, so they are made again only when that changes.
  void _readSynth() {
    if (identical(_synthFor, doc)) return;
    _synthFor = doc;
    String key(Iterable<Map<String, dynamic>> events) =>
        '${jsonEncode([for (final e in events) e]).hashCode.toRadixString(16)}-${doc.length.round()}';
    bool setting(Map<String, dynamic> e) => e['type'] == 'set' || e['type'] == 'ramp';
    _beatsKey = hasBeats(doc)
        ? key([
            for (final e in doc.events)
              if (setting(e) && ('${e['path']}'.startsWith('beats.') || '${e['path']}'.startsWith('mix.'))) e,
            {'start': doc.start},
          ])
        : null;
    // every words cue counts: a line typed on, other words or a clear change what is heard
    _typingKey = typeBursts(doc).isEmpty
        ? null
        : key([
            for (final e in doc.events)
              if ('${e['type']}'.startsWith('words') || (setting(e) && '${e['path']}'.startsWith('mix.'))) e,
          ]);
    // made once the editing pauses, so that they are there when Play is pressed (a long recording takes seconds)
    _synthAhead?.cancel();
    if (_beatsKey != null || _typingKey != null) _synthAhead = Timer(const Duration(seconds: 1), _makeAllSynth);
  }

  List<(String, String)> get _synthNames => [
    for (final (kind, key) in [('beats', _beatsKey), ('typing', _typingKey)])
      if (key != null) (kind, 'synth:$kind:$key'),
  ];

  Future<void> _makeAllSynth() async {
    for (final (kind, name) in _synthNames) {
      if (!mounted) return;
      if (!_synthReady.contains(name)) await _makeSynth(kind, name);
    }
  }

  /// The made-up sounds to play with the timeline at the playhead (once they are ready).
  List<PreviewSound> _synthSounds() {
    _readSynth();
    if (!_playing) return const [];
    final out = <PreviewSound>[];
    for (final (kind, name) in _synthNames) {
      if (!_synthReady.contains(name)) {
        _makeSynth(kind, name);
        continue;
      }
      out.add(PreviewSound('synth', name, 'synth:$kind', _t, 1.0, false));
    }
    return out;
  }

  /// Makes one of the sounds in the background, as a file the sound players can open.
  Future<void> _makeSynth(String kind, String name) async {
    if (_synthBusy || _synthFailed.contains(name) || _videos.containsKey(name)) return;
    _synthBusy = true;
    final text = doc.toText();
    final seconds = doc.length;
    try {
      final bytes = await renderInBackground(kind, text, seconds);
      await requireSpace(Directory.systemTemp, bytes.length);
      final dir = _videoDir ??= await Directory.systemTemp.createTemp('hivesight-edit');
      final file = File('${dir.path}${Platform.pathSeparator}${name.replaceAll(':', '-')}.wav');
      await file.writeAsBytes(bytes);
      _videos[name] = Future.value(file.path);
      // the one it takes the place of is no more use (and they are big)
      for (final old in _synthReady.where((n) => n.startsWith('synth:$kind:')).toList()) {
        _synthReady.remove(old);
        _videos.remove(old)?.then((path) => File(path).delete()).ignore();
      }
      if (mounted) setState(() => _synthReady.add(name));
    } catch (_) {
      // no sound from it, and no more tries for this one
      _synthFailed.add(name);
    } finally {
      _synthBusy = false;
    }
  }

  // ------------------------------------------------------------- what ffmpeg knows
  /// The file a clip plays and what kind it is ('image', 'video' or 'sound'), if it plays one.
  static (String, String)? _fileOf(Clip c) {
    final src = c.cue['source'];
    if (c.kind == ClipKind.visual && src is Map) {
      if (src['kind'] == 'image') return ('${src['file']}', 'image');
      if (src['kind'] == 'file') return ('${src['file']}', 'video');
    }
    if ((c.kind == ClipKind.music || c.kind == ClipKind.voice) && c.cue['file'] is String) {
      return ('${c.cue['file']}', 'sound');
    }
    return null;
  }

  /// Starts finding out about a file (once): its length, and frames or a waveform.
  void _wantArt(String file, String kind) {
    if (!_askedArt.add(file)) return;
    if (kind == 'image') {
      _mediaBytes(file).then((b) {
        _stills[file] = b;
        if (mounted) setState(() {});
      }, onError: (_) {});
      return;
    }
    _videoFile(file).then((path) async {
      await _probe.info(file, path);
      if (kind == 'video') {
        await _probe.thumbnails(file, path);
      } else {
        await _probe.waveform(file, path);
      }
    }, onError: (_) {});
  }

  ClipArt? _art(Clip c) {
    final f = _fileOf(c);
    if (f == null) return null;
    _wantArt(f.$1, f.$2);
    final info = _probe.infoNow(f.$1);
    final src = c.cue['source'];
    return ClipArt(
      still: f.$2 == 'image' ? _stills[f.$1] : null,
      frames: f.$2 == 'video' ? _probe.thumbnailsNow(f.$1) : null,
      wave: f.$2 == 'sound' ? _probe.waveformNow(f.$1) : null,
      from: _fromOf(c),
      duration: info?.duration,
      loop: src is Map && src['loop'] == true,
      aspect: info?.aspect ?? 16 / 9,
      layout: src is Map ? '${src['layout'] ?? 'mono'}' : 'mono',
    );
  }

  /// How long a video or sound lasts from where its clip starts in it (null: not known, or it isn't one).
  double? _remaining(Clip c) {
    final f = _fileOf(c);
    final d = f == null || f.$2 == 'image' ? null : _probe.infoNow(f.$1)?.duration;
    return d == null ? null : math.max(0.1, d - _fromOf(c));
  }

  /// The most a clip can be made to last: what's left of its file (null: no limit, or not known).
  double? _maxLength(Clip c) {
    final src = c.cue['source'];
    if (src is Map && src['loop'] == true) return null;
    return _remaining(c);
  }

  // ------------------------------------------------------------------- dragging
  /// The times a dragged clip's edge snaps to: the start, the playhead, the end and the other clips' edges.
  double _snapTo(double v, int skip) {
    if (!_snap) return v;
    final reach = 9 / _zoom;
    var best = v, near = reach;
    void tryAt(double x) {
      if ((x - v).abs() < near) {
        near = (x - v).abs();
        best = x;
      }
    }

    tryAt(0);
    tryAt(_t);
    _markers.forEach(tryAt);
    final e = clips.end;
    if (e != null) tryAt(e);
    for (var i = 0; i < clips.clips.length; i++) {
      if (i == skip) continue;
      final c = clips.clips[i];
      tryAt(c.start);
      if (c.end != null) tryAt(c.end!);
    }
    return best;
  }

  double _round3(double v) => (v * 1000).round() / 1000;

  static double _fromOf(Clip c) {
    final src = c.cue['source'];
    return (((src is Map ? src['from_s'] : null) ?? c.cue['from_s']) as num?)?.toDouble() ?? 0;
  }

  static bool _isMedia(Clip c) {
    final src = c.cue['source'];
    return c.kind == ClipKind.music ||
        c.kind == ClipKind.voice ||
        (c.kind == ClipKind.visual && src is Map && src['kind'] == 'file');
  }

  void _dragStart(int i, DragKind kind) {
    _dragBefore = clips.toText();
    _dragOrig = clips.clips[i].copy();
    _dragIndex = i;
    // dragging the edge of a picture in the selected transition keeps it selected
    final t = _selT;
    final keep =
        t != null &&
        t < clips.clips.length &&
        (kind == DragKind.trimStart || kind == DragKind.trimEnd) &&
        (i == t || identical(clips.transitionAt(clips.clips[t])?.from, clips.clips[i]));
    _dragMulti = null;
    if (kind == DragKind.move && _picked.length > 1 && _picked.contains(i)) {
      // carrying the whole selection: each as it was
      _dragMulti = {for (final j in _picked) j: clips.clips[j].copy()};
      setState(() => _selRaw = i);
    } else if (!keep) {
      _selectClip(i);
    }
  }

  void _drag(int i, DragKind kind, double dt, int dTracks) {
    final o = _dragOrig;
    if (o == null || i >= clips.clips.length) return;
    final c = clips.clips[i];
    switch (kind) {
      case DragKind.move:
        final len = o.length ?? 0;
        final raw = o.start + dt;
        final a = _snapTo(raw, i);
        final b = len > 0 ? _snapTo(raw + len, i) - len : raw;
        var start = (a - raw).abs() <= (b - raw).abs() ? a : b;
        if (_snap && (a == raw && b == raw)) start = raw;
        final multi = _dragMulti;
        if (multi == null) {
          c.start = _round3(math.max(0, start));
          final same = clips.tracksOf(c.kind);
          final want = o.track + dTracks;
          c.track = same.reduce((x, y) => (x - want).abs() <= (y - want).abs() ? x : y);
        } else {
          // the whole selection moves by as much as this one did, and none goes before 0
          final earliest = multi.values.map((m) => m.start).reduce(math.min);
          final by = math.max(-earliest, start - o.start);
          final tracksBy = dTracks;
          multi.forEach((j, orig) {
            final m = clips.clips[j];
            m.start = _round3(math.max(0, orig.start + by));
            final same = clips.tracksOf(m.kind);
            final want = orig.track + tracksBy;
            m.track = same.reduce((x, y) => (x - want).abs() <= (y - want).abs() ? x : y);
          });
        }
      case DragKind.trimStart:
        final from = _isMedia(o) ? _fromOf(o) : 0.0;
        final lo = _isMedia(o) ? math.max(0.0, o.start - from) : 0.0;
        final hi = o.end == null ? double.infinity : o.end! - 0.1;
        final ns = _snapTo(o.start + dt, i).clamp(lo, math.max(lo, hi)).toDouble();
        final shift = ns - o.start;
        c.start = _round3(ns);
        if (o.end != null) c.length = _round3(o.end! - ns);
        if (_isMedia(o)) {
          final f = _round3(from + shift);
          if (c.cue['source'] is Map) {
            c.cue['source'] = {...(c.cue['source'] as Map), 'from_s': f};
          } else {
            c.cue['from_s'] = f;
          }
        }
        c.subs = [
          for (final s in o.subs)
            if ((s['t'] as num) - shift >= 0) {...s, 't': _round3((s['t'] as num) - shift)},
        ];
      case DragKind.trimEnd:
        final end = o.start + (o.length ?? math.max(doc.length - o.start, 1)) + dt;
        var len = math.max(0.1, _snapTo(end, i) - o.start);
        final cap = _maxLength(o);
        if (cap != null && len > cap) len = cap;
        c.length = _round3(len);
        if (c.fadeOut > c.length!) c.fadeOut = c.length!;
      case DragKind.fadeIn:
        c.setFadeIn(math.min(math.max(0, (o.fadeIn ?? 0) + dt), o.length ?? 60));
      case DragKind.fadeOut:
        c.fadeOut = _round3(math.min(math.max(0, o.fadeOut - dt), o.length ?? 0));
    }
    setState(() => doc = clips.toTimeline());
  }

  void _dragEnd() {
    final i = _dragIndex, before = _dragBefore, multi = _dragMulti;
    _dragIndex = null;
    _dragOrig = null;
    _dragBefore = null;
    _dragMulti = null;
    if (i == null || before == null || i >= clips.clips.length) return;
    final moved = [
      for (final j in multi?.keys ?? [i])
        if (j < clips.clips.length) clips.clips[j],
    ];
    final lefts = {for (final c in moved) clips.tracks[c.track]};
    for (final c in moved) {
      _settle(c);
    }
    clips.normalizeTransitions();
    // tracks the clips left empty go (but one of each kind stays)
    for (final left in lefts) {
      final gone = clips.tracks.indexOf(left);
      if (gone >= 0 && !clips.clips.any((o) => o.track == gone) && clips.tracksOf(left.kind).length > 1) {
        clips.removeTrack(gone);
      }
    }
    setState(() {
      if (clips.toText() != before) {
        _undo.add(before);
        if (_undo.length > 100) _undo.removeAt(0);
        _redo.clear();
        _dirty = true;
      }
      doc = clips.toTimeline();
      _keepTransition();
      _version++;
    });
  }

  /// A clip dropped on top of another on its track goes to a track of its kind with room, or to a new one. A picture
  /// may overlap its neighbours there (one before it and one after it) as a transition.
  void _settle(Clip c) {
    // a voice has no end of its own in the recording: here it takes as long as what is left of its file
    double endOf(Clip x) {
      final plays = x.kind == ClipKind.voice ? _remaining(x) : null;
      return x.end ?? (plays == null ? double.infinity : x.start + plays);
    }

    bool clash(int track) {
      var before = 0, after = 0;
      for (final o in clips.clips) {
        if (identical(o, c) || o.track != track) continue;
        final ae = endOf(o), be = endOf(c);
        final overlap =
            o.start < c.start + math.max(be - c.start, 0.01) - 1e-3 &&
            c.start < o.start + math.max(ae - o.start, 0.01) - 1e-3;
        if (!overlap) continue;
        if (ClipDoc.isTransition(o, c)) {
          before++;
        } else if (ClipDoc.isTransition(c, o)) {
          after++;
        } else {
          return true;
        }
      }
      return before > 1 || after > 1;
    }

    if (!clash(c.track)) return;
    final mine = clips.tracksOf(c.kind)..sort((a, b) => (a - c.track).abs().compareTo((b - c.track).abs()));
    for (final t in mine) {
      if (!clash(t)) {
        c.track = t;
        return;
      }
    }
    c.track = clips.addTrack(c.kind);
  }

  /// Selects a clip. If the source monitor was opened from a clip, it moves to this one (when it plays a file).
  void _selectClip(int? i, {bool add = false}) {
    setState(() {
      _selT = null;
      if (i == null) {
        _sel = null;
      } else if (add) {
        // Shift or Ctrl: this one in or out of the selection
        if (!_picked.remove(i)) _picked.add(i);
        _selRaw = _picked.contains(i) ? i : _picked.lastOrNull;
      } else {
        _sel = i;
      }
    });
    if (!add &&
        i != null &&
        _inSource &&
        _srcClip != null &&
        i < clips.clips.length &&
        _fileOf(clips.clips[i]) != null) {
      _viewSourceOfClip();
    }
  }

  /// Forgets the selected transition if it's gone (the pictures no longer overlap, or the clip is).
  void _keepTransition() {
    final i = _selT;
    if (i != null && (i >= clips.clips.length || clips.transitionAt(clips.clips[i]) == null)) _selT = null;
  }

  Future<void> _transitionMenu(int i, Offset at) async {
    setState(() {
      _selT = i;
      _sel = null;
    });
    final pick = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: const [
        PopupMenuItem(value: 'dissolve', child: Text('Dissolve')),
        PopupMenuItem(value: 'fade', child: Text('Fade through black')),
        PopupMenuItem(value: 'length', child: Text('Set the length…')),
        PopupMenuDivider(),
        PopupMenuItem(value: 'remove', child: Text('Remove the transition')),
      ],
    );
    if (pick == null || !mounted || i >= clips.clips.length) return;
    final b = clips.clips[i];
    switch (pick) {
      case 'remove':
        _edit(() => clips.removeTransition(b));
      case 'length':
        final t = clips.transitionAt(b);
        final r = await _ask('Transition length', ['Seconds'], [t?.length ?? 1], 'Set it');
        if (r != null && mounted) _edit(() => clips.setTransition(b, length: r[0]));
      default:
        _edit(() => clips.setTransition(b, effect: pick));
    }
  }

  Widget _transitionInspector(int i) {
    final b = clips.clips[i];
    final t = clips.transitionAt(b);
    if (t == null) return const SizedBox.shrink();
    final label = '${b.transition}';
    return ListView(
      key: ValueKey('transition-${identityHashCode(b)}-$_version'),
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Transition', style: TextStyle(color: Kc.muted, fontSize: 12)),
        Text(
          'From ${cueSummary(t.from.cue)}\nto ${cueSummary(b.cue)}',
          style: const TextStyle(fontSize: 14),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: label == 'fade' ? 'fade' : 'dissolve',
          decoration: const InputDecoration(labelText: 'How it goes'),
          items: const [
            DropdownMenuItem(value: 'dissolve', child: Text('Dissolve (one picture into the other)')),
            DropdownMenuItem(value: 'fade', child: Text('Fade through black')),
          ],
          onChanged: (x) {
            if (x != null) _edit(() => clips.setTransition(b, effect: x));
          },
        ),
        const SizedBox(height: 12),
        TextFormField(
          initialValue: '${t.length}',
          decoration: const InputDecoration(labelText: 'Lasts (seconds)'),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          onChanged: (v) {
            final n = double.tryParse(v);
            if (n != null && n >= 0.1) _edit(() => clips.setTransition(b, length: n));
          },
        ),
        const Padding(
          padding: EdgeInsets.only(top: 4, bottom: 12),
          child: Text(
            'It lasts as long as the two pictures overlap: drag the edges of the transition on the timeline, or the edges of either picture.',
            style: TextStyle(color: Kc.dim, fontSize: 12),
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => _edit(() => clips.removeTransition(b)),
            icon: const Icon(Icons.close, size: 18),
            label: const Text('Remove the transition'),
          ),
        ),
      ],
    );
  }

  void _endStart() {
    _dragBefore = clips.toText();
    _endOrig = clips.length;
  }

  void _endDrag(double dt) {
    final o = _endOrig;
    if (o == null) return;
    final floor = clips.contentEnd;
    final to = math.max(floor, _snapTo(o + dt, -1));
    // right at the last clip's finish is no choice at all: the end goes with the clips
    clips.end = (to - floor).abs() < 0.05 ? null : _round3(to);
    setState(() => doc = clips.toTimeline());
  }

  void _endEnd() {
    final before = _dragBefore;
    _endOrig = null;
    _dragBefore = null;
    if (before == null || clips.toText() == before) return;
    setState(() {
      _undo.add(before);
      if (_undo.length > 100) _undo.removeAt(0);
      _redo.clear();
      _dirty = true;
      doc = clips.toTimeline();
    });
  }

  Future<void> _setEnd() async {
    final r = await _ask('End of the recording', ['Seconds'], [doc.length], 'Set it');
    if (r == null || !mounted) return;
    final floor = clips.contentEnd;
    _edit(() => clips.end = r[0] <= floor + 0.05 ? null : _round3(r[0]));
  }

  void _splitHere() {
    final chosen = _picked.toList()..sort();
    if (chosen.isEmpty) return;
    // try it on a copy first, so a cut that can't be made leaves no step to undo
    final probe = clips.copy();
    final cuttable = [
      for (final i in chosen)
        if (probe.split(probe.clips[i], _t) != null) i,
    ];
    if (cuttable.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Put the playhead inside a clip that can be cut (not a setting or a voice)')),
      );
      return;
    }
    _edit(() {
      for (final i in cuttable) {
        clips.split(clips.clips[i], _t);
      }
    });
  }

  void _zoomBy(double factor, double dx) {
    final old = _zoom;
    final anchor = ((_scroll.hasClients ? _scroll.offset : 0) + dx) / old;
    final nz = (old * factor).clamp(4.0, 400.0).toDouble();
    setState(() => _zoom = nz);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo((anchor * nz - dx).clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  /// The next clip edge after (or before) the playhead.
  void _jumpEdge(bool forward) {
    final edges = <double>{0, doc.length, ..._markers};
    for (final c in clips.clips) {
      edges.add(c.start);
      if (c.end != null) edges.add(c.end!);
    }
    final all = edges.toList()..sort();
    final target = forward ? all.where((x) => x > _t + 0.01) : all.where((x) => x < _t - 0.01);
    if (target.isNotEmpty) _seek(forward ? target.first : target.last);
  }

  /// Keys, when the editor is the page in front and no text is being typed.
  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return false;
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return false;
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null &&
        (focus.widget is EditableText || focus.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return false;
    }
    final k = e.logicalKey;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed || kb.isMetaPressed, shift = kb.isShiftPressed;
    if (ctrl) {
      if (k == LogicalKeyboardKey.keyZ) {
        shift ? _step(_redo, _undo) : _step(_undo, _redo);
      } else if (k == LogicalKeyboardKey.keyY) {
        _step(_redo, _undo);
      } else if (k == LogicalKeyboardKey.keyD) {
        _duplicate();
      } else if (k == LogicalKeyboardKey.keyC) {
        _copy();
      } else if (k == LogicalKeyboardKey.keyX) {
        _cut();
      } else if (k == LogicalKeyboardKey.keyV) {
        _paste();
      } else if (k == LogicalKeyboardKey.keyA) {
        _selectAll();
      } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
        _jumpEdge(k == LogicalKeyboardKey.arrowRight);
      } else {
        return false;
      }
      return true;
    }
    if (k == LogicalKeyboardKey.space) {
      if (_inSource || doc.length > 0) _tPlay();
    } else if (_inSource && (k == LogicalKeyboardKey.keyI || k == LogicalKeyboardKey.bracketLeft)) {
      _src.markHere(start: true);
    } else if (_inSource && (k == LogicalKeyboardKey.keyO || k == LogicalKeyboardKey.bracketRight)) {
      _src.markHere(start: false);
    } else if (_inSource && k == LogicalKeyboardKey.escape) {
      _viewTimeline();
    } else if (k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) {
      _delete();
    } else if (k == LogicalKeyboardKey.keyS) {
      _splitHere();
    } else if (k == LogicalKeyboardKey.keyM) {
      _toggleMarker();
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _tSkip(shift ? -5 : -1);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _tSkip(shift ? 5 : 1);
    } else if (k == LogicalKeyboardKey.comma) {
      _frameStep(-1);
    } else if (k == LogicalKeyboardKey.period) {
      _frameStep(1);
    } else if (k == LogicalKeyboardKey.home) {
      _tSeek(0);
    } else if (k == LogicalKeyboardKey.end) {
      _tSeek(_inSource ? _src.end : doc.length);
    } else if (k == LogicalKeyboardKey.equal || k == LogicalKeyboardKey.add || k == LogicalKeyboardKey.numpadAdd) {
      _zoomBy(1.4, _scroll.hasClients ? _scroll.position.viewportDimension / 2 : 300);
    } else if (k == LogicalKeyboardKey.minus || k == LogicalKeyboardKey.numpadSubtract) {
      _zoomBy(1 / 1.4, _scroll.hasClients ? _scroll.position.viewportDimension / 2 : 300);
    } else {
      return false;
    }
    return true;
  }

  // ------------------------------------------------------------------------ timeline
  Widget _timelinePanel() => Column(
    children: [
      _timelineBar(),
      Expanded(
        child: TimelineView(
          doc: clips,
          selected: _sel,
          t: _t,
          zoom: _zoom,
          scroll: _scroll,
          onSelect: (i, add) => _selectClip(i, add: add),
          picked: _picked,
          onMarqueeStart: (add) => _marqueeBase = add ? {..._picked} : {},
          onMarquee: _marquee,
          markers: _markers,
          onMarkerRemove: (m) => setState(() => _markers.remove(m)),
          storyCues: [
            for (final c in clips.others)
              if (isStoryCue(c)) c,
          ],
          selectedStoryCue: _storySel,
          onStoryCueDrag: _dragStoryCue,
          onItemMenu: _itemMenu,
          onEmptyMenu: _emptyMenu,
          onStoryCueDragEnd: () => _cueDragging = false,
          onStoryCue: (c) => setState(() {
            _sel = null;
            _selT = null;
            _storySel = c;
            _leftTab = widget.scene != null ? 2 : _leftTab;
          }),
          selectedTransition: _selT,
          onSelectTransition: (i) => setState(() {
            _selT = i;
            _sel = null;
          }),
          onTransitionMenu: _transitionMenu,
          art: _art,
          naturalLength: _remaining,
          dropInfo: _dropInfo,
          onDrop: _onDrop,
          onEndStart: _endStart,
          onEndDrag: _endDrag,
          onEndEnd: _endEnd,
          onSeek: (t) {
            if (_inSource) _viewTimeline();
            _seek(t, pastEnd: true);
          },
          onDragStart: _dragStart,
          onDrag: _drag,
          onDragEnd: _dragEnd,
          onZoom: _zoomBy,
        ),
      ),
    ],
  );

  Widget _timelineBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    child: Row(
      children: [
        IconButton(
          tooltip: 'Undo',
          icon: const Icon(Icons.undo),
          onPressed: _undo.isEmpty ? null : () => _step(_undo, _redo),
        ),
        IconButton(
          tooltip: 'Redo',
          icon: const Icon(Icons.redo),
          onPressed: _redo.isEmpty ? null : () => _step(_redo, _undo),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: 'Delete the selected clips or cue',
          icon: const Icon(Icons.delete_outline),
          onPressed: _hasSelection ? _delete : null,
        ),
        IconButton(
          tooltip: 'Split at the playhead (S)',
          icon: const Icon(Icons.content_cut),
          onPressed: _sel == null ? null : _splitHere,
        ),
        IconButton(
          tooltip: _snap ? 'Snapping to edges and the playhead (on)' : 'Snapping to edges and the playhead (off)',
          isSelected: _snap,
          icon: const Icon(Icons.straighten),
          selectedIcon: const Icon(Icons.straighten, color: Kc.pink),
          onPressed: () => setState(() => _snap = !_snap),
        ),
        IconButton(
          tooltip: 'Add or take away a marker at the playhead (M)',
          icon: const Icon(Icons.bookmark_add_outlined),
          onPressed: _toggleMarker,
        ),
        PopupMenuButton<ClipKind>(
          tooltip: 'Add a track',
          icon: const Icon(Icons.playlist_add),
          onSelected: (k) => _edit(() => clips.addTrack(k)),
          itemBuilder: (_) => const [
            PopupMenuItem(value: ClipKind.visual, child: Text('Picture track (above the others)')),
            PopupMenuItem(value: ClipKind.words, child: Text('Words track (another layer)')),
            PopupMenuItem(value: ClipKind.music, child: Text('Music track (for a crossfade)')),
            PopupMenuItem(value: ClipKind.voice, child: Text('Voice track')),
            PopupMenuItem(value: ClipKind.toys, child: Text('Toys track')),
            PopupMenuItem(value: ClipKind.estim, child: Text('E-stim track')),
            PopupMenuItem(value: ClipKind.look, child: Text('Settings track')),
          ],
        ),
        PopupMenuButton<String>(
          tooltip: 'More',
          onSelected: (v) => switch (v) {
            'end' => _trimHere(),
            'setend' => _setEnd(),
            'followend' => _edit(() => clips.end = null),
            'cut' => _cutOut(),
            _ => _shift(),
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'end', child: Text('End the recording at the playhead (cuts what is after)')),
            PopupMenuItem(value: 'setend', child: Text('Set the end of the recording…')),
            PopupMenuItem(value: 'followend', child: Text('End where the last clip does')),
            PopupMenuItem(value: 'cut', child: Text('Cut out a stretch…')),
            PopupMenuItem(value: 'room', child: Text('Make room…')),
          ],
        ),
        const Spacer(),
        Text('${clock(doc.length)} long', style: const TextStyle(color: Kc.muted)),
        const SizedBox(width: 12),
        IconButton(
          tooltip: 'Zoom out',
          icon: const Icon(Icons.zoom_out, size: 20),
          onPressed: () => setState(() => _zoom = (_zoom / 1.4).clamp(4.0, 400.0)),
        ),
        SizedBox(
          width: 140,
          child: Slider(value: _zoom.clamp(4.0, 400.0), min: 4, max: 400, onChanged: (v) => setState(() => _zoom = v)),
        ),
        IconButton(
          tooltip: 'Zoom in',
          icon: const Icon(Icons.zoom_in, size: 20),
          onPressed: () => setState(() => _zoom = (_zoom * 1.4).clamp(4.0, 400.0)),
        ),
        TextButton(
          onPressed: () => setState(() {
            final w = _scroll.hasClients ? _scroll.position.viewportDimension : 800;
            _zoom = (w / (doc.length + 2)).clamp(4.0, 400.0);
          }),
          child: const Text('Fit'),
        ),
      ],
    ),
  );

  // --------------------------------------------------------------------- preview
  /// The videos that start in the next few seconds, to be got ready.
  List<PreRoll> _preload() {
    final out = <PreRoll>[];
    for (final c in clips.clips) {
      final src = c.cue['source'];
      if (c.kind != ClipKind.visual || src is! Map || src['kind'] != 'file') continue;
      if (c.start <= _t || c.start > _t + 4) continue;
      out.add(
        PreRoll(
          '${src['file']}',
          ((src['from_s'] as num?) ?? 0).toDouble(),
          loop: src['loop'] == true,
          layout: '${src['layout'] ?? 'mono'}',
        ),
      );
    }
    return out;
  }

  static final _compact = ButtonStyle(
    visualDensity: VisualDensity.compact,
    padding: WidgetStateProperty.all(const EdgeInsets.symmetric(horizontal: 10)),
  );

  Widget _previewPanel() {
    final st = previewAt(doc, _t);
    final length = doc.length;
    final inSource = _inSource;
    final canPlay = inSource ? _src.hasClock : length > 0;
    final now = inSource ? _src.t : _t;
    final total = inSource ? _src.end : length;
    final part = _src.part;
    final name = inSource ? _src.file!.split('/').last : '';
    final sourceView = inSource
        ? SourceView(
            monitor: _src,
            bytes: _mediaBytes,
            video: _videoFile,
            wave: _probe.waveformNow(_src.file!),
            volume: _sound ? _srcGain : 0,
          )
        : null;
    return LayoutBuilder(
      builder: (context, box) {
        // The picture takes what the controls leave: they are always in reach, and it is never bigger than 16:9 across
        // (enlarged, the note under the controls may scroll out of sight: the picture gets the room)
        final reserve = inSource ? 312.0 : (_bigPreview ? 170.0 : 228.0);
        final pictureH = (box.maxHeight - 24 - reserve)
            .clamp(110.0, math.max(110.0, (box.maxWidth - 24) * 9 / 16))
            .toDouble();
        return Padding(
          padding: const EdgeInsets.all(12),
          child: ListView(
            children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: [
                  const ButtonSegment(
                    value: false,
                    label: Text('Timeline'),
                    icon: Icon(Icons.movie_filter_outlined, size: 16),
                  ),
                  ButtonSegment(
                    value: true,
                    enabled: _canViewSource,
                    label: Text(inSource ? 'Source: $name' : 'Source', overflow: TextOverflow.ellipsis),
                    icon: const Icon(Icons.perm_media_outlined, size: 16),
                  ),
                ],
                selected: {inSource},
                onSelectionChanged: (v) {
                  if (v.first) {
                    if (!inSource) _viewSourceOfClip();
                  } else {
                    _viewTimeline();
                  }
                },
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: pictureH,
                child: Center(
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRect(
                      child: inSource
                          // what is shown can be dragged onto the timeline: the clip it makes is the marked part
                          ? Draggable<_DropItem>(
                              data: _DropItem.media(
                                _src.file,
                                _src.kind == 'sound' ? 'music' : _src.kind,
                                from: part.from,
                                length: part.length,
                                layout: _src.layout,
                              ),
                              dragAnchorStrategy: pointerDragAnchorStrategy,
                              feedback: _dragChip(
                                Icons.movie_outlined,
                                _src.hasClock
                                    ? '$name  ${clock(part.from)}${part.length == null ? '' : ' for ${clock(part.length!)}'}'
                                    : name,
                              ),
                              child: sourceView!,
                            )
                          : PreviewView(
                              st: st,
                              bytes: _mediaBytes,
                              playing: _playing,
                              video: _videoFile,
                              volume: _sound ? 1 : 0,
                              preload: _preload(),
                              asks: askingAt(doc.events, _t, doc.length),
                            ),
                    ),
                  ),
                ),
              ),
              // what this is: the final result is made on the Vessel's device, not here
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Text(
                  "A preview is an approximation. The final result is rendered on the Vessel's device.",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Kc.dim, fontSize: 11, fontStyle: FontStyle.italic),
                ),
              ),
              if (canPlay)
                MarkedSlider(
                  value: now,
                  max: total,
                  markIn: inSource ? _src.markIn : null,
                  markOut: inSource ? _src.markOut : null,
                  onChanged: _tSeek,
                )
              else
                const SizedBox(height: 8),
              Row(
                children: [
                  // the time to one side, the transport in the middle, the sound switch to the other side
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (canPlay)
                            TimeField(
                              key: ValueKey(inSource),
                              seconds: now,
                              onSubmit: (v) => inSource ? _src.seek(v) : _seek(v, pastEnd: true),
                            )
                          else
                            const Text('–'),
                          Flexible(
                            child: Text(
                              ' / ${total <= 0 && inSource ? '…' : clock(total)}',
                              style: const TextStyle(color: Kc.muted),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Go to the start',
                    icon: const Icon(Icons.skip_previous),
                    visualDensity: VisualDensity.compact,
                    onPressed: canPlay ? () => _tSeek(0) : null,
                  ),
                  IconButton(
                    tooltip: 'Back 5 seconds',
                    icon: const Icon(Icons.replay_5),
                    visualDensity: VisualDensity.compact,
                    onPressed: canPlay ? () => _tSkip(-5) : null,
                  ),
                  IconButton(
                    tooltip: 'Back one frame (,)',
                    icon: const Icon(Icons.navigate_before),
                    visualDensity: VisualDensity.compact,
                    onPressed: canPlay ? () => _frameStep(-1) : null,
                  ),
                  IconButton.filled(
                    tooltip: _tPlaying ? 'Pause' : 'Play',
                    icon: Icon(_tPlaying ? Icons.pause : Icons.play_arrow),
                    onPressed: canPlay ? _tPlay : null,
                  ),
                  IconButton(
                    tooltip: 'Forward one frame (.)',
                    icon: const Icon(Icons.navigate_next),
                    visualDensity: VisualDensity.compact,
                    onPressed: canPlay ? () => _frameStep(1) : null,
                  ),
                  IconButton(
                    tooltip: 'Forward 5 seconds',
                    icon: const Icon(Icons.forward_5),
                    visualDensity: VisualDensity.compact,
                    onPressed: canPlay ? () => _tSkip(5) : null,
                  ),
                  IconButton(
                    tooltip: 'Go to the end',
                    icon: const Icon(Icons.skip_next),
                    visualDensity: VisualDensity.compact,
                    onPressed: canPlay ? () => _tSeek(total) : null,
                  ),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: IconButton(
                        tooltip: _sound ? 'Sound on in the preview' : 'Sound off in the preview',
                        icon: Icon(_sound ? Icons.volume_up_outlined : Icons.volume_off_outlined),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _sound = !_sound),
                      ),
                    ),
                  ),
                ],
              ),
              if (inSource) ...[
                // how it is laid out for the eyes, and the part marked: one line
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: [
                      if (_src.kind != 'sound') ...[
                        const Text('Eyes: ', style: TextStyle(color: Kc.muted)),
                        Expanded(
                          flex: 3,
                          child: DropdownButton<String>(
                            value: _src.layout,
                            isExpanded: true,
                            isDense: true,
                            underline: const SizedBox.shrink(),
                            items: [
                              for (final e in eyeLayouts.entries)
                                DropdownMenuItem(
                                  value: e.key,
                                  child: Text(e.value, overflow: TextOverflow.ellipsis),
                                ),
                            ],
                            onChanged: (v) {
                              if (v == null) return;
                              _layoutChosen = true;
                              _src.setLayout(v);
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      if (_src.hasClock)
                        Expanded(
                          flex: 4,
                          child: Text(
                            'Marked: ${clock(part.from)}${part.length == null ? '' : ' for ${clock(part.length!)}'}'
                            '${_src.markIn == null && _src.markOut == null ? ' (all)' : ''}',
                            textAlign: TextAlign.right,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Kc.muted),
                          ),
                        ),
                    ],
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (_src.hasClock) ...[
                      OutlinedButton(
                        style: _compact,
                        onPressed: () => _src.markHere(start: true),
                        child: const Text('Mark in  ['),
                      ),
                      OutlinedButton(
                        style: _compact,
                        onPressed: () => _src.markHere(start: false),
                        child: const Text('Mark out  ]'),
                      ),
                      if (_src.markIn != null || _src.markOut != null)
                        TextButton(style: _compact, onPressed: _src.clearMarks, child: const Text('Clear marks')),
                    ],
                    if (_sourceClip != null)
                      FilledButton.tonalIcon(
                        style: _compact,
                        onPressed: _applyMarks,
                        icon: const Icon(Icons.content_cut, size: 18),
                        label: const Text('Use this part in the clip'),
                      ),
                    FilledButton.icon(
                      style: _compact,
                      onPressed: _addFromSource,
                      icon: const Icon(Icons.add, size: 18),
                      label: Text('Add at ${clock(_t)}'),
                    ),
                  ],
                ),
              ] else ...[
                SoundBank(
                  sounds: _sound ? [...st.sounds, ..._synthSounds()] : const [],
                  playing: _playing,
                  file: _videoFile,
                ),
                const Text(
                  'Shows the left eye: a picture made for two eyes (side by side, top and bottom) shows its left part. Motion and distortion of words are not drawn. Binaural beats and typing sounds are made up here and play while the timeline plays. Toys are listed, never sent. The light pulse is never flashed here.',
                  style: TextStyle(color: Kc.dim, fontSize: 12),
                ),
                if (st.flag('photic.on')) const Text('Light pulse on (not shown)', style: TextStyle(color: Kc.warn)),
                if (st.music != null) Text('Music: ${st.music}', style: const TextStyle(color: Kc.muted)),
                if (st.voice != null) Text('Voice: ${st.voice}', style: const TextStyle(color: Kc.muted)),
                if (st.toys)
                  Text(
                    st.toyLevels.every((l) => l == 0)
                        ? 'Toys: stopped'
                        : 'Toys: ${[for (var i = 0; i < 6; i++)
                                if (st.toyLevels[i] > 0) 'V${i + 1} ${st.toyLevels[i]}'].join(', ')}'
                              '${st.toyPattern == null ? '' : ' (${st.toyPattern})'}',
                    style: const TextStyle(color: Kc.muted),
                  ),
                if (st.ended) const Text('The recording has ended', style: TextStyle(color: Kc.muted)),
              ],
            ],
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------------------ story
  /// What the scene is checked against: the story, with this scene as it is now (not as it was when it was opened).
  StoryDraft get _story => widget.scene!.draft.withSceneDoc(widget.scene!.id, doc);

  /// A change to a story cue. Typing makes many changes: those close together are one step to undo.
  void _storyEdit(void Function() change) {
    final now = DateTime.now();
    final close = _lastStoryEdit != null && now.difference(_lastStoryEdit!) < const Duration(seconds: 1) && _undo.isNotEmpty;
    _lastStoryEdit = now;
    if (!close) {
      _edit(change);
      return;
    }
    setState(() {
      change();
      doc = clips.toTimeline();
      _dirty = true;
    });
  }

  void _addStoryCue(String type) {
    final cue = newStoryCue(_story, widget.scene!.id, type, double.parse(_t.toStringAsFixed(2)));
    _lastStoryEdit = null;
    _edit(() => clips.others.add(cue));
    setState(() {
      _sel = null;
      _storySel = cue;
    });
  }

  Widget _storyList() {
    final cues = [
      for (final c in clips.others)
        if (isStoryCue(c)) c,
    ]..sort((a, b) => TimelineDoc.timeOf(a).compareTo(TimelineDoc.timeOf(b)));
    return ListView(
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Text(
            'Cues that run the story. They go at the playhead, and show as flags on the ruler.',
            style: TextStyle(color: Kc.dim, fontSize: 12),
          ),
        ),
        for (final (type, label) in const [
          ('marker', 'Marker: a place to jump to'),
          ('set_var', 'Set a variable'),
          ('jump', 'Jump to another scene'),
          ('choice', 'Choice: go by a condition'),
        ])
          ListTile(
            dense: true,
            leading: Icon(storyCueIcon(type)),
            title: Text(label),
            onTap: () => _addStoryCue(type),
          ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
          child: Text('In this scene', style: TextStyle(color: Kc.muted, fontSize: 12)),
        ),
        if (cues.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text('None yet.', style: TextStyle(color: Kc.dim, fontSize: 12)),
          ),
        for (final c in cues)
          ListTile(
            dense: true,
            selected: identical(c, _storySel),
            leading: Icon(storyCueIcon('${c['type']}'), color: Kc.pink),
            title: Text(storyCueSummary(c), overflow: TextOverflow.ellipsis),
            subtitle: Text(clock(TimelineDoc.timeOf(c))),
            trailing: IconButton(
              tooltip: 'Remove',
              icon: const Icon(Icons.delete_outline, size: 18),
              onPressed: () {
                _lastStoryEdit = null;
                _edit(() => clips.others.removeWhere((o) => identical(o, c)));
                if (identical(_storySel, c)) setState(() => _storySel = null);
              },
            ),
            onTap: () => setState(() {
              _sel = null;
              _selT = null;
              _storySel = c;
              _seek(TimelineDoc.timeOf(c));
            }),
          ),
      ],
    );
  }

  Widget _storyInspector(Map<String, dynamic> cue) => ListView(
    key: ValueKey('story-${identityHashCode(cue)}-$_version'),
    padding: const EdgeInsets.all(16),
    children: [
      StoryCueEditor(
        draft: _story,
        scene: widget.scene!.id,
        cue: cue,
        edit: _storyEdit,
        onTime: (t) => _storyEdit(() => cue['t'] = double.parse(t.toStringAsFixed(3))),
      ),
    ],
  );

  /// Hands the timeline back to the story map.
  void _done() {
    clips.onEnd = 'stop';
    doc.onEnd = 'stop';
    Navigator.of(context).pop(SceneEdit(TimelineDoc.parse(doc.toText()), _files.values.toList()));
  }

  /// Makes this recording the first scene of a story, and opens the story map on it.
  Future<void> _makeInteractive() async {
    final draft = StoryDraft.promote(TimelineDoc.parse(doc.toText()));
    final nav = Navigator.of(context);
    await nav.push(
      MaterialPageRoute<void>(
        builder: (_) => StoryEditorPage(
          g: widget.g,
          source: null,
          draft: draft,
          files: _files.values.toList(),
          title: _source == null ? 'New story' : '${titleWithoutEdited(_source!.title)} (interactive)',
          about: _source?.description ?? '',
          startDirty: true,
        ),
      ),
    );
  }

  // ------------------------------------------------------------------------ save
  Future<void> _save() async {
    final src = _source;
    final me = widget.g.comm.identity;
    if (me == null) return;
    final mine = src != null && listEquals(me.publicKey, src.authorKey);
    final hasVideo = _files.keys.any((n) => mediaKindOf(n) == 'video');
    // "(edited)" is only for a new file made from the original, and is never put on twice
    final plain = src == null ? 'New recording' : titleWithoutEdited(src.title);
    final title = TextEditingController(text: src == null ? plain : '$plain (edited)');
    var titleTyped = false;
    final about = TextEditingController(text: src?.description ?? '');
    final folder = await recordingsFolder();
    if (!mounted) return;
    var over = false, trim = false;
    var loop = clips.onEnd == 'loop';
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setState) => AlertDialog(
          title: const Text('Save the edited recording'),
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
                  DropdownButtonFormField<bool>(
                    initialValue: loop,
                    decoration: const InputDecoration(
                      labelText: 'When it ends',
                      helperText: 'Loop starts again at once, with no gap: make the end flow into the start.',
                      helperMaxLines: 2,
                    ),
                    items: const [
                      DropdownMenuItem(value: false, child: Text('Stop and wait')),
                      DropdownMenuItem(value: true, child: Text('Loop')),
                    ],
                    onChanged: (v) => setState(() => loop = v ?? loop),
                  ),
                  if (src != null)
                    RadioGroup<bool>(
                      groupValue: over,
                      onChanged: (v) => setState(() {
                        over = v ?? over;
                        // the title follows the choice until it has been typed in: the original's own, or marked as edited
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
                              mine
                                  ? 'The original is replaced.'
                                  : "It's someone else's recording: it can only be saved as yours, as a new file.",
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
                  Text(
                    'Signed with your key, so it will say it is yours. It goes in $folder.',
                    style: const TextStyle(color: Kc.muted),
                  ),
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
      clips.onEnd = loop ? 'loop' : 'stop';
      doc.onEnd = clips.onEnd;
      var text = doc.toText();
      var files = _files.values.toList();
      if (trim) {
        cut = await runWithProgress(
          context,
          'Trimming',
          (report) => trimVideos(timelineText: text, files: files, progress: report),
        );
        if (cut == null) {
          messenger.showSnackBar(
            const SnackBar(content: Text('Nothing to trim: the videos are mostly used, or loop. Saved whole.')),
          );
        } else {
          text = cut.timeline;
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
        report('Writing the recording', null);
        return writeEditedRecording(
          path,
          me: me,
          authorName: widget.g.comm.server.username,
          title: t,
          description: a,
          timelineText: text,
          media: files,
          progress: (done, total) => report('Writing the recording', done / total),
        );
      });
      _dirty = false;
      final saved = cut == null
          ? null
          : 'Trimmed videos from ${formatBytes(cut.before)} to ${formatBytes(cut.after)}. ';
      messenger.showSnackBar(SnackBar(content: Text('${saved ?? ''}Kept ${clock(length)} as $path')));
      if (over || cut != null) {
        // What the editor reads its videos and pictures from has changed (or been cut): carry on from the file kept
        final r = await Recording.open(path);
        if (!mounted) return;
        setState(() {
          _source = r;
          if (cut != null) {
            doc = TimelineDoc.parse(text);
            clips = ClipDoc.fromTimeline(doc);
            _sel = null;
            _undo.clear();
            _redo.clear();
          }
          _files
            ..clear()
            ..addEntries([for (final m in r.mediaFiles) MapEntry(m.name, m)]);
          _images.clear();
          // the made-up sounds are not from the file: they stay (forgotten here, they would be silent from then on)
          _videos.removeWhere((name, _) => !name.startsWith('synth:'));
        });
      }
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

/// What Copy and Cut took: clips (as they were), or one story cue.
class _Clipboard {
  final List<Clip> clips;
  final Map<String, dynamic>? cue;
  const _Clipboard(this.clips, this.cue);
}
