/// Records the Guide's processed voice to an Ogg Opus file while a recording is made (the port of voicerec.py):
/// the blocks that go to the Vessels (48 kHz stereo float) are piped to one ffmpeg, about 20 MB an hour.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

class VoiceRecorder {
  VoiceRecorder(this.ffmpeg, this.path, {this.kbps = 48}) {
    _started = _start();
  }

  final String ffmpeg, path;
  final int kbps;
  Process? _p;
  late final Future<void> _started;
  bool _finished = false;
  int frames = 0;
  final List<Uint8List> _early = [];

  Future<void> _start() async {
    try {
      final p = await Process.start(ffmpeg, [
        '-hide_banner', '-loglevel', 'error', '-nostdin', '-y',
        '-f', 'f32le', '-ar', '48000', '-ac', '2', '-i', 'pipe:0',
        '-c:a', 'libopus', '-b:a', '${kbps}k', '-f', 'ogg', path,
      ]);
      // Nothing is read from it, but a child whose output isn't taken can stall
      unawaited(p.stdout.drain<void>());
      unawaited(p.stderr.drain<void>());
      _p = p;
      if (_finished) {
        await _close();
        return;
      }
      for (final b in _early) {
        _write(b);
      }
      _early.clear();
    } catch (_) {
      _p = null;
    }
  }

  /// A block of stereo float samples (interleaved), as they go to the Vessels.
  void push(Float32List block) {
    if (_finished) return;
    frames += block.length ~/ 2;
    final bytes = Uint8List.fromList(block.buffer.asUint8List(block.offsetInBytes, block.lengthInBytes));
    if (_p == null) {
      _early.add(bytes); // ffmpeg is still starting: a second or so at most
      return;
    }
    _write(bytes);
  }

  void _write(Uint8List b) {
    try {
      _p!.stdin.add(b);
    } catch (_) {}
  }

  Future<void> _close() async {
    final p = _p;
    if (p == null) return;
    try {
      await p.stdin.close();
    } catch (_) {}
    try {
      await p.exitCode.timeout(const Duration(seconds: 8));
    } on TimeoutException {
      p.kill();
    }
  }

  /// Ends the file properly. False if nothing was recorded.
  Future<bool> finish() async {
    _finished = true;
    await _started;
    await _close();
    return frames > 0 && File(path).existsSync();
  }
}
