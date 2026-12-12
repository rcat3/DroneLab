/// Who may send to the wearer's toys right now: the turns senders hold, as the wearer's rules
/// (comm/sharing_rules.dart) set them. Pure logic with the time passed in, so the same cases run on the phone
/// (here) and on the unit (core/app/others.c, phase 2): test/share_cases.json.
///
/// A command from someone the rules already allow is [admit]ted: it takes a turn if one is free, refreshes the
/// one they hold, or is [Verdict.locked]. Turns are kept per class, or in one set for all of them (oneRule).
library;

import '../comm/sharing_rules.dart';

enum Verdict { ok, locked }

/// What a watcher is told about their own standing in a class.
enum Standing { open, yours, free, locked, stopped }

class Turn {
  final String key;
  String name;
  int lastCommand;

  /// Whether they have watched, so that leaving the page ends the turn (else it ends [Arbiter.graceMs] after
  /// their last command, for a sender that never watches).
  bool watched;
  Turn(this.key, this.name, this.lastCommand, this.watched);
}

class Arbiter {
  Arbiter(this.rules);

  /// The wearer's rules, as they are now.
  final SharingRules Function() rules;

  /// How long a sender who never watches keeps an until-they-leave turn, and how long a watch lasts without a
  /// keepalive.
  static const graceMs = 90000;

  final Map<int, List<Turn>> _turns = {};            // by pool
  final Map<String, Map<int, int>> _watching = {};   // key -> class -> expires (ms)

  /// Goes up whenever a turn is taken, ended or changed, or the wearer's STOP changes: for the host to tell
  /// watchers.
  int version = 0;

  /// The wearer stopped and hasn't allowed commands again.
  bool wearerStopped = false;

  bool _isWatching(String key, int pool, int now) {
    final w = _watching[key];
    if (w == null) return false;
    for (final e in w.entries) {
      if (e.value > now && (pool == 0 || rules().poolOf(e.key) == pool)) return true;
    }
    return false;
  }

  List<Turn> _pool(int cls) => _turns.putIfAbsent(rules().poolOf(cls), () => []);

  /// Ends turns that have run out.
  void expire(int now) {
    _watching.removeWhere((_, w) {
      w.removeWhere((_, until) => until <= now);
      return w.isEmpty;
    });
    for (final e in _turns.entries) {
      final r = e.key == 0 ? rules().all : rules().own(e.key);
      final before = e.value.length;
      e.value.removeWhere((t) {
        switch (r.mode) {
          case TurnMode.open:
            return true;
          case TurnMode.timed:
            return now - t.lastCommand >= r.seconds * 1000;
          case TurnMode.leave:
            if (_isWatching(t.key, e.key, now)) {
              t.watched = true;
              return false;
            }
            return t.watched || now - t.lastCommand >= graceMs;
        }
      });
      if (e.value.length != before) version++;
    }
  }

  /// A command for [cls] from [key] (already allowed by the rules). [stop] is a STOP.
  Verdict admit(int cls, String key, String name, int now, {bool stop = false}) {
    expire(now);
    final r = rules().ruleFor(cls);
    if (r.mode == TurnMode.open) return Verdict.ok;
    final pool = _pool(cls);
    final mine = pool.where((t) => t.key == key).firstOrNull;
    if (stop) {
      // A STOP never takes, ends or refreshes a turn
      return mine != null || rules().stopFromOthers ? Verdict.ok : Verdict.locked;
    }
    if (mine != null) {
      mine.lastCommand = now;
      mine.name = name;
      return Verdict.ok;
    }
    if (pool.length >= r.senders) return Verdict.locked;
    pool.add(Turn(key, name, now, _isWatching(key, rules().poolOf(cls), now)));
    version++;
    return Verdict.ok;
  }

  /// [key] has a page open for [classes]: until [now] + [graceMs], or the next keepalive.
  void watch(String key, Iterable<int> classes, int now) {
    final w = _watching.putIfAbsent(key, () => {});
    for (final c in classes) {
      w[c] = now + graceMs;
    }
    for (final pool in _turns.values) {
      for (final t in pool) {
        if (t.key == key) t.watched = true;
      }
    }
  }

  /// [key] has left (all its pages).
  void unwatch(String key, int now) {
    _watching.remove(key);
    for (final pool in _turns.values) {
      for (final t in pool) {
        if (t.key == key) t.watched = true;
      }
    }
    expire(now);
  }

  /// Ends [key]'s turns now. Returns the classes they held a turn in (the pool's classes, all of them if shared).
  List<int> remove(String key) {
    final held = <int>[];
    for (final e in _turns.entries) {
      final before = e.value.length;
      e.value.removeWhere((t) => t.key == key);
      if (e.value.length != before) {
        held.addAll(e.key == 0 ? SharingRules.classes : [e.key]);
        version++;
      }
    }
    return held;
  }

  /// The rules changed: every turn ends.
  void reset() {
    if (_turns.values.every((p) => p.isEmpty)) return;
    _turns.updateAll((_, p) => []);
    version++;
  }

  /// Whether [key] holds a turn in any class.
  bool holds(String key) => _turns.values.any((p) => p.any((t) => t.key == key));

  /// The wearer's own STOP: every turn ends, and with [locks] (the toys do lock commands out) nobody sends until
  /// [allow].
  void stopByWearer({bool locks = true}) {
    _turns.updateAll((_, p) => []);
    wearerStopped = locks;
    version++;
  }

  void allow() {
    if (!wearerStopped) return;
    wearerStopped = false;
    version++;
  }

  /// The names holding turns in [cls], in the order they took them.
  List<String> holders(int cls) => [for (final t in _pool(cls)) t.name];

  /// Who holds turns in [cls], by key.
  List<String> holderKeys(int cls) => [for (final t in _pool(cls)) t.key];

  /// What [key] is told about [cls].
  Standing standing(int cls, String key, int now) {
    expire(now);
    if (wearerStopped) return Standing.stopped;
    final r = rules().ruleFor(cls);
    if (r.mode == TurnMode.open) return Standing.open;
    final pool = _pool(cls);
    if (pool.any((t) => t.key == key)) return Standing.yours;
    return pool.length < r.senders ? Standing.free : Standing.locked;
  }
}
