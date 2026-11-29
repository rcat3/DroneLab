/// After Stop in the Guide's top bar: name the recording, say what it is,
/// and keep it (signed with the Guide's key) as a .hivesight file.
library;

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../comm/hivesight_guide.dart';
import '../../comm/hivesight_recording.dart';
import '../../comm/hivesight_recording_writer.dart';
import '../hivesight_share_dialog.dart';
import '../theme.dart';

const _dirKey = 'hiveSightRecordDir';

/// Where recordings are kept: ~/Documents/HiveSight unless changed.
Future<String> recordingsFolder() async {
  final saved = (await SharedPreferences.getInstance()).getString(_dirKey);
  if (saved != null && saved.isNotEmpty) return saved;
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
  return '$home${Platform.pathSeparator}Documents${Platform.pathSeparator}HiveSight';
}

String _fileName(String title) {
  final t = title.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').replaceAll(RegExp(r'\s+'), ' ');
  return t.isEmpty ? 'Recording' : (t.length > 80 ? t.substring(0, 80) : t);
}

String _clock(double s) => '${s ~/ 60}:${(s.round() % 60).toString().padLeft(2, '0')}';

/// Asks about the recording [g] has just made, and keeps it or throws it away.
/// Says where it went, or why not, through [messenger].
Future<void> saveRecorded(BuildContext context, HiveSightGuide g, ScaffoldMessengerState messenger) async {
  final rec = g.recorded;
  if (rec == null) return;
  final me = g.comm.identity;
  var folder = await recordingsFolder();
  final title = TextEditingController(text: 'Recording ${_stamp()}');
  final about = TextEditingController();
  if (!context.mounted) return;
  String? error;
  var busy = false;
  String? keptAt;
  var shareAfter = false;
  // Videos can be kept whole or cut down to the part the recording uses (when that saves anything)
  var trim = rec.trimmedMedia != null;
  final save = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (d) => StatefulBuilder(
      builder: (d, setState) {
        Future<void> keep(bool share) async {
          setState(() {
            error = null;
            busy = true;
          });
          try {
            final path = '$folder${Platform.pathSeparator}${await _free(folder, _fileName(title.text))}.hivesight';
            final signed = await signRecording(
              me: me!,
              authorName: g.comm.server.username,
              title: title.text.trim(),
              description: about.text.trim(),
              timelineText: trim ? rec.trimmedTimeline! : rec.timeline,
              media: trim ? rec.trimmedMedia! : rec.media,
              origin: rec.scripted ? 'script' : 'live',
            );
            final why = await g.saveRecorded(path, signed, trim: trim);
            if (why != null) {
              setState(() {
                error = "Couldn't save it: $why";
                busy = false;
              });
              return;
            }
            messenger.showSnackBar(SnackBar(content: Text('Kept ${_clock(signed.length)} as $path')));
            if (share) {
              keptAt = path;
              shareAfter = true;
            }
            if (d.mounted) Navigator.pop(d, true);
          } on FileSystemException catch (e) {
            setState(() {
              error = "Couldn't save it there: ${e.osError?.message ?? e.message}";
              busy = false;
            });
          }
        }

        return AlertDialog(
          title: const Text('Keep this recording?'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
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
                      labelText: 'Description (shown to whoever plays it, before it starts)',
                    ),
                    minLines: 3,
                    maxLines: 6,
                    maxLength: maxRecordingDescription,
                  ),
                  if (rec.media.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '${rec.media.length} ${rec.media.length == 1 ? 'file' : 'files'} (pictures and videos you showed, '
                        '${_size(_total(rec.media))}) will be copied into it.',
                        style: const TextStyle(color: Kc.muted),
                      ),
                    ),
                  if (rec.trimmedMedia != null) ...[
                    RadioGroup<bool>(
                      groupValue: trim,
                      onChanged: (v) => setState(() => trim = v ?? trim),
                      child: Column(
                        children: [
                          RadioListTile<bool>(
                            value: true,
                            title: Text(
                              'Keep only the part of each video that is used (${_size(_total(rec.trimmedMedia!))})',
                            ),
                            subtitle: const Text(
                              "Quick, and nothing is re-encoded. The videos can't be made longer in the editor afterwards.",
                            ),
                          ),
                          RadioListTile<bool>(
                            value: false,
                            title: Text('Keep the whole videos (${_size(_total(rec.media))})'),
                            subtitle: const Text('Bigger to keep and to share, and the videos can be extended later.'),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (rec.scripted)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: Text(
                        'Some of this was done by a script, and the recording says so.',
                        style: TextStyle(color: Kc.muted),
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          folder,
                          style: const TextStyle(color: Kc.muted),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final dir = await getDirectoryPath(confirmButtonText: 'Keep recordings here');
                          if (dir == null) return;
                          (await SharedPreferences.getInstance()).setString(_dirKey, dir);
                          setState(() => folder = dir);
                        },
                        child: const Text('Change folder…'),
                      ),
                    ],
                  ),
                  if (error != null) Text(error!, style: const TextStyle(color: Kc.softRed)),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy
                  ? null
                  : () async {
                      final sure = await showDialog<bool>(
                        context: d,
                        builder: (c) => AlertDialog(
                          title: const Text('Throw this recording away?'),
                          content: const Text("It hasn't been saved anywhere."),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Go back')),
                            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Throw away')),
                          ],
                        ),
                      );
                      if (sure == true && d.mounted) Navigator.pop(d, false);
                    },
              child: const Text('Discard'),
            ),
            OutlinedButton(
              onPressed: me == null || busy || title.text.trim().isEmpty ? null : () => keep(true),
              child: const Text('Save and share…'),
            ),
            FilledButton(
              onPressed: me == null || busy || title.text.trim().isEmpty ? null : () => keep(false),
              child: Text(busy ? 'Saving…' : 'Save'),
            ),
          ],
        );
      },
    ),
  );
  title.dispose();
  about.dispose();
  if (save != null) g.recorded = null;
  if (shareAfter && keptAt != null && context.mounted) {
    try {
      final kept = await Recording.open(keptAt!);
      if (context.mounted) await showShareDialog(context, kept);
    } on RecordingException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text("Couldn't share it: ${e.message}")));
    }
  }
}

int _total(Map<String, Map<String, dynamic>> media) =>
    media.values.fold<int>(0, (a, m) => a + (m['size'] as num).toInt());

String _size(int b) => b < 1 << 20
    ? '${(b / 1024).ceil()} KB'
    : b < 1 << 30
    ? '${(b / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(b / (1 << 30)).toStringAsFixed(2)} GB';

String _stamp() {
  final n = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${n.year}-${two(n.month)}-${two(n.day)} ${two(n.hour)}:${two(n.minute)}';
}

/// [name] with a number after it if that file's there already.
Future<String> _free(String folder, String name) async {
  var candidate = name, n = 2;
  while (await File('$folder${Platform.pathSeparator}$candidate.hivesight').exists()) {
    candidate = '$name $n';
    n++;
  }
  return candidate;
}
