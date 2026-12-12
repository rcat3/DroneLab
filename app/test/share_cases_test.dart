// Runs test/share_cases.json, the cases the unit's arbiter runs too (phase 2).
import 'dart:convert';
import 'dart:io';

import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/comm/sharing_rules.dart';
import 'package:dronelab/toys/arbiter.dart';
import 'package:flutter_test/flutter_test.dart';

const _classes = {
  'vibe': Capabilities.vibe,
  'estim': Capabilities.estim,
  'display': Capabilities.display,
  'sounds': Capabilities.sounds,
};

void main() {
  final cases = jsonDecode(File('test/share_cases.json').readAsStringSync())['cases'] as List;
  for (final c in cases) {
    test(c['name'] as String, () {
      final rules = SharingRules();
      final arb = Arbiter(() => rules);
      var now = 0;
      Verdict? last;
      for (final line in (c['script'] as List).cast<String>()) {
        final w = line.split(' ');
        int cls(String n) => _classes[n]!;
        switch (w[0]) {
          case 'rule':
            rules.own(cls(w[1]))
              ..mode = TurnMode.of(w[2])
              ..seconds = int.parse(w[3])
              ..senders = int.parse(w[4]);
          case 'onerule':
            rules.oneRule = w[1] == 'on';
            arb.reset();
          case 'all':
            rules.all
              ..mode = TurnMode.of(w[1])
              ..seconds = int.parse(w[2])
              ..senders = int.parse(w[3]);
          case 'stopfrom':
            rules.stopFromOthers = w[1] == 'on';
          case 'at':
            now = int.parse(w[1]);
          case 'cmd':
            last = arb.admit(cls(w[2]), w[1], w[1], now);
          case 'stop':
            last = arb.admit(cls(w[2]), w[1], w[1], now, stop: true);
          case 'watch':
            arb.watch(w[1], [for (final n in w.skip(2)) cls(n)], now);
          case 'unwatch':
            arb.unwatch(w[1], now);
          case 'wearerstop':
            arb.stopByWearer();
          case 'allow':
            arb.allow();
          case 'remove':
            arb.remove(w[1]);
          case 'expect':
            expect(last?.name, w[1], reason: line);
          case 'holders':
            arb.expire(now);
            expect(arb.holders(cls(w[1])).join(',').isEmpty ? '-' : arb.holders(cls(w[1])).join(','), w[2], reason: line);
          case 'standing':
            expect(arb.standing(cls(w[2]), w[1], now).name, w[3], reason: line);
          default:
            fail('unknown step: $line');
        }
      }
    });
  }
}
