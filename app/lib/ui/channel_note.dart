import 'package:flutter/material.dart';

import '../comm/capabilities.dart';
import '../comm/comm_controller.dart';
import '../comm/conversations.dart';
import '../toys/channel_state.dart';
import 'theme.dart';

/// What the Toys page for a whole channel says in place of a turn note: what was last commanded to it, or that
/// that isn't known yet. It is what was sent, not what anyone's toys did, and nobody is in control.
class ChannelNote extends StatelessWidget {
  final ChannelStates states;
  final String channelKey;

  /// Capabilities.vibe or estim: the class shown.
  final int cls;
  const ChannelNote({super.key, required this.states, required this.channelKey, required this.cls});

  /// "just now", "2 min ago", "3 h ago".
  static String ago(Duration d) {
    if (d.inSeconds < 20) return 'just now';
    if (d.inMinutes < 1) return '${d.inSeconds} s ago';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    return '${d.inHours} h ago';
  }

  @override
  Widget build(BuildContext context) {
    final s = states.of(channelKey, cls);
    const small = TextStyle(color: Kc.muted, fontSize: 13);
    final first = s.known
        ? 'Last commanded by ${s.mine ? 'you' : s.by}, '
            '${ago(DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(s.atMs)))}. '
            "This is what was sent to the channel, not what each person's toys did."
        : 'Not known yet. Nothing has been sent to this channel since the app started.';
    return Padding(
      key: const ValueKey('channel-note'),
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.groups_outlined, size: 18, color: Kc.muted),
          const SizedBox(width: 8),
          Expanded(child: Text(first, style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
        if (cls == Capabilities.estim)
          const Padding(
            padding: EdgeInsets.only(top: 4, left: 26),
            child: Text("People's E-stim ignores commands sent to a whole channel unless they've turned that on.",
                style: small),
          ),
      ]),
    );
  }
}

/// Who may command a server channel, when it isn't open to anyone in it: the commanders, or that it takes no
/// commands. Nothing for an open channel, a direct group or one person.
class ChannelRulesNote extends StatelessWidget {
  final CommController comm;
  final Conversation conversation;
  const ChannelRulesNote({super.key, required this.comm, required this.conversation});

  @override
  Widget build(BuildContext context) {
    if (conversation.kind != ConversationKind.server) return const SizedBox.shrink();
    final r = comm.serverChannelRules;
    if (r.isOpen) return const SizedBox.shrink();
    final may = comm.mayCommandServerChannel;
    final names = [for (final c in r.commanders) comm.commanderName(c)];
    // "you" last, as "Alice, Bob (you)"
    final others = names.where((n) => n != 'you').toList();
    final list = [...others, if (names.contains('you')) '(you)'].join(', ').replaceFirst(', (you)', ' (you)');
    final text = r.unknown
        ? "This channel's settings aren't known yet, so it takes no commands"
        : r.blocked
        ? 'This channel takes no commands sent to it'
        : may
            ? 'In charge here: $list'
            : 'Only ${others.length > 1 ? '${others.take(others.length - 1).join(', ')} and ${others.last}' : others.first} can command this channel';
    return Padding(
      key: const ValueKey('channel-rules-note'),
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(may ? Icons.shield_outlined : Icons.block_rounded, size: 18, color: may ? Kc.muted : Kc.warn),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: TextStyle(fontWeight: FontWeight.w600, color: may ? Kc.text : Kc.warn))),
      ]),
    );
  }
}
