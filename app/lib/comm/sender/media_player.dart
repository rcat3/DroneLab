/// A video file as a picture source with a play position: it can be paused, sought, and carries its sound.
///
/// One ffmpeg decodes the file at its natural pace: the picture (2560x720 I420) on its stdout, and, if the file
/// has sound, 48 kHz stereo 16-bit PCM to a loopback socket this opens (a Dart child process has only the one
/// output pipe). Pausing and seeking stop that ffmpeg and start another at the new place, the picture held
/// meanwhile, so no state is kept in ffmpeg.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'video_out.dart';

/// One packet of the sound: 10 ms, as the Linux sender's media stream.
const mediaBlockFrames = 480;

class MediaFileFrames implements FrameSource {
  MediaFileFrames(
    this.ffmpeg,
    this.path,
    this.layout, {
    required this.duration,
    this.hasAudio = false,
    this.loop = false,
    this.startAt = 0,
    this.videoDelayMs = 0,
    this.onEnd,
    this.onError,
  }) : _pos0 = startAt;

  final String ffmpeg, path, layout;

  /// Seconds, or 0 if unknown.
  final double duration;
  final bool hasAudio, loop;
  final double startAt;

  /// The picture is held back this long, to line up with the sound's shorter way to the phone.
  final int videoDelayMs;
  final void Function()? onEnd;
  final void Function(String why)? onError;

  /// Where the sound goes (10 ms of stereo, interleaved); null drops it (a preview, or not on air).
  void Function(Int16List samples)? onAudio;

  @override
  bool get exclusive => false;

  Process? _p;
  ServerSocket? _server;
  Socket? _sock;
  int _run = 0; // which ffmpeg: the answers of one that's been replaced are dropped
  double _pos0;
  int _frames = 0, _gen = 0;
  bool _have = false, _stopped = false, _paused = false, _holdFirst = false;
  // The size the program had when this was made (a restart into or out of a 360 session changes it)
  final int _size = frameBytes;
  late Uint8List _fill = Uint8List(_size), _ready = Uint8List(_size);
  int _filled = 0;
  final StringBuffer _err = StringBuffer();
  final BytesBuilder _pcm = BytesBuilder(copy: false);

  @override
  Uint8List? get frame => _have ? _ready : null;
  @override
  int get generation => _gen;

  bool get paused => _paused;

  /// Where the video is, in seconds.
  double get position {
    var p = _pos0 + (_paused ? 0 : _frames / progFps);
    if (duration > 0) p = loop ? p % duration : min(p, duration);
    return p;
  }

  @override
  Future<void> start() async {
    if (hasAudio) {
      _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      _server!.listen((s) {
        _sock = s;
        s.listen(_onAudioBytes, onError: (Object _) {}, cancelOnError: true);
      });
    }
    await _spawn(_pos0);
  }

  Future<void> _spawn(double from) async {
    _kill();
    final run = ++_run;
    _pos0 = from;
    _frames = 0;
    _filled = 0;
    _err.clear();
    final delay = videoDelayMs > 0 ? ',setpts=PTS+${(videoDelayMs / 1000).toStringAsFixed(3)}/TB' : '';
    final args = [
      '-hide_banner', '-loglevel', 'error', '-nostdin',
      // Decoded by the graphics chip where it can (ffmpeg goes on in software where it can't)
      '-hwaccel', 'auto',
      '-re',
      // ffmpeg's own loop doesn't work together with -ss (the picture freezes at the end), so after a seek the
      // end of the file starts it again from the top (below)
      if (loop && from <= 0) ...['-stream_loop', '-1'],
      if (from > 0) ...['-ss', from.toStringAsFixed(3)],
      '-i', path,
      '-filter_complex', '${layoutFilter(layout)}$delay[v]',
      '-map', '[v]', '-an', '-r', '$progFps', '-pix_fmt', 'yuv420p', '-flush_packets', '1', '-f', 'rawvideo', 'pipe:1',
      if (hasAudio && _server != null) ...[
        '-map', '0:a:0', '-vn', '-ac', '2', '-ar', '48000', '-f', 's16le', 'tcp://127.0.0.1:${_server!.port}',
      ],
    ];
    final p = await Process.start(ffmpeg, args);
    // Stopped, paused or sought again while it was starting: this one is out of date
    if (run != _run || _stopped) {
      p.kill();
      return;
    }
    _p = p;
    p.stdout.listen((c) {
      if (run == _run) _onData(c);
    }, onDone: () {
      if (run != _run || _stopped) return;
      if (loop && from > 0 && _have) {
        unawaited(_spawn(0));
        return;
      }
      if (_err.isNotEmpty && !_have) onError?.call(_err.toString().trim());
      onEnd?.call();
    });
    p.stderr.transform(utf8.decoder).listen((s) {
      if (_err.length < 2000) _err.write(s);
    });
  }

  void _kill() {
    _run++;
    _p?.kill();
    _p = null;
    _sock?.destroy();
    _sock = null;
    _pcm.clear();
  }

  void _onData(List<int> c) {
    if (_stopped) return;
    var o = 0;
    while (o < c.length) {
      final n = min(c.length - o, _size - _filled);
      _fill.setRange(_filled, _filled + n, c, o);
      _filled += n;
      o += n;
      if (_filled == _size) {
        final t = _ready;
        _ready = _fill;
        _fill = t;
        _filled = 0;
        _have = true;
        _gen++;
        _frames++;
        if (_holdFirst) {
          // A seek while paused: this is the picture there, and it stays
          _holdFirst = false;
          _paused = true;
          _kill();
          return;
        }
      }
    }
  }

  void _onAudioBytes(List<int> c) {
    final sink = onAudio;
    if (sink == null) return;
    _pcm.add(c);
    const block = mediaBlockFrames * 4;
    if (_pcm.length < block) return;
    final all = _pcm.takeBytes();
    var o = 0;
    for (; o + block <= all.length; o += block) {
      final b = Uint8List(block)..setRange(0, block, all, o);
      sink(Int16List.view(b.buffer));
    }
    if (o < all.length) _pcm.add(Uint8List.sublistView(all, o));
  }

  /// Hold the picture where it is, or go on from there.
  Future<void> setPaused(bool on) async {
    if (on == _paused || _stopped) return;
    if (on) {
      final at = position;
      _kill();
      _pos0 = at;
      _frames = 0;
      _paused = true;
    } else {
      _paused = false;
      await _spawn(_pos0);
    }
  }

  /// Go to [seconds]. Paused, the picture there is shown and held.
  Future<void> seek(double seconds) async {
    if (_stopped) return;
    var s = max(0.0, seconds);
    if (duration > 0) s = min(s, max(0.0, duration - 0.1));
    if (_paused) {
      _holdFirst = true;
      _paused = false;
      await _spawn(s);
      _pos0 = s;
      // (the picture is taken and the process stopped in _onData: paused again then)
      _frames = 0;
    } else {
      await _spawn(s);
    }
  }

  @override
  void stop() {
    _stopped = true;
    _kill();
    _server?.close();
    _server = null;
  }
}
