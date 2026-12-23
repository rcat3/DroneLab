/// The sound that goes to the Vessels on the media port as one stream: a video's own sound and the music, mixed
/// here in 10 ms blocks with gains that move smoothly (so a crossfade is exact), then sent as RTP L16 stereo.
/// The Dart counterpart of tools/hivesight-sender/audiomix.py.
///
/// The mixer's clock is a Stopwatch, not the timer's period: a Windows timer fires about every 15 ms however
/// short it's asked to be, so each tick sends every block that has come due (one or two) rather than one per tick.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

const mixRate = 48000;

/// One packet of the sound: 10 ms.
const mixBlockFrames = 480;

/// Seconds it keeps sending silence after the last sound, so the Vessel's buffer isn't left to run dry between tracks.
const _holdSeconds = 0.6;

/// One source of sound: a ring of stereo 16-bit frames the source fills (at its own pace) and the mixer empties,
/// and two gains: one that ramps (fades) and a steady one (the music's volume).
class MixTrack {
  MixTrack(this.id, {int capacityFrames = mixRate * 6, this.prefillFrames = mixRate ~/ 20})
    : _cap = capacityFrames,
      _ring = Int16List(capacityFrames * 2);

  final String id;
  final int _cap;
  final Int16List _ring;

  /// How much it waits to have in hand before it starts, and again after running dry.
  int prefillFrames;
  int _rd = 0, _fill = 0;
  bool _started = false;
  final Uint8List _carry = Uint8List(4);
  int _carryLen = 0;

  /// The gain now, where it's going, and its change per block.
  double gain = 1, target = 1, _step = 0;

  /// The steady second gain (the music's volume).
  double master = 1;

  /// Held: the mixer takes nothing from it (so whatever feeds it is held up when the ring is full).
  bool paused = false;

  /// Frames the mixer has taken since the last [clear]: a track's place in its file.
  int consumed = 0;

  /// Called when the ring has fallen below [drainBelowFrames]: the source may send more.
  void Function()? onDrain;
  int drainBelowFrames = mixRate * 2;

  int get buffered => _fill;

  /// The mixer's way of being told there's something to play (its clock runs only while there is).
  void Function()? wake;

  /// Interleaved stereo 16-bit samples from a source that already has them in blocks. The oldest go if it's full.
  void push(Int16List s) => _pushSamples(s, 0, s.length);

  /// Raw little-endian s16 stereo bytes in any chunking (a pipe's).
  void pushBytes(Uint8List c) {
    var o = 0;
    while (_carryLen > 0 && _carryLen < 4 && o < c.length) {
      _carry[_carryLen++] = c[o++];
    }
    if (_carryLen == 4) {
      _pushRaw(_carry, 0, 4);
      _carryLen = 0;
    }
    final whole = ((c.length - o) >> 2) << 2;
    if (whole > 0) {
      _pushRaw(c, o, whole);
      o += whole;
    }
    while (o < c.length) {
      _carry[_carryLen++] = c[o++];
    }
  }

  void _pushRaw(Uint8List b, int off, int len) {
    final bd = ByteData.sublistView(b, off, off + len);
    final n = len >> 1;
    final s = Int16List(n);
    for (var i = 0; i < n; i++) {
      s[i] = bd.getInt16(i * 2, Endian.little);
    }
    _pushSamples(s, 0, n);
  }

  void _pushSamples(Int16List s, int from, int to) {
    wake?.call();
    var n = (to - from) >> 1; // frames
    var o = from;
    if (n >= _cap) {
      o = to - _cap * 2;
      n = _cap;
    }
    if (_fill + n > _cap) {
      final drop = _fill + n - _cap;
      _rd = (_rd + drop) % _cap;
      _fill -= drop;
    }
    var w = (_rd + _fill) % _cap;
    final first = math.min(n, _cap - w);
    _ring.setRange(w * 2, (w + first) * 2, s, o);
    if (n > first) _ring.setRange(0, (n - first) * 2, s, o + first * 2);
    _fill += n;
  }

  /// Forget what's buffered (a seek, or the video changing).
  void clear() {
    _rd = 0;
    _fill = 0;
    _started = false;
    _carryLen = 0;
    consumed = 0;
  }

  void setGain(double g) {
    gain = target = g;
    _step = 0;
  }

  void fadeTo(double g, double secs) {
    target = g;
    final blocks = math.max(1.0, secs * mixRate / mixBlockFrames);
    _step = secs > 0 ? (target - gain) / blocks : target - gain;
  }

  /// Add the next 10 ms into [acc] (interleaved floats, full scale 1.0); false if it had nothing.
  bool mixInto(Float32List acc) {
    if (paused) return false;
    final g0 = gain;
    var g1 = g0;
    if (_step != 0) {
      g1 = g0 + _step;
      if ((_step > 0 && g1 >= target) || (_step < 0 && g1 <= target)) {
        g1 = target;
        _step = 0;
      }
      gain = g1;
    }
    if (!_started) {
      if (_fill < prefillFrames) return false;
      _started = true;
    }
    var have = mixBlockFrames;
    if (_fill < have) {
      _started = false; // ran dry: waits for a little again
      have = _fill;
    }
    if (have == 0) return false;
    final m = master / 32768.0;
    final a0 = g0 * m, da = (g1 - g0) * m / mixBlockFrames;
    var rd = _rd;
    for (var i = 0; i < have; i++) {
      final g = a0 + da * i;
      acc[i * 2] += _ring[rd * 2] * g;
      acc[i * 2 + 1] += _ring[rd * 2 + 1] * g;
      if (++rd == _cap) rd = 0;
    }
    _rd = rd;
    _fill -= have;
    consumed += have;
    if (_fill < drainBelowFrames) onDrain?.call();
    return true;
  }
}

class MediaMixer {
  /// [send] gets each 10 ms block (reused: copy it if it's kept); [volume] is the level of all of it.
  MediaMixer({required this.send, required this.volume});

  final void Function(Int16List block) send;
  final double Function() volume;
  final Map<String, MixTrack> _tracks = {};
  final Float32List _acc = Float32List(mixBlockFrames * 2);
  final Int16List _out = Int16List(mixBlockFrames * 2);
  final Stopwatch _clock = Stopwatch();
  Timer? _timer;
  int _sent = 0;
  double _lastSound = -100;

  /// RMS of what's going out, in dB from full scale; -100 for silence.
  double levelDb = -100;

  MixTrack track(String id, {int capacityFrames = mixRate * 6, int prefillFrames = mixRate ~/ 20}) {
    final t = _tracks[id] ??= MixTrack(id, capacityFrames: capacityFrames, prefillFrames: prefillFrames)
      ..wake = _ensureRunning;
    return t;
  }

  void drop(String id) => _tracks.remove(id);

  void _ensureRunning() {
    if (_timer != null) return;
    _clock
      ..reset()
      ..start();
    _sent = 0;
    _lastSound = -100;
    _timer = Timer.periodic(const Duration(milliseconds: 5), (_) => _tick());
  }

  void _tick() {
    final due = _clock.elapsedMicroseconds ~/ 10000;
    if (due - _sent > 20) _sent = due - 1; // a long stall: go on from now, not in a burst
    while (_sent < due) {
      _sent++;
      _block();
    }
    if (_clock.elapsedMicroseconds / 1e6 - _lastSound > _holdSeconds && _tracks.values.every((t) => t.buffered == 0)) {
      _timer?.cancel();
      _timer = null;
      levelDb = -100;
    }
  }

  void _block() {
    _acc.fillRange(0, _acc.length, 0);
    var any = false;
    for (final t in _tracks.values.toList()) {
      if (t.mixInto(_acc)) any = true;
    }
    final now = _clock.elapsedMicroseconds / 1e6;
    if (any) {
      _lastSound = now;
    } else if (now - _lastSound > _holdSeconds) {
      levelDb = -100;
      return; // nothing playing: nothing sent
    }
    final vol = volume() * 32767;
    var sum = 0.0;
    for (var i = 0; i < _acc.length; i++) {
      final v = (_acc[i].clamp(-1.0, 1.0) * vol).round().clamp(-32768, 32767);
      _out[i] = v;
      sum += v * v;
    }
    if (any) levelDb = 20 * math.log(math.sqrt(sum / _acc.length) / 32768 + 1e-9) / math.ln10;
    send(_out);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _tracks.clear();
  }
}
