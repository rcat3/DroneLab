// What the picture program says while a source is getting ready: waiting for its first picture, then on (or
// dropped when its process ends), as the Guide's "Getting ready" / "Camera starting" status needs. Needs ffmpeg.
import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/sender/video_out.dart';
import 'package:flutter_test/flutter_test.dart';

class _Fake implements FrameSource {
  _Fake({this.exclusive = false});
  @override
  final bool exclusive;
  Uint8List? picture;
  bool stopped = false;
  @override
  Uint8List? get frame => picture;
  @override
  int get generation => picture == null ? 0 : 1;
  @override
  Future<void> start() async {}
  @override
  void stop() => stopped = true;
}

bool _haveFfmpeg() {
  try {
    return Process.runSync('ffmpeg', ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

void main() {
  test('a source is waiting until it has a picture, then it is on', () async {
    final p = VideoProgram(ffmpeg: 'ffmpeg', kbps: 2000, send: (_) {});
    var changes = 0;
    p.onChange = () => changes++;
    await p.start();
    expect(p.phase, '');
    final src = _Fake();
    await p.take(src);
    expect(p.phase, 'waiting');
    expect(changes, 1);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(p.phase, 'waiting', reason: 'no picture yet');
    src.picture = Uint8List(frameBytes);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(p.phase, '');
    expect(p.onAirSource, same(src));
    expect(changes, 2);
    await p.stop();
  }, skip: _haveFfmpeg() ? false : 'no ffmpeg');

  test('a source whose process ended is dropped at once, and what is on air stays', () async {
    final p = VideoProgram(ffmpeg: 'ffmpeg', kbps: 2000, send: (_) {});
    var changes = 0;
    p.onChange = () => changes++;
    await p.start();
    final on = _Fake()..picture = Uint8List(frameBytes);
    await p.take(on);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final cam = _Fake(exclusive: true);
    await p.take(cam);
    expect(p.phase, 'waiting');
    p.abandon(cam);
    expect(p.phase, '');
    expect(cam.stopped, isTrue);
    expect(p.onAirSource, same(on));
    // Abandoning one that is not waiting does nothing
    final n = changes;
    p.abandon(on);
    expect(changes, n);
    await p.stop();
  }, skip: _haveFfmpeg() ? false : 'no ffmpeg');

  test('a changeover is "ramp" with its progress, then over', () async {
    final p = VideoProgram(ffmpeg: 'ffmpeg', kbps: 2000, send: (_) {});
    await p.start();
    final a = _Fake()..picture = Uint8List(frameBytes);
    await p.take(a);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final b = _Fake()..picture = Uint8List(frameBytes);
    await p.take(b, effect: 'dissolve', secs: 1.0);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    // Without the mixing library every change is a cut, so the ramp exists only where it is loaded
    if (p.phase == 'ramp') {
      expect(p.progress, inInclusiveRange(0.05, 0.9));
      await Future<void>.delayed(const Duration(milliseconds: 1000));
    }
    expect(p.phase, '');
    await p.stop();
  }, skip: _haveFfmpeg() ? false : 'no ffmpeg');
}
