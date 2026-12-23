import 'dart:convert';

import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/comm/rules.dart';
import 'package:dronelab/comm/sharing_rules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('defaults: E-stim one turn of 60 s, the rest open, STOP from others on, nothing shared', () {
    final s = HiveRules().sharing;
    expect(s.ruleFor(Capabilities.estim).mode, TurnMode.timed);
    expect(s.ruleFor(Capabilities.estim).seconds, 60);
    expect(s.ruleFor(Capabilities.estim).senders, 1);
    for (final c in [Capabilities.vibe, Capabilities.display, Capabilities.sounds]) {
      expect(s.ruleFor(c).mode, TurnMode.open);
    }
    expect(s.oneRule, isFalse);
    expect(s.stopFromOthers, isTrue);
  });

  test('settings are kept with the rules, and each class keeps its own while one rule is on', () {
    final r = HiveRules();
    r.sharing
      ..own(Capabilities.vibe).mode = TurnMode.leave
      ..own(Capabilities.estim).senders = 3
      ..all = TurnRule(TurnMode.timed, seconds: 20, senders: 2)
      ..oneRule = true
      ..stopFromOthers = false;
    final back = HiveRules.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>).sharing;
    expect(back.oneRule, isTrue);
    expect(back.stopFromOthers, isFalse);
    expect(back.ruleFor(Capabilities.vibe).seconds, 20);
    expect(back.poolOf(Capabilities.vibe), 0);
    back.oneRule = false;
    expect(back.ruleFor(Capabilities.vibe).mode, TurnMode.leave);
    expect(back.ruleFor(Capabilities.estim).senders, 3);
  });

  test('rules from before sharing existed are the defaults', () {
    final s = HiveRules.fromJson({'owned': true}).sharing;
    expect(s.ruleFor(Capabilities.estim).mode, TurnMode.timed);
  });
}
