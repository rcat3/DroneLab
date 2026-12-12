/// Takes the e-stim commands that came from others (OthersCommand.estimStop and
/// estimSet): once each, newer than the last from that person, decided by the
/// rules, and played on the box if they're allowed. The comm controller says
/// what came of each in the conversation.
library;

import 'dart:typed_data';

import '../comm/board_protocol.dart';
import '../comm/rules.dart';
import 'phone_estim.dart';

class EstimInbox {
  EstimInbox(this.rules, this.estim);

  final HiveRules Function() rules;
  final PhoneEstim? Function() estim;

  final Set<String> _seen = {};
  final Map<String, int> _counters = {};

  /// One command: [keyHex] is who signed it, [counter] its number (their clock, always more than their
  /// last), [scope] who it was for (OthersCommand.scope*), [what] the command from its first byte.
  /// Null for one already taken or refused, or an old one played back; otherwise whether it was taken.
  bool? take(String keyHex, int counter, int scope, Uint8List what, {bool muted = false}) {
    if (what.isEmpty) return null;
    if (!_seen.add('$keyHex:$counter')) return null;
    if (_seen.length > 128) _seen.remove(_seen.first);
    if (counter <= (_counters[keyHex] ?? 0)) return null;
    _counters[keyHex] = counter;
    final done = rules().decide(RuleClass.estim, keyHex,
            muted: muted,
            everyone: scope == OthersCommand.scopeEveryone,
            channel: scope == OthersCommand.scopeChannel) ==
        Decision.taken;
    final e = estim();
    if (done && e != null && e.rejects(what)) return false;   // the wearer stopped: not until they allow it
    if (done) e?.apply(what);
    return done;
  }
}
