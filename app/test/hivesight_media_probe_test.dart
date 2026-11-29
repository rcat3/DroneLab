import 'dart:io';

import 'package:dronelab/comm/hivesight_media_probe.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ProcessResult?> _ff(List<String> args) async {
  try {
    final r = await Process.run('ffmpeg', ['-v', 'error', '-y', ...args]);
    return r.exitCode == 0 ? r : null;
  } on ProcessException {
    return null;
  }
}

void main() {
  late Directory dir;
  String? video, tone, quiet;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('probe-test');
    final v = '${dir.path}/v.mp4', t = '${dir.path}/t.wav', q = '${dir.path}/q.wav';
    if (await _ff(['-f', 'lavfi', '-i', 'testsrc=d=6:s=160x90:r=10', '-pix_fmt', 'yuv420p', v]) != null) video = v;
    if (await _ff(['-f', 'lavfi', '-i', 'sine=f=440:d=2', t]) != null) tone = t;
    if (await _ff(['-f', 'lavfi', '-i', 'anullsrc=d=1', q]) != null) quiet = q;
  });

  tearDownAll(() => dir.delete(recursive: true));

  test('how long a video is, and how big', () async {
    if (video == null) return markTestSkipped('no ffmpeg');
    final p = MediaProbe();
    final i = (await p.info('v', video!))!;
    expect(i.duration, closeTo(6, 0.2));
    expect([i.width, i.height], [160, 90]);
    expect(i.hasVideo, isTrue);
    expect(i.fps, closeTo(10, 0.01));
    expect(p.infoNow('v'), isNotNull);
    expect((await p.info('t', tone!))!.hasVideo, isFalse);
    p.dispose();
  });

  test('frames along a video, as far apart as needed, and the nearest to a time', () async {
    if (video == null) return markTestSkipped('no ffmpeg');
    final p = MediaProbe();
    var told = 0;
    p.addListener(() => told++);
    final t = (await p.thumbnails('v', video!))!;
    expect(t.interval, MediaProbe.minInterval);
    expect(t.files.length, inInclusiveRange(3, 4)); // 0, 2, 4 (and maybe 6)
    expect(File(t.files.first).existsSync(), isTrue);
    expect(t.at(0), t.files.first);
    expect(t.at(2.1), t.files[1]);
    expect(t.at(1000), t.files.last);
    expect(told, greaterThan(0)); // the editor is told when they are ready
    expect(await p.thumbnails('t', tone!), isNull); // a sound has none
    p.dispose();
  });

  test('the shape of a sound: loud for a tone, nothing for silence', () async {
    if (tone == null || quiet == null) return markTestSkipped('no ffmpeg');
    final p = MediaProbe();
    final w = (await p.waveform('t', tone!))!;
    expect(w.seconds, closeTo(2, 0.1));
    expect(w.peak(0.5, 1.5), closeTo(0.125, 0.02)); // ffmpeg's sine is an eighth of full scale
    final q = (await p.waveform('q', quiet!))!;
    expect(q.peak(0, 1), 0);
    expect(p.waveformNow('t'), same(w));
    p.dispose();
  });

  test('a file that is not media gives nothing', () async {
    if (tone == null) return markTestSkipped('no ffmpeg');
    final bad = File('${dir.path}/x.wav')..writeAsStringSync('not audio');
    final p = MediaProbe();
    expect(await p.info('x', bad.path), isNull);
    expect(await p.waveform('x', bad.path), isNull);
    p.dispose();
  });
}
