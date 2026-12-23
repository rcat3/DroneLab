/// The driver for Magic Motion toys, and others made on them, as core/app/toy_magicmotion.c has it.
/// Untested on a toy.
///
/// They advertise just their model's name ("Flamingo", "Eidolon", "nyx"), and take commands on
/// characteristic 78667579-a914-... of service 78667579-7b48-..., in one of four layouts, by model,
/// with levels 0 to 100 (77 on the Krush):
///
///   V1:  0b ff 04 0a 32 32 00 04 08 L 64 00
///   V2:  10 ff 04 0a 32 0a 00 04 08 L1 64 00 04 08 L2 64 01
///   V3:  0b ff 04 0a 46 46 00 04 08 L 64 00
///   V4:  10 ff 04 0a 32 32 00 04 08 L1 64 00 04 08 L2 64 01
///
/// A one motor V4 toy gets its level in both places; a one motor V2 toy gets 0 for the second.
///
/// The names, layouts and levels are from the Buttplug project's device configuration and
/// protocols (https://github.com/buttplugio/buttplug).
library;

import 'level_session.dart';
import 'toy_driver.dart';

enum MagicMotionLayout { v1, v2, v3, v4 }

class MagicMotionModel {
  const MagicMotionModel(this.name, this.model, this.layout, this.outputs, this.kind, this.max);
  final String name; // as it advertises; a '*' at the end matches anything after
  final String model;
  final MagicMotionLayout layout;
  final int outputs;
  final OutputKind kind;
  final int max;
}

const _l1 = MagicMotionLayout.v1,
    _l2 = MagicMotionLayout.v2,
    _l3 = MagicMotionLayout.v3,
    _l4 = MagicMotionLayout.v4,
    _v = OutputKind.vibrate,
    _o = OutputKind.oscillate;

// Most specific names first: "Smart Mini Vibe*" catches the rest.
const _models = <MagicMotionModel>[
  MagicMotionModel('Smart Mini Vibe3', 'Vini', _l1, 1, _v, 100),
  MagicMotionModel('Smart Mini Vibe*', 'Smart Mini Vibe', _l1, 1, _v, 100),
  MagicMotionModel('Smart Bean', 'Smart Bean', _l1, 1, _v, 100),
  MagicMotionModel('Smart Bean3', 'FitCute Kegel Rejuve', _l1, 1, _v, 100),
  MagicMotionModel('Flamingo', 'Flamingo', _l1, 1, _v, 100),
  MagicMotionModel('Flamingo T', 'Flamingo', _l1, 1, _v, 100),
  MagicMotionModel('Magic Cell', 'Dante/Candy/Rise', _l1, 1, _v, 100),
  MagicMotionModel('Magic Wand', 'Wand', _l1, 1, _v, 100),
  MagicMotionModel('Fugu', 'Fugu', _l1, 1, _v, 100),
  MagicMotionModel('Fugu2', 'Fugu', _l1, 1, _v, 100),
  MagicMotionModel('Gballs2', 'G Vibe Gballs 2', _l1, 1, _v, 100),
  MagicMotionModel('GBalls3', 'G Vibe Gballs 3', _l1, 1, _v, 100),
  MagicMotionModel('FM-LILAC-101', 'Femometer Lilac', _l1, 1, _v, 100),
  MagicMotionModel('Xone', 'Xone', _l1, 1, _o, 100),
  MagicMotionModel('CBT002', 'FunTown Caleo', _l1, 1, _v, 100),
  MagicMotionModel('Lipstick', 'Awaken', _l2, 1, _v, 100),
  MagicMotionModel('Sword', 'Equinox', _l2, 1, _v, 100),
  MagicMotionModel('Curve', 'Solstice', _l2, 1, _v, 100),
  MagicMotionModel('Eidolon', 'Eidolon', _l2, 2, _v, 100),
  MagicMotionModel('Solstice X', 'Solstice X', _l2, 2, _v, 100),
  MagicMotionModel('funwand', 'Zenith', _l2, 1, _v, 100),
  MagicMotionModel('CBT001', 'FunTown Jive', _l2, 1, _v, 100), // its thrusting isn't in V2's commands
  MagicMotionModel('Krush', 'LoveLife Krush', _l3, 1, _v, 77),
  MagicMotionModel('funone', 'Bunny', _l4, 1, _v, 100),
  MagicMotionModel('Magic Sundi', 'Sundae', _l4, 1, _v, 100),
  MagicMotionModel('Kegel Coach', 'Kegel Coach', _l4, 1, _v, 100),
  MagicMotionModel('Magic Lotos', 'Lotos', _l4, 1, _v, 100),
  MagicMotionModel('nyx', 'Nyx', _l4, 1, _v, 100),
  MagicMotionModel('umi', 'Umi', _l4, 2, _v, 100),
  MagicMotionModel('funkegel', 'Crystal', _l4, 1, _v, 100),
  MagicMotionModel('bobi2', 'Bobi', _l4, 2, _v, 100),
];

MagicMotionModel? _find(String name) {
  for (final m in _models) {
    if (toyNameMatches(name, m.name)) return m;
  }
  return null;
}

class MagicMotionDriver extends ToyDriver {
  const MagicMotionDriver();

  @override
  String get maker => 'Magic Motion';

  @override
  bool claims(String name) => _find(name) != null;

  static final _service = uuidBytes('78667579-7b48-43db-b8c5-7928a6b0a335').join(',');

  @override
  bool service(String uuid) => uuidBytes(uuid).join(',') == _service;

  @override
  ({String send, String receive})? characteristics(String service) =>
      (send: '78667579-a914-49a4-8333-aa3c0cd8fedc', receive: '');

  @override
  ToySession start(Toy toy, ToyLink link) => MagicMotionSession(toy, link, _find(toy.name)!);
}

class MagicMotionSession extends LevelSession {
  MagicMotionSession(super.toy, super.link, this._model);
  final MagicMotionModel _model;

  @override
  List<ToyOutput> outputsOf() {
    toy.model = _model.model;
    return [for (var i = 0; i < _model.outputs; i++) ToyOutput(_model.kind, _model.max)];
  }

  @override
  List<int> encode(List<int> levels) {
    final first = levels[0];
    switch (_model.layout) {
      case MagicMotionLayout.v2 || MagicMotionLayout.v4:
        final second = _model.layout == MagicMotionLayout.v4 && _model.outputs == 1
            ? first
            : (levels.length > 1 ? levels[1] : 0);
        return [
          0x10, 0xff, 0x04, 0x0a, 0x32, _model.layout == MagicMotionLayout.v2 ? 0x0a : 0x32, 0x00, //
          0x04, 0x08, first, 0x64, 0x00, 0x04, 0x08, second, 0x64, 0x01,
        ];
      default:
        final p = _model.layout == MagicMotionLayout.v3 ? 0x46 : 0x32;
        return [0x0b, 0xff, 0x04, 0x0a, p, p, 0x00, 0x04, 0x08, first, 0x64, 0x00];
    }
  }
}
