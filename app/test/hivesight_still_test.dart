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
  // ---- a 360 session ----
  final p360 = (data['program360'] as List).cast<int>();
  var n360 = 0;
  for (final c in (data['cases360'] as List).map((e) => (e as Map).cast<String, dynamic>())) {
    final name = '360 ${n360++} ${c['picture']} ${c['layout']}';
    test('pixels $name', () async {
      final want = Uint8List.fromList(gzip.decode(base64Decode(c['i420'] as String)));
      final layout = '${c['layout']}';
      final w = c['w'] as int, h = c['h'] as int;
      final filter = layout.startsWith('eq')
          ? stillEqFilter(layout, w, h, p360[0], p360[1])
          : stillFilter(layout, w, h,
              eyeW: ew, eyeH: eh, frameW: p360[0], frameH: p360[1],
              zoom: (c['zoom'] as num).toDouble(), x: (c['x'] as num).toDouble(), y: (c['y'] as num).toDouble(), fit: '${c['fit']}');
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
      final ny = p360[0] * p360[1];
      var sum = 0;
      for (var i = 0; i < ny; i++) {
        sum += (got[i] - want[i]).abs();
      }
      expect(sum / ny, lessThan(3.0), reason: filter);
    }, skip: have ? false : 'no ffmpeg');
  }

  test('360: each layout makes a whole frame, with black where it should be', () async {
    addTearDown(configureProgram);
    configureProgram(is360: true, w: 192, h: 96);
    final sources = {
      'mono': '160x90', 'sbs': '320x90', 'hsbs': '160x90', 'tb': '160x180', 'htb': '160x90',
      'eq': '200x100', 'eqtb': '100x100', 'eqsbs': '200x50', 'eq180': '100x100', 'eq180tb': '50x100', 'eq180sbs': '100x50',
    };
    for (final e in sources.entries) {
      final r = await Process.run(
          ffmpeg,
          [
            '-hide_banner', '-loglevel', 'error', '-nostdin', '-f', 'lavfi', '-i', 'testsrc2=size=${e.value}:rate=1',
            '-filter_complex', layoutFilter(e.key), '-frames:v', '1', '-pix_fmt', 'yuv420p', '-f', 'rawvideo', 'pipe:1',
          ],
          stdoutEncoding: null);
      expect(r.exitCode, 0, reason: '${e.key}: ${r.stderr}');
      final f = r.stdout as List<int>;
      expect(f.length, frameBytes, reason: e.key);
      int y(int x, int row) => f[row * 192 + x];
      if (e.key.startsWith('eq')) {
        expect(y(96, 48) != 16 || y(97, 49) != 16 || y(60, 30) != 16, isTrue, reason: '${e.key} has a picture in the middle');
        // a 180 picture is in the middle half only
        if (e.key.startsWith('eq180')) {
          expect(y(10, 48), 16, reason: '${e.key}: black at the left');
          expect(y(185, 48), 16, reason: '${e.key}: black at the right');
        }
      } else {
        // the eyes are along the top (96 x 54 each) and the rest is black
        expect(y(100, 90), 16, reason: '${e.key}: black below the eyes');
        expect(y(5, 94), 16, reason: '${e.key}: black below the eyes');
      }
    }
  }, skip: have ? false : 'no ffmpeg');

  test('guessLayout and shapeNote are the Python sender\'s (media.guess_layout, media.shape_note)', () {
    const guesses = [
      ('holiday.mp4', 1920, 1080, 'mono'), ('scene_SBS.mp4', 3840, 1080, 'sbs'), ('scene.sbs.mp4', 1920, 1080, 'hsbs'),
      ('x-hsbs.mkv', 1920, 1080, 'hsbs'), ('film.half-ou.mp4', 1920, 1080, 'htb'), ('film-TB.mp4', 1920, 2160, 'tb'),
      ('film-ou.mp4', 3840, 2160, 'htb'), ('wide.mp4', 3840, 1080, 'sbs'), ('tall.mp4', 1080, 2160, 'tb'),
      ('world360.mp4', 3840, 1920, 'eq'), ('pair.mp4', 2880, 2880, 'eqtb'), ('odd.mp4', 1000, 900, 'mono'),
      ('side by side.mp4', 1920, 1080, 'hsbs'), ('LR clip.mov', 5760, 1440, 'sbs'), ('a_3d_b.mp4', 1920, 1080, 'hsbs'),
      ('noh.mp4', 100, 0, 'eqtb'),
    ];
    for (final g in guesses) {
      expect(guessLayout(g.$1, g.$2, g.$3), g.$4, reason: g.$1);
    }
    expect(shapeNote('eq', 3840, 1920), isNull);
    expect(shapeNote('eq', 1920, 1920),
        "1920x1920 isn't 2:1, which this 360 layout needs: a stereo pair is square (Stereo 360°, top / bottom) or 4:1 (side by side)");
    expect(shapeNote('eqtb', 3840, 1920), "3840x1920 isn't square, which this 360 layout needs: a mono 360 picture is 2:1 (360°)");
    expect(shapeNote('eq180sbs', 1000, 1000),
        "1000x1000 isn't 2:1, which this 360 layout needs: a side-by-side pair of 180 pictures is 2:1, a mono one is square");
    expect(shapeNote('eqsbs', 4000, 1000), isNull);
    expect(shapeNote('mono', 10, 10), isNull);
  });

  test('a still\'s layout in and out of a 360 session', () {
    expect(stillLayoutFor('auto', 2000, 1000, is360: true), 'eq');
    expect(stillLayoutFor('auto', 1000, 1000, is360: true), 'eqtb');
    expect(stillLayoutFor('auto', 1600, 900, is360: true), 'mono');
    expect(stillLayoutFor('sbs', 1600, 900, is360: true), 'sbs');
    expect(stillLayoutFor('eq180', 1000, 1000, is360: true), 'eq180');
    expect(stillLayoutFor('auto', 2000, 1000, is360: false), 'mono');
    expect(stillLayoutFor('eqtb', 1000, 1000, is360: false), 'tb');
    expect(stillLayoutFor('eq', 2000, 1000, is360: false), 'mono');
    expect(stillLayoutFor('hsbs', 1000, 500, is360: false), 'hsbs');
  });
}
