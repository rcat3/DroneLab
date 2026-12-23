// Runs test/share_host_cases.json, the cases the unit's host (core/app/turns.c) runs too.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/comm/sharing_rules.dart';
import 'package:dronelab/toys/arbiter.dart';
import 'package:dronelab/toys/share_host.dart';
import 'package:dronelab/toys/share_messages.dart';
import 'package:flutter_test/flutter_test.dart';

const _classes = {
  'vibe': Capabilities.vibe,
  'estim': Capabilities.estim,
  'display': Capabilities.display,
  'sounds': Capabilities.sounds,
};

Uint8List _hex(String s) =>
    s == '-' ? Uint8List(0) : Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
String _hexs(List<int> b) => b.isEmpty ? '-' : b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final cases = jsonDecode(File('test/share_host_cases.json').readAsStringSync())['cases'] as List;
  for (final c in cases) {
    test(c['name'] as String, () {
      final rules = SharingRules();
      final arb = Arbiter(() => rules);
      var now = 0;
      final sent = <(String, Uint8List)>[];
      final host = ShareHost(arb, send: (h, w) => sent.add((h, w)), clock: () => now);
      Verdict? last;
      int cls(String n) => _classes[n]!;
      for (final line in (c['script'] as List).cast<String>()) {
        final w = line.split(' ');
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
          case 'wearerstop':
            arb.stopByWearer();
          case 'allow':
            arb.allow();
          case 'expect':
            expect(last?.name, w[1], reason: line);
          case 'holders':
            arb.expire(now);
            final h = arb.holders(cls(w[1])).join(',');
            expect(h.isEmpty ? '-' : h, w[2], reason: line);
          case 'standing':
            expect(arb.standing(cls(w[2]), w[1], now).name, w[3], reason: line);
          case 'hostwatch':
            final spec = w[2] == '-' ? <List<String>>[] : [for (final p in w[2].split(',')) p.split('=')];
            var allowed = _classes.values.toSet(), answers = _classes.values.toSet();
            for (final e in w.skip(3)) {
              if (e.startsWith('allowed=')) allowed = {for (final n in e.substring(8).split(',')) if (n.isNotEmpty) cls(n)};
              if (e.startsWith('answers=')) answers = {for (final n in e.substring(8).split(',')) if (n.isNotEmpty) cls(n)};
            }
            host.onWatch(w[1], w[1], w[1],
                ShareWatch({for (final p in spec) cls(p[0]): p.length > 1 ? int.parse(p[1]) : 0}), allowed,
                mine: answers);
          case 'record':
            host.record(cls(w[1]), _hex(w[2]), fromKey: w.length > 4 && w[3] == 'from' ? w[4] : null);
          case 'apply':
            final from = w.length > 4 && w[3] == 'from' ? w[4] : null;
            final what = _hex(w[2]);
            final k = cls(w[1]);
            if (k == Capabilities.estim) {
              host.record(k, ShareHost.estimBody(host.body(k), what), fromKey: from);
            } else if (k == Capabilities.vibe) {
              host.record(k, ShareHost.vibeBody(host.body(k), what), fromKey: from);
            }
          case 'tick':
            host.tick();
          case 'clear':
            sent.clear();
          case 'nosent':
            expect(sent, isEmpty, reason: line);
          case 'state':
            final got = [for (final (h, m) in sent) if (h == w[1] && m[0] == OthersCommand.shareState) ShareState.parse(m)!]
                .where((s) => s.cls == cls(w[2]))
                .toList();
            expect(got, isNotEmpty, reason: line);
            final s = got.last;
            if (w[3] != '*') expect(s.rev, int.parse(w[3]), reason: line);
            expect(s.snapshot ? 'snapshot' : s.echo ? 'echo' : 'plain', w[4], reason: line);
            expect(_hexs(s.body), w[5], reason: line);
          case 'statecount':
            expect(
                sent.where((e) => e.$1 == w[1] && e.$2[0] == OthersCommand.shareState && e.$2[1] == cls(w[2])).length,
                int.parse(w[3]),
                reason: line);
          case 'access':
            final got = [for (final (h, m) in sent) if (h == w[1] && m[0] == OthersCommand.shareAccess) ShareAccess.parse(m)!]
                .where((a) => a.cls == cls(w[2]))
                .toList();
            expect(got, isNotEmpty, reason: line);
            expect(got.last.standing.name, w[3], reason: line);
            expect(got.last.holders.isEmpty ? '-' : got.last.holders.join(','), w[4], reason: line);
          case 'noaccess':
            expect(
                sent.where((e) => e.$1 == w[1] && e.$2[0] == OthersCommand.shareAccess && e.$2[1] == cls(w[2])),
                isEmpty,
                reason: line);
          case 'bytes':
            final mine = [for (final (h, m) in sent) if (h == w[1]) m];
            expect(mine, isNotEmpty, reason: line);
            expect(_hexs(mine.last), w[2], reason: line);
          case 'estimbody':
            expect(_hexs(ShareHost.estimBody(_hex(w[1]), _hex(w[2]))), w[3], reason: line);
          case 'vibebody':
            expect(_hexs(ShareHost.vibeBody(_hex(w[1]), _hex(w[2]))), w[3], reason: line);
          default:
            fail('unknown step: $line');
        }
      }
    });
  }
}
