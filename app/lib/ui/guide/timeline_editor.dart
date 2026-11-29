/// The timeline editor (Guide, on a computer): opens a recording, shows its cues on a time line,
/// lets them be moved, changed, added, removed, trimmed and cut, and keeps the result as a new
/// recording signed by the Guide's key. See docs/development/hivesight-recordings.md.
library;

import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../comm/hivesight_guide.dart';
import '../../comm/hivesight_preview_state.dart';
import '../../comm/hivesight_recording.dart';
import '../../comm/hivesight_recording_writer.dart';
import '../../comm/hivesight_timeline.dart';
import '../../comm/hivesight_toy_cue.dart';
import '../../comm/hivesight_trim.dart';
import '../theme.dart';
import 'progress_dialog.dart';
import 'save_recording.dart' show recordingsFolder;
import 'timeline_inspector.dart';
import 'timeline_preview.dart';
import 'timeline_util.dart';

export 'timeline_preview.dart' show PreviewView, VideoPane, SoundBank;
export 'timeline_util.dart' show mediaKindOf, cueSummary;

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
  final file = await openFile(
    initialDirectory: await Directory(folder).exists() ? folder : null,
    acceptedTypeGroups: const [
      XTypeGroup(label: 'HiveSight recordings', extensions: ['hivesight']),
    ],
  );
  if (file == null || !context.mounted) return;
  await openInEditor(context, g, file.path);
}

/// Opens the recording at [path] in the editor.
Future<void> openInEditor(BuildContext context, HiveSightGuide g, String path) async {
  final nav = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    final r = await Recording.open(path);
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

const _lanes = <String, List<String>>{
  'Look': ['set', 'ramp'],
  'Pictures': ['picture', 'video'],
  'Words': ['words', 'words_append', 'words_clear'],
  'Sound': ['audio', 'audio_stop', 'audio_ctl'],
  'Toys': ['toys'],
};

class TimelineEditorPage extends StatefulWidget {
  final HiveSightGuide g;

  /// The recording being edited (null: a new one).
  final Recording? source;
  final TimelineDoc doc;
  const TimelineEditorPage({super.key, required this.g, required this.source, required this.doc});

  @override
  State<TimelineEditorPage> createState() => _TimelineEditorPageState();
}

class _TimelineEditorPageState extends State<TimelineEditorPage> {
  late TimelineDoc doc = widget.doc;

  /// The recording being edited: where it was last kept (saving over it, or trimming, moves what the editor reads from).
  late Recording? _source = widget.source;
  final _undo = <String>[];
  final _redo = <String>[];
  int? _sel;
  double _zoom = 40; // pixels a second
  bool _dirty = false;
  bool _saving = false;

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

  /// The files the recording holds or has been given, by name inside it.
  late final Map<String, EditedMedia> _files = {for (final m in _source?.mediaFiles ?? <EditedMedia>[]) m.name: m};

  @override
  void dispose() {
    _timer?.cancel();
    _videoDir?.delete(recursive: true).catchError((_) => _videoDir!);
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
      }
    });
    setState(() => _playing = true);
  }

  void _pause() {
    _timer?.cancel();
    _clockWatch.stop();
    if (mounted) setState(() => _playing = false);
  }

  void _seek(double t) {
    final at = t.clamp(0.0, doc.length).toDouble();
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
    _undo.add(doc.toText());
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
    final was = _sel != null && _sel! < doc.events.length ? doc.events[_sel!] : null;
    setState(() {
      change();
      ToyParts.tidy(doc);
      _dirty = true;
      if (was != null && doc.events.any((e) => identical(e, was))) {
        _sel = doc.events.indexWhere((e) => identical(e, was));
      } else if (_sel != null && _sel! >= doc.events.length) {
        _sel = null;
      }
    });
  }

  void _step(List<String> from, List<String> to) {
    if (from.isEmpty) return;
    to.add(doc.toText());
    setState(() {
      doc = TimelineDoc.parse(from.removeLast());
      _sel = null;
      _dirty = true;
    });
  }

  double get _at => _sel == null ? doc.length : TimelineDoc.timeOf(doc.events[_sel!]);

  Future<bool> _leave() async {
    if (!_dirty) return true;
    final go = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Leave without saving?'),
        content: const Text('Your changes to this recording have not been saved.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Keep editing')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Leave')),
        ],
      ),
    );
    return go == true;
  }

  @override
  Widget build(BuildContext context) {
    final problems = doc.problems(_names);
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && await _leave() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _source == null ? 'New recording' : 'Edit: ${_source!.title.isEmpty ? 'Untitled' : _source!.title}',
          ),
          actions: [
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
            _toolbar(),
            if (problems.isNotEmpty)
              Container(
                width: double.infinity,
                color: Kc.raised,
                padding: const EdgeInsets.all(8),
                child: Text(problems.take(3).join('\n'), style: const TextStyle(color: Kc.softRed)),
              ),
            _strip(),
            const Divider(height: 1, color: Kc.line),
            Expanded(
              child: Row(
                children: [
                  SizedBox(width: 320, child: _list()),
                  const VerticalDivider(width: 1, color: Kc.line),
                  Expanded(
                    child: _sel == null
                        ? const Center(
                            child: Text('Select a cue', style: TextStyle(color: Kc.muted)),
                          )
                        : Inspector(
                            key: ValueKey('$_sel-${doc.events.length}-${_undo.length}'),
                            doc: doc,
                            index: _sel!,
                            media: _names,
                            onEdit: _edit,
                          ),
                  ),
                  const VerticalDivider(width: 1, color: Kc.line),
                  SizedBox(width: 440, child: _preview()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolbar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        PopupMenuButton<String>(
          tooltip: 'Add a cue at the selected one (or the end)',
          onSelected: _add,
          itemBuilder: (_) => [
            for (final e in _templates.keys) PopupMenuItem(value: e, child: Text(e)),
            const PopupMenuDivider(),
            for (final e in _fromMedia.keys) PopupMenuItem(value: e, child: Text(e)),
          ],
          child: const Chip(avatar: Icon(Icons.add, size: 18), label: Text('Add a cue')),
        ),
        OutlinedButton.icon(
          onPressed: _manageMedia,
          icon: const Icon(Icons.perm_media_outlined, size: 18),
          label: Text('Pictures, videos and sound (${_files.length})…'),
        ),
        OutlinedButton.icon(
          onPressed: _sel == null ? null : () => _edit(() => doc.removeAt(_sel!)),
          icon: const Icon(Icons.delete_outline, size: 18),
          label: const Text('Delete'),
        ),
        OutlinedButton.icon(
          onPressed: _sel == null ? null : () => _trimHere(),
          icon: const Icon(Icons.content_cut, size: 18),
          label: const Text('End here'),
        ),
        OutlinedButton.icon(
          onPressed: _cutOut,
          icon: const Icon(Icons.vertical_align_center, size: 18),
          label: const Text('Cut out a stretch…'),
        ),
        OutlinedButton.icon(
          onPressed: _shift,
          icon: const Icon(Icons.swap_horiz, size: 18),
          label: const Text('Make room…'),
        ),
        const SizedBox(width: 12),
        const Icon(Icons.zoom_in, size: 18, color: Kc.muted),
        SizedBox(
          width: 160,
          child: Slider(value: _zoom, min: 8, max: 200, onChanged: (v) => setState(() => _zoom = v)),
        ),
        Text('${clock(doc.length)} long', style: const TextStyle(color: Kc.muted)),
      ],
    ),
  );

  static final _templates = <String, Map<String, dynamic>>{
    'Set a setting': {'type': 'set', 'path': 'fx.fade', 'value': 1.0},
    'Ramp a setting': {'type': 'ramp', 'path': 'spiral.amount', 'to': 0.5, 's': 3.0},
    'Words': {'type': 'words', 'layer': 0, 'text': 'New words', 'size': 0.14, 'fade': 2.0},
    'Clear the words': {'type': 'words_clear', 'fade': 2.0},
    'Colour': {
      'type': 'picture',
      'source': {'kind': 'color', 'rgb': 0x802020},
      'transition': {'effect': 'fade', 's': 2.0},
    },
    'Black': {
      'type': 'picture',
      'source': {'kind': 'black'},
      'transition': {'effect': 'fade', 's': 2.0},
    },
    'Stop the music': {'type': 'audio_stop', 'track': 'music', 'fade_s': 2.0},
    'Hold the video': {'type': 'video', 'paused': true},
    'Let the video go': {'type': 'video', 'paused': false},
    'Jump the video to…': {'type': 'video', 'seek': 0.0},
    'Pause the music': {'type': 'audio_ctl', 'track': 'music', 'paused': true},
    'Resume the music': {'type': 'audio_ctl', 'track': 'music', 'paused': false},
    'Toys: set levels': {
      'type': 'toys',
      'v': ToyCue.set(1, [5]).encode(),
    },
    'Toys: stop': {'type': 'toys', 'v': const ToyCue.stop().encode()},
    'The end': {'type': 'end'},
  };

  /// The sender's built-in videos (logos turning), found beside the Guide's sender.
  static List<({String label, String path})> builtInVideos() {
    final script = HiveSightGuide.script;
    if (script == null) return const [];
    final dir = Directory('${File(script).parent.path}${Platform.pathSeparator}builtin');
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
    final cue = {
      'type': 'picture',
      'source': {'kind': 'file', 'file': name, 'layout': 'sbs', 'from_s': 0.0, 'loop': true},
      'transition': {'effect': 'fade', 's': 2.0},
      't': _sel == null ? doc.length : _at,
    };
    _edit(() => doc.add(cue));
    setState(() => _sel = doc.events.indexOf(cue));
  }

  static const _fromMedia = {
    'Built-in logo…': 'builtin',
    'Picture from a file…': 'image',
    'Video…': 'video',
    'Music…': 'music',
    'Voice track…': 'voice',
  };

  /// Files of a kind the cue needs: music and voice are sound.
  Iterable<String> _filesFor(String kind) =>
      _files.keys.where((n) => mediaKindOf(n) == (kind == 'music' || kind == 'voice' ? 'sound' : kind));

  Future<void> _addFromMedia(String label) async {
    final kind = _fromMedia[label]!;
    if (kind == 'builtin') return _addBuiltIn();
    var name = await _pickFile(kind);
    if (name == null || !mounted) return;
    final cue = switch (kind) {
      'image' => {
        'type': 'picture',
        'source': {'kind': 'image', 'file': name, 'layout': 'mono'},
        'transition': {'effect': 'fade', 's': 2.0},
      },
      'video' => {
        'type': 'picture',
        'source': {'kind': 'file', 'file': name, 'layout': 'mono', 'from_s': 0.0},
        'transition': {'effect': 'fade', 's': 2.0},
      },
      _ => {
        'type': 'audio',
        'track': kind == 'voice' ? 'voice' : 'music',
        'file': name,
        'from_s': 0.0,
        'gain': 0.5,
        'fade_s': 2.0,
      },
    };
    cue['t'] = _sel == null ? doc.length : _at;
    _edit(() => doc.add(cue));
    setState(() => _sel = doc.events.indexOf(cue));
  }

  /// Which file for a cue: one the recording has, or a new one.
  Future<String?> _pickFile(String kind) async {
    final have = _filesFor(kind).toList();
    if (have.isEmpty) {
      final added = await _addFiles(only: kind == 'music' || kind == 'voice' ? 'sound' : kind);
      return added.isEmpty ? null : added.first;
    }
    if (!mounted) return null;
    return showDialog<String>(
      context: context,
      builder: (d) => SimpleDialog(
        title: const Text('Which file?'),
        children: [
          for (final n in have)
            SimpleDialogOption(onPressed: () => Navigator.pop(d, n), child: Text(n.split('/').last)),
          const Divider(),
          SimpleDialogOption(
            onPressed: () async {
              final added = await _addFiles(only: kind == 'music' || kind == 'voice' ? 'sound' : kind);
              if (d.mounted) Navigator.pop(d, added.isEmpty ? null : added.first);
            },
            child: const Text('Add another file…'),
          ),
        ],
      ),
    );
  }

  /// Asks for files and adds them to the recording. Returns their names inside it.
  Future<List<String>> _addFiles({String? only}) async {
    final kinds = {'image': 'Pictures', 'video': 'Videos', 'sound': 'Sound'};
    final picked = await openFiles(
      acceptedTypeGroups: [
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
    );
    if (picked.isEmpty || !mounted) return const [];
    final messenger = ScaffoldMessenger.of(context);
    final names = <String>[];
    setState(() => _saving = true);
    try {
      for (final f in picked) {
        final base = f.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        if (mediaKindOf(base) == null) {
          messenger.showSnackBar(SnackBar(content: Text("${f.name} isn't a picture, video or sound the phone plays")));
          continue;
        }
        var name = 'media/$base', n = 2;
        while (_files.containsKey(name)) {
          name = 'media/$n-$base';
          n++;
        }
        _files[name] = await EditedMedia.fromFile(name, f.path);
        names.add(name);
      }
    } on FileSystemException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text("Couldn't read it: ${e.osError?.message ?? e.message}")));
    } finally {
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

  void _add(String name) {
    if (_fromMedia.containsKey(name)) {
      _addFromMedia(name);
      return;
    }
    final cue = jsonDecode(jsonEncode(_templates[name]!)) as Map<String, dynamic>;
    cue['t'] = _sel == null ? doc.length : _at;
    _edit(() => doc.add(cue));
    setState(() => _sel = doc.events.indexOf(cue));
  }

  void _trimHere() => _edit(() => doc.trim(_at));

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
    final r = await _ask('Cut out a stretch', ['From (seconds)', 'To (seconds)'], [_at, _at + 5], 'Cut it out');
    if (r != null && r[1] > r[0]) _edit(() => doc.cut(r[0], r[1]));
  }

  Future<void> _shift() async {
    final r = await _ask(
      'Make room',
      ['From (seconds)', 'Move later by (seconds, or less than 0 for earlier)'],
      [_at, 5],
      'Move them',
    );
    if (r != null && r[1] != 0) _edit(() => doc.shiftFrom(r[0], r[1]));
  }

  // ------------------------------------------------------------------- time line
  Widget _strip() {
    final width = (doc.length + 10) * _zoom;
    const row = 30.0;
    return SizedBox(
      height: 24 + row * _lanes.length,
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Column(
              children: [
                const SizedBox(height: 24),
                for (final l in _lanes.keys)
                  SizedBox(
                    height: row,
                    child: Center(
                      child: Text(l, style: const TextStyle(color: Kc.muted, fontSize: 12)),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: width,
                child: Stack(
                  children: [
                    for (
                      var s = 0;
                      s <= doc.length + 10;
                      s += (_zoom < 20
                          ? 10
                          : _zoom < 60
                          ? 5
                          : 1)
                    )
                      Positioned(
                        left: s * _zoom,
                        top: 0,
                        bottom: 0,
                        child: Container(
                          width: 1,
                          color: Kc.line,
                          alignment: Alignment.topLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 3),
                            child: Text('$s', style: const TextStyle(fontSize: 10, color: Kc.dim)),
                          ),
                        ),
                      ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: 24,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) => _seek(d.localPosition.dx / _zoom),
                        onHorizontalDragUpdate: (d) => _seek(d.localPosition.dx / _zoom),
                      ),
                    ),
                    for (var i = 0; i < doc.events.length; i++) _cueChip(i, row),
                    Positioned(
                      left: _t * _zoom,
                      top: 0,
                      bottom: 0,
                      child: IgnorePointer(child: Container(width: 2, color: Kc.pink)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cueChip(int i, double row) {
    final e = doc.events[i];
    final lane = _lanes.entries.toList().indexWhere((l) => l.value.contains(e['type']));
    final t = TimelineDoc.timeOf(e);
    final ramp = e['type'] == 'ramp' ? ((e['s'] as num?) ?? 0).toDouble() : 0.0;
    final selected = i == _sel;
    final isEnd = e['type'] == 'end';
    return Positioned(
      left: t * _zoom,
      top: 24 + (lane < 0 ? 0 : lane) * row + 4,
      height: row - 8,
      width: isEnd ? 4 : (ramp * _zoom < 14 ? 14 : ramp * _zoom),
      child: Tooltip(
        message: '${clock(t)}  ${cueSummary(e)}',
        child: GestureDetector(
          onTap: () => setState(() => _sel = i),
          onHorizontalDragStart: (_) => setState(() => _sel = i),
          onHorizontalDragUpdate: (d) {
            // Moves live; each drag is one step to undo (taken when it starts moving)
            final to = (TimelineDoc.timeOf(doc.events[_sel!]) + d.delta.dx / _zoom).clamp(0.0, 3600.0);
            if (_dragUndo != _undo.length + 1) {
              _undo.add(doc.toText());
              _redo.clear();
              _dragUndo = _undo.length;
            }
            setState(() {
              _sel = doc.move(_sel!, to);
              _dirty = true;
            });
          },
          onHorizontalDragEnd: (_) => _dragUndo = -1,
          child: Container(
            decoration: BoxDecoration(
              color: selected ? Kc.pink : (isEnd ? Kc.red : Kc.darkGreen),
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: selected ? Colors.white : Colors.transparent),
            ),
          ),
        ),
      ),
    );
  }

  int _dragUndo = -1;

  Widget _list() => ListView.builder(
    itemCount: doc.events.length,
    itemBuilder: (_, i) {
      final e = doc.events[i];
      return ListTile(
        dense: true,
        selected: i == _sel,
        selectedTileColor: Kc.raised,
        leading: SizedBox(
          width: 56,
          child: Text(clock(TimelineDoc.timeOf(e)), style: const TextStyle(color: Kc.muted)),
        ),
        title: Text(cueSummary(e), maxLines: 1, overflow: TextOverflow.ellipsis),
        onTap: () => setState(() => _sel = i),
      );
    },
  );

  // --------------------------------------------------------------------- preview
  Widget _preview() {
    final st = previewAt(doc, _t);
    final length = doc.length;
    final shown = [
      for (final e in st.values.entries)
        if (e.key != 'color.rgb' && e.value is! String && e.value != previewDefaults[e.key]) e,
    ]..sort((a, b) => a.key.compareTo(b.key));
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRect(
            child: PreviewView(
              st: st,
              bytes: _mediaBytes,
              playing: _playing,
              video: _videoFile,
              volume: _sound ? 1 : 0,
            ),
          ),
        ),
        Row(
          children: [
            IconButton(
              tooltip: _sound ? 'Sound on in the preview' : 'Sound off in the preview',
              icon: Icon(_sound ? Icons.volume_up_outlined : Icons.volume_off_outlined),
              onPressed: () => setState(() => _sound = !_sound),
            ),
            IconButton(
              tooltip: _playing ? 'Pause' : 'Play the preview',
              icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
              onPressed: length <= 0 ? null : _play,
            ),
            Expanded(
              child: Slider(
                value: _t.clamp(0.0, math.max(length, 0.001)),
                max: math.max(length, 0.001),
                onChanged: _seek,
              ),
            ),
            Text('${clock(_t)} / ${clock(length)}', style: const TextStyle(color: Kc.muted, fontSize: 12)),
          ],
        ),
        SoundBank(sounds: _sound ? st.sounds : const [], playing: _playing, file: _videoFile),
        const Text(
          'One eye, flat. Words, spiral, colours, pictures and videos are drawn, and sound is played (music, voice and '
          "the video's own, at the levels the recording sets); toys are listed, never sent. The light pulse is never flashed here.",
          style: TextStyle(color: Kc.dim, fontSize: 12),
        ),
        const SizedBox(height: 8),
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
        const SizedBox(height: 8),
        for (final e in shown)
          Text(
            '${e.key}  ${e.value is double ? (e.value as double).toStringAsFixed(2) : e.value}',
            style: const TextStyle(color: Kc.dim, fontSize: 12),
          ),
      ],
    );
  }

  // ------------------------------------------------------------------------ save
  Future<void> _save() async {
    final src = _source;
    final me = widget.g.comm.identity;
    if (me == null) return;
    final mine = src != null && listEquals(me.publicKey, src.authorKey);
    final hasVideo = _files.keys.any((n) => mediaKindOf(n) == 'video');
    final title = TextEditingController(text: src == null ? 'New recording' : '${src.title} (edited)');
    final about = TextEditingController(text: src?.description ?? '');
    final folder = await recordingsFolder();
    if (!mounted) return;
    var over = false, trim = false;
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
                      onChanged: (v) => setState(() => over = v ?? over),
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
            _undo.clear();
            _redo.clear();
          }
          _files
            ..clear()
            ..addEntries([for (final m in r.mediaFiles) MapEntry(m.name, m)]);
          _images.clear();
          _videos.clear();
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
