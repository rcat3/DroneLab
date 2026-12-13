/// The wearer's side of sharing: what each class's toys are doing (with a revision), who is watching, and the
/// pushes that tell them, at most about one a second each with a trailing send. Pure logic: the clock is passed in
/// and [tick] is called now and then, so tests run it without time (test/share_host_test.dart).
library;

import 'dart:typed_data';

import '../comm/board_protocol.dart';
import '../comm/capabilities.dart';
import 'arbiter.dart';
import 'share_messages.dart';

class _Watcher {
  final String key, handle;
  String name;
  final Set<int> classes = {};
  int lastKeepalive;
  int? lastSend;
  /// When it first had something waiting (for the log).
  int? dirtyAt;
  /// Classes to tell it about: the whole state, a snapshot (it asked, or is new), or just that it changed (echo).
  final Map<int, _Push> dirty = {};
  _Watcher(this.key, this.handle, this.name, this.lastKeepalive);
}

class _Push {
  bool snapshot, echo;
  _Push({this.snapshot = false, this.echo = false});
}

class ShareHost {
  ShareHost(this.arbiter, {required this.send, required this.clock, this.pushGap, this.log});

  final Arbiter arbiter;

  /// Puts [what] on its way to [handle] (whatever the caller calls its watcher: the person).
  final void Function(String handle, Uint8List what) send;
  final int Function() clock;

  /// The classes whose state is shared. Display and Sounds have no state to mirror (an empty body), only turns.
  static const classes = [Capabilities.vibe, Capabilities.estim, Capabilities.display, Capabilities.sounds];

  static const pushEvery = 1000;

  /// How long to leave between pushes to one watcher, if not [pushEvery]: longer for those reached over a way with
  /// less room.
  final int Function(String handle)? pushGap;

  /// Where timing notes go, if anywhere.
  final void Function(String line)? log;

  final Map<int, int> _rev = {for (final c in classes) c: 1};
  final Map<int, Uint8List> _body = {for (final c in classes) c: Uint8List(0)};
  final Map<String, _Watcher> _watchers = {};
  int _arbiterVersion = 0;

  int rev(int cls) => _rev[cls] ?? 0;
  Uint8List body(int cls) => _body[cls] ?? Uint8List(0);
  bool get hasWatchers => _watchers.isNotEmpty;
  bool isWatching(String key) => _watchers.containsKey(key);

  /// A sender's watch ([allowed]: the classes they may have). Leaving ends it. A class they asked for and may not
  /// have is told to them as denied (so their page can say so, and grey out), if it's ours to answer for
  /// ([mine]: all of them unless the unit answers for some); nothing else is said about it.
  void onWatch(String key, String handle, String name, ShareWatch w, Set<int> allowed, {Set<int>? mine}) {
    final now = clock();
    final want = {for (final c in w.have.keys) if (classes.contains(c) && allowed.contains(c)) c};
    final denied = [
      for (final c in w.have.keys)
        if (classes.contains(c) && !allowed.contains(c) && (mine ?? classes.toSet()).contains(c)) c
    ];
    void tellDenied() {
      for (final c in denied) {
        send(handle, ShareAccess(c, 0, Standing.denied, const []).encode());
      }
    }

    if (want.isEmpty) {
      if (_watchers.remove(key) != null) arbiter.unwatch(key, now);
      _sync(now);
      tellDenied();
      return;
    }
    final fresh = !_watchers.containsKey(key);
    final wt = _watchers.putIfAbsent(key, () => _Watcher(key, handle, name, now));
    wt
      ..name = name
      ..lastKeepalive = now
      ..classes.retainAll(want);
    arbiter.watch(key, want, now);
    for (final c in want) {
      wt.classes.add(c);
      if (fresh || w.have[c] != rev(c)) wt.dirty[c] = _Push(snapshot: true);
    }
    _sync(now);
    _flush(now);
    tellDenied();
  }

  /// [cls]'s toys are now as [newBody] says; [fromKey] is the sender of the command, who is told only that it
  /// happened (null for the wearer's own).
  void record(int cls, Uint8List newBody, {String? fromKey}) {
    if (!classes.contains(cls)) return;
    final now = clock();
    // Said again, as a sender does in case it was lost: nothing changed
    if (_same(_body[cls]!, newBody)) {
      _sync(now);
      _flush(now);
      return;
    }
    _body[cls] = newBody;
    _rev[cls] = (_rev[cls]! + 1) & 0xFFFFFFFF;
    for (final w in _watchers.values) {
      if (!w.classes.contains(cls)) continue;
      final p = w.dirty[cls];
      if (p == null) {
        w.dirty[cls] = _Push(echo: w.key == fromKey);
      } else if (w.key != fromKey) {
        p.echo = false;
      }
    }
    _sync(now);
    _flush(now);
  }

  /// Time passes: turns run out, watchers that stopped saying so are forgotten, and what's waiting goes out.
  void tick() {
    final now = clock();
    arbiter.expire(now);
    for (final k in [for (final w in _watchers.values) if (now - w.lastKeepalive >= Arbiter.graceMs) w.key]) {
      _watchers.remove(k);
      arbiter.unwatch(k, now);
    }
    _sync(now);
    _flush(now);
  }

  /// Turns changed (or the wearer stopped): every revision goes up and every watcher is told.
  void _sync(int now) {
    arbiter.expire(now);
    if (arbiter.version == _arbiterVersion) return;
    _arbiterVersion = arbiter.version;
    for (final c in classes) {
      _rev[c] = (_rev[c]! + 1) & 0xFFFFFFFF;
    }
    for (final w in _watchers.values) {
      for (final c in w.classes) {
        w.dirty.putIfAbsent(c, () => _Push(echo: true));
      }
    }
  }

  void _flush(int now) {
    for (final w in _watchers.values) {
      if (w.dirty.isEmpty) {
        w.dirtyAt = null;
        continue;
      }
      w.dirtyAt ??= now;
      final last = w.lastSend;
      if (last != null && now - last < (pushGap?.call(w.handle) ?? pushEvery)) continue;
      w.lastSend = now;
      log?.call('push to ${w.name}: waited ${now - w.dirtyAt!} ms, ${last == null ? 'first' : '${now - last} ms since the last'}, '
          '${w.dirty.length} class${w.dirty.length == 1 ? '' : 'es'}');
      w.dirtyAt = null;
      for (final e in w.dirty.entries) {
        final c = e.key;
        send(w.handle,
            ShareState(c, rev(c), body(c), snapshot: e.value.snapshot, echo: e.value.echo && !e.value.snapshot).encode());
        send(w.handle, ShareAccess(c, rev(c), arbiter.standing(c, w.key, now), arbiter.holders(c)).encode());
      }
      w.dirty.clear();
    }
  }

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // ----- What a class is doing, from the commands -----

  /// E-stim's body: `[levelA, levelB, preset, effect]` as a set (0x51) gives them (the preset kept when the set says 0),
  /// all 0 after a stop.
  static Uint8List estimBody(Uint8List prev, Uint8List what) {
    final preset = prev.length >= 4 ? prev[2] : 0;
    final effect = prev.length >= 4 ? prev[3] : 128;
    if (what.isNotEmpty && what[0] == OthersCommand.estimStop) return Uint8List.fromList([0, 0, preset, effect]);
    if (what.length < 5 || what[0] != OthersCommand.estimSet) return prev;
    return Uint8List.fromList([what[1], what[2], what[3] != 0 ? what[3] : preset, what[4]]);
  }

  /// The most bytes of Vibe sets one state carries.
  static const vibeRoom = 100;

  /// Vibe's body: the sets last applied (each a length, then the 0x41 command), later ones over earlier where they
  /// share channels; empty after a stop. A set takes the place of those whose channels it covers; the oldest go
  /// when there's no more room.
  static Uint8List vibeBody(Uint8List prev, Uint8List what) {
    if (what.isNotEmpty && what[0] == OthersCommand.vibeStop) return Uint8List(0);
    if (what.length < 2 || what[0] != OthersCommand.vibeSet) return prev;
    final sets = vibeSets(prev).where((s) => s[1] & ~what[1] != 0).toList()..add(what);
    var size = sets.fold<int>(0, (n, s) => n + 1 + s.length);
    while (sets.length > 1 && size > vibeRoom) {
      size -= 1 + sets.removeAt(0).length;
    }
    return Uint8List.fromList([for (final s in sets) ...[s.length, ...s]]);
  }

  /// The sets in a Vibe body, oldest first.
  static List<Uint8List> vibeSets(Uint8List body) {
    final out = <Uint8List>[];
    var at = 0;
    while (at < body.length && at + 1 + body[at] <= body.length && body[at] >= 2) {
      out.add(Uint8List.fromList(body.sublist(at + 1, at + 1 + body[at])));
      at += 1 + body[at];
    }
    return out;
  }
}
