/// Records a live session as a timeline: a tap on the Guide's cues (the port of tools/hivesight-sender/recorder.py).
///
///     final rec = Recorder(state, wordCues);
///     rec.start(onAir: ..., music: ...);   // snapshots what's set and showing now
///     rec.tap(cue);                        // every recordable cue that runs is logged, with its time
///     final timeline = rec.stop();
///
/// The result is the recording format's timeline (docs/development/hivesight-recordings.md), the same JSON as the
/// Python sender's, so the Recordings manager, the editors and the phones play it. Only what a recording may hold is
/// kept ([recordingSections]); a slider dragged is thinned to about ten values a second, and its last value kept.
library;

import 'dart:async';

const recordingSections = ['mix', 'beats', 'fx', 'spiral', 'photic', 'image', 'color'];
const recordingFormat = 1;
const _minGapS = 0.1; // between recorded values of one setting

double _r(double v, int places) {
  final k = [1, 10, 100, 1000][places];
  return (v * k).round() / k;
}

class Recorder {
  Recorder(this.state, this.wordCues, {double Function()? clock})
    : _clock = clock ?? _stopwatchClock();

  static double Function() _stopwatchClock() {
    final w = Stopwatch()..start();
    return () => w.elapsedMicroseconds / 1e6;
  }

  final Map<String, dynamic> state;
  final Map<int, Map<String, dynamic>> wordCues;
  final double Function() _clock;

  bool on = false;
  final List<Map<String, dynamic>> events = [];
  Map<String, dynamic> startState = {};

  /// A cue came from something other than the Guide page (the API, later).
  bool scripted = false;

  /// The one Vessel whose toys are recorded.
  String? toysFor;

  /// Name in the recording -> the file's path here.
  final Map<String, String> media = {};

  double _t0 = 0;
  final Map<String, double> _last = {};
  final Map<String, (double, Object?)> _held = {};
  final Map<String, Timer> _timers = {};

  double elapsed() => on ? (_clock() - _t0).clamp(0.0, double.infinity) : 0.0;

  /// [onAir]: what's on the picture now (see [picture]), so it starts with it; [music]: what's playing now (see [musicEvent]).
  void start({Map<String, dynamic>? onAir, Map<String, dynamic>? music, bool videoPaused = false}) {
    if (on) return;
    on = true;
    scripted = false;
    events.clear();
    media.clear();
    toysFor = null;
    _last.clear();
    _held.clear();
    _t0 = _clock();
    startState = {
      for (final s in recordingSections)
        if (state[s] is Map) s: _copy(state[s]),
    };
    // What's showing now starts the recording with it
    for (final layer in wordCues.keys.toList()..sort()) {
      events.add({...wordCues[layer]!, 't': 0.0});
    }
    if (onAir != null) picture(onAir, cut: true);
    if (music != null) musicEvent({'event': 'play', ...music});
    if (videoPaused) events.add({'t': 0.0, 'type': 'video', 'paused': true});
  }

  static dynamic _copy(Object? v) => v is Map
      ? {for (final e in v.entries) e.key: _copy(e.value)}
      : v is List
      ? [for (final x in v) _copy(x)]
      : v;

  /// What's now on the picture: {kind: file|image|color|black, path?, layout?, ...}. The transition is the switcher's,
  /// as it is now; files are named for the recording.
  void picture(Map<String, dynamic> desc, {bool cut = false}) {
    if (!on) return;
    final src = {
      for (final e in desc.entries)
        if (e.key != 'path') e.key: e.value,
    };
    if (desc['path'] != null) src['file'] = mediaName('${desc['path']}');
    final sw = state['switch'] is Map ? state['switch'] as Map : const {};
    var effect = '${sw['effect'] ?? 'cut'}';
    final secs = (sw['secs'] as num?)?.toDouble() ?? 0;
    if (!const ['cut', 'fade', 'dissolve'].contains(effect)) effect = 'fade';
    final t = cut ? 0.0 : elapsed();
    events.add({
      't': _r(t, 3),
      'type': 'picture',
      'source': src,
      'transition': {'effect': cut || effect == 'cut' ? 'cut' : effect, 's': cut || effect == 'cut' ? 0 : _r(secs, 2)},
    });
  }

  /// The music player's doing: {event: play, path, from_s, gain, fade_s} or {event: stop, fade_s}.
  void musicEvent(Map<String, dynamic> ev) {
    if (!on) return;
    final t = _r(elapsed(), 3);
    final fade = _r((ev['fade_s'] as num?)?.toDouble() ?? 0, 2);
    if (ev['event'] == 'play') {
      events.add({
        't': t,
        'type': 'audio',
        'track': 'music',
        'file': mediaName('${ev['path']}'),
        'from_s': _r((ev['from_s'] as num?)?.toDouble() ?? 0, 2),
        'gain': _r((ev['gain'] as num?)?.toDouble() ?? 1, 3),
        'fade_s': fade,
      });
    } else if (ev['event'] == 'stop') {
      events.add({'t': t, 'type': 'audio_stop', 'track': 'music', 'fade_s': fade});
    }
  }

  /// The Guide's voice, recorded in [path], has begun (now, on the recording's clock).
  void voice(String path) {
    if (on) {
      events.add({'t': _r(elapsed(), 3), 'type': 'audio', 'track': 'voice', 'file': mediaName(path), 'from_s': 0});
    }
  }

  /// The name [path] has inside the recording: media/NN-name, the same file the same name.
  String mediaName(String path) {
    for (final e in media.entries) {
      if (e.value == path) return e.key;
    }
    var base = path.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (base.length > 60) base = base.substring(0, 60);
    final name = 'media/${(media.length + 1).toString().padLeft(2, '0')}-$base';
    media[name] = path;
    return name;
  }

  /// Ends it and returns the timeline (with an `end` after the last cue).
  Map<String, dynamic> stop() {
    if (!on) return {};
    on = false;
    final t = _clock() - _t0;
    for (final h in _timers.values) {
      h.cancel();
    }
    _timers.clear();
    for (final key in _held.keys.toList()) {
      _emitHeld(key, t);
    }
    // held values are late by up to _minGapS; a stable sort keeps the order of equal times
    final sorted = [
      for (var i = 0; i < events.length; i++) (i, events[i]),
    ]..sort((a, b) {
      final c = (a.$2['t'] as num).compareTo(b.$2['t'] as num);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    final out = [for (final e in sorted) e.$2, {'t': _r(t, 3), 'type': 'end'}];
    return {'format': recordingFormat, 'start': startState, 'events': out};
  }

  Map<String, dynamic> status() => {'on': on, 'elapsed': on ? _r(elapsed(), 1) : 0.0, 'events': events.length};

  /// A cue the Guide ran (its message, with `type`): kept if it's one a recording holds. [fromGuide] false: a script's.
  void tap(Map<String, dynamic> cue, {bool fromGuide = true}) {
    if (!on) return;
    final t = elapsed();
    if (!fromGuide) scripted = true;
    switch (cue['type']) {
      case 'set':
        _set(cue['path'], cue['value'], t);
      case 'set_many':
        final v = cue['values'];
        if (v is Map) {
          for (final e in v.entries) {
            _set(e.key, e.value, t);
          }
        }
      case 'ramp':
        final path = cue['path'];
        if (path is String &&
            cue['to'] is num &&
            cue['s'] is num &&
            recordingSections.contains(path.split('.').first)) {
          _held.remove(path);
          events.add({'t': _r(t, 3), 'type': 'ramp', 'path': path, 'to': cue['to'], 's': cue['s']});
        }
      case 'media_seek':
        if (cue['pos'] is num) events.add({'t': _r(t, 3), 'type': 'video', 'seek': (cue['pos'] as num).toDouble()});
      case 'music_pause':
        events.add({'t': _r(t, 3), 'type': 'audio_ctl', 'track': 'music', 'paused': cue['paused'] == true});
      case 'music_seek':
        if (cue['pos'] is num) {
          events.add({'t': _r(t, 3), 'type': 'audio_ctl', 'track': 'music', 'seek': (cue['pos'] as num).toDouble()});
        }
      case 'toys':
        // A recording has one Vessel: the first whose toys were driven
        toysFor ??= cue['to'] as String?;
        if (cue['to'] == toysFor && cue['v'] is String) {
          events.add({'t': _r(t, 3), 'type': 'toys', 'v': cue['v']});
        }
      case 'words' || 'words_append' || 'words_clear':
        events.add({
          for (final e in cue.entries)
            if (!_notFields.contains(e.key)) e.key: e.value,
          't': _r(t, 3),
        });
    }
  }

  // What a message carries that isn't part of the cue
  static const _notFields = {'ref', 'at', 'in', 't'};

  void _set(Object? path, Object? value, double t) {
    if (path == 'media.paused' && value is bool) {
      events.add({'t': _r(t, 3), 'type': 'video', 'paused': value});
      return;
    }
    if (path is! String || !recordingSections.contains(path.split('.').first)) return;
    if (value is Map || value is List || value == null) return;
    if (t - (_last[path] ?? -1e9) >= _minGapS) {
      _put(path, value, t);
      return;
    }
    // Too soon after the last: keep it, and put it down shortly if nothing newer comes
    _held[path] = (t, value);
    _timers.putIfAbsent(
      path,
      () => Timer(const Duration(milliseconds: 100), () {
        _timers.remove(path);
        if (on) _emitHeld(path, elapsed());
      }),
    );
  }

  void _emitHeld(String path, double now) {
    final held = _held.remove(path);
    if (held != null) {
      final t = held.$1;
      _put(path, held.$2, t > now ? t : (now < t + _minGapS ? now : t + _minGapS));
    }
  }

  void _put(String path, Object? value, double t) {
    _held.remove(path);
    _last[path] = t;
    events.add({'t': _r(t, 3), 'type': 'set', 'path': path, 'value': value});
  }
}
