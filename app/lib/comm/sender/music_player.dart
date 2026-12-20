/// The Guide's music: files played to the Vessels through the media mixer, with a queue and a crossfade from one
/// track into the next. The Dart counterpart of tools/hivesight-sender/music.py.
///
/// A track is one ffmpeg decoding to 48 kHz stereo s16le on its stdout, as fast as the mixer's ring for it has
/// room: when the ring is full the pipe isn't read, and ffmpeg waits. Pausing is the mixer not taking from the
/// ring; seeking is a new ffmpeg at the new place.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'media_mixer.dart';

const audioExts = {
  '.mp3', '.flac', '.ogg', '.opus', '.wav', '.m4a', '.aac', '.wma', '.oga', '.mka', '.aif', '.aiff', //
};

/// The sound files under [dir] as names relative to it, sorted without regard to case (run in an isolate: a
/// music folder can be big).
List<String> scanAudio(String dir, {int limit = 4000}) {
  final d = Directory(dir);
  if (!d.existsSync()) return const [];
  final base = d.path.endsWith(Platform.pathSeparator) ? d.path : '${d.path}${Platform.pathSeparator}';
  final out = <String>[];
  try {
    for (final e in d.listSync(recursive: true, followLinks: false)) {
      if (e is! File || !e.path.startsWith(base)) continue;
      final rel = e.path.substring(base.length);
      final name = rel.split(RegExp(r'[\\/]')).last;
      final dot = name.lastIndexOf('.');
      if (name.startsWith('.') || dot < 0 || !audioExts.contains(name.substring(dot).toLowerCase())) continue;
      out.add(rel.replaceAll('\\', '/'));
      if (out.length >= limit) break;
    }
  } on FileSystemException catch (_) {}
  out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return out;
}

/// One track being played.
class PlayingTrack {
  PlayingTrack(this.name, this.path, this.track);

  final String name, path;
  final MixTrack track;
  Process? _p;
  StreamSubscription<List<int>>? _sub;
  int _run = 0;
  double _from = 0;
  bool decoded = false, paused = false, leaving = false, stopped = false, gotSound = false;
  double duration = 0;
  final StringBuffer err = StringBuffer();

  double get position => _from + track.consumed / mixRate;

  Future<void> spawn(String ffmpeg, double from, void Function(String why) onError) async {
    _kill();
    final run = ++_run;
    _from = from;
    decoded = false;
    gotSound = false;
    err.clear();
    track.clear();
    track.prefillFrames = mixRate ~/ 20;
    final p = await Process.start(ffmpeg, [
      '-hide_banner', '-loglevel', 'error', '-nostdin',
      if (from > 0) ...['-ss', from.toStringAsFixed(3)],
      '-i', path,
      '-vn', '-sn', '-dn', '-ac', '2', '-ar', '48000', '-f', 's16le', 'pipe:1',
    ]);
    // Stopped, or moved on again, while it was starting
    if (run != _run || stopped) {
      p.kill();
      return;
    }
    _p = p;
    track.onDrain = () {
      if (run == _run && (_sub?.isPaused ?? false) && track.buffered < mixRate * 2) _sub?.resume();
    };
    _sub = p.stdout.listen((c) {
      if (run != _run) return;
      gotSound = true;
      track.pushBytes(c is Uint8List ? c : Uint8List.fromList(c));
      if (track.buffered > mixRate * 4) _sub?.pause();
    }, onDone: () {
      if (run != _run) return;
      decoded = true;
      track.prefillFrames = 1; // a short file's tail still plays
      if (!gotSound && err.isNotEmpty) onError(err.toString().trim());
    });
    p.stderr.transform(utf8.decoder).listen((s) {
      if (err.length < 2000) err.write(s);
    });
  }

  void _kill() {
    _run++;
    _sub?.cancel();
    _sub = null;
    _p?.kill();
    _p = null;
  }

  void setPaused(bool on) {
    paused = on;
    track.paused = on;
  }

  void stop(MediaMixer mixer) {
    stopped = true;
    _kill();
    mixer.drop(track.id);
  }
}

class MusicPlayer {
  MusicPlayer({
    required this.mixer,
    required this.ffmpeg,
    required this.folder,
    required this.settings,
    required this.notify,
    required this.duration,
    this.onEvent,
  });

  final MediaMixer mixer;

  /// What the player does, for a recording: {event: play, path, from_s, gain, fade_s} or {event: stop, fade_s}.
  final void Function(Map<String, dynamic> event)? onEvent;
  final String Function() ffmpeg;

  /// The music folder (may change).
  final String Function() folder;

  /// The music section of the sender's state: vol, xfade_s, at_end.
  final Map<String, dynamic> Function() settings;
  final void Function(String text) notify;
  final Future<double> Function(String path) duration;

  final List<String> queue = [];
  PlayingTrack? current;
  final List<PlayingTrack> _leaving = [];
  Timer? _ticker;
  int _n = 0;

  // ----- the queue -----

  /// The file [name] means: a full path as picked, else a name in the music folder.
  File? resolve(String name) {
    if (RegExp(r'^([a-zA-Z]:[\\/]|[\\/])').hasMatch(name)) {
      final f = File(name);
      return f.existsSync() ? f : null;
    }
    if (name.contains('..')) return null;
    final f = File('${folder()}${Platform.pathSeparator}$name');
    return f.existsSync() ? f : null;
  }

  void enqueue(String name) {
    if (resolve(name) == null) {
      notify('Not found in the music folder: $name');
      return;
    }
    queue.add(name);
  }

  void remove(int index) {
    if (index >= 0 && index < queue.length) queue.removeAt(index);
  }

  void move(int src, int dst) {
    if (src < 0 || src >= queue.length) return;
    final item = queue.removeAt(src);
    queue.insert(math.max(0, math.min(dst, queue.length)), item);
  }

  void clear() => queue.clear();

  // ----- playing -----

  double _vol() => (settings()['vol'] as num?)?.toDouble() ?? 0.8;
  double _xfade() => math.max(0.0, (settings()['xfade_s'] as num?)?.toDouble() ?? 4.0);

  /// Start [name] now: the track playing goes out as this one comes in.
  Future<void> play(String name, {double? fade}) async {
    final f = resolve(name);
    if (f == null) {
      notify('Not found in the music folder: $name');
      return;
    }
    final xf = fade ?? _xfade();
    final track = mixer.track('music${++_n}', prefillFrames: mixRate ~/ 20);
    final p = PlayingTrack(name, f.path, track)..track.master = _vol();
    final old = current;
    current = p;
    onEvent?.call({'event': 'play', 'path': f.path, 'from_s': 0.0, 'gain': _vol(), 'fade_s': xf});
    if (old != null && xf > 0) {
      track.gain = 0;
      track.fadeTo(1, xf);
      _leave(old, xf);
    } else if (old != null) {
      _leave(old, 0);
    }
    _startTicker();
    try {
      await p.spawn(ffmpeg(), 0, (why) => _error(p, why));
    } catch (e) {
      notify("Can't play $name: $e");
      if (current == p) current = null;
      p.stop(mixer);
      return;
    }
    unawaited(duration(f.path).then((d) => p.duration = d));
  }

  void _leave(PlayingTrack old, double secs) {
    old.leaving = true;
    old.track.fadeTo(0, secs);
    _leaving.add(old);
    Timer(Duration(milliseconds: ((secs + 0.4) * 1000).round()), () {
      _leaving.remove(old);
      old.stop(mixer);
    });
  }

  /// The next queued track now, crossfaded. With none queued, nothing.
  void next() {
    if (queue.isNotEmpty) unawaited(play(queue.removeAt(0)));
  }

  void pause(bool on) => current?.setPaused(on);

  Future<void> seek(double seconds) async {
    final c = current;
    if (c == null) return;
    var s = math.max(0.0, seconds);
    if (c.duration > 0) s = math.min(s, math.max(0.0, c.duration - 0.2));
    try {
      await c.spawn(ffmpeg(), s, (why) => _error(c, why));
    } catch (e) {
      notify("Can't seek: $e");
    }
  }

  void stop() {
    final old = current;
    current = null;
    if (old != null) {
      _leave(old, math.min(_xfade(), 1.5));
      onEvent?.call({'event': 'stop', 'fade_s': math.min(_xfade(), 1.5)});
    }
  }

  void shutdown() {
    _ticker?.cancel();
    _ticker = null;
    current?.stop(mixer);
    current = null;
    for (final p in _leaving.toList()) {
      p.stop(mixer);
    }
    _leaving.clear();
  }

  // ----- by itself -----

  void _startTicker() => _ticker ??= Timer.periodic(const Duration(milliseconds: 100), (_) => _tick());

  void _tick() {
    final cur = current;
    if (cur == null) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    cur.track.master = _vol();
    for (final l in _leaving) {
      l.track.master = _vol();
    }
    if (cur.paused || cur.leaving) return;
    // The file's end reached by the mixer (the decoder's long done): on to the next, or round again
    if (cur.decoded && cur.track.buffered == 0 && cur.gotSound) {
      _ended(cur);
      return;
    }
    final dur = cur.duration;
    if (dur > 0) {
      final left = dur - cur.position;
      // A track shorter than twice the crossfade can't fade out before it's half over
      if (left <= math.min(_xfade(), dur / 2) + 0.05 && cur.position > 0.5) {
        if (queue.isNotEmpty) {
          next();
        } else if (settings()['at_end'] == 'loop') {
          unawaited(play(cur.name));
        }
      }
    }
  }

  void _ended(PlayingTrack p) {
    if (p != current) return;
    if (queue.isNotEmpty) {
      next();
    } else if (settings()['at_end'] == 'loop') {
      unawaited(play(p.name, fade: 0));
    } else {
      current = null;
      p.stop(mixer);
    }
  }

  void _error(PlayingTrack p, String message) {
    notify("Can't play ${p.name}: ${message.split('\n').last}");
    if (p == current) current = null;
    p.stop(mixer);
    if (queue.isNotEmpty) next();
  }

  /// For the Guide: the queue and what's playing.
  Map<String, dynamic> status() {
    final cur = current;
    return {
      'dir': folder(),
      'queue': List<String>.of(queue),
      'current': cur == null
          ? null
          : {
              'name': cur.name,
              'position': double.parse(cur.position.toStringAsFixed(1)),
              'duration': double.parse(cur.duration.toStringAsFixed(1)),
              'paused': cur.paused,
            },
    };
  }
}
