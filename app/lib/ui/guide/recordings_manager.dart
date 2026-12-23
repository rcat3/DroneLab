/// The Guide's list of its recordings (the files in the recordings folder): open one in the editor, share it by
/// a code, change its title and description, cut its videos down to the part used, find it in the folder, or
/// delete it.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:file_selector/file_selector.dart' show XTypeGroup;
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../comm/hivesight_export.dart';
import '../../comm/hivesight_guide.dart';
import '../../comm/hivesight_recording.dart';
import '../desktop_window.dart';
import '../../comm/hivesight_recording_writer.dart';
import '../../comm/hivesight_story_edit.dart';
import '../../comm/hivesight_timeline.dart';
import '../../comm/hivesight_trim.dart';
import '../hivesight_share_dialog.dart';
import '../pick_big_files.dart';
import '../theme.dart';
import 'export_video_dialog.dart';
import 'progress_dialog.dart';
import 'save_recording.dart' show recordingsFolder;
import 'story_editor.dart';
import 'timeline_editor.dart' show openInEditor, startEditor;

Future<void> showRecordingsManager(BuildContext context, HiveSightGuide g) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => RecordingsManagerPage(g: g)),
    );

class _Item {
  final String path;
  final Recording? r;
  final String? problem;
  final int bytes;
  final DateTime modified;
  const _Item(this.path, this.r, this.problem, this.bytes, this.modified);
}

String _size(int b) => b < 1 << 20
    ? '${(b / 1024).ceil()} KB'
    : b < 1 << 30
    ? '${(b / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(b / (1 << 30)).toStringAsFixed(2)} GB';

String _clock(double s) =>
    '${s ~/ 60}:${(s.round() % 60).toString().padLeft(2, '0')}';

String _date(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

String _safeName(String title) {
  final t = title
      .trim()
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ');
  return t.isEmpty ? 'Recording' : (t.length > 80 ? t.substring(0, 80) : t);
}

Future<String> _freePath(String folder, String name, {String? except}) async {
  var candidate = '$folder${Platform.pathSeparator}$name.hivesight', n = 2;
  while (await File(candidate).exists() && candidate != except) {
    candidate = '$folder${Platform.pathSeparator}$name $n.hivesight';
    n++;
  }
  return candidate;
}

/// Copies the recording at [src] into the recordings folder once it checks out, and returns it. A picked or
/// received file on Android is a temporary copy, deleted afterwards. Throws a [RecordingException] if it isn't a
/// recording this app can use.
Future<Recording> importRecordingFile(String src) async {
  try {
    final r = await Recording.open(src);
    final folder = await recordingsFolder();
    await Directory(folder).create(recursive: true);
    final dest = await _freePath(folder, _safeName(r.title));
    await File(src).copy('$dest.part');
    await File('$dest.part').rename(dest);
    return r;
  } finally {
    if (Platform.isAndroid) {
      try {
        await File(src).delete();
      } catch (_) {}
    }
  }
}

class RecordingsManagerPage extends StatefulWidget {
  final HiveSightGuide g;
  const RecordingsManagerPage({super.key, required this.g});

  @override
  State<RecordingsManagerPage> createState() => _RecordingsManagerPageState();
}

class _RecordingsManagerPageState extends State<RecordingsManagerPage> {
  List<_Item>? _items;
  String _folder = '';

  HiveSightGuide get g => widget.g;

  /// What size the window was before this made room for itself (null: it wasn't changed).
  Size? _windowBefore;

  @override
  void initState() {
    super.initState();
    _load();
    // The manager and the editors it opens want room, as the Guide does: a phone-sized window is too small
    DesktopWindow.grow(const Size(1600, 950)).then((was) {
      if (!mounted) {
        if (was != null) DesktopWindow.resize(was);
      } else {
        _windowBefore = was;
      }
    });
  }

  @override
  void dispose() {
    final was = _windowBefore;
    if (was != null) DesktopWindow.resize(was);
    super.dispose();
  }

  Future<void> _load() async {
    final folder = await recordingsFolder();
    final out = <_Item>[];
    final dir = Directory(folder);
    if (await dir.exists()) {
      await for (final e in dir.list()) {
        if (e is! File || !e.path.endsWith('.hivesight')) continue;
        final stat = await e.stat();
        try {
          out.add(
            _Item(
              e.path,
              await Recording.open(e.path),
              null,
              stat.size,
              stat.modified,
            ),
          );
        } on RecordingException catch (x) {
          out.add(_Item(e.path, null, x.message, stat.size, stat.modified));
        }
      }
    }
    out.sort((a, b) => b.modified.compareTo(a.modified));
    if (mounted) {
      setState(() {
        _items = out;
        _folder = folder;
      });
    }
  }

  bool _mine(Recording r) {
    final me = g.comm.identity;
    return me != null && listEquals(me.publicKey, r.authorKey);
  }

  void _say(String t) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<void> _open(_Item i) async {
    await openInEditor(context, g, i.path);
    await _load();
  }

  Future<void> _share(Recording r) => showShareDialog(context, r);

  /// Hands the file to the system's share panel (mail, Drive, Dropbox, a messenger...).
  Future<void> _shareFile(_Item i) async {
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(i.path, mimeType: 'application/octet-stream')],
          title: i.r?.title,
          subject: i.r?.title,
        ),
      );
    } catch (e) {
      _say("Couldn't share it: $e");
    }
  }

  /// Picks a recording someone sent and copies it into the recordings folder, once it checks out.
  Future<void> _import() async {
    final List<String> picked;
    try {
      picked = await pickBigFiles(
        groups: const [XTypeGroup(label: 'HiveSight recordings', extensions: ['hivesight'])],
      );
    } catch (e) {
      _say("Couldn't read that file: $e");
      return;
    }
    if (picked.isEmpty) return;
    try {
      _say('Added "${(await importRecordingFile(picked.first)).title}" to your recordings.');
    } on RecordingException catch (e) {
      _say("That isn't a recording this app can use: $e");
    } on FileSystemException catch (e) {
      _say("Couldn't copy it: ${e.osError?.message ?? e.message}");
    }
    await _load();
  }

  /// Opens the story map with this recording as its first scene.
  Future<void> _makeInteractive(_Item i) async {
    final r = i.r!;
    try {
      final draft = StoryDraft.promote(TimelineDoc.parse(await r.timelineText()));
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => StoryEditorPage(
            g: g,
            source: null,
            draft: draft,
            files: r.mediaFiles,
            title: '${r.title} (interactive)',
            about: r.description,
            startDirty: true,
          ),
        ),
      );
    } on RecordingException catch (e) {
      _say("Can't open that: $e");
    } on FormatException {
      _say("Can't open that: its timeline can't be read");
    }
    await _load();
  }

  Future<void> _showInFolder(_Item i) async {
    try {
      final dir = File(i.path).parent.path;
      await Process.run(Platform.isWindows ? 'explorer' : Platform.isMacOS ? 'open' : 'xdg-open', [dir]);
    } catch (_) {
      _say('Folder: ${File(i.path).parent.path}');
    }
  }

  Future<void> _delete(_Item i) async {
    final name = i.r?.title ?? i.path.split(Platform.pathSeparator).last;
    final go = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Delete "$name"?'),
        content: Text(
          'The file (${_size(i.bytes)}) is deleted from this computer. This can\'t be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (go != true) return;
    try {
      await File(i.path).delete();
    } on FileSystemException catch (e) {
      _say("Couldn't delete it: ${e.osError?.message ?? e.message}");
    }
    await _load();
  }

  /// Changes the title and description (and the name of the file, if asked): the manifest is signed again by
  /// this Guide's key, which is why only its own recordings can be changed.
  Future<void> _rename(_Item i) async {
    final r = i.r!;
    final me = g.comm.identity;
    if (me == null) return;
    final title = TextEditingController(text: r.title);
    final about = TextEditingController(text: r.description);
    var rename = true;
    final story = r.isStory;
    final timelineText = story ? '' : await r.timelineText();
    final wasLoop = !story && TimelineDoc.parse(timelineText).onEnd == 'loop';
    var loop = wasLoop;
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setState) => AlertDialog(
          title: const Text('Title, description and ending'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: title,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'Title'),
                  maxLength: 80,
                ),
                TextField(
                  controller: about,
                  decoration: const InputDecoration(
                    labelText: 'Description (shown to whoever plays it)',
                  ),
                  minLines: 3,
                  maxLines: 6,
                  maxLength: maxRecordingDescription,
                ),
                if (!story)
                DropdownButtonFormField<bool>(
                  initialValue: loop,
                  decoration: const InputDecoration(
                    labelText: 'When it ends',
                    helperText:
                        'Loop starts again at once, with no gap: the end should flow into the start.',
                    helperMaxLines: 2,
                  ),
                  items: const [
                    DropdownMenuItem(value: false, child: Text('Stop and wait')),
                    DropdownMenuItem(value: true, child: Text('Loop')),
                  ],
                  onChanged: (v) => setState(() => loop = v ?? loop),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: rename,
                  onChanged: (v) => setState(() => rename = v ?? rename),
                  title: const Text('Rename the file to match the title'),
                ),
                const Text(
                  "The recording is signed again with your key. Its videos aren't touched.",
                  style: TextStyle(color: Kc.muted),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    final t = title.text.trim(), a = about.text.trim();
    title.dispose();
    about.dispose();
    if (ok != true || t.isEmpty || !mounted) return;
    if (t == r.title && a == r.description && !rename && loop == wasLoop) return;
    try {
      await runWithProgress(context, 'Saving', (report) async {
        report('Writing the recording again', null);
        if (story) {
          final draft = StoryDraft.fromGraph(await r.storyGraph(lenient: true));
          await writeStoryRecording(
            i.path,
            me: me,
            authorName: g.comm.server.username,
            title: t,
            description: a,
            graphText: draft.graphText(),
            sceneTexts: draft.sceneTexts(),
            media: r.mediaFiles,
            origin: r.origin,
            created: r.created,
            progress: (done, total) => report('Writing the recording', done / total),
          );
        } else {
        await writeEditedRecording(
          i.path,
          me: me,
          authorName: g.comm.server.username,
          title: t,
          description: a,
          timelineText: loop == wasLoop
              ? timelineText
              : (TimelineDoc.parse(timelineText)..onEnd = loop ? 'loop' : 'stop').toText(),
          media: r.mediaFiles,
          origin: r.origin,
          created: r.created,
          progress: (done, total) =>
              report('Writing the recording', done / total),
        );
        }
        if (rename) {
          final dir = File(i.path).parent.path;
          final to = await _freePath(dir, _safeName(t), except: i.path);
          if (to != i.path) await File(i.path).rename(to);
        }
      });
    } on FileSystemException catch (e) {
      _say("Couldn't save it: ${e.osError?.message ?? e.message}");
    } on RecordingException catch (e) {
      _say("Couldn't save it: $e");
    }
    await _load();
  }

  /// Cuts each video down to the part the recording uses, as a new file or over the original.
  Future<void> _trim(_Item i) async {
    final r = i.r!;
    final me = g.comm.identity;
    if (me == null) return;
    final mine = _mine(r);
    var over = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setState) => AlertDialog(
          title: Text('Trim the videos in "${r.title}"'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Each video is cut down to the part the recording plays (a little before and after), without '
                  're-encoding. The videos can\'t be made longer in the editor afterwards.',
                  style: TextStyle(color: Kc.muted),
                ),
                const SizedBox(height: 8),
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
                          mine ? 'The original is replaced.' : "It's someone else's recording, so it can only be saved as yours, as a new file.",
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Trim'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final done = await runWithProgress(context, 'Trimming', (report) async {
        final story = r.isStory;
        final texts = story ? await r.storyTexts() : null;
        final out = await trimVideos(
          timelineText: story ? '' : await r.timelineText(),
          sceneTexts: texts?.$2,
          graphText: texts?.$1,
          files: r.mediaFiles,
          progress: report,
        );
        if (out == null) return null;
        try {
          report('Writing the recording', null);
          final dir = File(i.path).parent.path;
          final path = over
              ? i.path
              : await _freePath(dir, _safeName('${r.title} (trimmed)'));
          void writing(int done, int total) =>
              report('Writing the recording', done / total);
          if (story) {
            await writeStoryRecording(
              path,
              me: me,
              authorName: g.comm.server.username,
              title: over ? r.title : '${r.title} (trimmed)',
              description: r.description,
              graphText: texts!.$1,
              sceneTexts: out.scenes,
              media: out.files,
              origin: r.origin,
              created: r.created,
              progress: writing,
            );
          } else {
            await writeEditedRecording(
              path,
              me: me,
              authorName: g.comm.server.username,
              title: over ? r.title : '${r.title} (trimmed)',
              description: r.description,
              timelineText: out.timeline,
              media: out.files,
              origin: r.origin,
              created: r.created,
              progress: writing,
            );
          }
          return (before: out.before, after: out.after);
        } finally {
          await out.dispose();
        }
      });
      _say(
        done == null
            ? 'Nothing to trim: the videos are mostly used, loop, or there are none.'
            : 'Trimmed the videos from ${_size(done.before)} to ${_size(done.after)}.',
      );
    } on FileSystemException catch (e) {
      _say("Couldn't trim it: ${e.osError?.message ?? e.message}");
    } on RecordingException catch (e) {
      _say("Couldn't trim it: $e");
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Recordings'),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await startEditor(context, g, create: true);
              await _load();
            },
            icon: const Icon(Icons.add),
            label: const Text('New recording'),
          ),
          TextButton.icon(
            onPressed: () async {
              await startNewStory(context, g);
              await _load();
            },
            icon: const Icon(Icons.account_tree_outlined),
            label: const Text('New story'),
          ),
          TextButton.icon(
            onPressed: () async {
              await startEditor(context, g, create: false);
              await _load();
            },
            icon: const Icon(Icons.folder_open),
            label: const Text('Open recording…'),
          ),
          TextButton.icon(
            onPressed: _import,
            icon: const Icon(Icons.download),
            label: const Text('Import…'),
          ),
          IconButton(
            tooltip: 'Look again',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
        ],
      ),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'No recordings in $_folder yet. Record one with the red button.',
                style: const TextStyle(color: Kc.muted),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    '$_folder: ${items.length} ${items.length == 1 ? 'recording' : 'recordings'}, '
                    '${_size(items.fold<int>(0, (a, i) => a + i.bytes))}',
                    style: const TextStyle(color: Kc.muted),
                  ),
                ),
                for (final i in items) _row(i),
              ],
            ),
    );
  }

  Widget _row(_Item i) {
    final r = i.r;
    if (r == null) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.error_outline, color: Kc.softRed),
          title: Text(i.path.split(Platform.pathSeparator).last),
          subtitle: Text(
            "Can't be read: ${i.problem}  (${_size(i.bytes)})",
            style: const TextStyle(color: Kc.muted),
          ),
          trailing: IconButton(
            tooltip: 'Delete',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _delete(i),
          ),
        ),
      );
    }
    final mine = _mine(r);
    final uses = [
      if (r.features.contains('video')) 'video',
      if (r.features.contains('images')) 'pictures',
      if (r.features.contains('music') || r.features.contains('voice')) 'sound',
      if (r.features.contains('words')) 'words',
      if (r.features.contains('toys')) 'toys',
      if (r.features.contains('estim')) 'E-stim',
      if (r.features.contains('light_pulse')) 'light pulse',
    ];
    return Card(
      child: ListTile(
        isThreeLine: r.description.isNotEmpty,
        title: Text(r.title),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${_clock(r.length)} · ${_size(i.bytes)} · ${_date(r.created)} · ${mine ? 'yours' : 'by ${r.authorName}'}'
              '${uses.isEmpty ? '' : ' · ${uses.join(', ')}'}',
              style: const TextStyle(color: Kc.muted),
            ),
            if (r.description.isNotEmpty)
              Text(
                r.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Kc.dim),
              ),
          ],
        ),
        onTap: () => _open(i),
        trailing: PopupMenuButton<String>(
          onSelected: (v) {
            switch (v) {
              case 'open':
                _open(i);
              case 'share':
                _share(r);
              case 'sharefile':
                _shareFile(i);
              case 'rename':
                _rename(i);
              case 'interactive':
                _makeInteractive(i);
              case 'trim':
                _trim(i);
              case 'export':
                exportRecordingVideo(context, r, i.path, _say);
              case 'folder':
                _showInFolder(i);
              case 'delete':
                _delete(i);
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 'open',
              child: Text('Open in the editor'),
            ),
            const PopupMenuItem(
              value: 'share',
              child: Text('Share with a code…'),
            ),
            const PopupMenuItem(
              value: 'sharefile',
              child: Text('Share the file…'),
            ),
            PopupMenuItem(
              value: 'rename',
              enabled: mine,
              child: Text(
                mine
                    ? 'Title and description…'
                    : 'Title and description… (yours only)',
              ),
            ),
            if (!r.isStory)
              const PopupMenuItem(
                value: 'interactive',
                child: Text('Make interactive…'),
              ),
            PopupMenuItem(
              value: 'trim',
              enabled: r.features.contains('video') && canTrimVideos,
              child: const Text('Trim videos…'),
            ),
            PopupMenuItem(
              value: 'export',
              enabled: canExportVideo && !r.isStory,
              child: const Text('Export as video (3D or one eye)…'),
            ),
            const PopupMenuItem(
              value: 'folder',
              child: Text('Show in the folder'),
            ),
            const PopupMenuDivider(),
            const PopupMenuItem(value: 'delete', child: Text('Delete…')),
          ],
        ),
      ),
    );
  }
}
