/// What the simple makers' toys (We-Vibe, Magic Motion, Kiiroo) share, as core/app/toy_wevibe.c and
/// its like do: a command that carries every output's level, sent when any has changed, at most
/// every [sendGapMs]. A driver gives the model's outputs and how to put the levels in a command.
library;

import 'dart:typed_data';

import 'toy_driver.dart';

abstract class LevelSession implements ToySession {
  LevelSession(this.toy, this.link);
  final Toy toy;
  final ToyLink link;

  static const sendGapMs = 100;

  List<int> _sent = const [];
  bool _sentOnce = false;
  int _lastSend = -1 << 30;
  int _now = 0;
  bool _ready = false;

  /// This model's outputs: set once, from the toy's advertised name.
  List<ToyOutput> outputsOf();

  /// The command for these levels, one for each output.
  List<int> encode(List<int> levels);

  /// More to do as it connects: true when it's done. Sends with [send].
  bool start() => true;

  /// How long since the last send is up to the gap.
  bool get clear => _now - _lastSend >= sendGapMs;
  int get now => _now;

  bool send(List<int> data) {
    if (!link.send(data)) return false;
    _lastSend = _now;
    return true;
  }

  @override
  bool identify(int nowMs) {
    _now = nowMs;
    if (!_ready) {
      toy.outputs
        ..clear()
        ..addAll(outputsOf());
      _sent = List.filled(toy.outputs.length, 0);
      _ready = true;
    }
    return start();
  }

  @override
  void poll(int nowMs) {
    _now = nowMs;
    if (!_ready || !clear) return;
    final levels = [for (final o in toy.outputs) o.level];
    var changed = !_sentOnce;
    for (var i = 0; i < levels.length; i++) {
      changed |= levels[i] != _sent[i];
    }
    if (changed) _sendLevels(levels);
  }

  bool _sendLevels(List<int> levels) {
    if (!send(encode(levels))) return false; // a refused one is sent again by the next poll
    _sent = List.of(levels);
    _sentOnce = true;
    return true;
  }

  @override
  void stop() {
    if (!_ready) return;
    _sendLevels(List.filled(toy.outputs.length, 0));
  }

  @override
  void onData(Uint8List data) {}
}
