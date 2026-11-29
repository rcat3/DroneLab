/// The timeline editor (Guide, on a computer): opens a recording, shows its cues on a time line,
/// lets them be moved, changed, added, removed, trimmed and cut, and keeps the result as a new
/// recording signed by the Guide's key. See docs/development/hivesight-recordings.md.
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../comm/hivesight_guide.dart';
import '../../comm/hivesight_recording.dart';
import '../../comm/hivesight_recording_writer.dart';
import '../../comm/hivesight_timeline.dart';
import '../theme.dart';
import 'save_recording.dart' show recordingsFolder;

/// Asks for a recording and opens the editor on it.
Future<void> editRecording(BuildContext context, HiveSightGuide g) async {
  final folder = await recordingsFolder();
  final file = await openFile(
    initialDirectory: await Directory(folder).exists() ? folder : null,
    acceptedTypeGroups: const [
      XTypeGroup(label: 'HiveSight recordings', extensions: ['hivesight']),
    ],
  );
  if (file == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final r = await Recording.open(file.path);
    final doc = TimelineDoc.parse(await r.timelineText());
    if (!context.mounted) return;
    await Navigator.of(context).push(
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
  'Pictures': ['picture', 'film'],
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
      final k => '${k == 'file' ? 'Film' : 'Picture'} ${(e['source'] as Map?)?['file'] ?? ''}'.trim(),
    },
    'film' =>
      e['paused'] == null ? 'Film: jump to ${fmt(e['seek'])} s' : (e['paused'] == true ? 'Film: pause' : 'Film: play'),
    'audio' => 'Start ${e['track']}: ${e['file']}',
    'audio_stop' => 'Stop ${e['track']}',
    'audio_ctl' =>
      (e['paused'] == null
          ? 'Jump ${e['track']} to ${fmt(e['seek'])} s'
          : '${e['paused'] == true ? 'Pause' : 'Resume'} ${e['track']}'),
    'toys' => 'Toys',
    'end' => 'The end',
    final t => '$t',
  };
}

String _clock(double s) => '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';

class TimelineEditorPage extends StatefulWidget {
  final HiveSightGuide g;
  final Recording source;
  final TimelineDoc doc;
  const TimelineEditorPage({super.key, required this.g, required this.source, required this.doc});

  @override
  State<TimelineEditorPage> createState() => _TimelineEditorPageState();
}

class _TimelineEditorPageState extends State<TimelineEditorPage> {
  late TimelineDoc doc = widget.doc;
  final _undo = <String>[];
  final _redo = <String>[];
  int? _sel;
  double _zoom = 40; // pixels a second
  bool _dirty = false;
  bool _saving = false;

  Set<String> get _media => widget.source.mediaInfo.keys.toSet();

  /// Run [change] as one step that can be undone.
  void _edit(void Function() change) {
    _undo.add(doc.toText());
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
    setState(() {
      change();
      _dirty = true;
      if (_sel != null && _sel! >= doc.events.length) _sel = null;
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
    final problems = doc.problems(_media);
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && await _leave() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('Edit: ${widget.source.title.isEmpty ? 'Untitled' : widget.source.title}'),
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
                  SizedBox(width: 380, child: _list()),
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
                            media: _media,
                            onEdit: _edit,
                          ),
                  ),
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
          itemBuilder: (_) => [for (final e in _templates.keys) PopupMenuItem(value: e, child: Text(e))],
          child: const Chip(avatar: Icon(Icons.add, size: 18), label: Text('Add a cue')),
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
    'The end': {'type': 'end'},
  };

  void _add(String name) {
    final cue = jsonDecode(jsonEncode(_templates[name]!)) as Map<String, dynamic>;
    cue['t'] = _sel == null ? doc.length : _at;
    late int at;
    _edit(() => at = doc.add(cue));
    setState(() => _sel = at);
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
                    for (var i = 0; i < doc.events.length; i++) _cueChip(i, row),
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

  // ------------------------------------------------------------------------ save
  Future<void> _save() async {
    final title = TextEditingController(text: '${widget.source.title} (edited)');
    final about = TextEditingController(text: widget.source.description);
    final folder = await recordingsFolder();
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Save the edited recording'),
        content: SizedBox(
          width: 460,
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
              Text(
                'Signed with your key, so it will say it is yours. It goes in $folder.',
                style: const TextStyle(color: Kc.muted),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Save')),
        ],
      ),
    );
    final t = title.text.trim(), a = about.text.trim();
    title.dispose();
    about.dispose();
    if (ok != true || t.isEmpty || !mounted) return;
    final me = widget.g.comm.identity;
    if (me == null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    try {
      final base = t.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
      var path = '$folder${Platform.pathSeparator}$base.hivesight', n = 2;
      while (await File(path).exists()) {
        path = '$folder${Platform.pathSeparator}$base $n.hivesight';
        n++;
      }
      final s = widget.source;
      final length = await writeEditedRecording(
        path,
        me: me,
        authorName: widget.g.comm.server.username,
        title: t,
        description: a,
        timelineText: doc.toText(),
        mediaInfo: s.mediaInfo,
        mediaRanges: s.mediaRanges,
        sourcePath: s.path,
      );
      _dirty = false;
      messenger.showSnackBar(SnackBar(content: Text('Kept ${_clock(length)} as $path')));
    } on FileSystemException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text("Couldn't save it: ${e.osError?.message ?? e.message}")));
    } finally {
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
        for (final k in e.keys.where((k) => k != 't' && k != 'type'))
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
      ],
    );
  }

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
