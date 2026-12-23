/// Takes the e-stim commands that came from others (OthersCommand.estimStop and
/// estimSet): once each, newer than the last from that person, decided by the
/// rules, and played on the box if they're allowed. The comm controller says
/// what came of each in the conversation.
library;

import 'dart:typed_data';

import '../comm/board_protocol.dart';
import '../comm/capabilities.dart';
import '../comm/rules.dart';
import 'arbiter.dart';
import 'phone_estim.dart';

class EstimInbox {
  EstimInbox(this.rules, this.estim, {this.arbiter, this.now, this.onApplied});

  final HiveRules Function() rules;
  final PhoneEstim? Function() estim;

  /// Who may send now (arbiter.dart): a command from someone without a turn isn't taken.
  final Arbiter? arbiter;
  final int Function()? now;

  /// An applied command's sender and bytes, for the state to be shared.
  final void Function(String keyHex, Uint8List what)? onApplied;

  final Set<String> _seen = {};
  final Map<String, int> _counters = {};

  /// One command: [keyHex] is who signed it, [counter] its number (their clock, always more than their
  /// last), [scope] who it was for (OthersCommand.scope*), [what] the command from its first byte.
  /// Null for one already taken or refused, or an old one played back; otherwise whether it was taken.
  bool? take(String keyHex, int counter, int scope, Uint8List what, {bool muted = false, String name = ''}) {
    if (what.isEmpty) return null;
    // A broadcast carries no commands
    if (scope == OthersCommand.scopeEveryone) return false;
    if (!_seen.add('$keyHex:$counter')) return null;
    if (_seen.length > 128) _seen.remove(_seen.first);
    if (counter <= (_counters[keyHex] ?? 0)) return null;
    _counters[keyHex] = counter;
    final done = rules().decide(RuleClass.estim, keyHex,
            muted: muted,
            channel: scope == OthersCommand.scopeChannel) ==
        Decision.taken;
    final e = estim();
    if (done && e != null && e.rejects(what)) return false;   // the wearer stopped: not until they allow it
    if (done && arbiter != null) {
      final v = arbiter!.admit(Capabilities.estim, keyHex, name, now!(), stop: what[0] == OthersCommand.estimStop,
          channel: scope == OthersCommand.scopeChannel);
      if (v == Verdict.locked) return false;     // someone else has the turn
    }
    if (done && (e?.apply(what) ?? false)) onApplied?.call(keyHex, what);
    return done;
  }
}
