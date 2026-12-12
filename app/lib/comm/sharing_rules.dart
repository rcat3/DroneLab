/// How several senders take turns with one wearer's toys: a rule for each class (Vibe, E-stim, Display,
/// Sounds), or one rule for all of them. Kept with the wearer's rules (HiveRules.sharing); the arbiter
/// (toys/arbiter.dart) goes by them. docs/development/shared-toy-control.md has the plan.
library;

import 'capabilities.dart';

/// Who may send while others can: nobody's kept out ([open]), the one who sent first holds a turn until they
/// leave the control page ([leave]), or for [TurnRule.seconds] after their last command ([timed]).
enum TurnMode {
  open,
  leave,
  timed;

  static TurnMode of(Object? v) => TurnMode.values.firstWhere((m) => m.name == v, orElse: () => TurnMode.open);
}

class TurnRule {
  TurnMode mode;
  int seconds;

  /// How many hold a turn at once.
  int senders;
  TurnRule(this.mode, {this.seconds = 60, this.senders = 1});

  static const secondsMin = 5, secondsMax = 3600, sendersMax = 8;

  TurnRule copy() => TurnRule(mode, seconds: seconds, senders: senders);

  Map<String, Object> toJson() => {'mode': mode.name, 'seconds': seconds, 'senders': senders};
  static TurnRule fromJson(Map<String, dynamic> j) => TurnRule(TurnMode.of(j['mode']),
      seconds: ((j['seconds'] as num?)?.toInt() ?? 60).clamp(secondsMin, secondsMax),
      senders: ((j['senders'] as num?)?.toInt() ?? 1).clamp(1, sendersMax));
}

class SharingRules {
  /// The classes turns are taken in, by the capabilities' ids.
  static const classes = [Capabilities.vibe, Capabilities.estim, Capabilities.display, Capabilities.sounds];

  final Map<int, TurnRule> _rules = {};

  /// One rule, and one set of turns, for every class together.
  bool oneRule = false;
  TurnRule all = TurnRule(TurnMode.open);

  /// A STOP from anyone allowed to command the wearer stops every toy, without taking or costing a turn.
  bool stopFromOthers = true;

  /// A class's own rule: E-stim starts as one turn of 60 s, the rest open.
  TurnRule own(int cls) =>
      _rules.putIfAbsent(cls, () => cls == Capabilities.estim ? TurnRule(TurnMode.timed) : TurnRule(TurnMode.open));

  /// The rule that holds for a class now.
  TurnRule ruleFor(int cls) => oneRule ? all : own(cls);

  /// What a class's turns are kept in: its own, or 0 when all share one set.
  int poolOf(int cls) => oneRule ? 0 : cls;

  /// The rules as a unit has them (core/app/rules.h, section 0x05): flags (bit 0 one rule, bit 1 STOP from others), the
  /// rule for all, then each class's own: its id and the rule. A rule is its mode (0 open, 1 until they leave, 2
  /// timed), its seconds (2 bytes, little endian) and the senders allowed.
  List<int> encode() {
    List<int> rule(TurnRule r) => [r.mode.index, r.seconds & 0xFF, r.seconds >> 8, r.senders];
    return [
      (oneRule ? 1 : 0) | (stopFromOthers ? 2 : 0),
      ...rule(all),
      for (final c in classes) ...[c, ...rule(own(c))],
    ];
  }

  Map<String, Object> toJson() => {
        'rules': {for (final e in _rules.entries) '${e.key}': e.value.toJson()},
        'oneRule': oneRule,
        'all': all.toJson(),
        'stopFromOthers': stopFromOthers,
      };

  static SharingRules fromJson(Map<String, dynamic>? j) {
    final s = SharingRules();
    if (j == null) return s;
    for (final e in (j['rules'] as Map<String, dynamic>? ?? const {}).entries) {
      s._rules[int.parse(e.key)] = TurnRule.fromJson(e.value as Map<String, dynamic>);
    }
    s.oneRule = j['oneRule'] == true;
    if (j['all'] is Map<String, dynamic>) s.all = TurnRule.fromJson(j['all'] as Map<String, dynamic>);
    s.stopFromOthers = j['stopFromOthers'] != false;
    return s;
  }
}
