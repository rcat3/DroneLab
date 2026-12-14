/// A recording's timeline as the editor works on it: the start state and the timed
/// cues, changed in memory and written back as the timeline text. The cues are the
/// ones the format holds (docs/development/hivesight-recordings.md); the same
/// checks the sender makes before it writes one are made here.
library;

import 'dart:convert';

/// What a recording may set (the Vessel ignores everything else).
const timelineSettingSections = ['mix', 'beats', 'fx', 'spiral', 'photic', 'image', 'color'];

const timelineEventTypes = [
  'set',
  'ramp',
  'words',
  'words_append',
  'words_clear',
  'picture',
  'audio',
  'audio_stop',
  'audio_ctl',
  'video',
  'toys',
  'end',
  // an interactive recording's (hivesight_story.dart)
  'marker',
  'set_var',
  'jump',
  'choice',
];

class TimelineDoc {
  final Map<String, dynamic> start;
  final List<Map<String, dynamic>> events;

  /// What a player does at the end: `stop` (wait there) or `loop` (begin again at once, with no gap, so the
  /// author makes the join).
  String onEnd;

  TimelineDoc(this.start, this.events, {this.onEnd = 'stop'});

  /// Reads the text of a timeline.json. Throws [FormatException] if it isn't one.
  factory TimelineDoc.parse(String text) {
    final m = jsonDecode(text);
    if (m is! Map || m['events'] is! List) throw const FormatException('Not a timeline');
    return TimelineDoc(Map<String, dynamic>.from((m['start'] as Map?) ?? const {}), [
      for (final e in m['events'] as List) Map<String, dynamic>.from(e as Map),
    ], onEnd: m['on_end'] == 'loop' ? 'loop' : 'stop');
  }

  /// The timeline.json text (the format number is added when it's signed).
  String toText() => jsonEncode({'format': 1, 'start': start, 'events': events, if (onEnd == 'loop') 'on_end': onEnd});

  TimelineDoc copy() => TimelineDoc.parse(toText());

  /// When the last cue (or ramp) ends.
  double get length {
    var end = 0.0;
    for (final e in events) {
      final t = timeOf(e) + (e['type'] == 'ramp' ? ((e['s'] as num?) ?? 0).toDouble() : 0);
      if (t > end) end = t;
    }
    return end;
  }

  static double timeOf(Map<String, dynamic> e) => ((e['t'] as num?) ?? 0).toDouble();

  /// Puts [event] in its place in time (after any at the same time). Returns where it went.
  int add(Map<String, dynamic> event) {
    final t = timeOf(event);
    var i = events.length;
    while (i > 0 && timeOf(events[i - 1]) > t) {
      i--;
    }
    events.insert(i, event);
    return i;
  }

  void removeAt(int i) => events.removeAt(i);

  /// Moves cue [i] to [t] seconds (not before 0). Returns where it is now.
  int move(int i, double t) {
    final e = events.removeAt(i);
    e['t'] = _round(t < 0 ? 0 : t);
    return add(e);
  }

  /// Moves every cue at or after [from] by [by] seconds (negative closes a gap; none go before 0).
  void shiftFrom(double from, double by) {
    for (final e in events) {
      if (timeOf(e) >= from) {
        final t = timeOf(e) + by;
        e['t'] = _round(t < 0 ? 0 : t);
      }
    }
    events.sort((a, b) => timeOf(a).compareTo(timeOf(b)));
  }

  /// Cuts the recording off at [t]: the cues after it go, a ramp that runs past it is
  /// shortened, and it ends there.
  void trim(double t) {
    events.removeWhere((e) => timeOf(e) > t || e['type'] == 'end');
    for (final e in events) {
      if (e['type'] == 'ramp') {
        final s = ((e['s'] as num?) ?? 0).toDouble();
        if (timeOf(e) + s > t) e['s'] = _round(t - timeOf(e));
      }
    }
    events.add({'t': _round(t), 'type': 'end'});
  }

  /// Takes out the stretch from [a] to [b] and closes the gap: cues inside it go, those
  /// after it come [b]-[a] seconds earlier.
  void cut(double a, double b) {
    if (b <= a) return;
    events.removeWhere((e) => timeOf(e) >= a && timeOf(e) < b && e['type'] != 'end');
    for (final e in events) {
      if (timeOf(e) >= b) e['t'] = _round(timeOf(e) - (b - a));
    }
  }

  /// The files in the recording that the cues point at.
  Set<String> get mediaUsed => {
    for (final e in events) ...[
      if (e['type'] == 'audio' && e['file'] is String) e['file'] as String,
      if (e['type'] == 'picture' && (e['source'] as Map?)?['file'] is String) (e['source'] as Map)['file'] as String,
    ],
  };

  /// Why this timeline couldn't be played, one line each (none: it's fine). [media] is the
  /// files the recording holds.
  List<String> problems(Set<String> media) {
    final out = <String>[];
    var last = 0.0;
    for (var n = 0; n < events.length; n++) {
      final e = events[n];
      final type = e['type'];
      if (!timelineEventTypes.contains(type)) {
        out.add('Cue ${n + 1}: unknown kind "$type"');
        continue;
      }
      final t = e['t'];
      if (t is! num || t < 0) {
        out.add('Cue ${n + 1}: needs a time');
        continue;
      }
      if (t < last) out.add('Cue ${n + 1}: out of order');
      last = t.toDouble();
      if ((type == 'set' || type == 'ramp') && !timelineSettingSections.contains('${e['path']}'.split('.').first)) {
        out.add('Cue ${n + 1}: "${e['path']}" can\'t be set by a recording');
      }
      if (type == 'picture') {
        final src = e['source'];
        if (src is! Map || !const ['file', 'image', 'color', 'black'].contains(src['kind'])) {
          out.add('Cue ${n + 1}: a picture needs a source');
        } else if ((src['kind'] == 'file' || src['kind'] == 'image') && !media.contains(src['file'])) {
          out.add('Cue ${n + 1}: ${src['file']} isn\'t in the recording');
        }
      }
      if (type == 'audio' && !media.contains(e['file'])) out.add('Cue ${n + 1}: ${e['file']} isn\'t in the recording');
      if (type == 'toys' && !(e['v'] is String && (e['v'] as String).isNotEmpty && (e['v'] as String).length <= 400)) {
        out.add('Cue ${n + 1}: a toys cue needs a command');
      } else if (isEstimCue(e)) {
        final b = base64Decode(e['v'] as String);
        if (!((b[0] == 0x50 && b.length == 1) || (b[0] == 0x51 && b.length == 5 && b[1] <= 100 && b[2] <= 100))) {
          out.add('Cue ${n + 1}: an E-stim cue is a stop, or a set with levels 0 to 100');
        }
      }
    }
    return out;
  }

  static double _round(double v) => (v * 1000).round() / 1000;
}

/// Whether [e] is a toys cue for the E-stim box (a stop 0x50 or a set 0x51) rather than for Vibe toys.
bool isEstimCue(Map e) {
  if (e['type'] != 'toys' || e['v'] is! String) return false;
  try {
    final b = base64Decode(e['v'] as String);
    return b.isNotEmpty && (b[0] == 0x50 || b[0] == 0x51);
  } on FormatException {
    return false;
  }
}
