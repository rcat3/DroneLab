/// After Stop in the Guide's top bar: name the recording, say what it is,
/// and keep it (signed with the Guide's key) as a .hivesight file.
library;

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../comm/hivesight_guide.dart';
import '../../comm/hivesight_recording_writer.dart';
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
  final save = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (d) => StatefulBuilder(
      builder: (d, setState) => AlertDialog(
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
                      child: Text(folder, style: const TextStyle(color: Kc.muted), overflow: TextOverflow.ellipsis),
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
            onPressed: () async {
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
          FilledButton(
            onPressed: me == null || title.text.trim().isEmpty
                ? null
                : () async {
                    try {
                      final path = '$folder${Platform.pathSeparator}${await _free(folder, _fileName(title.text))}.hivesight';
                      final length = await writeRecording(
                        path,
                        me: me,
                        authorName: g.comm.server.username,
                        title: title.text.trim(),
                        description: about.text.trim(),
                        timelineText: rec.timeline,
                        origin: rec.scripted ? 'script' : 'live',
                      );
                      messenger.showSnackBar(SnackBar(content: Text('Kept ${_clock(length)} as $path')));
                      if (d.mounted) Navigator.pop(d, true);
                    } on FileSystemException catch (e) {
                      setState(() => error = "Couldn't save it there: ${e.osError?.message ?? e.message}");
                    }
                  },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  title.dispose();
  about.dispose();
  if (save != null) g.recorded = null;
}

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
