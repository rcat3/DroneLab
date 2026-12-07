/// Cutting a recording's videos down to the part its cues use, for a recording that's already made
/// (the manager's Trim, the editor's save). The sender's trim.py does the cutting (ffmpeg, a stream
/// copy: nothing is re-encoded); this runs it and hashes what it makes. A video can be inside another
/// recording's zip: it is read from there, not unpacked first.
library;

import 'dart:convert';
import 'dart:io';

import 'hivesight_guide.dart';
import 'hivesight_recording.dart';
import 'hivesight_recording_writer.dart';

/// The recording's files after trimming: [files] has the cut copies in place of the videos they
/// replace. Call [dispose] when the recording has been written (the copies are in a temporary folder).
class TrimOutcome {
  /// The cut timeline; for a story, empty: its scenes are in [scenes].
  final String timeline;
  final Map<String, String> scenes;
  final List<EditedMedia> files;
  final int before;
  final int after;
  final Directory _dir;
  TrimOutcome(this.timeline, this.files, this.before, this.after, this._dir, {this.scenes = const {}});

  Future<void> dispose() async {
    try {
      await _dir.delete(recursive: true);
    } catch (_) {}
  }
}

/// Whether the helper that cuts videos is here (the Guide's, so Linux for now).
bool get canTrimVideos => HiveSightGuide.script != null;

/// Cuts each video in [files] that [timelineText] uses part of. Null if nothing would be saved (the videos
/// loop, are mostly used, or there aren't any). [progress] hears what's being done and how far (0 to 1, or null).
///
/// A story gives [sceneTexts] (its scenes' timelines by file name) and its [graphText] instead of a timeline: a video
/// the scenes share is cut once, to the part any scene uses.
Future<TrimOutcome?> trimVideos({
  String timelineText = '',
  Map<String, String>? sceneTexts,
  String? graphText,
  required List<EditedMedia> files,
  required void Function(String text, double? fraction) progress,
}) async {
  final script = HiveSightGuide.script;
  if (script == null) {
    throw const RecordingException("Cutting videos needs the Guide's helper programs (Linux for now)");
  }
  final dir = await Directory.systemTemp.createTemp('hivesight-trim');
  var keep = false;
  try {
    final job = File('${dir.path}/job.json');
    await job.writeAsString(
      jsonEncode({
        if (sceneTexts != null) ...{
          'scenes': {for (final e in sceneTexts.entries) e.key: jsonDecode(e.value)},
          'graph': jsonDecode(graphText ?? '{}'),
        } else
          'timeline': jsonDecode(timelineText),
        'media': {
          for (final f in files) f.name: [f.path, f.offset, f.size],
        },
        'workdir': dir.path,
      }),
    );
    final trim = '${File(script).parent.path}/trim.py';
    final p = await Process.start(HiveSightGuide.python, [trim, job.path]);
    final err = StringBuffer();
    p.stderr.transform(utf8.decoder).listen(err.write);
    Map<String, dynamic>? result;
    await for (final line in p.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      final m = jsonDecode(line) as Map<String, dynamic>;
      if (m.containsKey('result')) {
        result = m['result'] as Map<String, dynamic>?;
      } else {
        final of = (m['of'] as num?)?.toDouble() ?? 0;
        progress('${m['progress']}', of > 0 ? (m['i'] as num).toDouble() / of : null);
      }
    }
    final code = await p.exitCode;
    if (code != 0) {
      final why = err.toString().trim().split('\n').lastOrNull ?? '';
      throw RecordingException("The videos couldn't be cut${why.isEmpty ? '' : ': $why'}");
    }
    if (result == null) return null;
    final cut = (result['media'] as Map).cast<String, String>();
    if (cut.isEmpty) return null;
    progress('Checking the cut videos', null);
    var before = 0, after = 0;
    final out = <EditedMedia>[];
    for (final f in files) {
      final path = cut[f.name];
      if (path == null) {
        out.add(f);
      } else {
        final m = await EditedMedia.fromFile(f.name, path);
        before += f.size;
        after += m.size;
        out.add(m);
      }
    }
    keep = true;
    final scenes = result['scenes'];
    return TrimOutcome(
      scenes == null ? jsonEncode(result['timeline']) : '',
      out,
      before,
      after,
      dir,
      scenes: scenes == null ? const {} : {for (final e in (scenes as Map).entries) e.key as String: jsonEncode(e.value)},
    );
  } finally {
    if (!keep) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }
}
