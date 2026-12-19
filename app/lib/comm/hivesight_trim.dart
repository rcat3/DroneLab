/// Cutting a recording's videos down to the part its cues use, for a recording that's already made
/// (the manager's Trim, the editor's save). ffmpeg does the cutting (a stream copy: nothing is
/// re-encoded) and this works out what to keep and hashes what it makes. The same rules as the sender's
/// trim.py, which the authoring server still uses (tools/hivesight-sender/tests/trim_cases.json checks both).
/// A video can be inside another recording's zip: it is read from there where ffmpeg can, else copied out.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'hivesight_recording.dart';
import 'hivesight_recording_writer.dart';
import 'media_tools.dart';

/// The recording's files after trimming: [files] has the cut copies in place of the videos they
/// replace. Call [dispose] when the recording has been written (the copies are in a temporary folder).
class TrimOutcome {
  /// The cut timeline; for a story, empty: its scenes are in [scenes].
  final String timeline;
  final Map<String, String> scenes;
  final List<EditedMedia> files;
  final int before;
  final int after;
  final Directory _dir;
  TrimOutcome(this.timeline, this.files, this.before, this.after, this._dir, {this.scenes = const {}});

  Future<void> dispose() async {
    try {
      await _dir.delete(recursive: true);
    } catch (_) {}
  }
}

/// Whether videos can be cut here: on a computer, where ffmpeg is (bundled on Windows).
bool get canTrimVideos => Platform.isLinux || Platform.isWindows || Platform.isMacOS;

const _marginS = 1.5; // kept after the last moment a video is used (the decoder runs a little ahead)
const _worthIt = 0.8; // only trimmed if what's used is less than this part of the video
const _lookBackS = 120.0; // how far before the start to look for a keyframe

double _num(Object? v, [double dflt = 0]) => v is num ? v.toDouble() : (v is String ? double.tryParse(v) ?? dflt : dflt);

/// The (first, last) second of each video file [timeline]'s picture cues play, or null for a file that must stay
/// whole (it loops, or the timeline uses it another way). [tail] is for a scene of a story: the picture showing when
/// the scene ends may play on into the next scene: that many seconds more, or null to keep the whole of it.
Map<String, (double, double)?> trimSpans(Map<String, dynamic> timeline, {double? tail = 0.0}) {
  final out = <String, (double, double)?>{};
  _Cur? cur;
  final events = [for (final e in (timeline['events'] as List? ?? const [])) (e as Map).cast<String, dynamic>()];
  var endT = 0.0;
  for (final e in events) {
    endT = math.max(endT, _num(e['t']));
  }

  void widen(String name, double lo, double hi) {
    if (out.containsKey(name) && out[name] == null) return;
    final (a, b) = out[name] ?? (lo, hi);
    out[name] = (math.min(a, lo), math.max(b, hi));
  }

  void advance(double t) {
    final c = cur;
    if (c == null) return;
    if (!c.paused && t > c.last) c.pos += t - c.last;
    c.last = math.max(c.last, t);
    widen(c.name, c.pos, c.pos);
  }

  for (final e in events) {
    final t = _num(e['t']);
    final kind = e['type'];
    if (kind == 'picture') {
      final tr = (e['transition'] as Map?) ?? const {};
      advance(t + _num(tr['s']));
      final src = (e['source'] as Map?) ?? const {};
      if (src['kind'] == 'file') {
        final name = src['file'] as String;
        final start = _num(src['from_s']);
        cur = _Cur(name, start, t);
        widen(name, start, start);
        final loop = src['loop'];
        if (loop != null && loop != false && loop != 0) out[name] = null;
      } else {
        cur = null;
      }
    } else if (kind == 'video' && cur != null) {
      advance(t);
      final c = cur;
      if (e.containsKey('seek')) {
        c.pos = _num(e['seek']);
        widen(c.name, c.pos, c.pos);
      }
      if (e.containsKey('paused')) {
        final p = e['paused'];
        c.paused = p != null && p != false && p != 0;
      }
    }
  }
  advance(endT + _marginS);
  final c = cur;
  if (c != null) {
    if (tail == null) {
      out[c.name] = null;
    } else if (tail > 0) {
      widen(c.name, c.pos, c.pos + tail);
    }
  }
  // A file the sound cues also play (not a video's own sound) is left whole
  for (final e in events) {
    if (e['type'] == 'audio' && out.containsKey(e['file'])) out[e['file'] as String] = null;
  }
  return {for (final k in out.entries) k.key: k.value == null ? null : (k.value!.$1, k.value!.$2 + _marginS)};
}

class _Cur {
  final String name;
  double pos;
  double last;
  bool paused = false;
  _Cur(this.name, this.pos, this.last);
}

double _transitionS(Object? obj) {
  var best = 0.0;
  if (obj is Map) {
    final tr = obj['transition'];
    if (tr is Map) best = _num(tr['s']);
    for (final v in obj.values) {
      best = math.max(best, _transitionS(v));
    }
  } else if (obj is List) {
    for (final v in obj) {
      best = math.max(best, _transitionS(v));
    }
  }
  return best;
}

/// [trimSpans] over several timelines (a story's scenes share their videos): the part of each file any of them uses,
/// or null if one needs all of it. With more than one timeline (or a named one) they are a story's scenes: the picture
/// showing when a scene ends plays on through the longest transition, and if some scene starts with no picture of its
/// own (it carries the last one on), that picture is kept whole.
Map<String, (double, double)?> mergedTrimSpans(Map<String, Map<String, dynamic>> timelines, [Map<String, dynamic>? graph]) {
  final out = <String, (double, double)?>{};
  final story = timelines.length > 1 || !timelines.containsKey('');
  double? tail = 0.0;
  if (story) {
    bool hasOpening(Map<String, dynamic> tl) => [for (final e in (tl['events'] as List? ?? const [])) e as Map]
        .any((e) => e['type'] == 'picture' && _num(e['t']) <= 0.05);
    final bare = timelines.values.any((tl) => !hasOpening(tl));
    tail = bare ? null : [for (final tl in timelines.values) _transitionS(tl), _transitionS(graph ?? const {})].reduce(math.max);
  }
  for (final tl in timelines.values) {
    for (final e in trimSpans(tl, tail: tail).entries) {
      final name = e.key, used = e.value;
      if (out.containsKey(name) && out[name] == null) continue;
      final old = out[name];
      if (used == null || !out.containsKey(name)) {
        out[name] = used;
      } else {
        out[name] = (math.min(old!.$1, used.$1), math.max(old.$2, used.$2));
      }
    }
  }
  return out;
}

/// The timeline with each trimmed video's places moved back by where its copy begins ([starts], by file name).
Map<String, dynamic> shiftTimeline(Map<String, dynamic> timeline, Map<String, double> starts) {
  final tl = (jsonDecode(jsonEncode(timeline)) as Map).cast<String, dynamic>();
  String? cur;
  double r3(double v) => (v * 1000).round() / 1000;
  for (final raw in (tl['events'] as List? ?? const [])) {
    final e = (raw as Map).cast<String, dynamic>();
    if (e['type'] == 'picture') {
      final src = ((e['source'] as Map?) ?? const {}).cast<String, dynamic>();
      cur = src['kind'] == 'file' ? src['file'] as String? : null;
      if (cur != null && starts.containsKey(cur)) {
        src['from_s'] = r3(math.max(0.0, _num(src['from_s']) - starts[cur]!));
      }
    } else if (e['type'] == 'video' && e.containsKey('seek') && cur != null && starts.containsKey(cur)) {
      e['seek'] = r3(math.max(0.0, _num(e['seek']) - starts[cur]!));
    }
  }
  return tl;
}

Future<String?> _run(List<String> args, Duration timeout) async {
  try {
    final p = await Process.start(args.first, args.sublist(1));
    final out = StringBuffer();
    final outDone = p.stdout.transform(utf8.decoder).forEach(out.write);
    p.stderr.drain<void>();
    final code = await p.exitCode.timeout(timeout, onTimeout: () {
      p.kill();
      return -1;
    });
    await outDone;
    return code == 0 ? out.toString() : null;
  } on ProcessException {
    return null;
  }
}

Future<double?> _duration(String url) async {
  final out = await _run([
    mediaTool('ffprobe'), '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', url, //
  ], const Duration(seconds: 60));
  return out == null ? null : double.tryParse(out.trim());
}

/// The time of the last video keyframe at or before [t].
Future<double?> _keyframeBefore(String url, double t) async {
  final lo = math.max(0.0, t - _lookBackS);
  final out = await _run([
    mediaTool('ffprobe'), '-v', 'error', '-select_streams', 'v:0', //
    '-read_intervals', '${lo.toStringAsFixed(3)}%${(t + 0.05).toStringAsFixed(3)}',
    '-show_entries', 'packet=pts_time,flags', '-of', 'csv=p=0', url,
  ], const Duration(seconds: 120));
  double? best;
  for (final line in (out ?? '').split('\n')) {
    final parts = line.trim().split(',');
    if (parts.length >= 2 && parts[1].contains('K')) {
      final k = double.tryParse(parts[0]);
      if (k != null && k <= t + 0.001) best = best == null ? k : math.max(best, k);
    }
  }
  return best;
}

/// A stream copy of [length] seconds from [start] (a keyframe): first video, first sound.
Future<bool> _cut(String src, String dest, double start, double length) async {
  final out = await _run([
    mediaTool('ffmpeg'), '-v', 'error', '-y', '-ss', start.toStringAsFixed(3), '-i', src, //
    '-t', length.toStringAsFixed(3), '-map', '0:v:0', '-map', '0:a:0?', '-c', 'copy', '-sn', '-dn',
    '-avoid_negative_ts', 'make_zero', dest,
  ], const Duration(minutes: 30));
  if (out == null) return false;
  final f = File(dest);
  return f.existsSync() && f.lengthSync() > 0;
}

/// What ffmpeg reads [m] from: its file, or, for a video inside another recording's zip, ffmpeg's subfile protocol, so
/// nothing is unpacked first. Where that can't be said (Windows paths, or the protocol's own punctuation in the path),
/// the piece is copied out into [workdir] instead.
Future<String> _sourceUrl(EditedMedia m, String workdir) async {
  if (m.offset == 0 && m.size == await File(m.path).length()) return m.path;
  if (Platform.isWindows || m.path.contains(RegExp(r'[,:|]'))) {
    final dest = '$workdir${Platform.pathSeparator}part-${m.name.split(RegExp(r'[\\/]')).last}';
    final f = await File(m.path).open();
    final o = await File(dest).open(mode: FileMode.write);
    try {
      await f.setPosition(m.offset);
      var left = m.size;
      while (left > 0) {
        final chunk = await f.read(math.min(left, 1 << 20));
        if (chunk.isEmpty) break;
        await o.writeFrom(chunk);
        left -= chunk.length;
      }
    } finally {
      await f.close();
      await o.close();
    }
    return dest;
  }
  return 'subfile,,start,${m.offset},end,${m.offset + m.size},,:${m.path}';
}

/// Cuts each video in [files] that [timelineText] uses part of. Null if nothing would be saved (the videos
/// loop, are mostly used, or there aren't any). [progress] hears what's being done and how far (0 to 1, or null).
///
/// A story gives [sceneTexts] (its scenes' timelines by file name) and its [graphText] instead of a timeline: a video
/// the scenes share is cut once, to the part any scene uses.
Future<TrimOutcome?> trimVideos({
  String timelineText = '',
  Map<String, String>? sceneTexts,
  String? graphText,
  required List<EditedMedia> files,
  required void Function(String text, double? fraction) progress,
}) async {
  if (!canTrimVideos) {
    throw const RecordingException("Cutting videos needs ffmpeg, which is only on computers");
  }
  final dir = await Directory.systemTemp.createTemp('hivesight-trim');
  var keep = false;
  try {
    final timelines = sceneTexts != null
        ? {for (final e in sceneTexts.entries) e.key: (jsonDecode(e.value) as Map).cast<String, dynamic>()}
        : {'': (jsonDecode(timelineText) as Map).cast<String, dynamic>()};
    final graph = sceneTexts != null ? (jsonDecode(graphText ?? '{}') as Map).cast<String, dynamic>() : null;
    final byName = {for (final f in files) f.name: f};
    final todo = [
      for (final e in mergedTrimSpans(timelines, graph).entries)
        if (e.value != null && byName.containsKey(e.key)) (e.key, e.value!),
    ];
    final starts = <String, double>{};
    final cut = <String, String>{};
    for (var i = 0; i < todo.length; i++) {
      final (name, used) = todo[i];
      progress('Cutting video ${i + 1} of ${todo.length}', i / todo.length);
      final m = byName[name]!;
      final url = await _sourceUrl(m, dir.path);
      final total = await _duration(url);
      if (total == null || total <= 0 || (used.$2 - used.$1) >= _worthIt * total) continue;
      final k = await _keyframeBefore(url, used.$1);
      if (k == null) continue;
      final end = math.min(total, used.$2);
      final dest = '${dir.path}${Platform.pathSeparator}${name.split(RegExp(r'[\\/]')).last}';
      if (!await _cut(url, dest, k, end - k)) continue;
      if (File(dest).lengthSync() >= m.size * _worthIt) continue;
      starts[name] = k;
      cut[name] = dest;
    }
    if (starts.isEmpty) return null;
    progress('Checking the cut videos', null);
    var before = 0, after = 0;
    final out = <EditedMedia>[];
    for (final f in files) {
      final path = cut[f.name];
      if (path == null) {
        out.add(f);
      } else {
        final m = await EditedMedia.fromFile(f.name, path);
        before += f.size;
        after += m.size;
        out.add(m);
      }
    }
    keep = true;
    return TrimOutcome(
      sceneTexts == null ? jsonEncode(shiftTimeline(timelines['']!, starts)) : '',
      out,
      before,
      after,
      dir,
      scenes: sceneTexts == null ? const {} : {for (final e in timelines.entries) e.key: jsonEncode(shiftTimeline(e.value, starts))},
    );
  } finally {
    if (!keep) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }
}
