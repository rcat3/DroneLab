/// The timeline editor's own view of a recording: clips with a start and a length on tracks, as in a
/// video editor. The file format and the Vessel's player are unchanged: a recording is still a list of
/// timed cues (see [TimelineDoc]), so a [ClipDoc] is made from one when the editor opens it
/// ([ClipDoc.fromTimeline]) and flattened back into one when it is kept ([ClipDoc.toTimeline]).
///
/// How lengths come out of the cues, and go back into them:
/// - A picture or video lasts until the next `picture` cue. Where visual clips overlap, the one on the
///   upper track (lower track index) shows and the others carry on underneath: the lower one comes back
///   when the upper one ends, a video where it would have got to. A gap is black.
/// - A transition is the overlap of two pictures on the same track: where the later one starts inside the
///   earlier one, the stretch they share is the fade or dissolve, as long as the overlap ([transitionAt]).
///   The picture cue's `transition.s` is made from it when the cues are written.
/// - Words last until a `words_clear` that names their layer (the clear's fade is the clip's last
///   [Clip.fadeOut] seconds) or until other words on the layer replace them. A words track is a layer.
/// - Music lasts until an `audio_stop` (its fade is the clip's last [Clip.fadeOut] seconds) or until the
///   next music crossfades it out: clips that overlap are a crossfade as long as the overlap.
/// - Voice has no end: it plays its file.
/// - A toys clip holds its channels until it ends (a stop, or a zero-level set) or a later clip takes them
///   over: the last to start owns a channel. Its fade-out is a few stepped sets, or a plain cut.
/// - `set` is a point (length 0) and `ramp` lasts its `s`.
/// - An effect (a spiral, binaural beats...) lasts a while and holds a set of settings; it is written as `set` and
///   `ramp` cues, which carry a tag (`fxg`), and the first of them the whole clip (`fxclip`), so that opening the
///   recording again finds the effect and not a heap of settings. A toys clip with a fade in or out is kept the same
///   way (its fades are stepped sets, which look like nothing else).
/// A clip with no length ([Clip.length] null) has no end of its own: it runs to the recording's end.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'board_protocol.dart' show OthersCommand;
import 'hivesight_effects.dart';
import 'hivesight_timeline.dart';
import 'hivesight_toy_cue.dart';

/// [estim] is a stretch of the wearer's E-stim box playing one set (levels A and B, a preset, the effect): a `0x51` toys cue
/// at its start and, at its end, a set of zero (or the set of the clip that has the box then).
enum ClipKind { look, visual, words, effect, music, voice, toys, estim }

/// How long a step of a toys fade-out is, seconds.
const toyFadeStep = 0.25;

class Track {
  final ClipKind kind;

  /// For words: which layer of words this track is.
  int layer;
  Track(this.kind, {this.layer = 0});
}

class Clip {
  final ClipKind kind;
  int track;
  double start;

  /// Seconds (null: no end of its own).
  double? length;

  /// The cue that starts it, without its time.
  Map<String, dynamic> cue;

  /// Cues that act on it while it runs (a video held or jumped, music held, words added), with their time
  /// as seconds after [start].
  List<Map<String, dynamic>> subs;

  /// Words, music, toys and effects: how long the last part of the clip fades out, seconds (0: a cut).
  double fadeOut;

  /// Toys and effects: how long the first part of the clip fades in, seconds (0: at once).
  double inFade;

  Clip(
    this.kind,
    this.track,
    this.start,
    this.length,
    this.cue, {
    List<Map<String, dynamic>>? subs,
    this.fadeOut = 0,
    this.inFade = 0,
  }) : subs = subs ?? [];

  double? get end => length == null ? null : start + length!;

  Clip copy() => Clip.fromJson(toJson());

  /// How a picture comes in: 'cut', 'fade' or 'dissolve' (null: not a picture).
  String? get transition => kind == ClipKind.visual ? '${(cue['transition'] as Map?)?['effect'] ?? 'cut'}' : null;

  /// Seconds it fades in (a picture's transition, words' fade, a sound's fade_s), or null if this kind doesn't.
  double? get fadeIn => switch (kind) {
    ClipKind.visual => transition == 'cut' ? 0.0 : (((cue['transition'] as Map?)?['s']) as num?)?.toDouble() ?? 0.0,
    ClipKind.words => (cue['fade'] as num?)?.toDouble() ?? 1.0,
    ClipKind.music || ClipKind.voice => (cue['fade_s'] as num?)?.toDouble() ?? 0.0,
    ClipKind.toys || ClipKind.effect => inFade,
    _ => null,
  };

  void setFadeIn(double seconds) {
    final v = _r(math.max(0, seconds));
    switch (kind) {
      case ClipKind.visual:
        final tr = Map<String, dynamic>.from((cue['transition'] as Map?) ?? const {});
        tr['effect'] = v == 0 ? 'cut' : (tr['effect'] == null || tr['effect'] == 'cut' ? 'fade' : tr['effect']);
        tr['s'] = v;
        cue['transition'] = tr;
      case ClipKind.words:
        cue['fade'] = v;
      case ClipKind.music || ClipKind.voice:
        cue['fade_s'] = v;
      case ClipKind.toys || ClipKind.effect:
        inFade = v;
      default:
    }
  }

  /// Whether it has a fade-out that can be set (it has to end).
  bool get canFadeOut =>
      length != null &&
      (kind == ClipKind.words || kind == ClipKind.music || kind == ClipKind.toys || kind == ClipKind.effect);

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'track': track,
    'start': start,
    if (length != null) 'length': length,
    'cue': cue,
    if (subs.isNotEmpty) 'subs': subs,
    if (fadeOut != 0) 'fadeOut': fadeOut,
    if (inFade != 0) 'inFade': inFade,
  };

  factory Clip.fromJson(Map<String, dynamic> j) => Clip(
    ClipKind.values.byName(j['kind'] as String),
    j['track'] as int,
    (j['start'] as num).toDouble(),
    (j['length'] as num?)?.toDouble(),
    _clone(j['cue']) as Map<String, dynamic>,
    subs: [for (final s in (j['subs'] as List?) ?? const []) _clone(s) as Map<String, dynamic>],
    fadeOut: ((j['fadeOut'] as num?) ?? 0).toDouble(),
    inFade: ((j['inFade'] as num?) ?? 0).toDouble(),
  );
}

Object? _clone(Object? v) => v == null ? null : jsonDecode(jsonEncode(v));

double _r(double v) => (v * 1000).round() / 1000;
const _eps = 0.0005;

double _t(Map<String, dynamic> e) => TimelineDoc.timeOf(e);

int _layerOf(Map<String, dynamic> e) => (e['layer'] as num?)?.toInt() ?? -1;

class ClipDoc {
  final Map<String, dynamic> start;
  final List<Track> tracks;
  final List<Clip> clips;

  /// Toy pattern definitions (the 0x45 parts), as cues without a time; they go before the first clip that
  /// plays the pattern.
  final List<Map<String, dynamic>> parts;

  /// Cues the editor has no clip for, kept as they were (with their times).
  final List<Map<String, dynamic>> others;

  /// Where the recording is set to end at the least (null: when the last clip does). The `end` cue is always made.
  double? end;

  /// What a player does when it reaches the end: `stop` (wait there) or `loop` (start again at once, with no gap).
  String onEnd;

  ClipDoc(
    this.start,
    this.tracks,
    this.clips, {
    List<Map<String, dynamic>>? parts,
    List<Map<String, dynamic>>? others,
    this.end,
    this.onEnd = 'stop',
  }) : parts = parts ?? [],
       others = others ?? [];

  Map<String, dynamic> toJson() => {
    'start': start,
    'tracks': [
      for (final t in tracks) {'kind': t.kind.name, 'layer': t.layer},
    ],
    'clips': [for (final c in clips) c.toJson()],
    'parts': parts,
    'others': others,
    if (end != null) 'end': end,
    if (onEnd != 'stop') 'on_end': onEnd,
  };

  factory ClipDoc.fromJson(Map<String, dynamic> j) => ClipDoc(
    _clone(j['start']) as Map<String, dynamic>,
    [
      for (final t in j['tracks'] as List)
        Track(ClipKind.values.byName((t as Map)['kind'] as String), layer: (t['layer'] as num).toInt()),
    ],
    [for (final c in j['clips'] as List) Clip.fromJson(Map<String, dynamic>.from(c as Map))],
    parts: [for (final p in j['parts'] as List) _clone(p) as Map<String, dynamic>],
    others: [for (final p in j['others'] as List) _clone(p) as Map<String, dynamic>],
    end: (j['end'] as num?)?.toDouble(),
    onEnd: (j['on_end'] as String?) ?? 'stop',
  );

  String toText() => jsonEncode(toJson());
  factory ClipDoc.parse(String text) => ClipDoc.fromJson(jsonDecode(text) as Map<String, dynamic>);
  ClipDoc copy() => ClipDoc.parse(toText());

  /// Where the recording ends: the explicit [end] if there is one, but never before the last clip finishes, so a
  /// clip added past the end carries the recording on with it.
  double get length => math.max(end ?? 0, _horizon);

  /// Where the last clip finishes (a clip with no end of its own counts as where it starts).
  double get contentEnd => _horizon;

  double get _horizon {
    var h = 0.0;
    for (final c in clips) {
      h = math.max(h, c.start + (c.length ?? 0));
    }
    for (final e in others) {
      h = math.max(h, _t(e));
    }
    return h;
  }

  /// The tracks of one kind, as indexes into [tracks].
  List<int> tracksOf(ClipKind k) => [
    for (var i = 0; i < tracks.length; i++)
      if (tracks[i].kind == k) i,
  ];

  /// Adds [t] at [index]; the clips on tracks from there down move with their tracks.
  void insertTrack(int index, Track t) {
    tracks.insert(index, t);
    for (final c in clips) {
      if (c.track >= index) c.track++;
    }
  }

  /// A track for a clip of [kind] from [start] for [length] seconds: the first of its kind with room, or a
  /// new one (above the others for pictures, which the upper ones hide; beside the last otherwise).
  int trackFor(ClipKind kind, double start, double? length) {
    final span = math.max(length ?? 0, 0.01);
    final mine = tracksOf(kind);
    for (final i in mine) {
      final free = clips.every(
        (c) =>
            c.track != i ||
            (c.length == null ? c.start + 0.01 : c.start + math.max(c.length!, 0.01)) <= start + _eps ||
            c.start >= start + span - _eps,
      );
      if (free) return i;
    }
    return addTrack(kind);
  }

  /// Adds a track of [kind]: above the others for pictures (the upper ones hide the lower), after the last of its
  /// kind otherwise. Returns its index.
  int addTrack(ClipKind kind) {
    final mine = tracksOf(kind);
    if (kind == ClipKind.visual) {
      final at = mine.isEmpty ? tracks.length : mine.first;
      insertTrack(at, Track(kind));
      return at;
    }
    final at = mine.isEmpty ? tracks.length : mine.last + 1;
    final layer = kind == ClipKind.words && mine.isNotEmpty ? mine.map((i) => tracks[i].layer).reduce(math.max) + 1 : 0;
    insertTrack(at, Track(kind, layer: layer));
    return at;
  }

  /// Puts a new clip on a track with room for it. Returns it.
  ///
  /// With [track] (one of its kind) it goes on that track whether or not there is room: the caller sorts out any
  /// overlap (a picture overlapping the one before it is a transition).
  Clip place(ClipKind kind, double start, double? length, Map<String, dynamic> cue, {double fadeOut = 0, int? track}) {
    final onIt = track != null && track >= 0 && track < tracks.length && tracks[track].kind == kind;
    final c = Clip(
      kind,
      onIt ? track : trackFor(kind, start, length),
      _r(start),
      length == null ? null : _r(length),
      cue,
      fadeOut: fadeOut,
    );
    clips.add(c);
    return c;
  }

  /// Takes away tracks no clip is on, keeping one of each kind.
  void tidyTracks() {
    for (var i = tracks.length - 1; i >= 0; i--) {
      final k = tracks[i].kind;
      if (clips.any((c) => c.track == i) || tracksOf(k).length <= 1) continue;
      removeTrack(i);
    }
  }

  /// Whether [a] and [b] (two pictures on one track) overlap the way a transition does: [b] starts inside
  /// [a] and [a] ends before [b] does.
  static bool isTransition(Clip a, Clip b) {
    final ae = a.end;
    if (a.kind != ClipKind.visual || b.kind != ClipKind.visual || ae == null) return false;
    return a.start < b.start - _eps && b.start < ae - _eps && ae <= (b.end ?? double.infinity) + _eps;
  }

  /// The picture [b] comes in over, and how long they overlap (the transition's length), if it does.
  ({Clip from, double length})? transitionAt(Clip b) {
    if (b.kind != ClipKind.visual) return null;
    Clip? best;
    for (final a in clips) {
      if (identical(a, b) || a.track != b.track || !isTransition(a, b)) continue;
      if (best == null || a.start > best.start) best = a;
    }
    return best == null ? null : (from: best, length: _r(best.end! - b.start));
  }

  /// Pictures that overlap have a transition: one that was a cut becomes a dissolve, and every one carries the
  /// length of its overlap.
  void normalizeTransitions() {
    for (final b in clips) {
      final t = transitionAt(b);
      if (t == null) continue;
      final tr = Map<String, dynamic>.from((b.cue['transition'] as Map?) ?? const {});
      if (tr['effect'] == null || tr['effect'] == 'cut') tr['effect'] = 'dissolve';
      tr['s'] = t.length;
      b.cue['transition'] = tr;
    }
  }

  /// Changes the transition into [b]: how it goes ('fade' or 'dissolve') and/or how long it lasts (the earlier
  /// picture is made to end that long after [b] starts).
  void setTransition(Clip b, {String? effect, double? length}) {
    final t = transitionAt(b);
    if (t == null) return;
    final tr = Map<String, dynamic>.from((b.cue['transition'] as Map?) ?? const {});
    if (effect != null && effect != 'cut') tr['effect'] = effect;
    if (length != null) {
      final len = _r(length.clamp(0.1, b.length ?? 3600).toDouble());
      t.from.length = _r(b.start + len - t.from.start);
      tr['s'] = len;
    }
    b.cue['transition'] = tr;
  }

  /// Takes the transition into [b] away: the earlier picture ends where [b] starts, and it comes in as a cut.
  void removeTransition(Clip b) {
    final t = transitionAt(b);
    if (t != null) t.from.length = _r(b.start - t.from.start);
    b.cue['transition'] = {'effect': 'cut', 's': 0};
  }

  /// Ends the recording at [t]: clips that start after it go, the others that run past it are cut short.
  void trim(double t) {
    clips.removeWhere((c) => c.start > t + _eps);
    for (final c in clips) {
      if (c.length != null && c.start + c.length! > t) c.length = _r(math.max(0, t - c.start));
    }
    others.removeWhere((e) => _t(e) > t + _eps);
    end = _r(t);
  }

  /// Takes out the stretch from [a] to [b] and closes the gap.
  void cut(double a, double b) {
    final d = b - a;
    if (d <= 0) return;
    clips.removeWhere((c) => c.start >= a - _eps && c.start < b - _eps && c.end != null && c.end! <= b + _eps);
    for (final c in clips) {
      final s = c.start, e = c.end;
      if (s >= b - _eps) {
        c.start = _r(s - d);
      } else if (s < a - _eps) {
        if (e != null && e > a) c.length = _r(c.length! - (math.min(e, b) - a));
        c.subs.removeWhere((x) => s + (x['t'] as num) >= a && s + (x['t'] as num) < b);
        for (final x in c.subs) {
          if (s + (x['t'] as num) >= b) x['t'] = _r((x['t'] as num) - d);
        }
      } else {
        // starts inside the stretch and goes on past it: it now starts where the stretch did
        final gone = b - s;
        c.start = _r(a);
        if (e != null) c.length = _r(e - b);
        c.subs.removeWhere((x) => (x['t'] as num) < gone);
        for (final x in c.subs) {
          x['t'] = _r((x['t'] as num) - gone);
        }
      }
    }
    others.removeWhere((e) => _t(e) >= a - _eps && _t(e) < b - _eps);
    for (final e in others) {
      if (_t(e) >= b - _eps) e['t'] = _r(_t(e) - d);
    }
    final x = end;
    if (x != null) end = _r(x >= b ? x - d : math.min(x, a));
  }

  /// Moves every clip that starts at or after [from] by [by] seconds (not before 0).
  void shiftFrom(double from, double by) {
    for (final c in clips) {
      if (c.start >= from - _eps) c.start = _r(math.max(0, c.start + by));
    }
    for (final e in others) {
      if (_t(e) >= from - _eps) e['t'] = _r(math.max(0, _t(e) + by));
    }
    final x = end;
    if (x != null && x >= from - _eps) end = _r(math.max(0, x + by));
  }

  /// Cuts clip [c] in two at [t]: the second part carries on from where the first leaves off. Returns it,
  /// or null where the clip can't be cut there (a setting, a voice, or too near an end).
  Clip? split(Clip c, double t) {
    final e = c.end;
    if (c.kind == ClipKind.voice || c.kind == ClipKind.look) return null;
    if (t <= c.start + 0.05 || (e != null && t >= e - 0.05)) return null;
    final rel = t - c.start;
    final at = playState(c, t);
    final b = Clip(
      c.kind,
      c.track,
      _r(t),
      e == null ? null : _r(e - t),
      _clone(c.cue) as Map<String, dynamic>,
      fadeOut: c.fadeOut,
    );
    for (final s in c.subs) {
      final r = (s['t'] as num).toDouble();
      if (r > rel + _eps) b.subs.add({...s, 't': _r(r - rel)});
    }
    c.subs.removeWhere((s) => (s['t'] as num) > rel + _eps);
    c.length = _r(rel);
    c.fadeOut = 0;
    switch (c.kind) {
      case ClipKind.visual:
        b.cue['transition'] = {'effect': 'cut', 's': 0};
        // a still's move is cut in two as well: the first part ends where the cut is, the second starts there
        final m = c.cue['motion'];
        final whole = (e ?? length) - (t - rel); // as long as it shows (a clip with no end runs to the recording's)
        if (m is Map && whole > _eps) {
          final f = (rel / whole).clamp(0.0, 1.0);
          final from = {...?(m['from'] as Map?)?.cast<String, dynamic>()};
          final to = {...?(m['to'] as Map?)?.cast<String, dynamic>()};
          final mid = <String, dynamic>{};
          for (final (k, rest) in const [('zoom', 1.0), ('x', 0.0), ('y', 0.0)]) {
            final a = (from[k] as num?)?.toDouble() ?? rest, z = (to[k] as num?)?.toDouble() ?? rest;
            mid[k] = _r(a + (z - a) * f);
          }
          c.cue['motion'] = {'from': from, 'to': mid};
          b.cue['motion'] = {'from': {...mid}, 'to': to};
        }
        if ((b.cue['source'] as Map?)?['kind'] == 'file') {
          b.cue['source'] = {...(b.cue['source'] as Map), 'from_s': _r(at.pos)};
          if (at.held) b.subs.insert(0, {'type': 'video', 'paused': true, 't': 0.0});
        }
      case ClipKind.music:
        b.cue['from_s'] = _r(at.pos);
        b.cue['fade_s'] = 0.0;
        if (at.held) b.subs.insert(0, {'type': 'audio_ctl', 'track': 'music', 'paused': true, 't': 0.0});
      case ClipKind.words:
        b.cue['fade'] = 0.0;
      case ClipKind.toys || ClipKind.effect:
        b.inFade = 0;
      default:
    }
    clips.insert(clips.indexOf(c) + 1, b);
    return b;
  }

  /// Takes track [i] away (it must have no clips on it).
  void removeTrack(int i) {
    tracks.removeAt(i);
    for (final c in clips) {
      if (c.track > i) c.track--;
    }
  }

  /// What a track is called in the editor.
  String trackName(int i) {
    final t = tracks[i];
    final same = tracksOf(t.kind);
    final n = same.length;
    final k = same.indexOf(i);
    return switch (t.kind) {
      ClipKind.look => n == 1 ? 'Settings' : 'Settings ${k + 1}',
      ClipKind.effect => n == 1 ? 'Effects' : 'Effects ${k + 1}',
      ClipKind.visual => n == 1 ? 'Picture' : 'Picture ${n - k}',
      ClipKind.words => n == 1 ? 'Words' : 'Words ${k + 1}',
      ClipKind.music => n == 1 ? 'Music' : 'Music ${k + 1}',
      ClipKind.voice => n == 1 ? 'Voice' : 'Voice ${k + 1}',
      ClipKind.toys => n == 1 ? 'Toys' : 'Toys ${k + 1}',
      ClipKind.estim => n == 1 ? 'E-stim' : 'E-stim ${k + 1}',
    };
  }

  // ------------------------------------------------------------------ cues to clips
  factory ClipDoc.fromTimeline(TimelineDoc d) {
    final clips = <Clip>[];
    final parts = <Map<String, dynamic>>[];
    final others = <Map<String, dynamic>>[];
    double? end;
    Clip? pic, music, voice, estimOpen;
    final words = <int, Clip>{};
    final owner = List<Clip?>.filled(OthersCommand.vibeChannels, null);

    Map<String, dynamic> cueOf(Map<String, dynamic> e) => (_clone(e) as Map<String, dynamic>)..remove('t');
    Map<String, dynamic> sub(Map<String, dynamic> e, Clip c) => {...cueOf(e), 't': _r(_t(e) - c.start)};
    Clip add(ClipKind k, Map<String, dynamic> e, [double? length]) {
      final c = Clip(k, 0, _t(e), length, cueOf(e));
      clips.add(c);
      return c;
    }

    // effects and faded toys carry their clip in the first of their cues; the cues made from it are dropped
    final carried = {
      for (final e in d.events)
        if (e['fxclip'] is Map && e['fxg'] != null) e['fxg'],
    };
    for (final e in d.events) {
      final t = _t(e);
      // a picture's move is kept on its picture cue (`motion`); the cues made from it are made again when it is written
      if (e['mg'] == true) continue;
      if (e['fxg'] != null && carried.contains(e['fxg'])) {
        final carry = e['fxclip'];
        if (carry is Map) {
          final c = Clip.fromJson({...Map<String, dynamic>.from(carry), 'track': 0, 'start': t});
          clips.add(c);
        }
        continue;
      }
      switch (e['type']) {
        case 'set':
          add(ClipKind.look, e, 0);
        case 'ramp':
          add(ClipKind.look, e, ((e['s'] as num?) ?? 0).toDouble());
        case 'words':
          final old = words[_layerOf(e)];
          if (old != null) old.length = _r(t - old.start);
          words[_layerOf(e)] = add(ClipKind.words, e);
        case 'words_append':
          final w = words[_layerOf(e)];
          if (w != null) w.subs.add(sub(e, w));
        case 'words_clear':
          final fade = ((e['fade'] as num?) ?? 0).toDouble();
          final layers = e['layers'];
          words.removeWhere((layer, w) {
            if (layers is List && !layers.contains(layer)) return false;
            w
              ..length = _r(t + fade - w.start)
              ..fadeOut = fade;
            return true;
          });
        case 'picture':
          if (pic != null) pic.length = _r(t - pic.start);
          pic = add(ClipKind.visual, e);
        case 'video':
          if (pic != null && (pic.cue['source'] as Map?)?['kind'] == 'file') pic.subs.add(sub(e, pic));
        case 'audio':
          final fade = ((e['fade_s'] as num?) ?? 0).toDouble();
          if (e['track'] == 'voice') {
            voice = add(ClipKind.voice, e);
          } else {
            if (music != null) music.length = _r(t + fade - music.start);
            music = add(ClipKind.music, e);
          }
        case 'audio_stop':
          if (music != null) {
            final fade = ((e['fade_s'] as num?) ?? 0).toDouble();
            music
              ..length = _r(t + fade - music.start)
              ..fadeOut = fade;
            music = null;
          }
        case 'audio_ctl':
          final c = e['track'] == 'voice' ? voice : music;
          if (c != null) c.subs.add(sub(e, c));
        case 'toys':
          if (isEstimCue(e)) {
            // a set (not both levels at zero) opens a stretch that the next set or a stop or zero closes
            final b = base64Decode('${e['v']}');
            if (estimOpen != null) {
              estimOpen.length = _r(t - estimOpen.start);
              estimOpen = null;
            }
            if (b[0] == OthersCommand.estimSet && b.length >= 3 && (b[1] > 0 || b[2] > 0)) estimOpen = add(ClipKind.estim, e);
            break;
          }
          if (ToyParts.partOf(e) != null) {
            parts.add(cueOf(e));
            break;
          }
          final c = ToyCue.parse('${e['v']}');
          if (c.kind == ToyKind.stop) {
            _release(owner, (1 << OthersCommand.vibeChannels) - 1, t, clips);
          } else if (c.kind == ToyKind.set) {
            final zero =
                !c.custom &&
                c.builtIn == null &&
                [
                  for (var i = 0; i < c.levels.length; i++)
                    if (c.mask & (1 << i) != 0) c.levels[i],
                ].every((l) => l == 0);
            if (zero) {
              _release(owner, c.mask, t, clips);
            } else {
              final n = add(ClipKind.toys, e);
              for (var i = 0; i < owner.length; i++) {
                if (c.mask & (1 << i) == 0) continue;
                final prev = owner[i];
                owner[i] = n;
                if (prev != null && !owner.contains(prev) && prev.length == null) prev.length = _r(t - prev.start);
              }
            }
          } else {
            others.add({...cueOf(e), 't': t});
          }
        case 'end':
          end = t;
        default:
          others.add({...cueOf(e), 't': t});
      }
    }
    // a fade or dissolve is the two pictures overlapping: the earlier one goes on for as long as it takes
    final pics = [
      for (final c in clips)
        if (c.kind == ClipKind.visual) c,
    ];
    for (var i = 1; i < pics.length; i++) {
      final tr = pics[i].cue['transition'];
      final s = tr is Map ? ((tr['s'] as num?) ?? 0).toDouble() : 0.0;
      if (tr is Map && tr['effect'] != 'cut' && s > 0) {
        final a = pics[i - 1], b = pics[i];
        a.length = _r(b.start - a.start + math.min(s, b.length ?? s));
      }
    }
    final doc = ClipDoc(
      Map<String, dynamic>.from(_clone(d.start) as Map),
      [],
      clips,
      parts: parts,
      others: others,
      end: end,
      onEnd: d.onEnd,
    );
    doc._effectsFromStart();
    doc._layOut();
    // an end that is just where the last clip finishes isn't a choice: it goes with the clips
    if (end != null && (end - doc.contentEnd).abs() < 0.05) doc.end = null;
    return doc;
  }

  /// A zero set or a stop at [t] on the channels in [mask]: the clips holding them let go. A clip that
  /// keeps other channels carries on as a second clip with just those.
  static void _release(List<Clip?> owner, int mask, double t, List<Clip> clips) {
    final seen = <Clip>{};
    for (var i = 0; i < owner.length; i++) {
      final c = owner[i];
      if (c == null || mask & (1 << i) == 0 || !seen.add(c)) continue;
      var rest = 0;
      for (var j = 0; j < owner.length; j++) {
        if (identical(owner[j], c) && mask & (1 << j) == 0) rest |= 1 << j;
      }
      final cue = ToyCue.parse('${c.cue['v']}');
      c.length = _r(t - c.start);
      for (var j = 0; j < owner.length; j++) {
        if (identical(owner[j], c)) owner[j] = null;
      }
      if (rest != 0) {
        final n = Clip(ClipKind.toys, 0, t, null, {
          ...c.cue,
          'v': ToyCue.set(
            rest,
            cue.levels,
            speed: cue.speed,
            react: cue.react,
            builtIn: cue.builtIn,
            hash: cue.hash,
          ).encode(),
        });
        clips.add(n);
        for (var j = 0; j < owner.length; j++) {
          if (rest & (1 << j) != 0) owner[j] = n;
        }
      }
    }
  }

  /// Gives every clip a track: one for each layer of words, otherwise the first one it fits on.
  void _layOut() {
    final horizon = _horizon;
    const order = [
      ClipKind.visual,
      ClipKind.words,
      ClipKind.effect,
      ClipKind.music,
      ClipKind.voice,
      ClipKind.toys,
      ClipKind.estim,
      ClipKind.look,
    ];
    for (final k in order) {
      final mine = clips.where((c) => c.kind == k).toList()..sort((a, b) => a.start.compareTo(b.start));
      if (k == ClipKind.estim && mine.isEmpty) continue; // a lane for the box only once there is something on it (Add a track, or a clip)
      if (k == ClipKind.words) {
        final layers = {for (final c in mine) _layerOf(c.cue)}.toList()..sort();
        if (layers.isEmpty) layers.add(0);
        for (final l in layers) {
          tracks.add(Track(k, layer: l));
        }
        final base = tracks.length - layers.length;
        for (final c in mine) {
          c.track = base + layers.indexOf(_layerOf(c.cue));
        }
        continue;
      }
      final base = tracks.length;
      final lanes = <double>[]; // when each lane is free
      for (final c in mine) {
        var lane = (k == ClipKind.voice || k == ClipKind.visual)
            ? 0
            : lanes.indexWhere((free) => free <= c.start + _eps);
        if (lane < 0) {
          lane = lanes.length;
        }
        while (lanes.length <= lane) {
          lanes.add(0);
        }
        lanes[lane] = c.end ?? (k == ClipKind.voice ? c.start : horizon + 1);
        c.track = base + lane;
      }
      final n = math.max(1, lanes.length);
      for (var i = 0; i < n; i++) {
        tracks.add(Track(k));
      }
    }
  }

  /// Binaural beats or background noise set in the recording's start state (as a script, the authoring tool or a recorded
  /// session may leave them) have no clip, so they would show nowhere and could have no fades. Each becomes an effect clip
  /// from the start to the end, with the settings it had, and they are taken out of the start state (the clip sets them at
  /// 0 s, which comes to the same).
  void _effectsFromStart() {
    Object? at(String key) {
      final dot = key.indexOf('.');
      final section = start[key.substring(0, dot)];
      return section is Map ? section[key.substring(dot + 1)] : null;
    }

    for (final (id, on) in [
      ('beats', at('beats.on') == true),
      ('noise', ((at('mix.noise_vol') as num?) ?? 0) > 0),
    ]) {
      final def = effectDef(id)!;
      if (!on || clips.any((c) => c.kind == ClipKind.effect && c.cue['effect'] == id)) continue;
      final params = <String, dynamic>{};
      for (final p in def.params) {
        if (p.hidden) continue;
        final value = at(p.key);
        // a setting the start state leaves out is at its usual value, not at what a new clip starts with
        params[p.key] = value ?? p.def;
      }
      for (final p in def.params) {
        final dot = p.key.indexOf('.');
        (start[p.key.substring(0, dot)] as Map?)?.remove(p.key.substring(dot + 1));
      }
      clips.add(Clip(ClipKind.effect, 0, 0, null, {'type': 'effect', 'effect': id, 'params': {...def.starts, ...params}}));
    }
    start.removeWhere((_, v) => v is Map && v.isEmpty);
  }

  // ------------------------------------------------------------------ clips to cues
  TimelineDoc toTimeline() {
    final ops = <_Op>[];
    var seq = 0;
    void put(double t, int order, Map<String, dynamic> e) => ops.add(_Op(_r(t), order, seq++, {...e, 't': _r(t)}));
    final horizon = length;
    double endOf(Clip c) => c.length == null ? double.infinity : c.start + c.length!;
    // by start; clips that start together keep the order they have in the list
    List<Clip> of(ClipKind k) {
      final mine = [
        for (var i = 0; i < clips.length; i++)
          if (clips[i].kind == k) (i, clips[i]),
      ];
      mine.sort((a, b) => a.$2.start != b.$2.start ? a.$2.start.compareTo(b.$2.start) : a.$1.compareTo(b.$1));
      return [for (final m in mine) m.$2];
    }

    void subsOf(Clip c, {double from = double.negativeInfinity, double to = double.infinity, bool incl = true}) {
      for (final s in c.subs) {
        final at = c.start + (s['t'] as num).toDouble();
        if (at < to - _eps && (incl ? at >= from - _eps : at > from + _eps)) {
          put(at, 2, {...s}..remove('t'));
        }
      }
    }

    // look: sets and ramps
    for (final c in of(ClipKind.look)) {
      put(c.start, 1, {
        ...c.cue,
        if (c.cue['type'] == 'ramp') 's': _r(c.length ?? ((c.cue['s'] as num?) ?? 0).toDouble()),
      });
    }

    _visuals(of(ClipKind.visual), horizon, put, subsOf);

    // words: by layer; a clear when one ends, unless more words take the layer then
    final clears = <(double, double), List<int>>{};
    final words = of(ClipKind.words);
    for (final c in words) {
      final layer = tracks[c.track].layer;
      final cue = {...c.cue};
      if (layer >= 0) {
        cue['layer'] = layer;
      } else {
        cue.remove('layer');
      }
      put(c.start, 1, cue);
      subsOf(c, to: endOf(c));
      if (c.length == null) continue;
      final end = c.start + c.length!;
      final taken = words.any(
        (o) => !identical(o, c) && tracks[o.track].layer == layer && o.start > c.start && o.start <= end + _eps,
      );
      if (taken) continue;
      final fade = math.min(c.fadeOut, c.length!);
      clears.putIfAbsent((_r(end - fade), _r(fade)), () => []).add(layer);
    }
    clears.forEach((k, layers) {
      put(k.$1, 0, {'type': 'words_clear', 'fade': k.$2, 'layers': layers..sort()});
    });

    // music: one at a time; overlap is the crossfade
    final music = of(ClipKind.music);
    for (var i = 0; i < music.length; i++) {
      final c = music[i];
      final prev = i == 0 ? null : music[i - 1];
      var fadeIn = ((c.cue['fade_s'] as num?) ?? 0).toDouble();
      if (prev != null && prev.length != null && c.start < prev.start + prev.length! - _eps) {
        fadeIn = prev.start + prev.length! - c.start;
      }
      put(c.start, 1, {...c.cue, 'fade_s': _r(fadeIn)});
      subsOf(c, to: endOf(c));
      final next = i + 1 < music.length ? music[i + 1] : null;
      if (c.length == null) continue;
      final end = c.start + c.length!;
      final crossed = next != null && next.start < end - _eps;
      final touching = next != null && (next.start - end).abs() <= _eps && c.fadeOut == 0;
      if (crossed || touching) continue;
      final fade = math.min(c.fadeOut, c.length!);
      put(end - fade, 0, {'type': 'audio_stop', 'track': 'music', 'fade_s': _r(fade)});
    }

    for (final c in of(ClipKind.voice)) {
      put(c.start, 1, c.cue);
      subsOf(c);
    }

    var group = 0;
    int nextGroup() => ++group;
    _effects(of(ClipKind.effect), put, nextGroup);
    _toys(of(ClipKind.toys), put, nextGroup);
    _estim(of(ClipKind.estim), put);

    for (final e in others) {
      put(_t(e), 1, {...e}..remove('t'));
    }
    put(length, 3, {'type': 'end'});

    ops.sort();
    return TimelineDoc(Map<String, dynamic>.from(_clone(start) as Map), [for (final o in ops) o.event], onEnd: onEnd);
  }

  void _visuals(
    List<Clip> vis,
    double horizon,
    void Function(double, int, Map<String, dynamic>) put,
    void Function(Clip, {double from, double to, bool incl}) subsOf,
  ) {
    double endOf(Clip c) => c.length == null ? double.infinity : c.start + c.length!;
    final cs = [
      for (final c in vis)
        if (endOf(c) - c.start > _eps) c,
    ];
    final cuts = <double>{
      horizon,
      for (final c in cs) ...[c.start, endOf(c)],
    }.toList()..sort();
    Clip? pick(double a, double b) {
      Clip? best;
      for (final c in cs) {
        if (c.start > a + _eps || endOf(c) < b - _eps) continue;
        if (best == null || c.track < best.track || (c.track == best.track && c.start >= best.start)) best = c;
      }
      return best;
    }

    // stretches of the same clip showing (or of black), merged
    final segs = <(double, double, Clip?)>[];
    for (var i = 0; i + 1 < cuts.length; i++) {
      final a = cuts[i], b = cuts[i + 1];
      final w = pick(a, b);
      if (segs.isNotEmpty && identical(segs.last.$3, w)) {
        segs[segs.length - 1] = (segs.last.$1, b, w);
      } else {
        segs.add((a, b, w));
      }
    }
    var shown = false;
    for (final (a, b, c) in segs) {
      if (c == null) {
        if (shown && a < horizon - _eps) {
          put(a, 1, {
            'type': 'picture',
            'source': {'kind': 'black'},
            'transition': {'effect': 'cut', 's': 0},
          });
        }
        continue;
      }
      shown = true;
      if ((a - c.start).abs() <= _eps) {
        final over = transitionAt(c);
        if (over == null) {
          put(a, 1, c.cue);
        } else {
          final effect = '${(c.cue['transition'] as Map?)?['effect'] ?? 'cut'}';
          put(a, 1, {
            ...c.cue,
            'transition': {'effect': effect, 's': effect == 'cut' ? 0 : over.length},
          });
        }
        if (c.cue['source'] is Map && (c.cue['source'] as Map)['kind'] == 'file') subsOf(c, from: a, to: b);
        _motion(c, a, put);
        continue;
      }
      // coming back after something above it: from where it has got to, with no transition
      final src = Map<String, dynamic>.from(_clone(c.cue['source']) as Map);
      final at = playState(c, a);
      if (src['kind'] == 'file') src['from_s'] = _r(at.pos);
      put(a, 1, {
        ...c.cue,
        'source': src,
        'transition': {'effect': 'cut', 's': 0},
      });
      if (src['kind'] == 'file') {
        if (at.held) put(a, 2, {'type': 'video', 'paused': true});
        subsOf(c, from: a, to: b, incl: false);
      }
      _motion(c, a, put);
    }
  }

  /// The framing a still starts with and the move it makes while it shows (the picture's `motion`), as the `set` and `ramp`
  /// cues of image.zoom, image.x and image.y, put right after the picture's own cue (a picture going out under a
  /// dissolve keeps the framing it had). Coming back at [at] part way through, it carries on from where the move had got to.
  void _motion(Clip c, double at, void Function(double, int, Map<String, dynamic>) put) {
    final src = c.cue['source'];
    final m = c.cue['motion'];
    if (src is! Map || src['kind'] != 'image' || m is! Map) return;
    final span = c.length ?? math.max(length - c.start, 0.0);
    if (span < _eps) return;
    final done = ((at - c.start) / span).clamp(0.0, 1.0);
    for (final (k, rest) in const [('zoom', 1.0), ('x', 0.0), ('y', 0.0)]) {
      final from = (((m['from'] as Map?)?[k]) as num?)?.toDouble() ?? rest;
      final to = (((m['to'] as Map?)?[k]) as num?)?.toDouble() ?? rest;
      final now = from + (to - from) * done;
      put(at, 2, {'type': 'set', 'path': 'image.$k', 'value': _r(now), 'mg': true});
      if ((to - from).abs() > 1e-6 && done < 1.0) {
        put(at, 2, {'type': 'ramp', 'path': 'image.$k', 'to': _r(to), 's': _r(span * (1 - done)), 'mg': true});
      }
    }
  }

  /// Where a video clip has got to at [t] (seconds in its file), and whether it is held, the way the
  /// preview and the player follow its pause and jump cues.
  static ({double pos, bool held}) playState(Clip c, double t) {
    final from = ((((c.cue['source'] as Map?)?['from_s']) ?? c.cue['from_s']) as num?)?.toDouble() ?? 0;
    final elapsed = t - c.start;
    var offset = 0.0;
    double? paused;
    for (final s in c.subs) {
      final r = (s['t'] as num).toDouble();
      if (r > elapsed + _eps) break;
      final now = paused ?? (r - offset);
      if (s['seek'] is num) {
        final seek = (s['seek'] as num).toDouble();
        offset = r - seek + from;
        if (paused != null) paused = seek;
      } else if (s['paused'] == true && paused == null) {
        paused = now;
      } else if (s['paused'] == false && paused != null) {
        offset = r - paused;
        paused = null;
      }
    }
    final now = paused ?? (elapsed - offset);
    return (pos: math.max(0.0, from + now), held: paused != null);
  }

  /// What an effect clip is made of in a recording: its settings set when it starts (glided in over its fade in),
  /// put back to what they usually are when it ends (glided out over its fade out). The last to start has a
  /// setting: an earlier effect that ends while a later one is on leaves it alone.
  void _effects(List<Clip> effects, void Function(double, int, Map<String, dynamic>) put, int Function() nextGroup) {
    // (when, rank, which, what): starts before the fade outs before the ends at the same moment
    final ops = <(double, int, int, Clip)>[];
    final ids = <Clip, int>{};
    final live = <Clip, ({double fadeIn, double fadeOut})>{};
    var n = 0;
    for (final c in effects) {
      final def = effectDef('${c.cue['effect']}');
      if (def == null) continue;
      ids[c] = nextGroup();
      final length = c.length;
      final fi = length == null ? c.inFade : math.min(c.inFade, length);
      final fo = length == null ? 0.0 : math.min(c.fadeOut, length - fi);
      live[c] = (fadeIn: math.max(0, fi), fadeOut: math.max(0, fo));
      ops.add((c.start, 0, n++, c));
      if (length != null) {
        if (fo > _eps) ops.add((c.start + length - fo, 1, n++, c));
        ops.add((c.start + length, 2, n++, c));
      }
    }
    ops.sort((a, b) {
      final x = a.$1.compareTo(b.$1);
      if (x != 0) return x;
      final y = a.$2.compareTo(b.$2);
      return y != 0 ? y : a.$3.compareTo(b.$3);
    });
    final owner = <String, Clip>{};
    final first = <Clip>{};
    // the cue as it goes into the recording: tagged as part of the clip, and the first carries the whole clip
    void emit(double t, Clip c, Map<String, dynamic> e) {
      final tagged = {...e, 'fxg': ids[c]};
      if (first.add(c)) tagged['fxclip'] = {...c.toJson()..remove('track')};
      put(t, 1, tagged);
    }

    for (final (t, rank, _, c) in ops) {
      final def = effectDef('${c.cue['effect']}')!;
      final fades = live[c]!;
      final given = (c.cue['params'] as Map?) ?? const {};
      for (final p in def.params) {
        final value = given[p.key] ?? p.start;
        if (rank == 0) {
          owner[p.key] = c;
          if (p.fades && p.kind != ParamKind.flag && fades.fadeIn > _eps) {
            emit(t, c, {'type': 'set', 'path': p.key, 'value': p.def});
            emit(t, c, {'type': 'ramp', 'path': p.key, 'to': value, 's': _r(fades.fadeIn)});
          } else {
            emit(t, c, {'type': 'set', 'path': p.key, 'value': value});
          }
        } else if (!identical(owner[p.key], c)) {
          continue;
        } else if (rank == 1) {
          if (p.fades && p.kind != ParamKind.flag) {
            emit(t, c, {'type': 'ramp', 'path': p.key, 'to': p.def, 's': _r(fades.fadeOut)});
          }
        } else {
          owner.remove(p.key);
          emit(t, c, {'type': 'set', 'path': p.key, 'value': p.def});
        }
      }
    }
  }

  /// The box: each clip sets it at its start. At its end the box goes to zero (on the wearer's own ramp), or back to the
  /// clip that still has it, a longer one this one was inside of.
  void _estim(List<Clip> list, void Function(double, int, Map<String, dynamic>) put) {
    final zero = {'type': 'toys', 'v': base64Encode([OthersCommand.estimSet, 0, 0, 0, 128])};
    for (final c in list) {
      put(c.start, 1, c.cue);
      final len = c.length;
      if (len == null) continue;
      final end = c.start + len;
      Clip? then;
      for (final o in list) {
        if (identical(o, c) || o.start > end + _eps || (o.end != null && o.end! <= end + _eps)) continue;
        if (then == null || o.start >= then.start) then = o;
      }
      if (then == null) {
        put(end, 1, zero);
      } else if (then.start < c.start) {
        put(end, 1, then.cue); // this one was inside it: it has the box again
      }
    }
  }

  void _toys(List<Clip> toys, void Function(double, int, Map<String, dynamic>) put, int Function() nextGroup) {
    // Last to start owns a channel. Starts before fade-in steps before fade-out steps before ends at the same
    // moment, so a clip that takes the channels over at the moment another ends isn't cut off in between.
    const start = 0, stepIn = 1, stepOut = 2, end = 3;
    final ops = <(double, int, int, Clip, int)>[]; // when, what, order, clip, which step
    var n = 0;
    final sent = <String>{};
    final ids = <Clip, int>{};
    final inSteps = <Clip, int>{}, outSteps = <Clip, int>{};
    for (final c in toys) {
      final cue = ToyCue.parse('${c.cue['v']}');
      final plain = cue.kind == ToyKind.set && !cue.custom && cue.builtIn == null;
      final length = c.length;
      final fi = plain ? (length == null ? c.inFade : math.min(c.inFade, length)) : 0.0;
      final fo = plain && length != null ? math.min(c.fadeOut, length - fi) : 0.0;
      ops.add((c.start, start, n++, c, 0));
      if (fi > _eps) {
        final steps = math.max(1, (fi / toyFadeStep).round());
        inSteps[c] = steps;
        for (var k = 1; k < steps; k++) {
          ops.add((c.start + k * fi / steps, stepIn, n++, c, k));
        }
      }
      if (length != null) {
        if (fo > _eps) {
          final steps = math.max(1, (fo / toyFadeStep).round());
          outSteps[c] = steps;
          for (var k = 1; k < steps; k++) {
            ops.add((c.start + length - fo + k * fo / steps, stepOut, n++, c, k));
          }
        }
        ops.add((c.start + length, end, n++, c, 0));
      }
      // a fade is stepped sets, which look like nothing else: the clip is carried in the first of them
      if (fi > _eps || fo > _eps) ids[c] = nextGroup();
    }
    ops.sort((a, b) {
      final x = a.$1.compareTo(b.$1);
      if (x != 0) return x;
      final y = a.$2.compareTo(b.$2);
      return y != 0 ? y : a.$3.compareTo(b.$3);
    });
    final owner = List<Clip?>.filled(OthersCommand.vibeChannels, null);
    final first = <Clip>{};
    Map<String, dynamic> toyCue(ToyCue c) => {'type': 'toys', 'v': c.encode()};
    void emit(double t, Clip c, Map<String, dynamic> e) {
      final id = ids[c];
      if (id == null) return put(t, 1, e);
      final tagged = {...e, 'fxg': id};
      if (first.add(c)) tagged['fxclip'] = {...c.toJson()..remove('track')};
      put(t, 1, tagged);
    }

    for (final (t, what, _, c, k) in ops) {
      final cue = ToyCue.parse('${c.cue['v']}');
      if (cue.kind != ToyKind.set) continue;
      if (what == start) {
        if (cue.custom && sent.add(cue.hashHex!)) {
          for (final p in parts) {
            if (ToyParts.partOf(p) == cue.hashHex) put(t, 1, {...p});
          }
        }
        final steps = inSteps[c];
        if (steps == null) {
          emit(t, c, c.cue);
        } else {
          // the first step of the fade in: a part of each level
          final levels = [for (final l in cue.levels) (l / steps).round()];
          emit(t, c, toyCue(ToyCue.set(cue.mask, levels, speed: cue.speed, react: cue.react)));
        }
        for (var i = 0; i < owner.length; i++) {
          if (cue.mask & (1 << i) != 0) owner[i] = c;
        }
        continue;
      }
      var mine = 0;
      for (var i = 0; i < owner.length; i++) {
        if (identical(owner[i], c)) mine |= 1 << i;
      }
      if (mine == 0) continue;
      if (what == end) {
        for (var i = 0; i < owner.length; i++) {
          if (identical(owner[i], c)) owner[i] = null;
        }
        emit(t, c, owner.every((o) => o == null) ? toyCue(const ToyCue.stop()) : toyCue(ToyCue.set(mine, const [])));
      } else if (what == stepIn) {
        final steps = inSteps[c]!;
        final levels = [for (final l in cue.levels) (l * (k + 1) / steps).round()];
        emit(t, c, toyCue(ToyCue.set(mine, levels, speed: cue.speed, react: cue.react)));
      } else {
        final steps = outSteps[c]!;
        final levels = [for (final l in cue.levels) (l * (1 - k / steps)).round()];
        emit(t, c, toyCue(ToyCue.set(mine, levels, speed: cue.speed, react: cue.react)));
      }
    }
  }
}

class _Op implements Comparable<_Op> {
  final double t;
  final int order, seq;
  final Map<String, dynamic> event;
  _Op(this.t, this.order, this.seq, this.event);

  @override
  int compareTo(_Op o) {
    if (t != o.t) return t.compareTo(o.t);
    if (order != o.order) return order.compareTo(o.order);
    return seq.compareTo(o.seq);
  }
}
