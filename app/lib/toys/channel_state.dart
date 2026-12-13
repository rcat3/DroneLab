/// What was last commanded to each channel (a server channel, a direct group, everyone): the toy commands the phone
/// heard sent to it, by anyone, and those it sent itself, merged as a wearer's state is (toys/share_host.dart). It
/// is what was *sent*, not what each member's toys did: a member may have ignored it, or been in someone else's turn.
/// A channel has no wearer to ask, no revisions and no one in control, so nothing here is checked or acknowledged.
/// Kept while the app runs, whether or not a page for the channel is open.
library;

import 'package:flutter/foundation.dart';

import '../comm/board_protocol.dart';
import '../comm/capabilities.dart';
import 'share_host.dart';

/// One class's last-commanded state on one channel.
class ChannelClassState {
  /// Whether anything has been heard (or sent) since the app started.
  bool known = false;
  Uint8List body = Uint8List(0);

  /// Who last commanded it (a name, 'You' if we did), and when (ms since the epoch).
  String by = '';
  bool mine = false;
  int atMs = 0;

  /// Goes up with every command taken in, for a page to see what's new.
  int count = 0;
}

class ChannelStates extends ChangeNotifier {
  /// The classes whose commands are merged: Display and Sounds have no state.
  static const classes = [Capabilities.vibe, Capabilities.estim];

  final Map<String, Map<int, ChannelClassState>> _byChannel = {};

  /// What's known of [cls] on the channel [key] (a conversation's key).
  ChannelClassState of(String key, int cls) => (_byChannel[key] ??= {}).putIfAbsent(cls, ChannelClassState.new);

  /// A toy command [what] (from its first byte) for [cls] was sent to the channel [key], by [who] ([mine]: us).
  void record(String key, int cls, Uint8List what, String who, int nowMs, {bool mine = false}) {
    if (!classes.contains(cls) || what.isEmpty) return;
    // Only a set or a stop is a state (a part of a pattern is only a definition)
    final op = what[0];
    if (cls == Capabilities.estim
        ? op != OthersCommand.estimSet && op != OthersCommand.estimStop
        : op != OthersCommand.vibeSet && op != OthersCommand.vibeStop) {
      return;
    }
    // A STOP stops every class of toy, as a wearer takes it
    final stop = op == OthersCommand.estimStop || op == OthersCommand.vibeStop;
    for (final c in stop ? classes : [cls]) {
      final s = of(key, c);
      final what1 = !stop ? what : Uint8List.fromList([c == Capabilities.estim ? OthersCommand.estimStop : OthersCommand.vibeStop]);
      s.body = c == Capabilities.estim ? ShareHost.estimBody(s.body, what1) : ShareHost.vibeBody(s.body, what1);
      s.known = true;
      s.by = mine ? 'You' : who;
      s.mine = mine;
      s.atMs = nowMs;
      s.count++;
    }
    notifyListeners();
  }
}
