/// What a recording looks like at a moment in it, worked out from its cues (the editor's preview).
/// It follows the Vessel's player: settings start from their defaults and the timeline's `start`,
/// a ramp glides from the value it found, a later set or ramp takes over, words keep their layer,
/// a picture change fades out through black and in again.
library;

import 'dart:math' as math;

import 'hivesight_timeline.dart';
import 'hivesight_toy_cue.dart';
import 'hivesight_vars.dart';
import 'patterns.dart' show PatternLibrary;

/// The defaults of the settings the preview draws (the Vessel's, for the same names).
const previewDefaults = <String, Object>{
  'fx.fade': 1.0,
  'spiral.amount': 0.0,
  'spiral.speed': 0.25,
  'spiral.arms': 3,
  'photic.on': false,
  'beats.on': false,
  'image.zoom': 1.0,
  'color.rgb': 0,
};

class PreviewWords {
  final int layer;
  final Map<String, dynamic> cue;
  final String text;

  /// How visible: 0 to 1, with the fade in and out.
  final double alpha;

  /// When they came on (seconds into the recording), for typing and the cursor.
  final double at;
  const PreviewWords(this.layer, this.cue, this.text, this.alpha, [this.at = 0]);
}

class PreviewPicture {
  final Map<String, dynamic> source;

  /// How much of it shows, 0 to 1 (a fade goes out through black and in again; a dissolve is this one
  /// coming in over [PreviewState.under]).
  final double alpha;

  /// Where a video has got to, seconds in it.
  final double videoAt;

  /// A video that is held (paused by a cue).
  final bool held;

  /// How a still was framed (zoom, x, y) when it started to go out under a dissolve or a fade: the picture going out keeps
  /// the framing it had, while the settings are already the next picture's (null: the settings as they are).
  final Map<String, double>? look;
  const PreviewPicture(this.source, this.alpha, this.videoAt, [this.held = false, this.look]);
}

/// A sound that is on at a moment: where it is in its file, how loud (the cue's gain, its fades and the
/// recording's mix settings), and whether a cue holds it.
class PreviewSound {
  final String track;
  final String file;

  /// Names it between moments: the same sound keeps its [id] while it plays.
  final String id;
  final double at;
  final double volume;
  final bool held;

  /// Where it is heard, -1 (left ear) to 1 (right ear). Only the voice is moved.
  final double pan;
  const PreviewSound(this.track, this.file, this.id, this.at, this.volume, this.held, {this.pan = 0});

  /// How loud each ear gets it (1 is as the file has it), worked out as the Vessel does.
  (double, double) get ears {
    if (pan == 0) return (volume, volume);
    final a = (pan.clamp(-1.0, 1.0) + 1) * math.pi / 4;
    return (volume * math.cos(a) * math.sqrt2, volume * math.sin(a) * math.sqrt2);
  }
}

class _Snd {
  final String track, file;
  final double start, from, gain, fadeIn;
  double offset = 0; // seconds of the file not played (held or jumped)
  double? heldAt; // where it is in the file while held
  double? stopAt;
  double stopFade = 0;
  double? outAt; // pushed off by another: when, and over how long
  double outFade = 0;
  _Snd(this.track, this.file, this.start, this.from, this.gain, this.fadeIn);

  String get id => '$track@$start:$file';

  double position(double t) => heldAt ?? from + (t - start - offset);

  /// 0 to 1 of the cue's gain; 0 once it has faded out for good.
  double envelope(double t) {
    var v = fadeIn <= 0 ? 1.0 : ((t - start) / fadeIn).clamp(0.0, 1.0);
    if (stopAt != null) v = v < _out(t, stopAt!, stopFade) ? v : _out(t, stopAt!, stopFade);
    if (outAt != null) v = v < _out(t, outAt!, outFade) ? v : _out(t, outAt!, outFade);
    return v;
  }

  static double _out(double t, double at, double fade) =>
      fade <= 0 ? (t >= at ? 0.0 : 1.0) : 1 - ((t - at) / fade).clamp(0.0, 1.0);
}

class PreviewState {
  final double t;
  final Map<String, Object> values;
  final List<PreviewWords> words;

  /// The picture showing (null: black).
  final PreviewPicture? picture;

  /// During a dissolve, the picture going out, which stays whole under [picture] while that comes in.
  final PreviewPicture? under;
  final List<PreviewSound> sounds;
  final bool toys;

  /// Where each toy channel (V1 first) has been left by the toys cues, 0 to 20, and the pattern last set.
  final List<int> toyLevels;
  final String? toyPattern;
  final bool ended;
  const PreviewState(
    this.t,
    this.values,
    this.words,
    this.picture,
    this.sounds,
    this.toys,
    this.toyLevels,
    this.toyPattern,
    this.ended, [
    this.under,
  ]);

  /// The files of the music and voice that are on (a music fading out as another comes in still counts).
  String? get music => sounds.where((x) => x.track == 'music').map((x) => x.file).lastOrNull;
  String? get voice => sounds.where((x) => x.track == 'voice').map((x) => x.file).lastOrNull;

  double number(String path, [double or = 0]) => (values[path] as num?)?.toDouble() ?? or;
  bool flag(String path) => values[path] == true || (values[path] is num && (values[path] as num) != 0);
}

PreviewState previewAt(TimelineDoc doc, double t) {
  final values = <String, Object>{...previewDefaults};
  void put(String path, Object? v) {
    if (v is num || v is bool || v is String) values[path] = v!;
  }

  doc.start.forEach((section, m) {
    if (m is Map) m.forEach((k, v) => put('$section.$k', v));
  });
  // path -> (from, to, start, seconds): a ramp still gliding
  final ramps = <String, (double, double, double, double)>{};
  final words = <int, _Words>{};
  Map<String, dynamic>? picture, before;
  final snds = <_Snd>[];
  _Snd? music, voice;
  var toys = false, ended = false;
  final toyLevels = List.filled(6, 0);
  String? toyPattern;
  double? videoPausedAt;
  var videoOffset = 0.0; // seconds of video not played (held or jumped)
  double? videoStart;
  var beforeHeld = false;
  var beforeAt = 0.0; // where the video that was on had got to when the picture changed
  Map<String, double>? beforeLook; // how a still was framed when the picture changed

  void settle(double now) {
    ramps.removeWhere((path, r) {
      if (now >= r.$3 + r.$4) {
        values[path] = r.$2;
        return true;
      }
      return false;
    });
  }

  double valueNow(String path, double now) {
    final r = ramps[path];
    if (r != null) return r.$1 + (r.$2 - r.$1) * ((now - r.$3) / r.$4).clamp(0.0, 1.0);
    return (values[path] as num?)?.toDouble() ?? 0;
  }

  for (final e in doc.events) {
    final et = TimelineDoc.timeOf(e);
    if (et > t) break;
    settle(et);
    switch (e['type']) {
      case 'set':
        final p = '${e['path']}';
        ramps.remove(p);
        put(p, e['value']);
      case 'ramp':
        final p = '${e['path']}';
        final s = ((e['s'] as num?) ?? 0).toDouble();
        final from = valueNow(p, et);
        ramps.remove(p);
        if (s <= 0) {
          put(p, e['to']);
        } else {
          values[p] = from;
          ramps[p] = (from, ((e['to'] as num?) ?? 0).toDouble(), et, s);
        }
      case 'words':
        words[(e['layer'] as num?)?.toInt() ?? -1] = _Words(e, '${e['text'] ?? ''}', et);
      case 'words_append':
        final w = words[(e['layer'] as num?)?.toInt() ?? -1];
        if (w != null) w.text += '${e['newline'] == false ? '' : '\n'}${e['text'] ?? ''}';
      case 'words_clear':
        final fade = ((e['fade'] as num?) ?? 0).toDouble();
        final layers = e['layers'];
        for (final entry in words.entries) {
          if (layers is List && !layers.contains(entry.key)) continue;
          entry.value.clearAt = et;
          entry.value.clearFade = fade;
        }
      case 'picture':
        beforeLook = {for (final k in const ['zoom', 'x', 'y']) k: valueNow('image.$k', et)};
        before = picture;
        final old = picture?['source'] as Map?;
        beforeAt = old?['kind'] == 'file'
            ? ((old?['from_s'] as num?)?.toDouble() ?? 0) + (videoPausedAt ?? (et - (videoStart ?? et) - videoOffset))
            : 0;
        beforeHeld = videoPausedAt != null;
        picture = {...e, 't': et};
        videoOffset = 0;
        videoPausedAt = null;
        videoStart = et;
      case 'video':
        final src = picture?['source'] as Map?;
        if (src?['kind'] == 'file') {
          final now = videoPausedAt ?? (et - (videoStart ?? et) - videoOffset);
          if (e['seek'] is num) {
            videoOffset =
                (et - (videoStart ?? et)) - (e['seek'] as num).toDouble() + ((src?['from_s'] as num?)?.toDouble() ?? 0);
            if (videoPausedAt != null) videoPausedAt = (e['seek'] as num).toDouble();
          } else if (e['paused'] == true && videoPausedAt == null) {
            videoPausedAt = now;
          } else if (e['paused'] == false && videoPausedAt != null) {
            videoOffset = (et - (videoStart ?? et)) - videoPausedAt;
            videoPausedAt = null;
          }
        }
      case 'audio':
        final voiceTrack = e['track'] == 'voice';
        final old = voiceTrack ? voice : music;
        final fade = ((e['fade_s'] as num?) ?? 0).toDouble();
        // one of each at a time: the one before goes as the new one comes (a cut if that has no fade in)
        if (old != null) {
          old.outAt = et;
          old.outFade = fade;
        }
        final snd = _Snd(
          voiceTrack ? 'voice' : 'music',
          '${e['file']}',
          et,
          ((e['from_s'] as num?) ?? 0).toDouble(),
          ((e['gain'] as num?) ?? 1).toDouble(),
          fade,
        );
        snds.add(snd);
        if (voiceTrack) {
          voice = snd;
        } else {
          music = snd;
        }
      case 'audio_stop':
        music?.stopAt = et;
        music?.stopFade = ((e['fade_s'] as num?) ?? 0).toDouble();
        music = null;
      case 'audio_ctl':
        final c = e['track'] == 'voice' ? voice : music;
        if (c != null) {
          if (e['seek'] is num) {
            c.offset = (et - c.start) - ((e['seek'] as num).toDouble() - c.from);
            if (c.heldAt != null) c.heldAt = (e['seek'] as num).toDouble();
          } else if (e['paused'] == true && c.heldAt == null) {
            c.heldAt = c.position(et);
          } else if (e['paused'] == false && c.heldAt != null) {
            c.offset = (et - c.start) - (c.heldAt! - c.from);
            c.heldAt = null;
          }
        }
      case 'toys':
        toys = true;
        final c = ToyCue.parse('${e['v']}');
        if (c.kind == ToyKind.stop) {
          toyLevels.fillRange(0, 6, 0);
          toyPattern = null;
        } else if (c.kind == ToyKind.set) {
          for (var i = 0; i < 6; i++) {
            if (c.mask & (1 << i) != 0) toyLevels[i] = c.levels[i];
          }
          toyPattern = c.custom
              ? (PatternLibrary.instance?.byHash(c.hashHex!)?.pattern.name ?? 'a custom pattern')
              : c.builtIn;
        }
      case 'end':
        ended = true;
    }
  }
  settle(t);
  for (final p in ramps.keys.toList()) {
    values[p] = valueNow(p, t);
  }

  final shown = <PreviewWords>[];
  for (final entry in words.entries) {
    final w = entry.value;
    final fade = ((w.cue['fade'] as num?) ?? 1).toDouble();
    var a = fade <= 0 ? 1.0 : ((t - w.at) / fade).clamp(0.0, 1.0);
    if (w.clearAt != null) {
      final out = w.clearFade <= 0 ? 0.0 : 1 - ((t - w.clearAt!) / w.clearFade).clamp(0.0, 1.0);
      if (out <= 0) continue;
      a = a < out ? a : out;
    }
    final opacity = ((w.cue['opacity'] as num?) ?? 1).toDouble();
    // {{variables}} are the Vessel's phone's to fill in: the preview shows made-up ones
    shown.add(
      PreviewWords(entry.key, w.cue, fillWordsVariables(w.text, VarsFacts.sample(elapsed: t)), a * opacity, w.at),
    );
  }

  PreviewPicture? shownPicture, underPicture;
  if (picture != null) {
    final tr = (picture['transition'] as Map?) ?? const {};
    final s = ((tr['s'] as num?) ?? 0).toDouble();
    final fading = tr['effect'] != 'cut' && s > 0;
    final p = fading ? ((t - (picture['t'] as double)) / s).clamp(0.0, 1.0) : 1.0;
    final src = Map<String, dynamic>.from(picture['source'] as Map);
    final oldSrc = before?['source'] as Map?;
    if (tr['effect'] == 'dissolve' && fading) {
      // the new one comes in over the old, which stays whole (a film that was on holds where it had got to)
      var at = 0.0;
      if (src['kind'] == 'file') {
        at =
            ((src['from_s'] as num?)?.toDouble() ?? 0) +
            (videoPausedAt ?? (t - (picture['t'] as double) - videoOffset));
        if (at < 0) at = 0;
      }
      shownPicture = PreviewPicture(src, p, at, videoPausedAt != null);
      if (p < 1 && oldSrc != null) {
        // the old film keeps playing under the dissolve, unless a cue had paused it
        final playing = !beforeHeld && oldSrc['kind'] == 'file';
        underPicture = PreviewPicture(
          Map<String, dynamic>.from(oldSrc),
          1,
          playing ? beforeAt + (t - (picture['t'] as double)) : beforeAt,
          !playing,
          beforeLook,
        );
      }
    } else if (fading && p < 0.5) {
      // still the old one on its way out
      shownPicture = oldSrc == null
          ? null
          : PreviewPicture(Map<String, dynamic>.from(oldSrc), 1 - p * 2, beforeAt, true, beforeLook);
    } else {
      final a = fading ? (p - 0.5) * 2 : 1.0;
      var at = 0.0;
      if (src['kind'] == 'file') {
        final started = picture['t'] as double;
        at = ((src['from_s'] as num?)?.toDouble() ?? 0) + (videoPausedAt ?? (t - started - videoOffset));
        if (at < 0) at = 0;
      }
      shownPicture = PreviewPicture(src, a, at, videoPausedAt != null);
    }
  }
  final sounds = <PreviewSound>[];
  for (final x in snds) {
    final env = x.envelope(t);
    if (env <= 0 && (x.stopAt != null || x.outAt != null) && t >= (x.stopAt ?? x.outAt!)) continue;
    final mix = x.track == 'voice' ? values['mix.voice_vol'] : values['mix.media_vol'];
    final master = (values['mix.master'] as num?)?.toDouble() ?? 1.0;
    final level = ((mix as num?)?.toDouble() ?? (x.track == 'voice' ? 0.9 : 1.0)) * master;
    var pan = 0.0;
    if (x.track == 'voice') {
      final sweep = (values['mix.autopan_hz'] as num?)?.toDouble() ?? 0;
      pan = sweep > 0 ? math.sin(2 * math.pi * sweep * t) : (values['mix.voice_pan'] as num?)?.toDouble() ?? 0;
    }
    sounds.add(
      PreviewSound(
        x.track,
        x.file,
        x.id,
        x.position(t).clamp(0.0, 1e9),
        x.gain * env * level,
        x.heldAt != null,
        pan: pan,
      ),
    );
  }
  return PreviewState(t, values, shown, shownPicture, sounds, toys, toyLevels, toyPattern, ended, underPicture);
}

class _Words {
  final Map<String, dynamic> cue;
  String text;
  final double at;
  double? clearAt;
  double clearFade = 0;
  _Words(this.cue, this.text, this.at);
}
