/// The messages that share the wearer's toys' state with the senders watching them (0x58, 0x59, 0x5A: see
/// docs/development/shared-toy-control.md). All are signed commands to one person, so a receiver knows whose they
/// are. Each class (Capabilities.vibe, estim) has its own revision, which goes up at every change.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../comm/board_protocol.dart';
import 'arbiter.dart';

/// A sender's watch: for each class, the revision it has. No classes means it has left. Sent when a page opens and
/// every [watchEvery] after: a receiver forgets a watcher after [Arbiter.graceMs] without one.
class ShareWatch {
  final Map<int, int> have;
  const ShareWatch(this.have);

  static const watchEvery = Duration(seconds: 30);

  /// Over direct comms, where a state that was lost is only made up by the next watch.
  static const watchEveryDirect = Duration(seconds: 10);

  Uint8List encode() => Uint8List.fromList([
        OthersCommand.shareWatch,
        have.length,
        for (final e in have.entries) ...[e.key, ..._u32(e.value)],
      ]);

  static ShareWatch? parse(Uint8List what) {
    if (what.length < 2 || what[0] != OthersCommand.shareWatch) return null;
    final n = what[1];
    if (what.length < 2 + n * 5) return null;
    return ShareWatch({for (var i = 0; i < n; i++) what[2 + i * 5]: _read32(what, 3 + i * 5)});
  }
}

/// A sender asking the wearer for permission to control a class of toys: the button on a page that's been told it
/// isn't allowed.
class ShareRequest {
  final int cls;
  const ShareRequest(this.cls);

  Uint8List encode() => Uint8List.fromList([OthersCommand.shareRequest, cls]);

  static ShareRequest? parse(Uint8List what) =>
      what.length < 2 || what[0] != OthersCommand.shareRequest ? null : ShareRequest(what[1]);
}

/// What the toys of a class are doing: [body] is the class's own (an E-stim set's levels, preset and effect; the Vibe sets
/// last applied), as [ShareHost] keeps it. [echo]: the receiver is only passing the revision on to the sender
/// of the change, who knows what it set; the body is empty.
class ShareState {
  final int cls, rev;
  final bool snapshot, echo;
  final Uint8List body;
  const ShareState(this.cls, this.rev, this.body, {this.snapshot = false, this.echo = false});

  Uint8List encode() => Uint8List.fromList([
        OthersCommand.shareState,
        cls,
        ..._u32(rev),
        (snapshot ? 1 : 0) | (echo ? 2 : 0),
        if (!echo) ...body,
      ]);

  static ShareState? parse(Uint8List what) {
    if (what.length < 7 || what[0] != OthersCommand.shareState) return null;
    final flags = what[6];
    return ShareState(what[1], _read32(what, 2), Uint8List.fromList(what.sublist(7)),
        snapshot: flags & 1 != 0, echo: flags & 2 != 0);
  }
}

/// Who may send, and who does: a watcher's own [standing], and the names of those holding turns.
class ShareAccess {
  final int cls, rev;
  final Standing standing;
  final List<String> holders;
  const ShareAccess(this.cls, this.rev, this.standing, this.holders);

  static const nameMax = 15;

  /// The message; with [maxLen] (a direct command's room), as many holders as fit, the first ones.
  Uint8List encode({int maxLen = 1 << 16}) {
    final names = <List<int>>[];
    var size = 8;
    for (final h in holders.take(8)) {
      final n = _cutName(h);
      if (size + 1 + n.length > maxLen) break;
      size += 1 + n.length;
      names.add(n);
    }
    return Uint8List.fromList([
      OthersCommand.shareAccess,
      cls,
      ..._u32(rev),
      standing.index,
      names.length,
      for (final n in names) ...[n.length, ...n],
    ]);
  }

  static ShareAccess? parse(Uint8List what) {
    if (what.length < 8 || what[0] != OthersCommand.shareAccess) return null;
    if (what[6] >= Standing.values.length) return null;
    final n = what[7];
    var at = 8;
    final names = <String>[];
    for (var i = 0; i < n; i++) {
      if (at >= what.length || at + 1 + what[at] > what.length) return null;
      names.add(utf8.decode(what.sublist(at + 1, at + 1 + what[at]), allowMalformed: true));
      at += 1 + what[at];
    }
    return ShareAccess(what[1], _read32(what, 2), Standing.values[what[6]], names);
  }

  static List<int> cutName(String s) => _cutName(s);

  static List<int> _cutName(String s) {
    var b = utf8.encode(s);
    if (b.length > nameMax) {
      var n = nameMax;
      while (n > 0 && (b[n] & 0xC0) == 0x80) {
        n--;
      }
      b = b.sublist(0, n);
    }
    return b;
  }
}

/// A class's state and the access that goes with it, for the same revision, in one message (0x5C): over direct
/// comms, where each message costs the unit's radio three sends.  The state's flags (bit 0 snapshot, bit 1 echo), the
/// access's standing and holders (names as in [ShareAccess]), then the state's body unless it's an echo.
class ShareBoth {
  static const header = 7;      // op, class, revision (4), flags

  /// [state] and [access] (0x59 and 0x5A messages) as one message in [maxLen] bytes, holders cut to fit; null if they
  /// aren't a pair or the state's body leaves no room.
  static Uint8List? combine(Uint8List state, Uint8List access, int maxLen) {
    final s = ShareState.parse(state), a = ShareAccess.parse(access);
    if (s == null || a == null || s.cls != a.cls || s.rev != a.rev) return null;
    final names = <List<int>>[];
    var size = header + 2 + (s.echo ? 0 : s.body.length);
    if (size > maxLen) return null;
    for (final h in a.holders.take(8)) {
      final n = ShareAccess.cutName(h);
      if (size + 1 + n.length > maxLen) break;
      size += 1 + n.length;
      names.add(n);
    }
    return Uint8List.fromList([
      OthersCommand.shareBoth,
      s.cls,
      ..._u32(s.rev),
      (s.snapshot ? 1 : 0) | (s.echo ? 2 : 0),
      a.standing.index,
      names.length,
      for (final n in names) ...[n.length, ...n],
      if (!s.echo) ...s.body,
    ]);
  }

  /// The two it was made of, from [what]; null if it isn't one.
  static (ShareState, ShareAccess)? split(Uint8List what) {
    if (what.length < header + 2 || what[0] != OthersCommand.shareBoth) return null;
    if (what[header] >= Standing.values.length) return null;
    final cls = what[1], rev = _read32(what, 2), flags = what[6];
    final n = what[header + 1];
    var at = header + 2;
    final names = <String>[];
    for (var i = 0; i < n; i++) {
      if (at >= what.length || at + 1 + what[at] > what.length) return null;
      names.add(utf8.decode(what.sublist(at + 1, at + 1 + what[at]), allowMalformed: true));
      at += 1 + what[at];
    }
    final echo = flags & 2 != 0;
    return (
      ShareState(cls, rev, Uint8List.fromList(echo ? const [] : what.sublist(at)), snapshot: flags & 1 != 0, echo: echo),
      ShareAccess(cls, rev, Standing.values[what[header]], names)
    );
  }
}

/// [what] as it can go in [maxLen] bytes (a direct command's room): a state that doesn't fit isn't sent (null; the
/// access that goes with it says where the sender stands), an access names the holders that fit.
Uint8List? fitting(Uint8List what, int maxLen) {
  if (what.length <= maxLen) return what;
  if (what.isNotEmpty && what[0] == OthersCommand.shareBoth) return null;
  if (what.isNotEmpty && what[0] == OthersCommand.shareAccess) {
    final a = ShareAccess.parse(what);
    return a?.encode(maxLen: maxLen);
  }
  return null;
}

/// Whether revision [a] is newer than [b], counted round the 32 bits.
bool revNewer(int a, int b) {
  final d = (a - b) & 0xFFFFFFFF;
  return d != 0 && d < 0x80000000;
}

List<int> _u32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
int _read32(Uint8List b, int at) => b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24);
