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
import 'package:fvp/fvp.dart' as fvp;
import 'package:video_player/video_player.dart';

import '../../comm/hivesight_guide.dart';
import '../../comm/hivesight_preview_state.dart';
import '../../comm/hivesight_recording.dart';
import '../../comm/hivesight_recording_writer.dart';
import '../../comm/hivesight_timeline.dart';
import '../../comm/hivesight_toy_cue.dart';
import '../../comm/hivesight_trim.dart';
import '../../comm/patterns.dart' show PatternLibrary, builtInPatterns;
import '../../comm/board_protocol.dart' show OthersCommand;
import '../theme.dart';
import 'progress_dialog.dart';
import 'save_recording.dart' show recordingsFolder;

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

/// What a media file is, by its name: 'image', 'video' or 'sound' (null: not one the Vessel plays).
String? mediaKindOf(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  if (const ['png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp'].contains(ext)) return 'image';
  if (const ['mp4', 'm4v', 'mov', 'mkv', 'webm', '3gp'].contains(ext)) return 'video';
  if (const ['ogg', 'opus', 'mp3', 'm4a', 'aac', 'wav', 'flac'].contains(ext)) return 'sound';
  return null;
}

const _lanes = <String, List<String>>{
  'Look': ['set', 'ramp'],
  'Pictures': ['picture', 'video'],
  'Words': ['words', 'words_append', 'words_clear'],
  'Sound': ['audio', 'audio_stop', 'audio_ctl'],
  'Toys': ['toys'],
};

/// Words for [e], one line.
String cueSummary(Map<String, dynamic> e) {
  String fmt(Object? v) => v is num ? (v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2)) : '$v';
  return switch (e['type']) {
    'set' => '${e['path']} = ${fmt(e['value'])}',
    'ramp' => '${e['path']} to ${fmt(e['to'])} over ${fmt(e['s'])} s',
    'words' => 'Words: "${e['text']}"',
    'words_append' => 'More words: "${e['text']}"',
    'words_clear' => 'Clear the words',
    'picture' => switch ((e['source'] as Map?)?['kind']) {
      'color' => 'Colour',
      'black' => 'Black',
      final k => '${k == 'file' ? 'Video' : 'Picture'} ${(e['source'] as Map?)?['file'] ?? ''}'.trim(),
    },
    'video' =>
      e['paused'] == null
          ? 'Video: jump to ${fmt(e['seek'])} s'
          : (e['paused'] == true ? 'Video: pause' : 'Video: play'),
    'audio' => 'Start ${e['track']}: ${e['file']}',
    'audio_stop' => 'Stop ${e['track']}',
    'audio_ctl' =>
      (e['paused'] == null
          ? 'Jump ${e['track']} to ${fmt(e['seek'])} s'
          : '${e['paused'] == true ? 'Pause' : 'Resume'} ${e['track']}'),
    'toys' => ToyCue.parse('${e['v']}').summary,
    'end' => 'The end',
    final t => '$t',
  };
}

String _bytes(int b) => b < 1 << 20
    ? '${(b / 1024).ceil()} KB'
    : b < 1 << 30
    ? '${(b / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(b / (1 << 30)).toStringAsFixed(2)} GB';

String _clock(double s) => '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';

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
                        : _Inspector(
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
        Text('${_clock(doc.length)} long', style: const TextStyle(color: Kc.muted)),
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
                              '${_bytes(m.size)} · ${used.contains(m.name) ? 'used' : 'not used: left out when saved'}',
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
        message: '${_clock(t)}  ${cueSummary(e)}',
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
          child: Text(_clock(TimelineDoc.timeOf(e)), style: const TextStyle(color: Kc.muted)),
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
            Text('${_clock(_t)} / ${_clock(length)}', style: const TextStyle(color: Kc.muted, fontSize: 12)),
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
      final saved = cut == null ? null : 'Trimmed videos from ${_bytes(cut.before)} to ${_bytes(cut.after)}. ';
      messenger.showSnackBar(SnackBar(content: Text('${saved ?? ''}Kept ${_clock(length)} as $path')));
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

/// The fields of one cue: its time and each of its settings, changed as typed.
class _Inspector extends StatelessWidget {
  final TimelineDoc doc;
  final int index;
  final Set<String> media;
  final void Function(void Function()) onEdit;
  const _Inspector({super.key, required this.doc, required this.index, required this.media, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final e = doc.events[index];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(cueSummary(e), style: const TextStyle(fontSize: 16)),
        const SizedBox(height: 8),
        _field('Time (seconds)', '${e['t']}', (v) {
          final t = double.tryParse(v);
          if (t != null && t >= 0 && t != TimelineDoc.timeOf(e)) onEdit(() => doc.move(index, t));
        }),
        for (final k in e.keys.where((k) => k != 't' && k != 'type')) ..._fieldsFor(e, k),
      ],
    );
  }

  List<Widget> _fieldsFor(Map<String, dynamic> e, String k) {
    final v = e[k];
    if (k == 'source' && v is Map) return _source(e, Map<String, dynamic>.from(v));
    if (k == 'transition' && v is Map) {
      final tr = Map<String, dynamic>.from(v);
      return [
        _choice('Change by', '${tr['effect'] ?? 'cut'}', const [
          'cut',
          'fade',
          'dissolve',
        ], (x) => onEdit(() => e[k] = {...tr, 'effect': x})),
        _field('Change takes (seconds)', '${tr['s'] ?? 0}', (x) {
          final n = double.tryParse(x);
          if (n != null && n >= 0 && n <= 60) onEdit(() => e[k] = {...tr, 's': n});
        }),
      ];
    }
    if (k == 'v' && e['type'] == 'toys' && v is String) return _toys(e, v);
    if (k == 'track' && v is String) {
      return [
        _choice('Track', v, const ['music', 'voice'], (x) => onEdit(() => e[k] = x)),
      ];
    }
    if (k == 'file' && v is String) {
      return [
        _choice('File', v, {...media, v}.toList(), (x) => onEdit(() => e[k] = x)),
      ];
    }
    return [
      switch (e[k]) {
        final bool b => SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(k),
          value: b,
          onChanged: (v) => onEdit(() => e[k] = v),
        ),
        final num n => _field(k, '$n', (v) {
          final x = num.tryParse(v);
          if (x != null && x != n) onEdit(() => e[k] = x);
        }),
        final String s => _field(k, s, (v) {
          if (v != s) onEdit(() => e[k] = v);
        }),
        final other => _field(k, jsonEncode(other), (v) {
          try {
            final x = jsonDecode(v);
            if (x is Map || x is List) onEdit(() => e[k] = x);
          } on FormatException {
            // not valid yet: wait
          }
        }, lines: 3),
      },
    ];
  }

  List<Widget> _toys(Map<String, dynamic> e, String v) {
    final c = ToyCue.parse(v);
    if (c.kind == ToyKind.stop) return [const Text('Stops every toy.', style: TextStyle(color: Kc.muted))];
    if (c.kind != ToyKind.set) {
      return [Text(c.summary, style: const TextStyle(color: Kc.muted))];
    }
    void put(ToyCue n) => onEdit(() => e['v'] = n.encode());
    ToyCue with_({int? mask, List<int>? levels, int? speed, Object? pattern = _keep}) => ToyCue.set(
      mask ?? c.mask,
      levels ?? c.levels,
      speed: speed ?? c.speed,
      react: c.react,
      builtIn: identical(pattern, _keep) ? c.builtIn : pattern as String?,
      hash: identical(pattern, _keep) ? c.hash : null,
    );
    // The patterns to choose from: the built-in ones, then the library's (favourites first), and the one
    // the cue has if the library doesn't.
    final lib = PatternLibrary.instance;
    final mine = [...?lib?.entries.where((x) => x.favourite), ...?lib?.entries.where((x) => !x.favourite)];
    final labels = {for (final x in mine) 'lib:${x.hash}': x.pattern.name};
    if (c.custom && !labels.containsKey('lib:${c.hashHex}')) {
      labels['lib:${c.hashHex}'] = 'A pattern not in the library (${c.hashHex!.substring(0, 8)})';
    }
    void choose(String x) {
      if (x.startsWith('lib:')) {
        final entry = lib?.byHash(x.substring(4));
        if (entry == null) return;
        onEdit(() {
          e['v'] = ToyCue.set(c.mask, c.levels, speed: c.speed, react: c.react, hash: entry.pattern.hash).encode();
          ToyParts.add(doc, e, entry.pattern);
        });
      } else {
        put(with_(pattern: x == 'None' ? null : x));
      }
    }

    return [
      const Text('Toy channels (V1 to V6, as the Vessel has their toys mapped)', style: TextStyle(color: Kc.muted)),
      for (var i = 0; i < OthersCommand.vibeChannels; i++)
        Row(
          children: [
            Checkbox(
              value: c.mask & (1 << i) != 0,
              onChanged: (x) => put(with_(mask: x == true ? c.mask | (1 << i) : c.mask & ~(1 << i))),
            ),
            SizedBox(width: 32, child: Text('V${i + 1}')),
            Expanded(
              child: Slider(
                value: c.levels[i].toDouble(),
                max: OthersCommand.levelTop.toDouble(),
                divisions: OthersCommand.levelTop,
                label: '${c.levels[i]}',
                onChanged: c.mask & (1 << i) == 0 ? null : (x) => put(with_(levels: [...c.levels]..[i] = x.round())),
              ),
            ),
            SizedBox(width: 24, child: Text('${c.levels[i]}')),
          ],
        ),
      _choice(
        'Pattern',
        c.custom ? 'lib:${c.hashHex}' : (c.builtIn ?? 'None'),
        ['None', ...builtInPatterns, ...labels.keys],
        choose,
        labels: labels,
      ),
      if (c.builtIn != null || c.custom)
        _field('Pattern speed (25 to 300 %)', '${c.speed}', (x) {
          final n = int.tryParse(x);
          if (n != null && n >= 25 && n <= 300) put(with_(speed: n));
        }),
    ];
  }

  static const _keep = Object();

  List<Widget> _source(Map<String, dynamic> e, Map<String, dynamic> src) {
    void put(Map<String, dynamic> m) => onEdit(() => e['source'] = m);
    final kind = '${src['kind']}';
    return [
      Text(switch (kind) {
        'color' => 'A colour',
        'black' => 'Black',
        'image' => 'A picture',
        _ => 'A video',
      }, style: const TextStyle(color: Kc.muted)),
      if (kind == 'color')
        _field(
          'Colour (#rrggbb)',
          '#${(((src['rgb'] as num?) ?? 0).toInt() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
          (x) {
            final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(x.trim());
            if (m != null) put({...src, 'rgb': int.parse(m.group(1)!, radix: 16)});
          },
        ),
      if (kind == 'image' || kind == 'file') ...[
        _choice('File', '${src['file']}', {...media, '${src['file']}'}.toList(), (x) => put({...src, 'file': x})),
        _choice(
          'Made for',
          '${src['layout'] ?? 'mono'}',
          const ['mono', 'sbs', 'hsbs', 'tb', 'htb'],
          (x) => put({...src, 'layout': x}),
          labels: const {
            'mono': 'The same in both eyes',
            'sbs': 'Side by side',
            'hsbs': 'Half side by side',
            'tb': 'Top and bottom',
            'htb': 'Half top and bottom',
          },
        ),
      ],
      if (kind == 'file') ...[
        _field('Start the video at (seconds in)', '${src['from_s'] ?? 0}', (x) {
          final n = double.tryParse(x);
          if (n != null && n >= 0) put({...src, 'from_s': n});
        }),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Loop'),
          value: src['loop'] == true,
          onChanged: (x) => put({...src, 'loop': x}),
        ),
      ],
    ];
  }

  Widget _choice(
    String label,
    String value,
    List<String> options,
    void Function(String) changed, {
    Map<String, String> labels = const {},
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: DropdownButtonFormField<String>(
      initialValue: options.contains(value) ? value : null,
      decoration: InputDecoration(labelText: label),
      isExpanded: true,
      items: [
        for (final o in options)
          DropdownMenuItem(
            value: o,
            child: Text(labels[o] ?? o.split('/').last, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (x) {
        if (x != null && x != value) changed(x);
      },
    ),
  );

  Widget _field(String label, String value, void Function(String) changed, {int lines = 1}) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: TextFormField(
      initialValue: value,
      decoration: InputDecoration(labelText: label),
      maxLines: lines,
      onChanged: changed,
      inputFormatters: lines == 1 && label.startsWith('Time')
          ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))]
          : null,
    ),
  );
}

Color _rgb(Object? v, [Color or = Colors.black]) => v is num ? Color(0xFF000000 | (v.toInt() & 0xFFFFFF)) : or;

Color _hex(Object? v) {
  final m = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch('$v');
  return m == null ? Colors.white : Color(0xFF000000 | int.parse(m.group(1)!, radix: 16));
}

/// One eye of the recording at a moment: what the picture, spiral and words look like.
class PreviewView extends StatelessWidget {
  final PreviewState st;
  final Future<Uint8List> Function(String) bytes;

  /// Whether the preview is running, and where a video's file is (null: videos are only a card).
  final bool playing;
  final Future<String> Function(String)? video;

  /// How loud a video's own sound is (0: muted); the recording's mix and the picture's fade scale it.
  final double volume;
  const PreviewView({
    super.key,
    required this.st,
    required this.bytes,
    this.playing = false,
    this.video,
    this.volume = 0,
  });

  Widget _videoCard(Map<String, dynamic> src, PreviewPicture p) => ColoredBox(
    color: const Color(0xFF14202C),
    child: Center(
      child: Text(
        '${'${src['file']}'.split('/').last}\n${_clock(p.videoAt)} in',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Kc.muted),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final h = box.maxHeight;
        final p = st.picture;
        // One picture: a colour, a still or a video. The one going out under a dissolve doesn't play or sound.
        Widget one(PreviewPicture p, {bool under = false}) {
          final src = p.source;
          final w = switch (src['kind']) {
            'color' => ColoredBox(
              color: _rgb(!under && st.number('color.rgb') != 0 ? st.number('color.rgb') : src['rgb']),
            ),
            'image' => FutureBuilder<Uint8List>(
              future: bytes('${src['file']}'),
              builder: (_, snap) => snap.hasData
                  ? Transform.scale(
                      scale: under ? 1 : st.number('image.zoom', 1),
                      child: Image.memory(snap.data!, fit: BoxFit.contain, gaplessPlayback: true),
                    )
                  : const SizedBox.expand(),
            ),
            'file' =>
              video == null
                  ? _videoCard(src, p)
                  : VideoPane(
                      key: ValueKey('${under ? 'under:' : ''}${src['file']}'),
                      file: video!('${src['file']}'),
                      at: p.videoAt,
                      playing: playing && !p.held && !under,
                      loop: src['loop'] == true,
                      layout: '${src['layout'] ?? 'mono'}',
                      volume: under ? 0 : volume * st.number('mix.master', 1) * st.number('mix.media_vol', 1) * p.alpha,
                      card: _videoCard(src, p),
                    ),
            _ => const SizedBox.expand(),
          };
          return under ? w : Opacity(opacity: p.alpha.clamp(0.0, 1.0), child: w);
        }

        final under = st.under;
        final Widget picture = p == null
            ? const SizedBox.expand()
            : Stack(fit: StackFit.expand, children: [if (under != null) one(under, under: true), one(p)]);
        final amount = st.number('spiral.amount');
        return ColoredBox(
          color: Colors.black,
          child: Opacity(
            opacity: st.number('fx.fade', 1).clamp(0.0, 1.0),
            child: Stack(
              fit: StackFit.expand,
              children: [
                picture,
                if (amount > 0)
                  CustomPaint(
                    painter: _SpiralPainter(
                      amount.clamp(0.0, 1.0),
                      st.number('spiral.arms', 3).round().clamp(1, 12),
                      st.number('spiral.speed', 0.25),
                      st.t,
                    ),
                  ),
                for (final w in st.words)
                  if (w.alpha > 0)
                    Align(
                      alignment: Alignment(
                        ((w.cue['x'] as num?) ?? 0).toDouble(),
                        -((w.cue['y'] as num?) ?? 0).toDouble(),
                      ),
                      child: Opacity(
                        opacity: w.alpha.clamp(0.0, 1.0),
                        child: Text(
                          w.text,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: _hex(w.cue['color']),
                            fontSize: (((w.cue['size'] as num?) ?? 0.12).toDouble() * h).clamp(6.0, h),
                            fontWeight: w.cue['bold'] == true ? FontWeight.bold : FontWeight.normal,
                            fontStyle: w.cue['italic'] == true ? FontStyle.italic : FontStyle.normal,
                          ),
                        ),
                      ),
                    ),
                if (st.ended)
                  const Center(
                    child: Text('End of Recording', style: TextStyle(color: Kc.muted)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SpiralPainter extends CustomPainter {
  final double amount, speed, t;
  final int arms;
  _SpiralPainter(this.amount, this.arms, this.speed, this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide * 0.7;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.shortestSide * 0.03
      ..color = Kc.pink.withValues(alpha: amount * 0.8);
    for (var a = 0; a < arms; a++) {
      final path = Path();
      for (var i = 0; i <= 120; i++) {
        final u = i / 120;
        final ang = a * 2 * math.pi / arms + u * 3 * math.pi - t * speed * 2 * math.pi;
        final o = c + Offset(math.cos(ang), math.sin(ang)) * (u * r);
        i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_SpiralPainter o) => true;
}

var _fvpReady = false;

/// A video in the preview: copied out of the recording, opened, and held to where the preview is
/// (played while it plays, put at its place when it is held or moved). Muted: sound isn't previewed.
class VideoPane extends StatefulWidget {
  final Future<String> file;
  final double at;
  final bool playing;
  final double volume;

  /// A video that goes round again when it ends.
  final bool loop;

  /// How it's laid out for the two eyes: one eye's half is shown.
  final String layout;

  /// Shown while the video is being got ready, or if it can't be played.
  final Widget card;
  const VideoPane({
    super.key,
    required this.file,
    required this.at,
    required this.playing,
    this.volume = 0,
    this.loop = false,
    this.layout = 'mono',
    required this.card,
  });

  @override
  State<VideoPane> createState() => _VideoPaneState();
}

class _VideoPaneState extends State<VideoPane> {
  _SafePlayer? _p;
  bool _failed = false;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      if (!_fvpReady && (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
        fvp.registerWith(
          options: {
            'platforms': ['linux', 'windows', 'macos'],
            // Software decoding: the preview is small, and a graphics card's decoder (NVDEC) left threads
            // alive that crashed the driver when the app quit
            'video.decoders': ['FFmpeg'],
          },
        );
        _fvpReady = true;
      }
      final c = VideoPlayerController.file(File(await widget.file));
      await c.initialize();
      await c.setLooping(widget.loop);
      final p = _SafePlayer(c);
      if (!mounted) {
        p.dispose();
        return;
      }
      setState(() => _p = p);
      _sync(force: true);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didUpdateWidget(VideoPane old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync({bool force = false}) {
    final p = _p;
    if (p == null) return;
    final c = p.c;
    p.volume(widget.volume.clamp(0.0, 1.0));
    var at = widget.at;
    final len = c.value.duration.inMilliseconds / 1000;
    if (widget.loop && len > 0) at = at % len;
    final want = Duration(milliseconds: (at * 1000).round());
    var drift = (c.value.position - want).inMilliseconds.abs();
    if (widget.loop && len > 0) {
      // Near the join the player and the preview can be either side of it
      final round = (len * 1000).round();
      if (round - drift < drift) drift = round - drift;
    }
    if (widget.playing) {
      if (force || drift > 400 || !_running) p.seek(want, force: force || !_running);
      if (!_running) p.play();
      _running = true;
    } else {
      if (_running) p.pause();
      _running = false;
      p.seek(want);
    }
  }

  @override
  void dispose() {
    _p?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _p?.c;
    if (_failed || c == null) return widget.card;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: switch (widget.layout) {
          'sbs' || 'hsbs' => AspectRatio(
            aspectRatio: c.value.aspectRatio / 2,
            child: ClipRect(
              child: Align(
                alignment: Alignment.centerLeft,
                widthFactor: 0.5,
                child: AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
              ),
            ),
          ),
          'tb' || 'htb' => AspectRatio(
            aspectRatio: c.value.aspectRatio * 2,
            child: ClipRect(
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: 0.5,
                child: AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
              ),
            ),
          ),
          _ => AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
        },
      ),
    );
  }
}

/// The sounds of the moment, played: one player for each, opened when it first comes in and let go
/// when it is over. Held to where the preview is, as the video is.
class SoundBank extends StatefulWidget {
  final List<PreviewSound> sounds;
  final bool playing;
  final Future<String> Function(String) file;
  const SoundBank({super.key, required this.sounds, required this.playing, required this.file});

  @override
  State<SoundBank> createState() => _SoundBankState();
}

class _SoundBankState extends State<SoundBank> {
  final _players = <String, _SafePlayer?>{}; // null: being opened
  final _running = <String>{};
  final _broken = <String>{};

  @override
  void didUpdateWidget(SoundBank old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  Future<void> _open(PreviewSound s) async {
    _players[s.id] = null;
    try {
      if (!_fvpReady && (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
        fvp.registerWith(
          options: {
            'platforms': ['linux', 'windows', 'macos'],
            // Software decoding: the preview is small, and a graphics card's decoder (NVDEC) left threads
            // alive that crashed the driver when the app quit
            'video.decoders': ['FFmpeg'],
          },
        );
        _fvpReady = true;
      }
      final c = VideoPlayerController.file(File(await widget.file(s.file)));
      await c.initialize();
      final p = _SafePlayer(c);
      if (!mounted || !_players.containsKey(s.id)) {
        p.dispose();
        return;
      }
      _players[s.id] = p;
      _sync(force: true);
    } catch (_) {
      _players.remove(s.id);
      _broken.add(s.id);
    }
  }

  void _sync({bool force = false}) {
    final ids = {for (final s in widget.sounds) s.id};
    for (final id in _players.keys.where((id) => !ids.contains(id)).toList()) {
      _players.remove(id)?.dispose();
      _running.remove(id);
    }
    for (final s in widget.sounds) {
      if (_broken.contains(s.id)) continue;
      if (!_players.containsKey(s.id)) {
        _open(s);
        continue;
      }
      final p = _players[s.id];
      if (p == null) continue;
      p.volume(s.volume.clamp(0.0, 1.0));
      final go = widget.playing && !s.held;
      if (go) {
        final drift = (p.c.value.position.inMilliseconds / 1000 - s.at).abs();
        if (force || !_running.contains(s.id) || drift > 0.4) {
          p.seek(Duration(milliseconds: (s.at * 1000).round()), force: force || !_running.contains(s.id));
        }
        if (!_running.contains(s.id)) p.play();
        _running.add(s.id);
      } else if (_running.remove(s.id)) {
        p.pause();
      }
    }
  }

  @override
  void dispose() {
    for (final p in _players.values) {
      p?.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// A player used carefully: the video backend is native, and a seek or volume call every frame, or a
/// player let go with a call still pending, can bring it down. So a seek isn't sent while one is on its
/// way or for a place it was just sent to, a level only when it changes, and nothing after it's let go.
class _SafePlayer {
  final VideoPlayerController c;
  bool _gone = false;
  bool _seeking = false;
  Duration? _last;
  double _level = -1;
  _SafePlayer(this.c);

  void volume(double v) {
    if (_gone || (v - _level).abs() < 0.01) return;
    _level = v;
    c.setVolume(v).catchError((_) {});
  }

  void seek(Duration to, {bool force = false}) {
    if (_gone || _seeking) return;
    if (!force && _last != null && (to - _last!).inMilliseconds.abs() < 30) return;
    _last = to;
    _seeking = true;
    c.seekTo(to).catchError((_) {}).whenComplete(() => _seeking = false);
  }

  void play() {
    if (!_gone) c.play().catchError((_) {});
  }

  void pause() {
    if (!_gone) c.pause().catchError((_) {});
  }

  /// Lets it go once what was asked of it has had time to finish.
  void dispose() {
    if (_gone) return;
    _gone = true;
    c.pause().catchError((_) {});
    Future<void>.delayed(const Duration(milliseconds: 250), () => c.dispose().catchError((_) {}));
  }
}
