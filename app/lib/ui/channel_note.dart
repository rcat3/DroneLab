import 'package:flutter/material.dart';

import '../comm/capabilities.dart';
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
