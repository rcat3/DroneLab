// A real cut with ffmpeg: a 60 s video of which a picture cue uses 10 s. Skipped where ffmpeg isn't on the PATH.
import 'dart:convert';
import 'dart:io';

import 'package:dronelab/comm/hivesight_media_server.dart';
import 'package:dronelab/comm/hivesight_recording_writer.dart';
import 'package:dronelab/comm/hivesight_trim.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('free space on the temp volume is found', () async {
    final free = await freeBytes(Directory.systemTemp);
    expect(free, isNotNull);
    expect(free, greaterThan(0));
  });

  final hasFfmpeg = () {
    try {
      return Process.runSync('ffmpeg', ['-version']).exitCode == 0;
    } catch (_) {
      return false;
    }
  }();

  test('trim cuts a video down to the part used and moves the cues', () async {
    final dir = await Directory.systemTemp.createTemp('trim-run');
    addTearDown(() => dir.delete(recursive: true));
    final src = '${dir.path}${Platform.pathSeparator}long.mp4';
    final made = await Process.run('ffmpeg', [
      '-v', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc=size=160x120:rate=25:duration=60', //
      '-f', 'lavfi', '-i', 'sine=frequency=440:duration=60', '-c:v', 'libx264', '-g', '50', '-keyint_min', '50',
      '-sc_threshold', '0', '-c:a', 'aac', '-shortest', src,
    ]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final media = await EditedMedia.fromFile('long.mp4', src);
    final timeline = jsonEncode({
      'events': [
        {'t': 0, 'type': 'picture', 'source': {'kind': 'file', 'file': 'long.mp4', 'from_s': 30}},
        {'t': 10, 'type': 'text'},
      ],
    });
    final steps = <String>[];
    final out = await trimVideos(timelineText: timeline, files: [media], progress: (t, f) => steps.add(t));
    expect(out, isNotNull);
    addTearDown(out!.dispose);
    expect(out.after, lessThan(out.before * 0.5));
    final tl = jsonDecode(out.timeline) as Map;
    final from = ((tl['events'] as List).first['source']['from_s'] as num).toDouble();
    expect(from, inInclusiveRange(0, 2.1)); // keyframes every 2 s: the copy starts at the one before 30 s
    final probe = await Process.run('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', out.files.single.path]);
    expect(double.parse('${probe.stdout}'.trim()), inInclusiveRange(10, 16));
  }, skip: hasFfmpeg ? false : 'ffmpeg is not on the PATH');
}
