/// The channels of the phone's toys, as core/app/toys.c has them for the
/// unit's: V1 to V6, each with a level from 0 to 20, a pattern that plays on
/// it, and a speed for the pattern. Each of a toy's outputs follows one
/// channel, or none, and runs at its channel's level scaled to its own range.
/// Commands (others.h 0x40 stop, 0x41 set) set the channels as a whole.
///
/// A channel with a pattern is "driven": its level is how high the pattern
/// takes it, and what it runs at is worked out from them as they go.
/// Reactions (a channel following its wearer's voice or movement) come from
/// the unit's sensors, so the phone doesn't run them.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../comm/board_protocol.dart';
import '../comm/hivesight_toy_cue.dart';
import '../comm/patterns.dart';
import 'toy_driver.dart';

/// How hard a pattern runs, 0 to 1, on a row, [ms] in; below 0 where nothing drives the row.
typedef PatternFn = double Function(int row, int ms);

/// Finds a pattern: a built-in one by its name, or a custom one by its hash
/// (8 bytes, hex); null for one that isn't here (yet).
typedef PatternFinder = PatternFn? Function(String? builtIn, String? hashHex);

PatternFn? findPattern(String? builtIn, String? hashHex) {
  if (builtIn != null) {
    if (!builtInPatterns.contains(builtIn)) return null;
    return (row, ms) => builtInLevel(builtIn, row, ms / 1000);
  }
  final e = hashHex == null ? null : PatternLibrary.instance?.byHash(hashHex);
  if (e == null) return null;
  final p = e.pattern;
  return (row, ms) => p.level(row, ms) ?? -1;
}

class ToyChannel {
  /// As set; while driven, how high the pattern goes.
  int level = 0;

  /// What it's running at now.
  int out = 0;
  int speed = 100;

  /// What plays: its key (the name, or the hash), and how.
  String? patternKey;
  PatternFn? pattern;

  /// Held at 0 till a custom pattern, by its hash, comes.
  String? waitingFor;
  int patternMs = 0;
  int row = 0;

  bool get driven => pattern != null || waitingFor != null;
}

class ToyEngine {
  ToyEngine({PatternFinder? finder}) : _find = finder ?? findPattern;

  static const channelCount = OthersCommand.vibeChannels;
  static const levelTop = OthersCommand.levelTop;
  static const speedMin = 25, speedMax = 300;

  final PatternFinder _find;
  final List<ToyChannel> channels = List.generate(channelCount, (_) => ToyChannel());
  int _last = -1;

  /// Whether anything's on: a channel above 0 or a pattern playing.
  bool get active => channels.any((c) => c.level > 0 || c.driven || c.out > 0);

  /// A channel's place among [mask]'s: 0 for the lowest.
  static int _rowIn(int mask, int channel) {
    var row = 0;
    for (var c = 0; c < channel; c++) {
      row += (mask >> c) & 1;
    }
    return row;
  }

  /// Stop every pattern, and set every channel to 0.
  void stopAll() {
    for (final c in channels) {
      c
        ..level = 0
        ..out = 0
        ..pattern = null
        ..patternKey = null
        ..waitingFor = null;
    }
    _softMs = -1;
  }

  /// A command's bytes: a stop, or a set (a part of a pattern is for the
  /// pattern library, not for us). Returns whether it was one of ours.
  bool apply(Uint8List what) {
    if (what.isEmpty) return false;
    if (what[0] == OthersCommand.vibeStop) {
      stopAll();
      return true;
    }
    if (what[0] != OthersCommand.vibeSet) return false;
    final cue = ToyCue.parse(base64Encode(what));
    // A reaction follows the wearer's voice or movement, which only a unit senses: nothing to do
    if (cue.kind != ToyKind.set || cue.react != 0) return false;
    set(cue.mask, cue.levels, speed: cue.speed, builtIn: cue.builtIn, hash: cue.custom ? cue.hashHex : null);
    return true;
  }

  /// Set the channels in [mask] as a whole, as toys_set does: each one's
  /// level, the speed and the pattern (a built-in by name, or a custom one
  /// by hash, which holds them at 0 till it's here). A channel already
  /// playing the pattern keeps its place in it, and one that starts it takes
  /// the place of one of the others that's playing it, so they're in step.
  void set(int mask, List<int> levels, {int speed = 100, String? builtIn, String? hash}) {
    mask &= (1 << channelCount) - 1;
    final key = hash ?? builtIn;
    final fn = key == null ? null : _find(builtIn, hash);
    final waiting = hash != null && fn == null;
    // A built-in one that isn't ours is no pattern at all.
    final pattern = waiting ? null : fn;
    var inStep = false;
    var place = 0;
    for (var c = 0; c < channelCount && pattern != null && !inStep; c++) {
      if (mask & (1 << c) != 0 && channels[c].patternKey == key && channels[c].pattern != null) {
        inStep = true;
        place = channels[c].patternMs;
      }
    }
    final s = speed.clamp(speedMin, speedMax);
    for (var c = 0; c < channelCount; c++) {
      if (mask & (1 << c) == 0) continue;
      final ch = channels[c];
      ch.speed = s;
      ch.level = (c < levels.length ? levels[c] : 0).clamp(0, levelTop);
      ch.row = _rowIn(mask, c);
      ch.waitingFor = waiting ? hash : null;
      if (pattern != null && ch.patternKey != key) ch.patternMs = inStep ? place : 0;
      ch.pattern = pattern;
      ch.patternKey = pattern != null || waiting ? key : null;
    }
  }

  /// Advance to [nowMs]: patterns play, and the waiting ones start when
  /// theirs has come, all together.
  /// How long a soft start takes to come up to the levels set, and how far into it (-1: not soft). After the
  /// wearer allows commands again, the first one comes up gradually from 0, whatever the sender's screen says.
  static const softStartMs = 2500;
  int _softMs = -1;
  void softStart() => _softMs = 0;

  void tick(int nowMs) {
    final dt = _last < 0 ? 0 : nowMs - _last;
    _last = nowMs;
    // Those waiting for a pattern that's come, in step
    for (final ch in channels) {
      final w = ch.waitingFor;
      if (w == null) continue;
      final fn = _find(null, w);
      if (fn == null) continue;
      for (final o in channels) {
        if (o.waitingFor == w) {
          o
            ..waitingFor = null
            ..pattern = fn
            ..patternMs = 0;
        }
      }
    }
    for (final ch in channels) {
      if (!ch.driven) {
        ch.out = ch.level;
        continue;
      }
      if (ch.waitingFor != null) {
        ch.out = 0; // held till its pattern comes
        continue;
      }
      ch.patternMs += dt * ch.speed ~/ 100;
      final v = ch.pattern!(ch.row, ch.patternMs);
      ch.out = v <= 0 ? 0 : (v * ch.level + 0.5).floor();
    }
    if (_softMs >= 0) {
      _softMs += dt;
      final f = (_softMs / softStartMs).clamp(0.0, 1.0);
      if (f >= 1.0) {
        _softMs = -1;
      } else {
        for (final ch in channels) {
          ch.out = (ch.out * f).floor();
        }
      }
    }
  }

  /// Each of a toy's outputs at its channel's level, scaled to its own range.
  void setOutputs(Toy toy) {
    for (final o in toy.outputs) {
      final out = o.channel >= 0 && o.channel < channelCount ? channels[o.channel].out : 0;
      o.level = (out * o.max + levelTop ~/ 2) ~/ levelTop;
    }
  }
}
