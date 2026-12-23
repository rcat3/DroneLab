/// The driver for We-Vibe toys, as core/app/toy_wevibe.c has it. Untested on a toy.
///
/// They advertise just their model's name ("Sync", "Moxie", "Chorus"), and take 8-byte commands on
/// characteristic f000c000 of service f000bb03. All of a toy's motors go in each command, in one of
/// three layouts, by model:
///
///   4-bit:   0f 03 00 (ext | int << 4) 00 03 00 00     levels 0 to 15
///   8-bit:   0f 03 00 ext+3 int+3 on 00 00             levels 0 to 12, 22 or 27
///   Chorus:  0f 03 00 int ext on 00 00                 levels 0 to 30
///
/// where int is the first motor, ext the second (the first again on a one motor toy), and on has
/// bit 0 set while int runs and bit 1 while ext does. All of them stop with 0f 00 00 00 00 00 00 00.
/// A 4-bit toy is sent 0f 03 00 99 00 03 00 00 and then the stop as it connects.
///
/// The names, layouts and levels are from the Buttplug project's device configuration and
/// protocols (https://github.com/buttplugio/buttplug).
library;

import 'level_session.dart';
import 'toy_driver.dart';

enum WeVibeLayout { bit4, bit8, chorus }

class WeVibeModel {
  const WeVibeModel(this.name, this.model, this.layout, this.motors, this.max);
  final String name; // as it advertises
  final String model;
  final WeVibeLayout layout;
  final int motors;
  final int max;
}

const _b4 = WeVibeLayout.bit4, _b8 = WeVibeLayout.bit8, _ch = WeVibeLayout.chorus;

const _models = <WeVibeModel>[
  WeVibeModel('Bloom', 'Bloom', _b4, 1, 15),
  WeVibeModel('Ditto', 'Ditto', _b4, 1, 15),
  WeVibeModel('Jive', 'Jive', _b4, 1, 15),
  WeVibeModel('Pivot', 'Pivot', _b4, 1, 15),
  WeVibeModel('Rave', 'Rave', _b4, 1, 15),
  WeVibeModel('Verge', 'Verge', _b4, 1, 15),
  WeVibeModel('Wish', 'Wish', _b4, 1, 15),
  WeVibeModel('Cougar', '4 Plus', _b4, 2, 15),
  WeVibeModel('4 Plus', '4 Plus', _b4, 2, 15),
  WeVibeModel('4_Plus', '4 Plus', _b4, 2, 15),
  WeVibeModel('4plus', '4 Plus', _b4, 2, 15),
  WeVibeModel('classic', '4 Plus', _b4, 2, 15),
  WeVibeModel('Classic', '4 Plus', _b4, 2, 15),
  WeVibeModel('Gala', 'Gala', _b4, 2, 15),
  WeVibeModel('Nova', 'Nova', _b4, 2, 15),
  WeVibeModel('Sync', 'Sync', _b4, 2, 15),
  WeVibeModel('Melt', 'Melt', _b8, 1, 22),
  WeVibeModel('Melt 2', 'Melt', _b8, 1, 22),
  WeVibeModel('Moxie', 'Moxie', _b8, 1, 12),
  WeVibeModel('Vector', 'Vector', _b8, 2, 12),
  WeVibeModel('Wand', 'Wand', _b8, 1, 22),
  WeVibeModel('Wand 2', 'Wand 2', _b8, 1, 22),
  WeVibeModel('Bond', 'Bond', _b8, 1, 27),
  WeVibeModel('Nelson', 'Bond', _b8, 1, 27),
  WeVibeModel('Nova2', 'Nova 2', _b8, 2, 27),
  WeVibeModel('Nova_2', 'Nova 2', _b8, 2, 27),
  WeVibeModel('Nova 2', 'Nova 2', _b8, 2, 27),
  WeVibeModel('Jive 2', 'Jive 2', _b8, 1, 12),
  WeVibeModel('Jive Lite', 'Jive Lite', _b8, 1, 12),
  WeVibeModel('Chorus', 'Chorus', _ch, 2, 30),
  WeVibeModel('skeena', 'Chorus', _ch, 2, 30),
  WeVibeModel('Sync 2', 'Sync 2', _ch, 2, 30),
  WeVibeModel('Sync Lite', 'Sync Lite', _ch, 1, 30),
  WeVibeModel('Sync O', 'Sync O', _ch, 1, 30),
];

WeVibeModel? _find(String name) {
  for (final m in _models) {
    if (toyNameMatches(name, m.name)) return m;
  }
  return null;
}

class WeVibeDriver extends ToyDriver {
  const WeVibeDriver();

  @override
  String get maker => 'We-Vibe';

  @override
  bool claims(String name) => _find(name) != null;

  @override
  bool service(String uuid) => uuidBytes(uuid).join(',') == _service;

  @override
  ({String send, String receive})? characteristics(String service) =>
      (send: 'f000c000-0451-4000-b000-000000000000', receive: '');

  static final _service = uuidBytes('f000bb03-0451-4000-b000-000000000000').join(',');

  @override
  ToySession start(Toy toy, ToyLink link) => WeVibeSession(toy, link, _find(toy.name)!);
}

class WeVibeSession extends LevelSession {
  WeVibeSession(super.toy, super.link, this._model);
  final WeVibeModel _model;
  int _initStep = 0;

  @override
  List<ToyOutput> outputsOf() {
    toy.model = _model.model;
    return [for (var i = 0; i < _model.motors; i++) ToyOutput(OutputKind.vibrate, _model.max)];
  }

  @override
  List<int> encode(List<int> levels) {
    final inner = levels[0];
    final ext = levels[_model.motors > 1 ? 1 : 0];
    final out = List.filled(8, 0);
    out[0] = 0x0f;
    if (inner == 0 && ext == 0) return out;
    final on = (ext != 0 ? 2 : 0) | (inner != 0 ? 1 : 0);
    out[1] = 0x03;
    switch (_model.layout) {
      case WeVibeLayout.bit4:
        out[3] = ext | (inner << 4);
        out[5] = 0x03;
      case WeVibeLayout.bit8:
        out[3] = ext + 3;
        out[4] = inner + 3;
        out[5] = on;
      case WeVibeLayout.chorus:
        out[3] = inner;
        out[4] = ext;
        out[5] = on;
    }
    return out;
  }

  /// A 4-bit toy's start-up, one command each poll.
  @override
  bool start() {
    if (_model.layout != WeVibeLayout.bit4 || _initStep >= 2) return true;
    if (!clear) return false;
    const init = [
      [0x0f, 0x03, 0x00, 0x99, 0x00, 0x03, 0x00, 0x00],
      [0x0f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    ];
    if (send(init[_initStep])) _initStep++;
    return false;
  }
}
