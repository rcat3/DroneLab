import 'dart:convert';
import 'dart:io';

import 'video_out.dart' show eyeW, eyeH, programPad;

/// Lines up the two eyes of a stereo camera that isn't quite lined up (the port of
/// tools/hivesight-sender/stereo_calibration.py: the same files, the same windows).
///
/// A calibration is a JSON file in a folder, used for the camera whose USB id it names:
/// `{"version": 1, "usb_id": "32e4:0035", "frame": [2560, 720], "shift": {"left": [dx, dy], "right": [dx, dy]}}`.
/// `frame` is the camera mode it was measured in. `shift` is how far each eye's picture is moved, in that
/// eye's pixels (positive: right and down); the eyes' windows are smaller than the eye by twice the biggest
/// shift, so the picture is magnified a little to fill the eye again.
class StereoCalibration {
  final String usbId, file;
  final int frameW, frameH;
  final List<double> left, right;
  const StereoCalibration(this.usbId, this.file, this.frameW, this.frameH, this.left, this.right);

  static StereoCalibration? parse(Object? j, String file) {
    try {
      final m = j as Map;
      if (m['version'] != 1) return null;
      final frame = m['frame'] as List, shift = m['shift'] as Map;
      List<double> eye(Object? e) {
        final l = e as List;
        if (l.length != 2) throw const FormatException('shift');
        return [for (final v in l) (v as num).toDouble()];
      }

      if (frame.length != 2) return null;
      return StereoCalibration('${m['usb_id'] ?? ''}'.toLowerCase(), file, (frame[0] as num).toInt(),
          (frame[1] as num).toInt(), eye(shift['left']), eye(shift['right']));
    } catch (_) {
      return null;
    }
  }

  /// The calibration for the camera with USB id [usbId] ('vvvv:pppp') in [dir], or null.
  static StereoCalibration? load(String? dir, String? usbId) {
    if (dir == null || usbId == null) return null;
    final d = Directory(dir);
    if (!d.existsSync()) return null;
    final files = d.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final f in files) {
      try {
        final c = parse(jsonDecode(f.readAsStringSync()), f.path);
        if (c != null && c.usbId == usbId.toLowerCase()) return c;
      } catch (_) {}
    }
    return null;
  }

  /// Python's round(): halves go to the even number, so the windows come out as the sender's on Linux.
  static int _round(double v) {
    final f = v.floorToDouble(), d = v - f;
    if (d < 0.5) return f.toInt();
    if (d > 0.5) return f.toInt() + 1;
    return f.toInt().isEven ? f.toInt() : f.toInt() + 1;
  }

  /// Where each eye's picture is cut from a [w] x [h] side-by-side frame, as (x, y, w, h) left and right:
  /// the same size for both, whole pixels, inside their half. Null when there's nothing to correct: another
  /// camera mode than it was measured in, or no shift.
  List<List<int>>? windows(int w, int h) {
    if (w != frameW || h != frameH) return null;
    final ew = w ~/ 2, eh = h;
    final mx = [left[0].abs(), right[0].abs()].reduce((a, b) => a > b ? a : b);
    final my = [left[1].abs(), right[1].abs()].reduce((a, b) => a > b ? a : b);
    if (mx < 0.05 && my < 0.05) return null;
    final zoom = [eh / (eh - 2 * (my + 1)), ew / (ew - 2 * (mx + 1))].reduce((a, b) => a > b ? a : b);
    final cw = (ew / zoom).floor() ~/ 2 * 2, ch = (eh / zoom).floor() ~/ 2 * 2;
    final lx = _round((ew - cw) / 2 - left[0]), ly = _round((eh - ch) / 2 - left[1]);
    final rx = lx + _round(left[0] - right[0]), ry = ly + _round(left[1] - right[1]);
    int clamp(int v, int hi) => v < 0 ? 0 : (v > hi ? hi : v);
    return [
      [clamp(lx, ew - cw), clamp(ly, eh - ch), cw, ch],
      [ew + clamp(rx, ew - cw), clamp(ry, eh - ch), cw, ch],
    ];
  }

  /// The filter graph from the camera's frame to the program picture, each eye cut at its window.
  static String filter(List<List<int>> win) {
    String eye(List<int> r) => 'crop=${r[2]}:${r[3]}:${r[0]}:${r[1]},scale=$eyeW:$eyeH';
    return '[0:v]split[a][b];[a]${eye(win[0])}[l];[b]${eye(win[1])}[r];[l][r]hstack${programPad()},format=yuv420p';
  }
}
