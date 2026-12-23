/// Exporting a recording as a video file (MP4) that can be shared, a stereo one for 3D or one eye's. The sender's
/// export.py plays the recording offline (see docs/development/hivesight-recordings.md, "Exporting as a video").
library;

import 'dart:convert';
import 'dart:io';

import 'hivesight_guide.dart';
import 'hivesight_recording.dart';

/// Whether the helper that makes the video is here (the Guide's, so Linux for now).
bool get canExportVideo => HiveSightGuide.script != null;

/// What to make: [eye] is `left`, `right` or `both` (stereo, laid out as [layout]: `sbs`, `hsbs`, `tb`, `htb`).
/// [width] x [height] is one eye's size. [frame] is `picture` (cropped to the picture) or `vessel` (the Vessel's whole field).
class VideoExportOptions {
  final String eye;
  final String layout;
  final int width;
  final int height;
  final int fps;
  final String frame;

  /// `flat` (one view) or `equirect` (a 360 video: [width] x [height] is each eye's whole sphere).
  final String projection;
  const VideoExportOptions({
    this.eye = 'both',
    this.layout = 'sbs',
    this.width = 1280,
    this.height = 720,
    this.fps = 30,
    this.frame = 'picture',
    this.projection = 'flat',
  });
}

/// A running export that can be stopped.
class VideoExport {
  Process? _p;
  bool cancelled = false;

  void cancel() {
    cancelled = true;
    _p?.kill();
  }
}

/// Makes the video at [out] from the recording at [recordingPath]. [progress] hears what's being done and how
/// far (0 to 1). Returns the size of the file; throws a [RecordingException] if it fails or [job] is cancelled.
Future<int> exportVideo({
  required String recordingPath,
  required String out,
  required VideoExportOptions options,
  required VideoExport job,
  required void Function(String text, double? fraction) progress,
}) async {
  final script = HiveSightGuide.script;
  if (script == null) {
    throw const RecordingException(
      "Making a video needs the Guide's helper programs (Linux for now)",
    );
  }
  final tool = '${File(script).parent.path}/export.py';
  final p = await Process.start(HiveSightGuide.python, [
    tool,
    recordingPath,
    out,
    '--json',
    '--eye',
    options.eye,
    '--layout',
    options.layout,
    '--size',
    '${options.width}x${options.height}',
    '--fps',
    '${options.fps}',
    '--frame',
    options.frame,
    '--projection',
    options.projection,
  ]);
  job._p = p;
  if (job.cancelled) p.kill();
  final err = StringBuffer();
  p.stderr.transform(utf8.decoder).listen(err.write);
  Map<String, dynamic>? result;
  await for (final line
      in p.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    try {
      final m = jsonDecode(line) as Map<String, dynamic>;
      if (m.containsKey('result')) {
        result = m['result'] as Map<String, dynamic>?;
      } else {
        final of = (m['of'] as num?)?.toDouble() ?? 0;
        progress(
          '${m['progress']}',
          of > 0 ? (m['i'] as num).toDouble() / of : null,
        );
      }
    } on FormatException {
      // not one of ours
    }
  }
  final code = await p.exitCode;
  if (job.cancelled) {
    try {
      File('$out.part').deleteSync();
    } catch (_) {}
    throw const RecordingException('Stopped');
  }
  if (code != 0 || result == null) {
    final why = err.toString().trim().split('\n').lastOrNull ?? '';
    throw RecordingException(
      "The video couldn't be made${why.isEmpty ? '' : ': $why'}",
    );
  }
  return (result['bytes'] as num).toInt();
}
