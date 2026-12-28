/// Sounds the Vessel makes up itself, made up again for the editor's preview: binaural beats, and the typing sounds of
/// words that type themselves out. They are approximations (the Vessel's device does the real thing, with its own
/// synthesis), but they follow the recording: what the settings are doing is read from [previewAt] every
/// [controlStep] seconds, so a beat that glides or a volume that fades is heard gliding and fading.
///
/// Each comes out as one stereo WAV as long as the recording, silent where nothing sounds, so that the preview can
/// play it as a sound that starts at 0 and follows the playhead.
library;

import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'hivesight_preview_state.dart';
import 'hivesight_timeline.dart';

const synthRate = 12000;

/// How often the settings are read, seconds.
const controlStep = 0.25;

/// The longest a synthesised sound goes on, seconds (past it, silence).
const synthMost = 900.0;

/// Makes [kind] ('beats' or 'typing') for the recording whose timeline is [timeline] (its JSON), [seconds] long, on
/// another isolate so that the page isn't held up. A function of its own and not a closure in a widget's method,
/// because a closure there carries the whole widget with it, timers and all, which can't be sent.
Future<Uint8List> renderInBackground(String kind, String timeline, double seconds) => Isolate.run(() {
  final doc = TimelineDoc.parse(timeline);
  return kind == 'beats' ? renderBeats(beatPoints(doc, seconds), seconds) : renderTyping(typeBursts(doc), seconds);
});

/// What the binaural beats are doing at a moment.
class BeatPoint {
  final bool on;
  final double carrier, beat, bandwidth, volume, noiseVolume;

  /// 'tone', 'pink' or 'white'.
  final String source;
  const BeatPoint(this.on, this.carrier, this.beat, this.bandwidth, this.volume, this.noiseVolume, this.source,
      [this.noiseColor = 'pink', this.noiseTone = 'full']);

  final String noiseColor, noiseTone;

  double get level => on ? volume : 0;
}

/// Whether anything in [doc] turns the beats on (so it is worth reading the settings through it).
bool hasBeats(TimelineDoc doc) {
  bool on(Object? v) => v == true || (v is num && v != 0);
  if (doc.start['beats'] is Map && on((doc.start['beats'] as Map)['on'])) return true;
  if (doc.start['mix'] is Map && on((doc.start['mix'] as Map)['noise_vol'])) return true;
  return doc.events.any(
    (e) =>
        (e['type'] == 'set' || e['type'] == 'ramp') &&
        (e['path'] == 'beats.on' || e['path'] == 'mix.noise_vol') &&
        on(e['value'] ?? e['to']),
  );
}

/// The beats settings through the recording, one point every [controlStep] seconds from 0 to [seconds].
List<BeatPoint> beatPoints(TimelineDoc doc, double seconds) {
  final points = <BeatPoint>[];
  final n = (math.min(seconds, synthMost) / controlStep).ceil() + 1;
  for (var i = 0; i < n; i++) {
    final s = previewAt(doc, i * controlStep);
    final master = s.number('mix.master', 1);
    points.add(
      BeatPoint(
        s.flag('beats.on'),
        s.number('beats.carrier_hz', 200),
        s.number('beats.beat_hz', 6),
        s.number('beats.noise_bw', 1500),
        s.number('mix.beats_vol', 0.25) * master,
        s.number('mix.noise_vol', 0) * master,
        '${s.values['beats.source'] ?? 'tone'}',
        '${s.values['beats.bg_color'] ?? 'pink'}',
        '${s.values['beats.bg_tone'] ?? 'full'}',
      ),
    );
  }
  return points;
}

/// The beats as a stereo WAV [seconds] long: the left ear has the carrier, the right has it [BeatPoint.beat] Hz higher.
/// For noise ("pink" or "white") each ear has a band of real noise around the carrier, [BeatPoint.bandwidth] Hz wide, and
/// the right ear's band is the left's moved up by the beat (the noise is made as a slowly wandering pair of numbers, I and
/// Q, which are then spun round at the carrier's frequency: spinning the right ear's a little faster is the shift).
Uint8List renderBeats(List<BeatPoint> points, double seconds, {int rate = synthRate}) {
  final n = (math.min(seconds, synthMost) * rate).round();
  final out = Int16List(n * 2);
  if (points.isEmpty) return wavOf(out, rate);
  final rand = math.Random(7);
  var pl = 0.0, pr = 0.0;
  final noise = _NoiseBed(rate);
  // the wandering pairs: a wide one and a narrow one (pink noise has more of its sound in its low part)
  final wide = _Wander(), narrow = _Wander();
  var power = 0.0; // of the noise beats before their level is set
  var noiseRun = 0;
  const tau = 2 * math.pi;
  double gauss() => (rand.nextDouble() + rand.nextDouble() + rand.nextDouble() + rand.nextDouble() - 2) * 1.732;
  for (var i = 0; i < n; i++) {
    final x = i / rate / controlStep;
    final k = math.min(x.floor(), points.length - 1);
    final a = points[k], b = points[math.min(k + 1, points.length - 1)];
    final f = x - k;
    double lerp(double p, double q) => p + (q - p) * f;
    final level = lerp(a.level, b.level);
    final bed = lerp(a.noiseVolume, b.noiseVolume);
    if (level <= 0.0005 && bed <= 0.0005) {
      continue;
    }
    final carrier = lerp(a.carrier, b.carrier), beat = lerp(a.beat, b.beat);
    double l = 0, r = 0;
    if (level > 0.0005) {
      if (a.source == 'tone') {
        l = 0.5 * math.sin(pl);
        r = 0.5 * math.sin(pr);
      } else {
        if (i % 32 == 0) {
          final cutoff = math.max(25.0, lerp(a.bandwidth, b.bandwidth) / 2);
          wide.tune(cutoff, rate);
          narrow.tune(cutoff / 4, rate);
        }
        wide.step(gauss(), gauss());
        narrow.step(gauss(), gauss());
        var zi = wide.i, zq = wide.q;
        if (a.source == 'pink') {
          zi = 0.45 * wide.i + 0.55 * narrow.i;
          zq = 0.45 * wide.q + 0.55 * narrow.q;
        }
        final cl = math.cos(pl), sl = math.sin(pl), cr = math.cos(pr), sr = math.sin(pr);
        l = zi * cl - zq * sl;
        r = zi * cr - zq * sr;
        // a steady loudness, however wide the band: the level is divided by how loud the noise has been, as the
        // Vessel does it (the plain average at first, so the noise doesn't swell in; then over about a second)
        power += ((l * l + r * r) / 2 - power) / math.min(++noiseRun, rate);
        final g = math.min(0.354 / math.sqrt(power + 1e-9), 100.0);
        l *= g;
        r *= g;
      }
      pl += tau * carrier / rate;
      pr += tau * (carrier + beat) / rate;
    } else {
      pl += tau * carrier / rate;
      pr += tau * (carrier + beat) / rate;
    }
    var nl = 0.0, nr = 0.0;
    if (bed > 0.0005) {
      noise.next(a.noiseColor, a.noiseTone);
      nl = noise.left * bed;
      nr = noise.right * bed;
    }
    out[i * 2] = _s16((l * level + nl) * 32767);
    out[i * 2 + 1] = _s16((r * level + nr) * 32767);
  }
  return wavOf(out, rate);
}

/// A second-order Butterworth high or low pass.
class _Biquad {
  double _b0 = 1, _b1 = 0, _b2 = 0, _a1 = 0, _a2 = 0, _x1 = 0, _x2 = 0, _y1 = 0, _y2 = 0;

  _Biquad([double? f, int rate = synthRate, bool high = false]) {
    if (f != null) set(f, rate, high);
  }

  void set(double f, int rate, [bool high = false]) {
    final w0 = 2 * math.pi * f / rate, al = math.sin(w0) / (2 * 0.7071), c = math.cos(w0), a0 = 1 + al;
    _b0 = (high ? (1 + c) / 2 : (1 - c) / 2) / a0;
    _b1 = (high ? -(1 + c) : 1 - c) / a0;
    _b2 = _b0;
    _a1 = -2 * c / a0;
    _a2 = (1 - al) / a0;
  }

  double process(double v) {
    final o = _b0 * v + _b1 * _x1 + _b2 * _x2 - _a1 * _y1 - _a2 * _y2;
    _x2 = _x1;
    _x1 = v;
    _y2 = _y1;
    _y1 = o;
    return o;
  }
}

/// The background noise, as the Vessel makes it (AudioEngine.kt's NoiseBed).
class _NoiseBed {
  final int rate;
  _NoiseBed(this.rate);

  double left = 0, right = 0;
  final _rand = math.Random(3);
  final _pinks = List.generate(3, (_) => Float64List(3));
  final _brown = Float64List(2);
  late final _brownHp = List.generate(2, (_) => _Biquad(20, rate, true));
  late final _deepHp = List.generate(3, (_) => _Biquad(20, rate, true));
  late final _deepLp = List.generate(3, (_) => [_Biquad(110, rate), _Biquad(110, rate)]);
  late final _airLp = List.generate(2, (_) => _Biquad(600, rate));
  final _cut = [_Biquad(), _Biquad()];
  bool _cutOn = false;
  String _tone = '';
  int _n = 0;

  double _white() => _rand.nextDouble() * 2 - 1;

  double _pink(int i) {
    final w = _white(), b = _pinks[i];
    b[0] = 0.99765 * b[0] + w * 0.0990460;
    b[1] = 0.96300 * b[1] + w * 0.2965164;
    b[2] = 0.57000 * b[2] + w * 1.0526913;
    return (b[0] + b[1] + b[2] + w * 0.1848) * 0.11;
  }

  double _deep(int i) => _deepLp[i][1].process(_deepLp[i][0].process(_deepHp[i].process(_pink(i))));

  void next(String color, String tone) {
    if (tone != _tone) {
      _tone = tone;
      final f = const {'soft': 2000.0, 'dull': 600.0, 'deep': 200.0}[tone];
      _cutOn = f != null;
      if (f != null) {
        for (final c in _cut) {
          c.set(f, rate);
        }
      }
    }
    final t = _n++ / rate;
    switch (color) {
      case 'engine':
        final common = _deep(2);
        double sine(double hz) => math.sin(2 * math.pi * hz * t);
        final tones = 0.0356 * sine(55) + 0.0259 * sine(55.5) + 0.0113 * sine(82.5) + 0.0065 * sine(110);
        double side(int ch) =>
            (1.887 * common + 0.943 * _deep(ch)) * (1 + 0.07 * math.sin(2 * math.pi * 5 / 64 * t + ch * 1.3)) +
            0.2395 * _airLp[ch].process(_pink(ch)) * (1 + 0.12 * math.sin(2 * math.pi * 3 / 64 * t + ch * 2.6)) +
            tones;
        left = side(0);
        right = side(1);
      case 'white':
        left = 0.333 * _white();
        right = 0.333 * _white();
      case 'brown':
        double side(int ch) => 0.752 * _brownHp[ch].process(_brown[ch] = 0.996 * _brown[ch] + 0.05 * _white());
        left = side(0);
        right = side(1);
      default:
        left = _pink(0);
        right = _pink(1);
    }
    if (_cutOn) {
      left = _cut[0].process(left);
      right = _cut[1].process(right);
    }
  }
}

/// A pair of slowly wandering numbers (noise that has been through two low-pass filters each): complex noise as wide as
/// the cutoff, around 0 Hz.
class _Wander {
  double i = 0, q = 0, i2 = 0, q2 = 0;
  double _a = 0.1;

  void tune(double cutoff, int rate) => _a = 1 - math.exp(-2 * math.pi * cutoff / rate);

  void step(double ni, double nq) {
    i2 += (ni - i2) * _a;
    q2 += (nq - q2) * _a;
    i += (i2 - i) * _a;
    q += (q2 - q) * _a;
  }
}

/// Words that type themselves out with a sound: when, what they say, how fast and what it sounds like.
class TypeBurst {
  final double t, speed, level;
  final String text, sound;

  /// When they are taken away (by other words or a clear), so that typing stops there.
  double until;
  TypeBurst(this.t, this.text, this.speed, this.sound, this.level, [this.until = double.infinity]);
}

const typeSounds = ['tick', 'scan', 'pulse', 'fm', 'blip', 'click'];

/// What a layer of words is doing, for the lines typed on to it.
class _Typing {
  final double speed;
  final String sound;
  final bool typing;

  /// When everything on it so far is out, which a further line waits for.
  double ready;
  final bursts = <TypeBurst>[];
  _Typing(this.speed, this.sound, this.typing, this.ready);
}

/// The typing in [doc]: each `words` cue that types itself out with a sound, and the lines typed on to it later
/// (`words_append`), which the Vessel starts their `pause` after the ones before are out.
List<TypeBurst> typeBursts(TimelineDoc doc) {
  final out = <TypeBurst>[];
  final layers = <int, _Typing>{};
  int layerOf(Map<String, dynamic> e) => (e['layer'] as num?)?.toInt() ?? -1;
  void add(_Typing w, double at, String text) {
    final end = at + text.length / w.speed;
    w.ready = math.max(w.ready, end);
    if (!typeSounds.contains(w.sound)) return;
    final s = previewAt(doc, at);
    final b = TypeBurst(at, text, w.speed, w.sound, s.number('mix.type_vol', 0.5) * s.number('mix.master', 1));
    w.bursts.add(b);
    out.add(b);
  }

  void cut(int layer, double at) {
    for (final b in layers.remove(layer)?.bursts ?? const <TypeBurst>[]) {
      b.until = math.min(b.until, at);
    }
  }

  final events = [...doc.events]..sort((a, b) => TimelineDoc.timeOf(a).compareTo(TimelineDoc.timeOf(b)));
  for (final e in events) {
    final t = TimelineDoc.timeOf(e);
    switch (e['type']) {
      case 'words':
        cut(layerOf(e), t);
        final w = layers[layerOf(e)] = _Typing(
          (((e['type_speed'] as num?) ?? 25).toDouble()).clamp(2.0, 120.0),
          '${e['type_sound'] ?? 'off'}',
          e['typing'] == true,
          t + ((e['fade'] as num?) ?? 1).toDouble(),
        );
        if (w.typing) add(w, t, '${e['text'] ?? ''}');
      case 'words_append':
        final w = layers[layerOf(e)];
        if (w == null || !w.typing) continue;
        add(w, math.max(t, w.ready) + ((e['pause'] as num?) ?? 2).toDouble(), '${e['text'] ?? ''}');
      case 'words_clear':
        final which = e['layers'];
        final gone = t + ((e['fade'] as num?) ?? 0).toDouble();
        for (final layer in layers.keys.toList()) {
          if (which is! List || which.contains(layer)) cut(layer, gone);
        }
    }
  }
  return out;
}

/// The typing sounds as a stereo WAV [seconds] long: a sound for each letter (not for spaces) when it is typed, and no
/// more than 25 a second.
Uint8List renderTyping(List<TypeBurst> bursts, double seconds, {int rate = synthRate}) {
  final n = (math.min(seconds, synthMost) * rate).round();
  final mono = Float32List(n);
  final rand = math.Random(11);
  for (final b in bursts) {
    final every = math.max(1, (b.speed / 25).ceil());
    var typed = 0;
    for (var i = 0; i < b.text.length; i++) {
      final c = b.text.codeUnitAt(i);
      if (c <= 32) continue;
      if (typed++ % every != 0) continue;
      final at = ((b.t + i / b.speed) * rate).round();
      if (at >= n || b.t + i / b.speed >= b.until) break;
      _stamp(mono, at, b.sound, c, b.level * 0.5, rate, rand);
    }
  }
  final out = Int16List(n * 2);
  for (var i = 0; i < n; i++) {
    final v = _s16(mono[i] * 32767);
    out[i * 2] = v;
    out[i * 2 + 1] = v;
  }
  return wavOf(out, rate);
}

/// One letter's sound put into [buf] at sample [at]: like the Vessel's, but made up on the spot.
void _stamp(Float32List buf, int at, String sound, int code, double gain, int rate, math.Random rand) {
  final (ms, voice) = switch (sound) {
    'tick' => (8, (double t, int i) => (math.sin(2 * math.pi * 3200 * t) * 0.6 + (rand.nextDouble() * 2 - 1) * 0.4)),
    'click' => (10, (double t, int i) => (rand.nextDouble() * 2 - 1) * 0.9),
    'scan' => (45, (double t, int i) => math.sin(2 * math.pi * (800 * t + 17000 * t * t))),
    'pulse' => (60, (double t, int i) => math.sin(2 * math.pi * 90 * t)),
    'fm' => (70, (double t, int i) => math.sin(2 * math.pi * 1200 * t + 3 * math.sin(2 * math.pi * 300 * t))),
    _ => (40, (double t, int i) => math.sin(2 * math.pi * (600 + (code % 24) * 40) * t)), // blip
  };
  final len = rate * ms ~/ 1000;
  for (var i = 0; i < len && at + i < buf.length; i++) {
    final t = i / rate;
    buf[at + i] += voice(t, i) * math.exp(-5 * i / len) * gain;
  }
}

int _s16(double v) => v.isNaN ? 0 : v.clamp(-32768.0, 32767.0).round();

/// 16-bit stereo samples as a WAV file's bytes.
Uint8List wavOf(Int16List stereo, int rate) {
  final data = stereo.lengthInBytes;
  final b = ByteData(44 + data);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  b.setUint32(4, 36 + data, Endian.little);
  text(8, 'WAVEfmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little); // PCM
  b.setUint16(22, 2, Endian.little); // two channels
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 4, Endian.little);
  b.setUint16(32, 4, Endian.little);
  b.setUint16(34, 16, Endian.little);
  text(36, 'data');
  b.setUint32(40, data, Endian.little);
  final bytes = b.buffer.asUint8List();
  bytes.setRange(44, 44 + data, stereo.buffer.asUint8List(stereo.offsetInBytes, data));
  return bytes;
}
