/// The editor's source monitor: a picture, video or sound chosen in the media panel, shown in the preview's place
/// and played on its own clock, with in and out marks to take just part of it to the timeline.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../comm/hivesight_media_probe.dart';
import '../../comm/hivesight_preview_state.dart';
import '../theme.dart';
import 'timeline_preview.dart';
import 'timeline_util.dart';

class SourceMonitor extends ChangeNotifier {
  /// What is being looked at (its name in the recording; null: the preview shows the timeline) and what it is:
  /// 'image', 'video' or 'sound'.
  String? file;
  String kind = 'video';

  /// How long it is (null: not known yet).
  double? duration;
  double t = 0;
  bool playing = false;

  /// Where a part of it to take starts and ends, seconds (null: the start, the end).
  double? markIn, markOut;

  Timer? _timer;
  final _watch = Stopwatch();
  double _from = 0;

  bool get active => file != null;

  /// Whether it has a length to play through (a picture hasn't).
  bool get hasClock => kind != 'image' && (duration ?? 0) > 0;
  double get end => duration ?? 0;

  void show(String name, String what, double? length) {
    _stop();
    file = name;
    kind = what;
    duration = length;
    t = 0;
    markIn = null;
    markOut = null;
    notifyListeners();
  }

  void close() {
    _stop();
    if (file == null) return;
    file = null;
    notifyListeners();
  }

  void setDuration(double? d) {
    if (d == duration) return;
    duration = d;
    notifyListeners();
  }

  void play() {
    if (!hasClock) return;
    if (playing) return pause();
    if (t >= end - 0.01) t = 0;
    _from = t;
    _watch
      ..reset()
      ..start();
    _timer = Timer.periodic(const Duration(milliseconds: 33), (_) {
      final at = _from + _watch.elapsedMilliseconds / 1000;
      if (at >= end) {
        t = end;
        pause();
      } else {
        t = at;
        notifyListeners();
      }
    });
    playing = true;
    notifyListeners();
  }

  void pause() {
    _stop();
    notifyListeners();
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _watch.stop();
    playing = false;
  }

  void seek(double to) {
    if (!hasClock) return;
    t = to.clamp(0.0, end).toDouble();
    if (playing) {
      _from = t;
      _watch
        ..reset()
        ..start();
    }
    notifyListeners();
  }

  void skip(double by) => seek(t + by);

  void markHere({required bool start}) {
    if (!hasClock) return;
    if (start) {
      markIn = t;
      if (markOut != null && markOut! <= t) markOut = null;
    } else {
      markOut = t;
      if (markIn != null && markIn! >= t) markIn = null;
    }
    notifyListeners();
  }

  void clearMarks() {
    markIn = null;
    markOut = null;
    notifyListeners();
  }

  /// Where a clip made from it starts in the file and how long it lasts (null: to the end or not known).
  ({double from, double? length}) get part {
    final a = markIn ?? 0;
    final b = markOut ?? duration;
    return (from: a, length: b == null ? null : math.max(0.1, b - a));
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }
}

/// The source monitor's picture: the still, the video (played from the monitor's clock) or the sound's shape.
class SourceView extends StatelessWidget {
  final SourceMonitor monitor;
  final Future<Uint8List> Function(String) bytes;
  final Future<String> Function(String) video;
  final Waveform? wave;
  final double volume;
  const SourceView({
    super.key,
    required this.monitor,
    required this.bytes,
    required this.video,
    required this.wave,
    required this.volume,
  });

  @override
  Widget build(BuildContext context) {
    final f = monitor.file!;
    return ColoredBox(
      color: Colors.black,
      child: switch (monitor.kind) {
        'image' => FutureBuilder<Uint8List>(
          future: bytes(f),
          builder: (_, snap) => snap.hasData
              ? Image.memory(snap.data!, fit: BoxFit.contain, gaplessPlayback: true)
              : const SizedBox.expand(),
        ),
        'video' => VideoPane(
          key: ValueKey('source:$f'),
          file: video(f),
          at: monitor.t,
          playing: monitor.playing,
          volume: volume,
          card: Center(
            child: Text(f.split('/').last, style: const TextStyle(color: Kc.muted)),
          ),
        ),
        _ => Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(painter: _SoundPainter(wave, monitor.t, monitor.markIn, monitor.markOut, monitor.duration)),
            Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Text(f.split('/').last, style: const TextStyle(color: Kc.muted)),
              ),
            ),
            SoundBank(
              sounds: [PreviewSound('music', f, 'source:$f', monitor.t, volume, false)],
              playing: monitor.playing,
              file: video,
            ),
          ],
        ),
      },
    );
  }
}

class _SoundPainter extends CustomPainter {
  final Waveform? wave;
  final double t;
  final double? markIn, markOut, duration;
  _SoundPainter(this.wave, this.t, this.markIn, this.markOut, this.duration);

  @override
  void paint(Canvas canvas, Size size) {
    final d = duration ?? wave?.seconds ?? 0;
    if (d <= 0) return;
    final mid = size.height / 2;
    final w = wave;
    final a = markIn, b = markOut;
    if (a != null || b != null) {
      final x0 = (a ?? 0) / d * size.width, x1 = (b ?? d) / d * size.width;
      canvas.drawRect(Rect.fromLTRB(x0, 0, x1, size.height), Paint()..color = Kc.pink.withValues(alpha: 0.14));
    }
    if (w != null) {
      final paint = Paint()
        ..color = const Color(0xFF9B7FD6)
        ..strokeWidth = 1.5;
      for (var x = 0.0; x < size.width; x += 2) {
        final v = (w.peak(x / size.width * d, (x + 2) / size.width * d) / w.maxPeak).clamp(0.0, 1.0);
        final h = math.max(0.5, v * (mid - 10));
        canvas.drawLine(Offset(x, mid - h), Offset(x, mid + h), paint);
      }
    }
    final mark = Paint()
      ..color = Kc.pink
      ..strokeWidth = 2;
    for (final m in [a, b]) {
      if (m != null) canvas.drawLine(Offset(m / d * size.width, 0), Offset(m / d * size.width, size.height), mark);
    }
    final x = t / d * size.width;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = Kc.softRed
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_SoundPainter o) =>
      o.t != t || o.wave != wave || o.markIn != markIn || o.markOut != markOut || o.duration != duration;
}

/// "0:03.2 / 0:12.0 (in 0:01.0, out 0:09.0)" for the monitor.
String sourceTimes(SourceMonitor m) {
  final marks = [if (m.markIn != null) 'in ${clock(m.markIn!)}', if (m.markOut != null) 'out ${clock(m.markOut!)}'];
  return '${clock(m.t)} / ${m.duration == null ? '…' : clock(m.duration!)}${marks.isEmpty ? '' : '   ${marks.join(', ')}'}';
}
