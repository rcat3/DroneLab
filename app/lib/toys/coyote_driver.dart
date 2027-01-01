/// The DG-LAB Coyote 3.0 as a box for the e-stim engine (estim_engine.dart).
/// Protocol: DG-LAB-OPENSOURCE coyote/v3/README.md, checked against the box in
/// the phase 1 bench tests (Notes/coyote3-estim.md).
///
/// The box advertises without a name: it is found by its address, or by the
/// manufacturer data id [coyoteCompanyId]; only once connected is it
/// "47L121000". It stops its pulses when the 100 ms stream stops, but keeps its
/// strength until the link drops, then forgets it.
///
///   B0 (20 bytes, every 100 ms, written without response)
///     0xB0, seq<<4 | modeA<<2 | modeB (0 none, 1 up, 2 down, 3 set), strength A, strength B (0..200),
///     4 x wire frequency A (10..240: the pulse period in ms, so 10 is 100 Hz), 4 x intensity A (0..100: the pulse
///     width, about 7 + 1.5 us a step), the same for B.
///     An invalid value in a channel's four discards that channel's pulses.
///   B1 (notify): 0xB1, seq, strength A, strength B: acknowledges a change with a sequence number 1..15.
///   BF (write): 0xBF, limit A, limit B, 4 balance/tuning bytes. A set above a limit puts that channel at 0.
library;

import 'dart:typed_data';

import 'estim_engine.dart';
import 'estim_generator.dart';

const coyoteCompanyId = 14663;
const coyoteService = '0000180c-0000-1000-8000-00805f9b34fb';
const coyoteWrite = '0000150a-0000-1000-8000-00805f9b34fb';
const coyoteNotify = '0000150b-0000-1000-8000-00805f9b34fb';
const coyoteBatteryService = '0000180a-0000-1000-8000-00805f9b34fb';
const coyoteBattery = '00001500-0000-1000-8000-00805f9b34fb';
const coyoteName = '47L121000';

/// The way to the box's write characteristic.
abstract class CoyoteLink {
  /// Writes without response. Whether it could be sent.
  bool write(Uint8List data);
}

/// A B0 command. [wave] null (or a channel's pairs null) discards that channel's pulses.
Uint8List coyoteB0({
  int seq = 0,
  int modeA = 0,
  int modeB = 0,
  int strengthA = 0,
  int strengthB = 0,
  List<List<int>>? waveA,
  List<List<int>>? waveB,
}) {
  final out = Uint8List(20);
  out[0] = 0xB0;
  out[1] = ((seq & 15) << 4) | ((modeA & 3) << 2) | (modeB & 3);
  out[2] = strengthA.clamp(0, 200);
  out[3] = strengthB.clamp(0, 200);
  void put(int at, List<List<int>>? w) {
    if (w == null || w.length != 4) {
      for (var i = 0; i < 4; i++) {
        out[at + 4 + i] = 101; // invalid intensity: the box drops the pulses
      }
      return;
    }
    for (var i = 0; i < 4; i++) {
      out[at + i] = w[i][0].clamp(10, 240);
      out[at + 4 + i] = w[i][1].clamp(0, 100);
    }
  }

  put(4, waveA);
  put(12, waveB);
  return out;
}

/// A BF command: the box's soft limits (0..200), then its two balance parameters for both channels (0..255, kept
/// by the box through power cycles): the frequency balance (at slow rates it turns each pulse into a cluster of
/// 1 ms-spaced pulses: 0 none, 160 two, 255 four, scope-measured) and the intensity balance (widens slow pulses a
/// little).
Uint8List coyoteBF(int limitA, int limitB, {int freq = coyoteFreqBalance, int width = coyoteWidthBalance}) =>
    Uint8List.fromList([
      0xBF,
      limitA.clamp(0, 200),
      limitB.clamp(0, 200),
      freq.clamp(0, 255),
      freq.clamp(0, 255),
      width.clamp(0, 255),
      width.clamp(0, 255),
    ]);

/// What the app sets: the MK-312 sends single pulses, so no clusters (DG-LAB's own default, 160, doubles the slow ones).
const coyoteFreqBalance = 0;
const coyoteWidthBalance = 0;

/// A B1 reply: its sequence number and the strengths it's at; null for anything else.
({int seq, int a, int b})? coyoteParseB1(Uint8List d) {
  if (d.length < 4 || d[0] != 0xB1) return null;
  return (seq: d[1], a: d[2], b: d[3]);
}

class CoyoteBox implements EstimBox {
  CoyoteBox(this.link);
  final CoyoteLink link;

  /// How long to wait for an acknowledgement before asking again.
  static const ackMs = 400;

  int _limitA = 0, _limitB = 0;
  bool _limitsSent = false;

  /// The balance parameters sent with the limits (see [coyoteBF]).
  int balanceFreq = coyoteFreqBalance, balanceWidth = coyoteWidthBalance;

  /// Change them now, while connected.
  void setBalance(int freq, int width) {
    balanceFreq = freq.clamp(0, 255);
    balanceWidth = width.clamp(0, 255);
    if (_limitsSent) link.write(_bf());
  }

  Uint8List _bf() => coyoteBF(_limitA, _limitB, freq: balanceFreq, width: balanceWidth);
  bool _ready = false;
  int _seq = 0;
  int _pendingSeq = 0;
  int _pendingAt = 0;
  int _lastProbe = -1;

  /// What we last asked of the box (strengths).
  int _wantA = 0, _wantB = 0;
  int? _actualA, _actualB;

  @override
  bool get ready => _ready;
  @override
  int? get actualA => _actualA;
  @override
  int? get actualB => _actualB;

  int _nextSeq() {
    _seq = _seq % 15 + 1;
    return _seq;
  }

  @override
  void begin(int maxA, int maxB, int nowMs) {
    _limitA = maxA;
    _limitB = maxB;
    _ready = false;
    _actualA = _actualB = null;
    _wantA = _wantB = 0;
    _pendingSeq = 0;
    // The limits first, then (poll) a strength set to 0 that the box has to confirm before anything plays
    link.write(_bf());
    _limitsSent = true;
    _lastProbe = -1;
    _probe(nowMs);
  }

  /// "Set 0": the box answers with the strengths it is at.
  void _probe(int nowMs) {
    _lastProbe = nowMs;
    _pendingSeq = _nextSeq();
    _pendingAt = nowMs;
    link.write(coyoteB0(seq: _pendingSeq, modeA: 3, modeB: 3));
  }

  @override
  void poll(int nowMs) {
    if (!_limitsSent) return;
    if (_lastProbe >= 0 && nowMs - _lastProbe >= ackMs) {
      link.write(_bf());
      _probe(nowMs);
    }
  }

  @override
  void onData(Uint8List data, int nowMs) {
    final r = coyoteParseB1(data);
    if (r == null) return;
    _actualA = r.a;
    _actualB = r.b;
    if (r.seq == _pendingSeq && _pendingSeq != 0) {
      _pendingSeq = 0;
      if (!_ready && r.a == 0 && r.b == 0) _ready = true;
    }
  }

  @override
  void play(int nowMs, int strengthA, int strengthB, EstimFrame frame) {
    if (!_ready) return;
    final a = strengthA.clamp(0, _limitA), b = strengthB.clamp(0, _limitB);
    var seq = 0, ma = 0, mb = 0;
    final pending = _pendingSeq != 0 && nowMs - _pendingAt < ackMs;
    if (!pending && (a != _wantA || b != _wantB)) {
      seq = _nextSeq();
      ma = a != _wantA ? 3 : 0;
      mb = b != _wantB ? 3 : 0;
      _pendingSeq = seq;
      _pendingAt = nowMs;
      _wantA = a;
      _wantB = b;
    }
    link.write(coyoteB0(
      seq: seq,
      modeA: ma,
      modeB: mb,
      strengthA: a,
      strengthB: b,
      waveA: frame.channel('A'),
      waveB: frame.channel('B'),
    ));
  }

  @override
  void silence(int nowMs) {
    _wantA = _wantB = 0;
    _pendingSeq = _nextSeq();
    _pendingAt = nowMs;
    link.write(coyoteB0(seq: _pendingSeq, modeA: 3, modeB: 3));
  }
}
