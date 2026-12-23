/// Box-neutral e-stim presets (estim_presets.json) and the generator that plays
/// one as the Coyote's pulse data: per channel four 25 ms pairs of frequency
/// (wire 10..240: the pulse PERIOD in ms, see [estimFreqToWire]) and intensity (0..100: the pulse width) for every 100 ms.
///
/// The generator makes the shape only. How strong the box is set is the
/// engine's job (see estim_calibration.dart), so nothing here can get past the
/// wearer's maximum. Everything is deterministic from the preset, the effect
/// value and the seed, so the golden tests (test/estim_cases.json) can pin it
/// and a C port can run the same cases.
///
/// Lane values are 0..1 inside the preset's range; times are in seconds. A
/// preset is a list of stages that play in turn and loop. A stage has a lane per
/// value (freq, level, gate) for each channel: "both" is the base, "A" and "B"
/// change it (a lane that names a "shape" replaces the base lane, otherwise its
/// fields are merged into it). The effect value (0..1, the multi-adjust knob of
/// the MK-312) moves the numbers the preset's "effect" list names, between its
/// at0 and at1 (or along measured "pts", [effect, value] pairs): it multiplies them, or with "op": "set"
/// replaces them. The
/// target "freq.pmul" multiplies the output pulse period (frequency / value).
/// The box's knob is linear through zero: the multiplier is value / 128, so the
/// presets use at0 0 and at1 255/128 and the default 128 / 255 gives exactly 1.
///
/// The preset's range gives the frequency span in Hz. With "freq_scale":
/// "period" a frequency lane moves linearly in pulse period, which is how the
/// MK-312's sweeps move (Waves, Climb). A frequency lane may state its numbers
/// in Hz (v_hz, min_hz, max_hz, from_hz, to_hz) instead of 0..1. The level lane
/// is the pulse charge (peak volts times main-phase width) as a share of what
/// Intense gives at the same setting. A tri lane's "phase" (0..1) starts it part
/// way round its cycle.
library;

import 'dart:convert';
import 'dart:math' as math;

/// The fastest the Coyote pulses: its wire value is the pulse period in ms and the shortest is 10 ms (scope-measured,
/// Notes/coyote3-estim.md). The MK-312's presets reach 333 Hz; above this they play at this rate instead.
const estimMaxHz = 100.0;

/// A pulse rate in Hz as the box's wire value (10..240). The wire value is the pulse PERIOD in milliseconds, in the
/// vendor's steps: 10..100 ms one for one, 100..600 ms in fives (100..200), 600..1000 ms in tens (200..240).
int estimFreqToWire(num hz) {
  final p = (1000 / hz.clamp(1, estimMaxHz)).toDouble();
  final w = p <= 100 ? p : (p <= 600 ? (p - 100) / 5 + 100 : (p - 600) / 10 + 200);
  return w.round().clamp(10, 240);
}

/// The intensity (0..100, the pulse width, about 7 + 1.5 us per step) that plays a pulse of charge [level] (a share of the
/// MK-312 Intense's pulse) at [hz]. Above [estimMaxHz] the box can't pulse as fast, so each pulse is made wider to
/// deliver the charge per second the MK-312 would, up to the box's widest. Nothing here can exceed the calibration wave
/// (100 Hz, full width): it is the strongest the box makes.
int estimIntensity(double level, double hz) {
  final boost = hz > estimMaxHz ? hz / estimMaxHz : 1.0;
  return (level * boost * 100).round().clamp(0, 100);
}

/// 100 ms of pulses: four (frequency, intensity) pairs per channel.
class EstimFrame {
  final List<int> aFreq, aInt, bFreq, bInt;
  const EstimFrame(this.aFreq, this.aInt, this.bFreq, this.bInt);

  /// [frequency, intensity] per 25 ms step, for the channel 'A' or 'B'.
  List<List<int>> channel(String ch) {
    final f = ch == 'A' ? aFreq : bFreq, i = ch == 'A' ? aInt : bInt;
    return [for (var k = 0; k < 4; k++) [f[k], i[k]]];
  }
}

class _Effect {
  final String target; // 'lane.field', or 'stage.dur'
  final bool set;
  final double at0, at1;
  final int? stage;
  final String? ch;

  /// Measured points [effect, value], by effect, in place of the straight line from at0 to at1.
  final List<List<double>>? pts;
  _Effect(Map m)
    : target = m['target'] as String,
      set = m['op'] == 'set',
      pts = m['pts'] == null
          ? null
          : [for (final p in m['pts'] as List) [for (final x in p as List) (x as num).toDouble()]],
      at0 = m['pts'] != null ? ((m['pts'] as List).first as List)[1].toDouble() : (m['at0'] as num).toDouble(),
      at1 = m['pts'] != null ? ((m['pts'] as List).last as List)[1].toDouble() : (m['at1'] as num).toDouble(),
      stage = m['stage'] as int?,
      ch = m['ch'] as String?;
}

class _Stage {
  final Object? dur; // number, [min, max] or null for "until the preset ends"
  final Map<String, Map<String, Map<String, dynamic>>> lanes; // channel -> lane -> spec
  _Stage(this.dur, this.lanes);
}

/// One preset, parsed.
class EstimPreset {
  final String id, name;
  final int? mk312Mode;
  final double freqLo, freqHi, levelLo, levelHi;
  final bool freqPeriod;
  final double effectDefault;
  final List<_Effect> _effects;
  final List<_Stage> _stages;
  final List<String>? pickIds;
  final List<double>? pickHold;

  EstimPreset._(this.id, this.name, this.mk312Mode, this.freqLo, this.freqHi, this.levelLo, this.levelHi, this.freqPeriod,
      this.effectDefault, this._effects, this._stages, this.pickIds, this.pickHold);

  /// A frequency lane value (0..1) as Hz inside the range.
  double vToHz(double v) {
    if (!freqPeriod) return freqLo + v * (freqHi - freqLo);
    final slow = 1 / freqLo, fast = 1 / freqHi;
    return 1 / (slow + v * (fast - slow));
  }

  /// Hz as a frequency lane value, the inverse of [vToHz].
  double hzToV(double hz) {
    if (!freqPeriod) return (hz - freqLo) / (freqHi - freqLo);
    final slow = 1 / freqLo, fast = 1 / freqHi;
    return (1 / hz - slow) / (fast - slow);
  }

  factory EstimPreset.parse(Map m) {
    final range = (m['range'] as Map?) ?? const {};
    List<double> r(String k, List<double> d) => range[k] == null ? d : [for (final x in range[k] as List) (x as num).toDouble()];
    final f = r('freq', [50, 150]), l = r('level', [0, 1]);
    final stages = <_Stage>[];
    for (final s in (m['stages'] as List?) ?? const []) {
      s as Map;
      final lanes = <String, Map<String, Map<String, dynamic>>>{'A': {}, 'B': {}};
      final both = (s['both'] as Map?) ?? const {};
      for (final ch in ['A', 'B']) {
        final over = (s[ch] as Map?) ?? const {};
        for (final lane in {...both.keys, ...over.keys}) {
          final b = both[lane] == null ? <String, dynamic>{} : Map<String, dynamic>.from(both[lane] as Map);
          final o = over[lane] == null ? <String, dynamic>{} : Map<String, dynamic>.from(over[lane] as Map);
          lanes[ch]![lane as String] = o.containsKey('shape') ? o : {...b, ...o};
        }
      }
      stages.add(_Stage(s['dur'], lanes));
    }
    final pick = m['pick'] as Map?;
    return EstimPreset._(
      m['id'] as String,
      m['name'] as String,
      m['mk312_mode'] as int?,
      f[0], f[1], l[0], l[1],
      range['freq_scale'] == 'period',
      128 / 255, // the MK-312's multi-adjust rests at 128

      [for (final e in (m['effect'] as List?) ?? const []) _Effect(e as Map)],
      stages,
      pick == null ? null : [for (final x in pick['ids'] as List) x as String],
      pick == null ? null : [for (final x in pick['hold'] as List) (x as num).toDouble()],
    );
  }
}

/// All the presets, in list order.
class EstimLibrary {
  final List<EstimPreset> presets;
  final Map<String, EstimPreset> _byId;
  EstimLibrary(this.presets) : _byId = {for (final p in presets) p.id: p};

  factory EstimLibrary.parse(String json) =>
      EstimLibrary([for (final p in (jsonDecode(json) as Map)['presets'] as List) EstimPreset.parse(p as Map)]);

  EstimPreset? operator [](String id) => _byId[id];

  /// A generator for [id], at [effect] (0..1; null for the preset's default).
  EstimGenerator generator(String id, {double? effect, int seed = 1}) {
    final p = _byId[id];
    if (p == null) throw ArgumentError('no preset $id');
    return EstimGenerator._(this, p, effect ?? p.effectDefault, _Rng(seed));
  }
}

class _Rng {
  int _s;
  _Rng(int seed) : _s = (seed * 2654435761 + 1) & 0xFFFFFFFF {
    if (_s == 0) _s = 1;
    for (var i = 0; i < 4; i++) {
      next();
    }
  }

  /// xorshift32, 0 up to but not including 1.
  double next() {
    var x = _s;
    x ^= (x << 13) & 0xFFFFFFFF;
    x ^= x >> 17;
    x ^= (x << 5) & 0xFFFFFFFF;
    _s = x & 0xFFFFFFFF;
    return _s / 4294967296.0;
  }

  double between(double a, double b) => a + (b - a) * next();
}

/// Looks up a lane's numbers with the effect applied.
class _Src {
  final EstimGenerator g;
  final int stage;
  final String ch, lane;
  final Map<String, dynamic> spec;
  _Src(this.g, this.stage, this.ch, this.lane, this.spec);

  double _fx(String field, double x) => g._applyEffect('$lane.$field', stage, ch, x);

  /// A single number field.
  double n(String field, double def) {
    final v = spec[field];
    return _fx(field, v is num ? v.toDouble() : (v is List ? (v[0] as num).toDouble() : def));
  }

  /// A number or [min, max] field, as a random draw.
  double draw(String field, double def) {
    final v = spec[field];
    if (v is List) return g._rng.between(_fx(field, (v[0] as num).toDouble()), _fx(field, (v[1] as num).toDouble()));
    return _fx(field, v is num ? v.toDouble() : def);
  }

  String? str(String field) => spec[field] as String?;
}

abstract class _Lane {
  double step(double dt);
}

class _Steady extends _Lane {
  final _Src s;
  _Steady(this.s);
  @override
  double step(double dt) => s.n('v', 0.5);
}

class _Tri extends _Lane {
  final _Src s;
  late double phase = (s.spec['phase'] as num?)?.toDouble() ?? 0;
  _Tri(this.s);
  @override
  double step(double dt) {
    phase += dt / math.max(s.n('period', 4), 0.05);
    final f = phase - phase.floorToDouble();
    final t = 1 - (1 - 2 * f).abs();
    final lo = s.n('min', 0), hi = s.n('max', 1);
    return lo + (hi - lo) * t;
  }
}

class _Ramp extends _Lane {
  final _Src s;
  final double stageDur;
  double prog = 0;
  int dir = 1;
  _Ramp(this.s, this.stageDur);
  @override
  double step(double dt) {
    final dur = math.max(s.spec.containsKey('dur') ? s.n('dur', 10) : (stageDur.isFinite ? stageDur : 10), 0.05);
    prog += dir * dt / dur;
    final end = s.str('end') ?? 'hold';
    if (prog >= 1 || prog <= 0) {
      if (end == 'loop') {
        prog -= prog.floorToDouble();
      } else if (end == 'reverse') {
        dir = -dir;
        prog = prog.clamp(0.0, 1.0);
      } else {
        prog = prog.clamp(0.0, 1.0);
      }
    }
    final a = s.n('from', 0), b = s.n('to', 1);
    return a + (b - a) * prog;
  }
}

class _Random extends _Lane {
  final _Src s;
  double cur = 0, target = 0, left = 0, hold = 1;
  _Random(this.s) {
    cur = _pick();
    target = _pick();
    hold = left = _hold();
  }
  double _pick() => s.g._rng.between(s.n('min', 0), s.n('max', 1));
  double _hold() => math.max(s.draw('hold', 1), 0.05);
  @override
  double step(double dt) {
    left -= dt;
    if (left <= 0) {
      cur = target;
      target = _pick();
      hold = left = _hold();
    }
    return s.spec['smooth'] == true ? cur + (target - cur) * (1 - left / hold) : cur;
  }
}

/// 1 while a channel is on, 0 while its gate is off.
class _Gate {
  final _Src? s;
  bool on = true;
  double left = 0;
  _Gate(this.s) {
    if (s != null) {
      on = s!.str('start') != 'off';
      left = _len();
    }
  }
  double _len() => math.max(s!.draw(on ? 'on' : 'off', 1), 0.025);
  bool step(double dt) {
    if (s == null) return true;
    left -= dt;
    while (left <= 0) {
      on = !on;
      left += _len();
    }
    return on;
  }
}

class _Chan {
  final _Lane freq, level;
  final _Gate gate;
  _Chan(this.freq, this.level, this.gate);
}

/// Plays one preset, 100 ms a call to [next], from its start.
class EstimGenerator {
  final EstimLibrary _lib;
  final EstimPreset preset;
  double _effect;
  final _Rng _rng;
  int _stage = 0;
  double _stageLeft = double.infinity;
  Map<String, _Chan> _chans = {};
  EstimGenerator? _sub;
  double _subLeft = 0;

  EstimGenerator._(this._lib, this.preset, this._effect, this._rng) {
    if (preset.pickIds != null) {
      _pickNext();
    } else {
      _enter(0);
    }
  }

  /// The effect value, 0..1; takes hold from the next call, without a jump in a running wave.
  double get effect => _effect;
  set effect(double e) {
    _effect = e.clamp(0.0, 1.0);
    _sub?.effect = _effect;
  }

  double _applyEffect(String target, int stage, String ch, double x) {
    var v = x;
    for (final e in preset._effects) {
      if (e.target != target || (e.stage != null && e.stage != stage) || (e.ch != null && e.ch != ch)) continue;
      final k = e.pts != null ? _along(e.pts!, _effect) : e.at0 + (e.at1 - e.at0) * _effect;
      v = e.set ? k : v * k;
    }
    return v;
  }

  /// The value at [x] between the points [pts] ([x, value], by x): straight lines from one to the next.
  static double _along(List<List<double>> pts, double x) {
    if (x <= pts.first[0]) return pts.first[1];
    for (var i = 1; i < pts.length; i++) {
      if (x <= pts[i][0]) {
        final a = pts[i - 1], b = pts[i];
        return a[1] + (b[1] - a[1]) * (x - a[0]) / (b[0] - a[0]);
      }
    }
    return pts.last[1];
  }

  double _draw(Object? raw, int stage) {
    if (raw == null) return double.infinity;
    if (raw is List) {
      return _rng.between(_applyEffect('stage.dur', stage, '', (raw[0] as num).toDouble()),
          _applyEffect('stage.dur', stage, '', (raw[1] as num).toDouble()));
    }
    return _applyEffect('stage.dur', stage, '', (raw as num).toDouble());
  }

  void _enter(int i) {
    _stage = i;
    final st = preset._stages[i];
    _stageLeft = _draw(st.dur, i);
    _chans = {};
    for (final ch in ['A', 'B']) {
      final lanes = st.lanes[ch]!;
      _Lane build(String name, double def) {
        var spec = lanes[name] ?? {'shape': 'steady', 'v': def};
        if (name == 'freq') {
          spec = Map<String, dynamic>.from(spec);
          for (final k in ['v', 'min', 'max', 'from', 'to']) {
            final hz = spec['${k}_hz'];
            if (hz is num) spec[k] = preset.hzToV(hz.toDouble());
          }
        }
        final src = _Src(this, i, ch, name, spec);
        switch (spec['shape']) {
          case 'tri':
            return _Tri(src);
          case 'ramp':
            return _Ramp(src, _stageLeft);
          case 'random':
            return _Random(src);
          default:
            return _Steady(src);
        }
      }

      final g = lanes['gate'];
      _chans[ch] = _Chan(build('freq', 0.5), build('level', 1), _Gate(g == null ? null : _Src(this, i, ch, 'gate', g)));
    }
  }

  void _pickNext() {
    final ids = preset.pickIds!;
    final id = ids[(_rng.next() * ids.length).floor().clamp(0, ids.length - 1)];
    _sub = _lib.generator(id, effect: _effect, seed: (_rng.next() * 1e6).floor() + 1);
    final h = preset.pickHold!;
    _subLeft = _rng.between(h[0], h[1]);
  }

  /// The next 100 ms.
  EstimFrame next() {
    if (_sub != null) {
      if (_subLeft <= 0) _pickNext();
      _subLeft -= 0.1;
      return _sub!.next();
    }
    final out = {for (final ch in ['A', 'B']) ch: (<int>[], <int>[])};
    for (var k = 0; k < 4; k++) {
      const dt = 0.025;
      if (_stageLeft <= 0) _enter((_stage + 1) % preset._stages.length);
      _stageLeft -= dt;
      for (final ch in ['A', 'B']) {
        final c = _chans[ch]!;
        final f = c.freq.step(dt).clamp(0.0, 1.0), l = c.level.step(dt).clamp(0.0, 1.0);
        final on = c.gate.step(dt);
        // "freq.pmul" stretches the pulse period of the whole channel (the multi-adjust of Rhythm, Orgasm, Intense).
        final pm = _applyEffect('freq.pmul', _stage, ch, 1.0);
        final hz = pm == 1.0 ? preset.vToHz(f) : (preset.vToHz(f) / math.max(pm, 0.001)).clamp(preset.freqLo, preset.freqHi);
        final level = preset.levelLo + l * (preset.levelHi - preset.levelLo);
        out[ch]!.$1.add(estimFreqToWire(hz));
        out[ch]!.$2.add(on ? estimIntensity(level, hz) : 0);
      }
    }
    return EstimFrame(out['A']!.$1, out['A']!.$2, out['B']!.$1, out['B']!.$2);
  }
}
