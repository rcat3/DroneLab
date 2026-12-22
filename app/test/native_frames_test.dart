// The frame pipes to ffmpeg (native/dl_frames.c through native_frames.dart): a source reads whole frames ffmpeg
// writes, a sink writes whole frames ffmpeg reads, and neither hangs when the other end never comes.
// The library is tools/hivesight-sender/build/libdl_frames.so (build_fx.sh) or DL_FRAMES_LIB (the Windows build:
// dronelab_fx.dll); without it, or without ffmpeg, these are skipped.
import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/sender/native_frames.dart';
import 'package:dronelab/comm/sender/rtp.dart';
import 'package:flutter_test/flutter_test.dart';

final _lib = Platform.environment['DL_FRAMES_LIB'] ?? '../tools/hivesight-sender/build/libdl_frames.so';
bool get _haveLib => File(_lib).existsSync() || Platform.isWindows;

bool get _haveFfmpeg {
  try {
    return Process.runSync('ffmpeg', ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

const w = 320, h = 180, fb = w * h * 3 ~/ 2;

Future<void> until(bool Function() ok, {int ms = 8000, String why = 'timed out'}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail(why);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  setUpAll(() {
    NativeFrames.libraryPath = _lib;
    NativeFrames.reset();
  });
  final skip = _haveLib && _haveFfmpeg ? false : 'needs libdl_frames (build_fx.sh) and ffmpeg';

  test('a source reads the frames ffmpeg writes, whole and in order', () async {
    final src = NativeFrames.instance!.openSource(fb)!;
    expect(src.state, lessThan(2), reason: 'waiting for ffmpeg, or (a FIFO) reading');
    expect(src.take(), isNull, reason: 'no frame yet');
    final gen = Process.start('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=${w}x$h:rate=30', '-frames:v', '60',
      '-pix_fmt', 'yuv420p', '-f', 'rawvideo', src.path,
    ]);
    // What ffmpeg makes of the same, to compare with (the last of its 60 frames)
    final want = await Process.run(
        'ffmpeg',
        [
          '-hide_banner', '-loglevel', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=${w}x$h:rate=30', '-frames:v', '60',
          '-pix_fmt', 'yuv420p', '-f', 'rawvideo', 'pipe:1',
        ],
        stdoutEncoding: null);
    final all = want.stdout as List<int>;
    expect(all.length, 60 * fb);
    await until(() => src.state == 2, why: 'the pipe did not end');
    expect(src.generation, 60);
    final last = src.take()!;
    expect(last.length, fb);
    expect(last, orderedEquals(all.sublist(59 * fb)), reason: 'the last frame is the 60th, whole');
    await (await gen).exitCode;
    src.close();
  }, skip: skip);

  test('a frame held by a reader is not overwritten while the source goes on', () async {
    final src = NativeFrames.instance!.openSource(fb)!;
    // ffmpeg makes 300 frames as fast as it can
    final p = await Process.start('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=${w}x$h:rate=1000', '-frames:v', '300',
      '-pix_fmt', 'yuv420p', '-f', 'rawvideo', src.path,
    ]);
    await until(() => src.generation > 3);
    final held = src.take()!;
    final copy = Uint8List.fromList(held);
    final at = src.generation;
    await until(() => src.state == 2, why: 'the pipe did not end');
    expect(src.generation, 300);
    expect(src.generation, greaterThan(at), reason: 'it went on while held');
    expect(held, orderedEquals(copy), reason: 'what was held did not change');
    await p.exitCode;
    src.close();
  }, skip: skip);

  test('a sink writes the frames it is given, whole, and drops one when the encoder is behind', () async {
    final sink = NativeFrames.instance!.openSink(fb)!;
    final p = await Process.start('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', '${w}x$h', '-i', sink.path,
      '-f', 'rawvideo', 'pipe:1',
    ]);
    final got = BytesBuilder(copy: false);
    final done = p.stdout.forEach(got.add);
    p.stderr.drain<void>();
    final sent = <int>[]; // the value each committed frame was filled with
    var dropped = 0;
    for (var i = 0; i < 40; i++) {
      final b = sink.begin();
      if (b == null) {
        dropped++;
      } else {
        b.fillRange(0, fb, i + 1);
        sink.commit();
        sent.add(i + 1);
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await until(() => sink.written == sent.length, why: 'frames not all written: ${sink.written} of ${sent.length}');
    sink.close();
    await done;
    final bytes = got.takeBytes();
    expect(bytes.length, sent.length * fb);
    for (var i = 0; i < sent.length; i++) {
      expect(bytes[i * fb], sent[i], reason: 'frame $i starts with its own value');
      expect(bytes[(i + 1) * fb - 1], sent[i], reason: 'and ends with it: whole');
    }
    // (a frame is dropped when the one before is still being written; none is lost half way)
    expect(dropped + sent.length, 40);
  }, skip: skip);

  test('a sink with nobody reading drops frames and closes without hanging', () async {
    final sink = NativeFrames.instance!.openSink(fb)!;
    expect(sink.state, 0);
    var committed = 0, dropped = 0;
    for (var i = 0; i < 10; i++) {
      final b = sink.begin();
      if (b == null) {
        dropped++;
      } else {
        committed++;
        sink.commit();
      }
    }
    expect(committed, 1, reason: 'one waits to be written, the rest are refused');
    expect(dropped, 9);
    final t = Stopwatch()..start();
    sink.close();
    expect(t.elapsedMilliseconds, lessThan(2000));
  }, skip: skip);

  test('a source whose ffmpeg never comes closes without hanging', () {
    final src = NativeFrames.instance!.openSource(fb)!;
    final t = Stopwatch()..start();
    src.close();
    expect(t.elapsedMilliseconds, lessThan(2000));
  }, skip: skip);

  test('a source whose ffmpeg is killed half way through a frame keeps its last whole frame', () async {
    final src = NativeFrames.instance!.openSource(fb)!;
    final p = await Process.start('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-y', '-re', '-f', 'lavfi', '-i', 'testsrc2=size=${w}x$h:rate=30',
      '-pix_fmt', 'yuv420p', '-f', 'rawvideo', src.path,
    ]);
    await until(() => src.generation >= 5);
    p.kill();
    await p.exitCode;
    await until(() => src.state == 2, why: 'did not notice the end');
    final g = src.generation;
    expect(g, greaterThanOrEqualTo(5));
    expect(src.take(), isNotNull);
    src.close();
  }, skip: skip);

  test('a sink writes the frame of a source from where it is, and writes the last frame again, with no copy', () async {
    final src = NativeFrames.instance!.openSource(fb)!;
    final gen = await Process.start('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=${w}x$h:rate=30', '-frames:v', '10',
      '-pix_fmt', 'yuv420p', '-f', 'rawvideo', src.path,
    ]);
    await until(() => src.state == 2, why: 'the source did not end');
    await gen.exitCode;
    final posted = Uint8List.fromList(src.take()!);
    final sink = NativeFrames.instance!.openSink(fb)!;
    final p = await Process.start('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', '${w}x$h', '-i', sink.path,
      '-f', 'rawvideo', 'pipe:1',
    ]);
    final got = BytesBuilder(copy: false);
    final done = p.stdout.forEach(got.add);
    p.stderr.drain<void>();
    await until(() => sink.state == 1, why: 'ffmpeg did not connect');
    expect(sink.idle, isTrue);
    expect(sink.repeat(), isFalse, reason: 'nothing has been written to repeat');
    final ptr = src.hold(2)!;
    expect(sink.post(ptr), isTrue);
    await until(() => sink.written == 1 && sink.idle);
    expect(sink.repeat(), isFalse, reason: 'a posted frame is not one that can be repeated');
    final b = sink.begin()!;
    b.fillRange(0, fb, 77);
    sink.commit();
    await until(() => sink.written == 2 && sink.idle);
    expect(sink.repeat(), isTrue);
    await until(() => sink.written == 3 && sink.idle);
    sink.close();
    await done;
    final bytes = got.takeBytes();
    expect(bytes.length, 3 * fb);
    expect(bytes.sublist(0, fb), orderedEquals(posted), reason: 'the posted frame, whole');
    expect(bytes.sublist(fb, 2 * fb).every((v) => v == 77), isTrue);
    expect(bytes.sublist(2 * fb).every((v) => v == 77), isTrue, reason: 'repeated');
    src.close();
  }, skip: skip);

  test('UDP packets are sent by a thread of the library, whole and in order, to every destination', () async {
    final rx1 = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final rx2 = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final got1 = <Uint8List>[], got2 = <Uint8List>[];
    // (all that has come is read at each wake-up: a burst gives one)
    void drain(RawDatagramSocket rx, List<Uint8List> got) {
      while (true) {
        final d = rx.receive();
        if (d == null) break;
        got.add(d.data);
      }
    }

    rx1.listen((e) => e == RawSocketEvent.read ? drain(rx1, got1) : null);
    rx2.listen((e) => e == RawSocketEvent.read ? drain(rx2, got2) : null);
    final fan = UdpFan();
    await fan.open();
    fan.add('127.0.0.1', rx1.port);
    fan.add('127.0.0.1', rx2.port);
    expect(fan.sendBuffer, greaterThan(0));
    for (var i = 0; i < 200; i++) {
      // (every tenth is as long as the sound's blocks, 1932 bytes)
      fan.send(Uint8List.fromList([i, 1, 2, 3, ...List.filled(i % 10 == 5 ? 1928 : i % 50, 7)]));
      if (i % 5 == 4) await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    await until(() => got1.length >= 200 && got2.length >= 200, why: 'packets: ${got1.length}, ${got2.length}; dropped ${fan.dropped}, sent ${fan.sent}${fan.threadStats}');
    for (var i = 0; i < 200; i++) {
      expect(got1[i][0], i);
      expect(got1[i].length, i % 10 == 5 ? 1932 : 4 + i % 50);
      expect(got2[i][0], i);
    }
    expect(fan.dropped, 0);
    expect(fan.threadStats, contains('0 refused'));
    fan.close();
    rx1.close();
    rx2.close();
  }, skip: skip);

  test('a process can be adopted (a no-op where there is no job object) and closing a UDP sender is quick', () async {
    final p = await Process.start('sleep', ['5']).catchError((_) => Process.start('ping', ['-n', '5', '127.0.0.1']));
    NativeFrames.instance!.adopt(p.pid);
    p.kill();
    final u = NativeFrames.instance!.openUdp(65536)!;
    final t = Stopwatch()..start();
    u.close();
    expect(t.elapsedMilliseconds, lessThan(1000));
  }, skip: skip);

  test('speed: 3840x1920 frames through a source and a sink', () async {
    const big = 3840 * 1920 * 3 ~/ 2;
    final src = NativeFrames.instance!.openSource(big)!;
    final p = await Process.start('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'color=c=gray:size=3840x1920:rate=1000',
      '-frames:v', '300', '-pix_fmt', 'yuv420p', '-f', 'rawvideo', src.path,
    ]);
    final t = Stopwatch()..start();
    await until(() => src.state == 2, ms: 20000, why: 'slow: ${src.generation} frames');
    final rate = src.generation / t.elapsedMilliseconds * 1000;
    // ignore: avoid_print
    print('source: ${rate.toStringAsFixed(0)} frames/s at 3840x1920 (Dart pipes: 28)');
    expect(src.generation, 300);
    await p.exitCode;
    src.close();

    final sink = NativeFrames.instance!.openSink(big)!;
    final q = await Process.start('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', '3840x1920', '-framerate', '1000',
      '-i', sink.path, '-f', 'null', '-',
    ]);
    q.stdout.drain<void>();
    q.stderr.drain<void>();
    final u = Stopwatch()..start();
    var n = 0;
    while (u.elapsed.inSeconds < 4) {
      final b = sink.begin();
      if (b != null) {
        sink.commit();
        n++;
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    }
    // ignore: avoid_print
    print('sink: ${(sink.written / u.elapsedMilliseconds * 1000).toStringAsFixed(0)} frames/s at 3840x1920 (Dart pipes: 40), $n offered');
    expect(sink.written, greaterThan(60));
    sink.close();
    q.kill();
  }, skip: skip, timeout: const Timeout(Duration(seconds: 60)));
}
