/// Plays an e-stim preset on a box for one wearer: owns the strength (what the
/// wearer's calibration allows, how fast it may rise) and streams the shape
/// the generator makes, 100 ms at a time. Nothing here relies on the box to
/// limit anything: the strength sent is never above the wearer's maximum, and a
/// box that reports more than that is silenced.
///
/// A box is whatever takes strengths and 100 ms frames ([EstimBox]); the
/// Coyote's is in coyote_driver.dart, a later MK-312 one can sit beside it. The
/// host calls [tick] every 20..50 ms or so; there are no timers in here.
library;

import 'dart:typed_data';

import 'estim_calibration.dart';
import 'estim_generator.dart';

/// What the engine needs from a box.
abstract class EstimBox {
  /// Whether it's ready: the wearer's limits are in it and it answered.
  bool get ready;

  /// Connected: put the wearer's maximum strengths (0..200) in the box and
  /// find out where its strengths are. Called again after every reconnect.
  void begin(int maxA, int maxB, int nowMs);

  /// Called each tick while not [ready], for retries.
  void poll(int nowMs);

  /// 100 ms: the strengths wanted (already within the wearer's maximum) and
  /// the pulses to play.
  void play(int nowMs, int strengthA, int strengthB, EstimFrame frame);

  /// Strength 0 on both channels and no pulses.
  void silence(int nowMs);

  /// What it sent us.
  void onData(Uint8List data, int nowMs);

  /// The strengths it says it's at, or null before it said.
  int? get actualA;
  int? get actualB;
}

enum EstimState { off, arming, playing, stopped }

class EstimEngine {
  EstimEngine(this.box, this.library, {this.rampUpPerSec = 40});

  final EstimBox box;
  final EstimLibrary library;

  /// How fast a channel's strength may rise, in strength steps (0..200) a second. It may fall at once.
  int rampUpPerSec;

  EstimCalibration calibrationA = const EstimCalibration();
  EstimCalibration calibrationB = const EstimCalibration();

  /// The sender's levels, 0..1 of the wearer's range.
  double levelA = 0, levelB = 0;

  EstimState state = EstimState.off;
  EstimGenerator? _gen;
  String? _presetId;
  double _effect = 128 / 255;
  int _seed = 1;
  int _lastFrame = -1;
  int _lastTick = -1;
  double _strengthA = 0, _strengthB = 0;
  int _stopFrames = 0;

  /// How long a new preset takes to come up to the level, as the MK-312 does at a mode start, and when it began
  /// (null: at the next tick). The strength is cut at once when the preset changes, and climbs from 0.
  int fadeInMs = 2500;
  int? _fadeFrom;
  bool _fading = false;

  /// Whether it's playing, or about to: a level above 0 and not stopped.
  bool get active => state != EstimState.off && state != EstimState.stopped && (levelA > 0 || levelB > 0);

  String? get presetId => _presetId;
  int get strengthA => _strengthA.round();
  int get strengthB => _strengthB.round();

  /// Plays [id] from its start (null for none). Throws if the library hasn't it.
  void setPreset(String? id, {double? effect, int? seed}) {
    final changed = id != _presetId;
    _presetId = id;
    if (changed && id != null) {
      // Cut what was playing and bring the new one in gradually
      _strengthA = _strengthB = 0;
      _fading = true;
      _fadeFrom = null;
    }
    if (effect != null) _effect = effect.clamp(0.0, 1.0);
    if (seed != null) _seed = seed;
    _gen = id == null ? null : library.generator(id, effect: _effect, seed: _seed);
  }

  /// The levels now set come up gradually from 0, as a new preset does.
  void softStart() {
    _fading = true;
    _fadeFrom = null;
  }

  /// The preset just set plays at once, with no fade-in (the calibration wave).
  void noFade() => _fading = false;

  /// The effect (multi-adjust) value, 0..1, live.
  set effect(double e) {
    _effect = e.clamp(0.0, 1.0);
    _gen?.effect = _effect;
  }

  /// Both channels' levels, 0..1 of what the wearer accepts.
  void setLevels(double a, double b) {
    levelA = a.clamp(0.0, 1.0);
    levelB = b.clamp(0.0, 1.0);
    if (state == EstimState.stopped && (levelA > 0 || levelB > 0)) state = EstimState.arming; // tick plays it once the box is ready
  }

  /// The box is connected: arm it with the wearer's limits before any level.
  void connected(int nowMs) {
    _strengthA = _strengthB = 0;
    _lastFrame = -1;
    _lastTick = nowMs;
    if (!calibrationA.isSet && !calibrationB.isSet) {
      state = EstimState.off;
      return;
    }
    state = EstimState.arming;
    box.begin(calibrationA.max.clamp(0, 200), calibrationB.max.clamp(0, 200), nowMs);
  }

  /// The link dropped: the box forgets its strengths, so everything starts again from [connected].
  void disconnected() {
    state = EstimState.off;
    _strengthA = _strengthB = 0;
    _lastFrame = -1;
  }

  /// STOP: strength 0 and no pulses at once, and levels 0 until new ones come.
  void stop(int nowMs) {
    levelA = levelB = 0;
    _strengthA = _strengthB = 0;
    state = EstimState.stopped;
    _stopFrames = 3;
    box.silence(nowMs);
  }

  void onData(Uint8List data, int nowMs) => box.onData(data, nowMs);

  int _cap(double level, EstimCalibration c) => c.isSet ? c.strengthFor(level) : 0;

  /// Told each 100 ms frame what each channel runs at: the level (0..255, the share of the wearer's maximum times the
  /// pulse width) and the pulse period (wire value, 10..240; 0 for none), for A then B. All zeros while silent.
  /// The unit's Toy Visualizer draws it, so it's what the wearer feels (after the ramp, fade and maximum).
  void Function(int levelA, int periodA, int levelB, int periodB)? onTrace;

  void _trace(int nowMs, EstimFrame? f) {
    final cb = onTrace;
    if (cb == null) return;
    var la = 0, pa = 0, lb = 0, pb = 0;
    if (f != null) {
      final maxA = calibrationA.isSet ? calibrationA.max.clamp(1, 200) : 1;
      final maxB = calibrationB.isSet ? calibrationB.max.clamp(1, 200) : 1;
      for (var k = 0; k < 4; k++) {
        final a = f.aInt[k] * _strengthA / maxA * 255 / 100, b = f.bInt[k] * _strengthB / maxB * 255 / 100;
        if (a > la) {
          la = a.round().clamp(0, 255);
          pa = f.aFreq[k];
        }
        if (b > lb) {
          lb = b.round().clamp(0, 255);
          pb = f.bFreq[k];
        }
      }
    }
    cb(la, pa.clamp(0, 255), lb, pb.clamp(0, 255));
  }

  /// Advance to [nowMs]: a frame goes to the box every 100 ms.
  void tick(int nowMs) {
    final dtMs = _lastTick < 0 ? 0 : nowMs - _lastTick;
    _lastTick = nowMs;
    if (state == EstimState.off) return;
    if (state == EstimState.stopped) {
      if (_stopFrames > 0 && (_lastFrame < 0 || nowMs - _lastFrame >= 100)) {
        _lastFrame = nowMs;
        _stopFrames--;
        box.silence(nowMs);
        _trace(nowMs, null);
      }
      return;
    }
    if (!box.ready) {
      state = EstimState.arming;
      box.poll(nowMs);
      return;
    }
    // A box above the wearer's maximum (or one that isn't at 0 when we arm) is not played.
    final maxA = calibrationA.isSet ? calibrationA.max.clamp(0, 200) : 0;
    final maxB = calibrationB.isSet ? calibrationB.max.clamp(0, 200) : 0;
    final aa = box.actualA, ab = box.actualB;
    if ((aa != null && aa > maxA) || (ab != null && ab > maxB)) {
      _strengthA = _strengthB = 0;
      if (_lastFrame < 0 || nowMs - _lastFrame >= 100) {
        _lastFrame = nowMs;
        box.silence(nowMs);
        _trace(nowMs, null);
      }
      return;
    }
    state = EstimState.playing;
    // Strength: down at once, up at the ramp limit
    final step = rampUpPerSec * dtMs / 1000.0;
    double move(double cur, int want, int max) {
      final w = want.clamp(0, max);
      return w <= cur ? w.toDouble() : (cur + step).clamp(0.0, w.toDouble());
    }

    var fade = 1.0;
    if (_fading) {
      final from = _fadeFrom ??= nowMs;
      fade = fadeInMs <= 0 ? 1.0 : ((nowMs - from) / fadeInMs).clamp(0.0, 1.0);
      if (fade >= 1.0) _fading = false;
    }
    _strengthA = move(_strengthA, (_cap(levelA, calibrationA) * fade).round(), maxA);
    _strengthB = move(_strengthB, (_cap(levelB, calibrationB) * fade).round(), maxB);
    if (_lastFrame >= 0 && nowMs - _lastFrame < 100) return;
    _lastFrame = nowMs;
    final g = _gen;
    if (g == null) {
      box.silence(nowMs);
      _trace(nowMs, null);
      return;
    }
    final frame = g.next();
    box.play(nowMs, strengthA, strengthB, frame);
    _trace(nowMs, frame);
  }
}
