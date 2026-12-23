/// What the timeline editor needs to know about a picture, video or sound beyond its bytes: how long it is,
/// frames to show along a video's clip, and the shape of a sound. All of it comes from ffmpeg and ffprobe, which have
/// to be installed; without them the answers are null and the editor carries on without thumbnails and
/// waveforms. Results are kept by file name, and the slow ones run a couple at a time in the background.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'media_tools.dart';

class MediaInfo {
  /// Seconds (null: it has none, as a picture).
  final double? duration;

  /// The size of the picture, if it has one.
  final int? width, height;
  final bool hasVideo;

  /// Frames a second of a video (null: not known, or no picture).
  final double? fps;
  const MediaInfo(this.duration, this.width, this.height, this.hasVideo, [this.fps]);

  /// Width over height of one frame (1 if unknown).
  double get aspect => (width ?? 0) > 0 && (height ?? 0) > 0 ? width! / height! : 16 / 9;
}

/// Frames taken evenly along a video: [files] are pictures [interval] seconds apart, the first at 0.
class Thumbnails {
  final List<String> files;
  final double interval;
  const Thumbnails(this.files, this.interval);

  /// The frame nearest to [seconds] into the video.
  String at(double seconds) => files[(seconds / interval).floor().clamp(0, files.length - 1)];
}

/// The loudness of a sound, [perSecond] values to each second, each 0 to 1.
class Waveform {
  final Float32List peaks;
  final int perSecond;
  Waveform(this.peaks, this.perSecond);

  double get seconds => peaks.length / perSecond;

  /// The loudest it gets anywhere, 0 to 1.
  late final double maxPeak = peaks.fold<double>(0, math.max);

  /// How tall to draw a peak, 0 to 1: by how loud it really is, from nothing at -50 dB (hiss, room noise) to full at
  /// 0 dB. It is not scaled to the file's own loudest part, so a quiet file looks quiet and a silent one looks silent.
  static double level(double peak) {
    if (peak <= 0) return 0;
    final db = 20 * math.log(peak) / math.ln10;
    return ((db + 50) / 50).clamp(0.0, 1.0);
  }

  /// The loudest it gets anywhere, in dB below full scale (null: silent).
  double? get maxDb => maxPeak <= 0 ? null : 20 * math.log(maxPeak) / math.ln10;

  /// The loudest it gets from [from] to [to] seconds.
  double peak(double from, double to) {
    var a = (from * perSecond).floor().clamp(0, peaks.length - 1);
    var b = (to * perSecond).ceil().clamp(a + 1, peaks.length);
    var m = 0.0;
    for (; a < b; a++) {
      if (peaks[a] > m) m = peaks[a];
    }
    return m;
  }
}

class MediaProbe extends ChangeNotifier {
  /// How many frames at most are taken from one video, and how far apart at least.
  static const maxFrames = 90;
  static const minInterval = 2.0;
  static const waveformRate = 20;

  /// Whether ffmpeg answered. Null until it has been tried.
  bool? available;

  final _info = <String, Future<MediaInfo?>>{};
  final _thumbs = <String, Future<Thumbnails?>>{};
  final _waves = <String, Future<Waveform?>>{};
  final _done = <String, Object>{};
  Directory? _dir;
  var _running = 0;
  final _queue = <Completer<void>>[];
  var _disposed = false;

  /// What is known already (null: not asked for yet, or not ready, or not possible).
  MediaInfo? infoNow(String key) => _done['info:$key'] as MediaInfo?;
  Thumbnails? thumbnailsNow(String key) => _done['thumbs:$key'] as Thumbnails?;
  Waveform? waveformNow(String key) => _done['wave:$key'] as Waveform?;

  Future<T> _slot<T>(Future<T> Function() job) async {
    while (_running >= 2) {
      final c = Completer<void>();
      _queue.add(c);
      await c.future;
    }
    _running++;
    try {
      return await job();
    } finally {
      _running--;
      if (_queue.isNotEmpty) _queue.removeAt(0).complete();
    }
  }

  void _finished(String name, Object? value) {
    if (value == null || _disposed) return;
    _done[name] = value;
    notifyListeners();
  }

  /// How long it is and how big. [key] names the file for later; [path] is a file ffprobe can open.
  Future<MediaInfo?> info(String key, String path) => _info.putIfAbsent(key, () async {
    final r = await _run(mediaTool('ffprobe'), [
      '-v',
      'error',
      '-select_streams',
      'v:0',
      '-show_entries',
      'stream=width,height,avg_frame_rate,r_frame_rate:format=duration',
      '-of',
      'json',
      path,
    ]);
    if (r == null) return null;
    try {
      final j = jsonDecode(r.stdout as String) as Map<String, dynamic>;
      final streams = (j['streams'] as List?) ?? const [];
      final s = streams.isEmpty ? null : streams.first as Map<String, dynamic>;
      final d = double.tryParse('${(j['format'] as Map?)?['duration']}');
      final info = MediaInfo(
        d,
        s?['width'] as int?,
        s?['height'] as int?,
        s != null,
        _rate('${s?['avg_frame_rate']}') ?? _rate('${s?['r_frame_rate']}'),
      );
      _finished('info:$key', info);
      return info;
    } on FormatException {
      return null;
    }
  });

  /// Frames along a video, for its clip on the timeline.
  Future<Thumbnails?> thumbnails(String key, String path, {int height = 48}) => _thumbs.putIfAbsent(key, () async {
    final i = await info(key, path);
    final d = i?.duration;
    if (i == null || !i.hasVideo || d == null || d <= 0) return null;
    final interval = math.max(minInterval, d / maxFrames);
    final dir = await Directory('${(await _tmp()).path}${Platform.pathSeparator}t${_thumbs.length}').create();
    final r = await _slot(
      () => _run(mediaTool('ffmpeg'), [
        '-v',
        'error',
        // A big picture (a 4K or 8K 360 video) takes minutes to decode in full for a strip of small frames: only its
        // key frames are decoded (the fps filter below fills the gaps), without the loop filter, on all cores
        if ((i.width ?? 0) * (i.height ?? 0) > 4000000) ...['-skip_frame', 'nokey', '-skip_loop_filter', 'all', '-threads', '0'],
        '-i',
        path,
        '-vf',
        'fps=1/${interval.toStringAsFixed(3)},scale=-2:$height',
        '-q:v',
        '6',
        '-frames:v',
        '${(d / interval).ceil() + 1}',
        '${dir.path}${Platform.pathSeparator}%04d.jpg',
      ]),
    );
    if (r == null) return null;
    final files = [for (final f in dir.listSync().whereType<File>()) f.path]..sort();
    if (files.isEmpty) return null;
    final t = Thumbnails(files, interval);
    _finished('thumbs:$key', t);
    return t;
  });

  /// The shape of a sound (or of a video's sound).
  Future<Waveform?> waveform(String key, String path) => _waves.putIfAbsent(key, () async {
    return _slot(() async {
      final Process p;
      try {
        p = await Process.start(mediaTool('ffmpeg'), [
          '-v',
          'error',
          '-i',
          path,
          '-vn',
          '-ac',
          '1',
          '-ar',
          '4000',
          '-f',
          's16le',
          '-',
        ]);
      } on ProcessException {
        available = false;
        return null;
      }
      available = true;
      unawaited(p.stderr.drain<void>());
      const bucket = 4000 ~/ waveformRate;
      final peaks = <double>[];
      var m = 0, n = 0;
      int? carry;
      await for (final chunk in p.stdout) {
        var i = 0;
        if (carry != null && chunk.isNotEmpty) {
          m = _fold(m, _s16(carry, chunk[0]));
          n++;
          i = 1;
          carry = null;
          if (n == bucket) {
            peaks.add(m / 32768);
            m = 0;
            n = 0;
          }
        }
        for (; i + 1 < chunk.length; i += 2) {
          m = _fold(m, _s16(chunk[i], chunk[i + 1]));
          if (++n == bucket) {
            peaks.add(m / 32768);
            m = 0;
            n = 0;
          }
        }
        if (i < chunk.length) carry = chunk[i];
      }
      if (n > 0) peaks.add(m / 32768);
      if (await p.exitCode != 0 || peaks.isEmpty) return null;
      final w = Waveform(Float32List.fromList(peaks), waveformRate);
      _finished('wave:$key', w);
      return w;
    });
  });

  /// "30000/1001" as frames a second (null if it isn't one, or is 0).
  static double? _rate(String text) {
    final p = text.split('/');
    final n = double.tryParse(p.first), d = p.length > 1 ? double.tryParse(p[1]) : 1.0;
    if (n == null || d == null || d == 0 || n == 0) return null;
    return n / d;
  }

  static int _s16(int lo, int hi) {
    final v = (hi << 8) | lo;
    return v >= 0x8000 ? v - 0x10000 : v;
  }

  static int _fold(int m, int sample) => sample.abs() > m ? sample.abs() : m;

  Future<Directory> _tmp() async => _dir ??= await Directory.systemTemp.createTemp('hivesight-art');

  Future<ProcessResult?> _run(String exe, List<String> args) async {
    try {
      final r = await Process.run(exe, args, stdoutEncoding: utf8);
      available = true;
      return r.exitCode == 0 ? r : null;
    } on ProcessException {
      available = false;
      return null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _dir?.delete(recursive: true).catchError((_) => _dir!);
    super.dispose();
  }
}
