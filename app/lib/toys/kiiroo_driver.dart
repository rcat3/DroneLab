/// The driver for Kiiroo's vibrators, and OhMiBod's and others made on them, as core/app/toy_kiiroo.c
/// has it. Untested on a toy. Their strokers (Keon, Onyx, Launch) aren't here: they take positions,
/// not levels.
///
/// They advertise just their model's name ("Pearl2", "OhMiBod LUMEN"), and take commands in one of
/// two layouts, by model, with levels 0 to 100 (6 on the Pulse Solo):
///
///   V2:    L1 L2 L3    every motor, 0 for those it hasn't, on
///                      characteristic 88f82581 of service 88f82580
///   V2.1:  01 L        on characteristic 1902 of service 1900, or
///                      a0d70002 of service a0d70001
///
/// The names, layouts and levels are from the Buttplug project's device configuration and
/// protocols (https://github.com/buttplugio/buttplug).
library;

import 'level_session.dart';
import 'toy_driver.dart';

class KiirooModel {
  const KiirooModel(this.name, this.model, this.v2, this.motors, this.max);
  final String name; // as it advertises
  final String model;
  final bool v2; // else V2.1
  final int motors;
  final int max;
}

const _models = <KiirooModel>[
  KiirooModel('Pearl2', 'Pearl 2', true, 1, 100),
  KiirooModel('Fuse', 'OhMiBod Fuse', true, 2, 100),
  KiirooModel('Virtual Rabbit', 'Virtual Rabbit', true, 2, 100),
  KiirooModel('Virtual Blowbot', 'Virtual Blowbot', true, 3, 100),
  KiirooModel('Titan', 'Titan', true, 3, 100),
  KiirooModel('Pearl2.1', 'Pearl 2.1', false, 1, 100),
  KiirooModel('Pearl2+', 'Pearl 2+', false, 1, 100),
  KiirooModel('Pearl 2+', 'Pearl 2+', false, 1, 100),
  KiirooModel('Pearl3', 'Pearl 3', false, 1, 100),
  KiirooModel('Pearl 3', 'Pearl 3', false, 1, 100),
  KiirooModel('Cliona', 'Cliona', false, 1, 100),
  KiirooModel('Titan1.1', 'Titan 1.1', false, 1, 100), // its stroker isn't here
  KiirooModel('Fuse1.1', 'OhMiBod Fuse 1.1', false, 1, 100),
  KiirooModel('OhMiBod 4.0', 'OhMiBod Esca 2', false, 1, 100),
  KiirooModel('OhMiBod ESCA', 'OhMiBod Esca 2', false, 1, 100),
  KiirooModel('OhMiBod LUMEN', 'OhMiBod Lumen', false, 1, 100),
  KiirooModel('OhMiBod NEX2', 'OhMiBod NEX|2', false, 1, 100),
  KiirooModel('OhMiBod NEX3', 'OhMiBod NEX|3', false, 1, 100),
  KiirooModel('OhMiBod Foxy', 'OhMiBod Foxy', false, 1, 100),
  KiirooModel('OhMiBod Chill Panty Vibe', 'OhMiBod Chill', false, 1, 100),
  KiirooModel('OhMiBod Sphinx', 'OhMiBod Sphinx', false, 1, 100),
  KiirooModel('Pulse Interactive', 'Hot Octopuss Pulse Solo', false, 1, 6),
];

KiirooModel? _find(String name) {
  for (final m in _models) {
    if (toyNameMatches(name, m.name)) return m;
  }
  return null;
}

class KiirooDriver extends ToyDriver {
  const KiirooDriver();

  @override
  String get maker => 'Kiiroo';

  @override
  bool claims(String name) => _find(name) != null;

  // service, then the characteristic commands go to
  static const _pairs = [
    ('88f82580-0000-01e6-aace-0002a5d5c51b', '88f82581-0000-01e6-aace-0002a5d5c51b'), // V2
    ('00001900-0000-1000-8000-00805f9b34fb', '00001902-0000-1000-8000-00805f9b34fb'), // V2.1
    ('a0d70001-4c16-4ba7-977a-d394920e13a3', 'a0d70002-4c16-4ba7-977a-d394920e13a3'), // V2.1, the other
  ];

  static String _key(String uuid) => uuidBytes(uuid).join(',');

  @override
  bool service(String uuid) => _pairs.any((p) => _key(p.$1) == _key(uuid));

  /// V2.1's service 1900 has a characteristic that can be written to ahead of the one commands go
  /// to, so only the one they go to will do.
  @override
  ({String send, String receive})? characteristics(String service) {
    for (final p in _pairs) {
      if (_key(p.$1) == _key(service)) return (send: p.$2, receive: '');
    }
    return null;
  }

  @override
  ToySession start(Toy toy, ToyLink link) => KiirooSession(toy, link, _find(toy.name)!);
}

class KiirooSession extends LevelSession {
  KiirooSession(super.toy, super.link, this._model);
  final KiirooModel _model;

  @override
  List<ToyOutput> outputsOf() {
    toy.model = _model.model;
    return [for (var i = 0; i < _model.motors; i++) ToyOutput(OutputKind.vibrate, _model.max)];
  }

  @override
  List<int> encode(List<int> levels) =>
      _model.v2 ? [for (var i = 0; i < 3; i++) i < levels.length ? levels[i] : 0] : [0x01, levels[0]];
}
