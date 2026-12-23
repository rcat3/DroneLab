/// Keeps the camera (or the test pattern), while it is on air during a recording, as an MP4 the recording plays
/// (the port of clipwriter.py). The program's frames (both eyes side by side) go to one ffmpeg, which encodes
/// them as H.264 on its own; the main isolate only hands each picture over, and drops one if ffmpeg is behind.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'video_out.dart' show progW, progH, progFps;

/// The clip that a source is being kept in, looked up by the program as it sends each picture.
final Expando<ClipWriter> clipOf = Expando<ClipWriter>('clip');

class ClipWriter {
  ClipWriter(this.ffmpeg, this.path, {this.kbps = 6000, this.log}) {
    _started = _start();
  }

  final String ffmpeg, path;
  final int kbps;
  final void Function(String)? log;
  Process? _p;
  late final Future<void> _started;
  bool _finished = false, _writing = false;
  int frames = 0;
  Future<void>? _done;
  final Uint8List _buf = Uint8List(progW * progH * 3 ~/ 2);

  Future<void> _start() async {
    try {
      final p = await Process.start(ffmpeg, [
        '-hide_banner', '-loglevel', 'error', '-nostdin', '-y',
        // Pictures are stamped as they arrive, so one dropped for being late doesn't speed the clip up
        '-use_wallclock_as_timestamps', '1',
        '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', '${progW}x$progH', '-i', 'pipe:0',
        '-c:v', 'libx264', '-preset', 'veryfast', '-b:v', '${kbps}k', '-maxrate', '${kbps * 3 ~/ 2}k',
        '-bufsize', '${kbps * 2}k', '-g', '${progFps * 2}', '-pix_fmt', 'yuv420p', '-r', '$progFps',
        '-movflags', '+faststart', path,
      ]);
      unawaited(p.stdout.drain<void>());
      p.stderr.drain<void>().ignore();
      p.stdin.done.catchError((Object _) {});
      _p = p;
      if (_finished) await _close();
    } catch (e) {
      log?.call("can't make a clip of the picture: $e");
      _p = null;
    }
  }

  /// One picture (a whole I420 frame); it is copied here, as the source goes on changing its own.
  void push(Uint8List frame) {
    final p = _p;
    if (_finished || p == null || _writing) return;
    _writing = true;
    try {
      _buf.setRange(0, _buf.length, frame);
      p.stdin.add(_buf);
      p.stdin.flush().then((_) => _writing = false, onError: (Object _) => _writing = false);
      frames++;
    } catch (_) {
      _writing = false;
    }
  }

  Future<void> _close() async {
    final p = _p;
    if (p == null) return;
    try {
      await p.stdin.close();
    } catch (_) {}
    try {
      await p.exitCode.timeout(const Duration(seconds: 20));
    } on TimeoutException {
      p.kill();
    }
  }

  /// Ends the file properly (it takes a moment); safe to call again.
  Future<void> finish() {
    _finished = true;
    return _done ??= _started.then((_) => _close());
  }
}
