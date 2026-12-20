import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'video_out.dart';

/// Cameras for the sender that has no GStreamer: ffmpeg finds and reads them. This file is the
/// per-platform capture adapter. DirectShow (Windows) is here; avfoundation (macOS) would be
/// another [CaptureAdapter] with its own listing and input arguments, nothing else changing.
class CameraMode {
  final String format; // mjpeg or yuyv
  final int width, height;
  final List<int> fps;
  const CameraMode(this.format, this.width, this.height, this.fps);
}

class CameraInfo {
  final String id, name;
  final List<CameraMode> modes;
  const CameraInfo(this.id, this.name, this.modes);
}

/// What the Guide chose: the camera, how it's read and how its picture is laid out.
class CameraSetup {
  final String device, format, layout;
  final int width, height, fps;
  const CameraSetup({
    this.device = '',
    this.format = 'mjpeg',
    this.width = 2560,
    this.height = 720,
    this.fps = 30,
    this.layout = 'sbs',
  });

  CameraSetup.fromMessage(Map<String, dynamic> m, CameraSetup old)
      : device = m['device'] is String ? m['device'] as String : old.device,
        format = m['format'] is String ? m['format'] as String : old.format,
        layout = m['layout'] is String ? m['layout'] as String : old.layout,
        width = m['width'] is num ? (m['width'] as num).toInt() : old.width,
        height = m['height'] is num ? (m['height'] as num).toInt() : old.height,
        fps = m['fps'] is num ? (m['fps'] as num).toInt() : old.fps;

  @override
  bool operator ==(Object other) =>
      other is CameraSetup &&
      other.device == device &&
      other.format == format &&
      other.layout == layout &&
      other.width == width &&
      other.height == height &&
      other.fps == fps;
  @override
  int get hashCode => Object.hash(device, format, layout, width, height, fps);
}

abstract class CaptureAdapter {
  Future<List<CameraInfo>> list(String ffmpeg);

  /// ffmpeg's input arguments for [s] (before the output).
  List<String> input(CameraSetup s);

  static CaptureAdapter? forThisPlatform() => Platform.isWindows ? DirectShowAdapter() : null;
}

class DirectShowAdapter implements CaptureAdapter {
  /// The names of the video devices in the output of `-list_devices true -f dshow -i dummy`.
  static List<String> parseDevices(String text) {
    final out = <String>[];
    for (final line in const LineSplitter().convert(text)) {
      final m = RegExp(r'"(.+)" \(video\)').firstMatch(line);
      if (m != null && !out.contains(m.group(1))) out.add(m.group(1)!);
    }
    return out;
  }

  /// The modes in the output of `-list_options true -f dshow -i video=NAME`.
  static List<CameraMode> parseModes(String text) {
    final seen = <String, CameraMode>{};
    final re = RegExp(r'(vcodec|pixel_format)=(\w+)\s+min s=(\d+)x(\d+) fps=([\d.]+) max s=(\d+)x(\d+) fps=([\d.]+)');
    for (final line in const LineSplitter().convert(text)) {
      final m = re.firstMatch(line);
      if (m == null) continue;
      final format = m.group(2) == 'mjpeg' ? 'mjpeg' : m.group(2) == 'yuyv422' ? 'yuyv' : null;
      if (format == null || m.group(3) != m.group(6) || m.group(4) != m.group(7)) continue;
      final lo = double.parse(m.group(5)!), hi = double.parse(m.group(8)!);
      final fps = [for (final f in const [5, 10, 15, 20, 24, 25, 30, 50, 60]) if (f >= lo - 0.5 && f <= hi + 0.5) f];
      if (fps.isEmpty) continue;
      final key = '$format ${m.group(3)}x${m.group(4)}';
      seen.putIfAbsent(key, () => CameraMode(format, int.parse(m.group(3)!), int.parse(m.group(4)!), fps));
    }
    return seen.values.toList();
  }

  /// ffmpeg writes these lists on stderr and then fails: that's how they're asked for.
  Future<String> _ask(String ffmpeg, List<String> args) async {
    final r = await Process.run(ffmpeg, ['-hide_banner', ...args], stderrEncoding: const Utf8Codec(allowMalformed: true))
        .timeout(const Duration(seconds: 15));
    return '${r.stderr}';
  }

  @override
  Future<List<CameraInfo>> list(String ffmpeg) async {
    try {
      final names = parseDevices(await _ask(ffmpeg, ['-list_devices', 'true', '-f', 'dshow', '-i', 'dummy']));
      final out = <CameraInfo>[];
      for (final n in names) {
        final modes = parseModes(await _ask(ffmpeg, ['-list_options', 'true', '-f', 'dshow', '-i', 'video=$n']));
        out.add(CameraInfo(n, n, modes));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  @override
  List<String> input(CameraSetup s) => [
        // A small buffer (about half a second at most) and no look-ahead: if ffmpeg is ever behind, frames are lost, not queued into a delay
        '-fflags', 'nobuffer', '-flags', 'low_delay', '-threads', '4',
        '-f', 'dshow', '-rtbufsize', '4M',
        '-video_size', '${s.width}x${s.height}',
        '-framerate', '${s.fps}',
        if (s.format == 'mjpeg') ...['-vcodec', 'mjpeg'] else ...['-pixel_format', 'yuyv422'],
        '-i', 'video=${s.device}',
      ];
}

/// The camera as a source of the program's picture (a stereo camera's frame is the two eyes already).
FfmpegFrames cameraFrames(String ffmpeg, CaptureAdapter adapter, CameraSetup s,
        {void Function(String)? onError, void Function()? onEnd}) =>
    FfmpegFrames(ffmpeg, adapter.input(s), layoutFilter(s.layout), onError: onError, onEnd: onEnd, exclusive: true);
