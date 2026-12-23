/// The driver for Lovense toys, as core/app/toy_lovense.c has it.
///
/// They advertise names starting "LVS-" (or "LOVE-" on some older ones), and
/// take plain text commands ending in ';' on a serial-style service, with
/// replies sent back as notifications:
///
///   DeviceType;    replies `<model>:<firmware>:<address>;`, e.g. "P:37:..."
///   Battery;       replies with the percentage, e.g. "85;" (some put an 's'
///                  in front of it)
///   Vibrate:N;     level 0 to 20 on single motor devices, replies "OK;"
///   Vibrate1:N;    and Vibrate2:N; for each motor on two motor devices
///   Rotate:N;      0 to 20 on devices that rotate
///   Air:Level:N;   0 to 3 on the Max's air pump
///   Mply:a:b:c;    all the motors at once, on the Lapis and newer Flexer
///
/// The services, commands and model list are from the Buttplug project's
/// device configuration (https://github.com/buttplugio/buttplug).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'toy_driver.dart';

/// How a model takes its commands.
enum LovenseStyle {
  single, // Vibrate:N;
  dual, // Vibrate1:N; Vibrate2:N;
  max, // Vibrate:N; Air:Level:N;
  rotate, // Vibrate:N; Rotate:N;
  multi, // Mply:a:b:c;
  stroker, // Mply:N:20;
}

class LovenseModel {
  const LovenseModel(this.id, this.model, this.style, this.kinds);
  final String id; // what DeviceType replies with
  final String? model;
  final LovenseStyle style;
  final List<OutputKind> kinds;
}

const _v = OutputKind.vibrate, _r = OutputKind.rotate, _a = OutputKind.air, _o = OutputKind.oscillate;
const _s = LovenseStyle.single, _d = LovenseStyle.dual;

const lovenseModels = <LovenseModel>[
  LovenseModel('S', 'Lush', _s, [_v]),
  LovenseModel('AN', 'Lush Anal', _s, [_v]),
  LovenseModel('Z', 'Hush', _s, [_v]),
  LovenseModel('L', 'Ambi', _s, [_v]),
  LovenseModel('ZA', 'Synth', _s, [_v]),
  LovenseModel('W', 'Domi', _s, [_v]),
  LovenseModel('O', 'Osci', _s, [_v]),
  LovenseModel('V', 'Mission', _s, [_v]),
  LovenseModel('CA', 'Mission 2', _s, [_v]),
  LovenseModel('X', 'Ferri', _s, [_v]),
  LovenseModel('R', 'Diamo', _s, [_v]),
  LovenseModel('ED', 'Gush', _s, [_v]),
  LovenseModel('EZ', 'Gush 2', _s, [_v]),
  LovenseModel('T', 'Calor', _s, [_v]),
  LovenseModel('Q', 'Tenera', _s, [_v]),
  LovenseModel('SD', 'Vulse', _s, [_v]),
  LovenseModel('EI', 'Flexer', _s, [_v]), // older firmware
  LovenseModel('ToyS', 'Dolp', _s, [_v]),
  LovenseModel('QB', 'Fizz', _s, [_v]),
  LovenseModel('F', 'Sex Machine', _s, [_o]),
  LovenseModel('FS', 'Mini Sex Machine', _s, [_o]),
  LovenseModel('P', 'Edge', _d, [_v, _v]),
  LovenseModel('J', 'Dolce', _d, [_v, _v]),
  LovenseModel('OC', 'Osci 3', _d, [_v, _v]),
  LovenseModel('EB', 'Hyphy', _d, [_v, _v]),
  LovenseModel('N', 'Gemini', _d, [_v, _v]),
  LovenseModel('EA', 'Gravity', _d, [_v, _o]),
  LovenseModel('WD', 'Spinel', _d, [_v, _o]),
  LovenseModel('B', 'Max', LovenseStyle.max, [_v, _a]),
  LovenseModel('A', 'Nora', LovenseStyle.rotate, [_v, _r]),
  LovenseModel('C', 'Nora', LovenseStyle.rotate, [_v, _r]),
  LovenseModel('CB', 'Velvo', LovenseStyle.rotate, [_v, _r]),
  LovenseModel('EL', 'Ridge', LovenseStyle.rotate, [_v, _r]),
  LovenseModel('U', 'Lapis', LovenseStyle.multi, [_v, _v, _v]),
  LovenseModel('EI3', 'Flexer', LovenseStyle.multi, [_v, _v, _r]), // firmware 3 and later
  LovenseModel('H', 'Solace', LovenseStyle.stroker, [_o]),
  LovenseModel('BA', 'Solace Pro', LovenseStyle.stroker, [_o]),
];

/// For a model that isn't in the list.
const _unknownModel = LovenseModel('', null, LovenseStyle.single, [_v]);

LovenseModel? lovenseModelById(String id) {
  for (final m in lovenseModels) {
    if (m.id == id) return m;
  }
  return null;
}

/// When DeviceType gets no answer: names like "LVS-Z36" carry the model's
/// letters before the digits.
LovenseModel? lovenseModelFromName(String name) {
  final m = RegExp(r'-([A-Z]+)[0-9]').firstMatch(name);
  return m == null ? null : lovenseModelById(m.group(1)!);
}

class LovenseDriver extends ToyDriver {
  const LovenseDriver();

  @override
  String get maker => 'Lovense';

  @override
  bool claims(String name) => name.startsWith('LVS-') || name.startsWith('LOVE-');

  /// XXXX00?1-002?-4bd4-bbd5-a6920e4c5653 (the usual one), the Nordic UART
  /// service, or 0000fff0 on some older devices.
  @override
  bool service(String uuid) {
    final u = uuidBytes(uuid);
    const tail = [0x4b, 0xd4, 0xbb, 0xd5, 0xa6, 0x92, 0x0e, 0x4c, 0x56, 0x53];
    var tailMatches = true;
    for (var i = 0; i < tail.length; i++) {
      if (u[6 + i] != tail[i]) tailMatches = false;
    }
    if (tailMatches && u[2] == 0x00 && (u[3] & 0x0F) == 0x01 && u[4] == 0x00 && (u[5] == 0x23 || u[5] == 0x24)) {
      return true;
    }
    final s = uuid.toLowerCase();
    return s == '6e400001-b5a3-f393-e0a9-e50e24dcca9e' || s == '0000fff0-0000-1000-8000-00805f9b34fb';
  }

  @override
  ToySession start(Toy toy, ToyLink link) => LovenseSession(toy, link);
}

class LovenseSession implements ToySession {
  LovenseSession(this.toy, this.link);
  final Toy toy;
  final ToyLink link;

  static const sendGapMs = 100; // at most one command per device this often
  static const identifyEveryMs = 500;
  static const identifyTries = 5; // before going by its advertised name instead
  static const batteryEveryMs = 30000; // also keeps the connection busy, which some devices want

  LovenseModel? model;
  List<int> _sent = const [];
  int _tries = 0;
  bool _batteryAsked = false;
  int _lastSend = -1 << 30, _lastIdentify = -1 << 30, _lastBattery = 0;
  int _now = 0;
  final StringBuffer _reply = StringBuffer();

  bool _send(String command) {
    if (!link.send(ascii.encode(command))) return false;
    _lastSend = _now;
    return true;
  }

  void _setModel(LovenseModel m) {
    model = m;
    toy.model = m.model ?? toy.name;
    toy.outputs
      ..clear()
      ..addAll([for (final k in m.kinds) ToyOutput(k, k == OutputKind.air ? 3 : 20)]);
    _sent = List.filled(m.kinds.length, 0);
  }

  /// The command that sets output [i] to its level in [levels], for this model.
  String _command(List<int> levels, int i) {
    final m = model!;
    final level = levels[i];
    switch (m.style) {
      case LovenseStyle.dual:
        return 'Vibrate${i + 1}:$level;';
      case LovenseStyle.max:
        return i == 0 ? 'Vibrate:$level;' : 'Air:Level:$level;';
      case LovenseStyle.rotate:
        return i == 0 ? 'Vibrate:$level;' : 'Rotate:$level;';
      case LovenseStyle.multi:
        return 'Mply:${levels[0]}:${levels[1]}:${levels[2]};';
      case LovenseStyle.stroker:
        // The Solace has to be told the stroke range is 0 to stop it.
        return 'Mply:$level:${level == 0 && m.id == 'H' ? 0 : 20};';
      case LovenseStyle.single:
        return 'Vibrate:$level;';
    }
  }

  /// Send every level that has changed, one after another.
  void _sendLevels() {
    final m = model!;
    final levels = [for (final o in toy.outputs) o.level];
    for (var i = 0; i < levels.length; i++) {
      if (levels[i] == _sent[i]) continue;
      if (!_send(_command(levels, i))) continue;
      if (m.style == LovenseStyle.multi) {
        _sent = List.of(levels); // one command sets them all
        break;
      }
      _sent[i] = levels[i];
    }
  }

  @override
  void stop() {
    final m = model;
    if (m == null) return;
    final zero = List.filled(m.kinds.length, 0);
    for (var i = 0; i < zero.length; i++) {
      // Only what went out counts as sent: a write refused because another
      // is still going leaves the output differing from what the toy has, and
      // the next poll sends it again.
      if (_send(_command(zero, i))) {
        if (m.style == LovenseStyle.multi) {
          _sent = List.filled(zero.length, 0);
        } else {
          _sent[i] = 0;
        }
      }
      if (m.style == LovenseStyle.multi) break; // one command does them all
    }
  }

  void _handleReply(String text) {
    // DeviceType: "<model>:<firmware>:<address>"
    final colon = text.indexOf(':');
    if (colon > 0 && model == null && RegExp(r'^[A-Z]').hasMatch(text)) {
      var id = text.substring(0, colon);
      if (id == 'EI' && (int.tryParse(RegExp(r'^\d+').stringMatch(text.substring(colon + 1)) ?? '') ?? 0) >= 3) {
        id = 'EI3';
      }
      _setModel(lovenseModelById(id) ?? _unknownModel);
      return;
    }
    // Battery: a number, perhaps after an 's'
    final digits = text.startsWith('s') ? text.substring(1) : text;
    final value = int.tryParse(digits);
    if (value == null || digits.isEmpty) return; // "OK", "ERR" and the like
    if (_batteryAsked && value <= 100 && RegExp(r'^\d+$').hasMatch(digits)) {
      toy.battery = value;
      _batteryAsked = false;
    }
  }

  @override
  void onData(Uint8List data) {
    for (final b in data) {
      if (b == 0x3B) {
        // ';'
        _handleReply(_reply.toString());
        _reply.clear();
      } else if (_reply.length < 31) {
        _reply.writeCharCode(b);
      }
    }
  }

  @override
  bool identify(int nowMs) {
    _now = nowMs;
    if (model == null && nowMs - _lastIdentify >= identifyEveryMs) {
      if (_tries >= identifyTries) {
        _setModel(lovenseModelFromName(toy.name) ?? _unknownModel);
      } else if (_send('DeviceType;')) {
        _tries++;
        _lastIdentify = nowMs;
      }
    }
    if (model == null) return false;
    _lastBattery = nowMs - batteryEveryMs; // ask straight away
    return true;
  }

  @override
  void poll(int nowMs) {
    _now = nowMs;
    if (nowMs - _lastSend < sendGapMs) return;
    // The battery first when it's due, as a pattern keeps the levels changing.
    if (nowMs - _lastBattery >= batteryEveryMs) {
      if (_send('Battery;')) {
        _batteryAsked = true;
        _lastBattery = nowMs;
      }
      return;
    }
    _sendLevels();
  }
}
