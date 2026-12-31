/// A virtual Coyote 3, for trying E-stim on a computer without a box: it takes the box's own commands
/// (coyote_driver.dart) and behaves as the bench found the real one does, so everything above the Bluetooth link
/// runs as it would with hardware. What it's putting out is shown by ui/virtual_estim_panel.dart. It can't tell
/// anything about the radio, or about how a pattern feels.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'coyote_driver.dart';

/// The id it is connected to by, never remembered as the wearer's box.
const virtualCoyoteId = 'virtual-coyote';

/// What one channel did in a 25 ms step.
typedef VirtualPulse = ({int strength, int wire, int width});

class VirtualCoyoteChannel {
  int limit = 200, strength = 0;

  /// The last [VirtualCoyote.history] steps, oldest first; a width of 0 is no pulses.
  final trace = <VirtualPulse>[];
}

class VirtualCoyote extends ChangeNotifier implements CoyoteLink {
  VirtualCoyote({int Function()? clock}) : _clock = clock ?? _wallClock;

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;

  /// Steps of 25 ms kept: 5 seconds.
  static const history = 200;

  /// Pulses stop this long after the last B0, which come every 100 ms.
  static const streamMs = 250;

  final int Function() _clock;
  final a = VirtualCoyoteChannel(), b = VirtualCoyoteChannel();
  void Function(Uint8List)? _notify;
  void Function()? _dropped;
  int _lastStream = 0;

  /// A pretend battery, which runs down a percent a minute while it's connected.
  static const drainMs = 60000;
  late final int _charge = 70 + math.Random().nextInt(30);
  int _used = 0, _connectedAt = 0;
  int get battery =>
      math.max(1, _charge - (_used + (connected ? _clock() - _connectedAt : 0)) ~/ drainMs);

  /// The time the traces reach.
  int _traceAt = 0;

  bool get connected => _notify != null;

  /// Whether pulses are still coming: the strengths stay when they stop.
  bool get streaming => connected && _clock() - _lastStream < streamMs;

  CoyoteLink connect(void Function(Uint8List) onData, void Function() onDropped) {
    _forget();
    _notify = onData;
    _dropped = onDropped;
    _traceAt = _connectedAt = _clock();
    notifyListeners();
    return this;
  }

  /// The app lets go of it: as the real box, it forgets its strengths.
  void disconnect() {
    if (connected) _used += _clock() - _connectedAt;
    _notify = null;
    _dropped = null;
    _forget();
    notifyListeners();
  }

  /// Switched off at the box: the link drops.
  void switchOff() {
    final dropped = _dropped;
    disconnect();
    dropped?.call();
  }

  void _forget() {
    _lastStream = 0;
    for (final c in [a, b]) {
      c
        ..limit = 200
        ..strength = 0
        ..trace.clear();
    }
  }

  @override
  bool write(Uint8List data) {
    if (!connected) return false;
    if (data.length >= 3 && data[0] == 0xBF) {
      a.limit = data[1];
      b.limit = data[2];
    } else if (data.length == 20 && data[0] == 0xB0) {
      final seq = data[1] >> 4;
      _change(a, (data[1] >> 2) & 3, data[2]);
      _change(b, data[1] & 3, data[3]);
      advance();
      _pulses(a, data, 4);
      _pulses(b, data, 12);
      _lastStream = _traceAt = _clock();
      if (seq != 0) _notify?.call(Uint8List.fromList([0xB1, seq, a.strength, b.strength]));
    }
    notifyListeners();
    return true;
  }

  /// Bring the traces up to now: with no stream coming, time still passes, with no pulses.
  void advance() {
    if (!connected || streaming) return;
    final steps = (_clock() - _traceAt) ~/ 25;
    if (steps <= 0) return;
    _traceAt += steps * 25;
    for (final c in [a, b]) {
      for (var i = 0; i < steps && i < history; i++) {
        c.trace.add((strength: c.strength, wire: 0, width: 0));
      }
      _trim(c);
    }
  }

  void _trim(VirtualCoyoteChannel c) {
    if (c.trace.length > history) c.trace.removeRange(0, c.trace.length - history);
  }

  /// Mode 1 up, 2 down, 3 set. A strength over the soft limit puts the channel at 0.
  void _change(VirtualCoyoteChannel c, int mode, int value) {
    if (mode == 0) return;
    final want = switch (mode) { 1 => c.strength + value, 2 => c.strength - value, _ => value };
    c.strength = want > c.limit || want < 0 ? 0 : want;
  }

  /// Four frequencies then four intensities. An invalid value in any of them drops the channel's 100 ms.
  void _pulses(VirtualCoyoteChannel c, Uint8List d, int at) {
    var ok = true;
    for (var i = 0; i < 4; i++) {
      if (d[at + i] < 10 || d[at + i] > 240 || d[at + 4 + i] > 100) ok = false;
    }
    for (var i = 0; i < 4; i++) {
      c.trace.add((strength: c.strength, wire: ok ? d[at + i] : 0, width: ok ? d[at + 4 + i] : 0));
    }
    _trim(c);
  }
}

/// The pulse rate a wire value stands for (the inverse of estimFreqToWire, estim_generator.dart).
double virtualCoyoteHz(int wire) {
  if (wire <= 0) return 0;
  final period = wire <= 100 ? wire : (wire <= 200 ? (wire - 100) * 5 + 100 : (wire - 200) * 10 + 600);
  return 1000 / period;
}
