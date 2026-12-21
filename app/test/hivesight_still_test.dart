// The Dart still-picture placement must give what the Python sender's stills.py gives: the cases in
// tools/hivesight-sender/tests/still_cases.json were made by running it (tests/make_still_cases.py). The boxes
// must be the same; the frame ffmpeg makes from the filter must be the same picture within a small tolerance
// (the resizers differ at edges, and the source box starts within half a pixel of Python's). The pixel checks need
// ffmpeg on the PATH (or DL_FFMPEG).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/sender/dart_sender.dart' show scanMedia;
import 'package:dronelab/comm/sender/still_layout.dart';
import 'package:dronelab/comm/sender/video_out.dart';
import 'package:flutter_test/flutter_test.dart';

final ffmpeg = Platform.environment['DL_FFMPEG'] ?? 'ffmpeg';

bool _haveFfmpeg() {
  try {
    return Process.runSync(ffmpeg, ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

bool _haveProbe() {
  try {
    return Process.runSync('ffprobe', ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

void main() {
  const dir = '../tools/hivesight-sender/tests';
  final data = (jsonDecode(File('$dir/still_cases.json').readAsStringSync()) as Map).cast<String, dynamic>();
  final eye = (data['eye'] as List).cast<int>();
  final ew = eye[0], eh = eye[1];
  final have = _haveFfmpeg();
  var n = 0;
  for (final c in (data['cases'] as List).map((e) => (e as Map).cast<String, dynamic>())) {
    final name = '${n++} ${c['picture']} ${c['layout']} ${c['fit']} z${c['zoom']} x${c['x']} y${c['y']}';
    final w = c['w'] as int, h = c['h'] as int;
    final zoom = (c['zoom'] as num).toDouble(), x = (c['x'] as num).toDouble(), y = (c['y'] as num).toDouble();
    test('boxes $name', () {
      final r = eyeRegions('${c['layout']}', w, h);
      final want = (c['boxes'] as List);
      final got = [r.left, r.right].map((reg) => eyeBox(reg, r.stretch, ew, eh, zoom, x, y, '${c['fit']}')).toList();
      for (var i = 0; i < 2; i++) {
        final g = got[i], wv = want[i] as List?;
        if (wv == null) {
          expect(g, isNull);
          continue;
        }
        expect(g, isNotNull);
        final gl = [g!.cx0, g.cy0, g.cx1, g.cy1, g.ux0, g.uy0, g.ux1, g.uy1];
        for (var k = 0; k < 8; k++) {
          expect(gl[k], closeTo(wv[k] as num, 1e-9), reason: 'eye $i value $k');
        }
      }
    });
    test('pixels $name', () async {
      final want = Uint8List.fromList(gzip.decode(base64Decode(c['i420'] as String)));
      final filter = stillFilter('${c['layout']}', w, h, eyeW: ew, eyeH: eh, zoom: zoom, x: x, y: y, fit: '${c['fit']}');
      final r = await Process.run(
          ffmpeg,
          [
            '-hide_banner', '-loglevel', 'error', '-nostdin', '-i', '$dir/${c['picture']}', '-filter_complex', filter,
            '-frames:v', '1', '-pix_fmt', 'yuv420p', '-f', 'rawvideo', 'pipe:1',
          ],
          stdoutEncoding: null);
      expect(r.exitCode, 0, reason: '${r.stderr}\n$filter');
      final got = r.stdout as List<int>;
      expect(got.length, want.length, reason: filter);
      // The luma plane: what the eye sees
      final ny = ew * 2 * eh;
      var sum = 0, worst = 0;
      for (var i = 0; i < ny; i++) {
        final d = (got[i] - want[i]).abs();
        sum += d;
        if (d > worst) worst = d;
      }
      final mean = sum / ny;
      // ignore: avoid_print
      if (Platform.environment['STILL_STATS'] != null) print('STAT $name mean=${mean.toStringAsFixed(2)} max=$worst');
      expect(mean, lessThan(3.0), reason: filter);
    }, skip: have ? false : 'no ffmpeg');
  }
  test('ImageFrames draws again when placed, one render at a time, the newest settings last', () async {
    final src = ImageFrames(ffmpeg, '$dir/still_cases/wide.png', 'mono', placed: true);
    await src.start();
    final first = src.frame;
    expect(first, isNotNull);
    expect(first!.length, frameBytes);
    expect(src.generation, 1);
    // Three changes while it works: the second and third come while the first is rendering, the last wins
    src.place('mono', 2, 0.2, 0, 'fit');
    src.place('mono', 3, 0.5, 0.5, 'fit');
    src.place('mono', 4, -0.5, 0.1, 'fill');
    expect(src.zoom, 4);
    for (var i = 0; i < 100 && src.generation < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(src.generation, inInclusiveRange(2, 3));
    // What is held is the last settings' picture, not the first's
    final want = ImageFrames(ffmpeg, '$dir/still_cases/wide.png', 'mono', placed: true, zoom: 4, x: -0.5, y: 0.1, fit: 'fill');
    await want.start();
    expect(src.frame, orderedEquals(want.frame!));
    expect(src.frame, isNot(orderedEquals(first)));
    // The same settings again are not a new picture
    final g = src.generation;
    src.place('mono', 4, -0.5, 0.1, 'fill');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(src.generation, g);
    src.stop();
    want.stop();
  }, skip: have && _haveProbe() ? false : 'no ffmpeg');
  test('a picture over 6000 px is shrunk first, as stills.load does', () async {
    final f = stillFilter('mono', 7000, 3500);
    expect(f, startsWith('[0:v]scale=6000:3000:flags=lanczos[big];[big]format=rgb24'));
    expect(stillFilter('mono', 6000, 3000), startsWith('[0:v]format=rgb24'));
    final r = await Process.run(
        ffmpeg,
        [
          '-hide_banner', '-loglevel', 'error', '-nostdin', '-f', 'lavfi', '-i', 'color=c=red:size=7000x3500:rate=1',
          '-filter_complex', f, '-frames:v', '1', '-pix_fmt', 'yuv420p', '-f', 'rawvideo', 'pipe:1',
        ],
        stdoutEncoding: null);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect((r.stdout as List<int>).length, frameBytes);
  }, skip: have ? false : 'no ffmpeg');

  test('the media folder is looked through once for pictures and videos', () {
    final d = Directory.systemTemp.createTempSync('scanmedia');
    try {
      for (final n in ['b.PNG', 'A.mp4', 'sub/c.jpg', 'sub/d.MKV', '.hidden.png', 'notes.txt', 'e']) {
        final f = File('${d.path}/$n')..createSync(recursive: true);
        f.writeAsBytesSync([0]);
      }
      final m = scanMedia(d.path);
      expect(m.images, ['b.PNG', 'sub/c.jpg']);
      expect(m.videos, ['A.mp4', 'sub/d.MKV']);
      expect(scanMedia('${d.path}/nothere').images, isEmpty);
    } finally {
      d.deleteSync(recursive: true);
    }
  });
}
