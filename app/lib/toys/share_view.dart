/// A sender's view of one wearer's toys: what the wearer's app has told it (state and who holds turns), kept while
/// a Toys page for them is open. It watches (and says so again every [ShareWatch.watchEvery]), and leaves on [dispose].
/// A page applies what comes through [onBody]; applying it never sends a command.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../comm/capabilities.dart';
import 'arbiter.dart';
import 'share_messages.dart';

class ShareClassView {
  /// The revisions of the last state and access taken; the class is known once one has come.
  int stateRev = 0, accessRev = 0;
  bool known = false;

  /// When a state was last taken (ms).
  int stateAtMs = 0;
  Uint8List body = Uint8List(0);
  Standing standing = Standing.open;
  List<String> holders = const [];

  /// The revision to say it has: the older of the two, so a missing one is asked for again.
  int get have => !known ? 0 : revNewer(stateRev, accessRev) ? accessRev : stateRev;
}

class ShareView extends ChangeNotifier {
  ShareView({
    required this.wearerKey,
    required this.send,
    this.sendRequest,
    this.every,
    this.answerAfter,
    this.answerGap = const Duration(milliseconds: 1500),
    this.classes = const [Capabilities.vibe, Capabilities.estim, Capabilities.display, Capabilities.sounds],
  });

  /// The wearer's key in hex: only what they sign is taken.
  final String wearerKey;
  final List<int> classes;

  /// Puts a watch on its way to the wearer.
  final void Function(ShareWatch w) send;

  /// How often to say we're watching, as it is now (shorter over direct comms, which loses more): checked every few
  /// seconds. Null: every [ShareWatch.watchEvery].
  final Duration Function()? every;

  /// How soon after hearing something to say so with a watch, so the wearer knows it got here (and says it again if it
  /// didn't); null for none, as on the server, which doesn't lose them.
  final Duration? Function()? answerAfter;
  final Duration answerGap;
  Timer? _answer;

  /// Puts a request for permission on its way to the wearer.
  final void Function(ShareRequest r)? sendRequest;

  /// The classes we've asked permission for, until it's given (or the page is closed).
  final Set<int> requested = {};

  /// Ask the wearer to allow us [cls].
  void requestAccess(int cls) {
    if (_disposed || sendRequest == null) return;
    requested.add(cls);
    sendRequest!(ShareRequest(cls));
    notifyListeners();
  }

  /// How long after a state a snapshot older than it is taken for a late copy, and ignored.
  static const staleSnapshotMs = 10000;

  final Map<int, ShareClassView> _views = {};
  Timer? _timer;
  bool _disposed = false;

  /// Called with a class and the state's body each time the wearer tells of a change someone else made.
  void Function(int cls, Uint8List body)? onBody;

  ShareClassView of(int cls) => _views.putIfAbsent(cls, ShareClassView.new);

  /// Where the wearer says this sender stands in [cls].
  Standing standing(int cls) => of(cls).standing;

  /// Who holds turns in [cls].
  List<String> holders(int cls) => of(cls).holders;

  /// Whether this sender can't send in [cls] now: someone else holds the turns, or the wearer has stopped.
  bool locked(int cls) => const [Standing.locked, Standing.stopped, Standing.denied].contains(standing(cls));

  /// Begin watching: now, and every [ShareWatch.watchEvery].
  void start({bool keepalive = true}) {
    _sendWatch();
    if (!keepalive) return;
    final e = every;
    _timer = e == null
        ? Timer.periodic(ShareWatch.watchEvery, (_) => _sendWatch())
        : Timer.periodic(const Duration(seconds: 5), (_) {
            if (DateTime.now().difference(_watchedAt) >= e()) _sendWatch();
          });
  }

  DateTime _watchedAt = DateTime.fromMillisecondsSinceEpoch(0);

  void _sendWatch() {
    _watchedAt = DateTime.now();
    _send();
  }

  void _send() => send(ShareWatch({for (final c in classes) c: of(c).have}));

  /// The page is closed: leave.
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _answer?.cancel();
    send(const ShareWatch({}));
    super.dispose();
  }

  /// Something came from the wearer: say what we have, soon, if the way it came is one that loses messages.
  void _heardSomething() {
    final after = answerAfter?.call();
    if (after == null || (_answer?.isActive ?? false)) return;
    // Not more than every so often: each is a command the radio has to carry, and answered with another if what we
    // have is already out of date
    final wait = after + answerGap - DateTime.now().difference(_watchedAt);
    _answer = Timer(wait > after ? wait : after, _sendWatch);
  }

  void onState(ShareState s) {
    if (_disposed) return;
    _heardSomething();
    final v = of(s.cls);
    if (!s.snapshot && v.known && !revNewer(s.rev, v.stateRev)) return;
    // A snapshot that's older than what we have, and soon after it: one sent again, or held up on the way, that would
    // put the toys back as they were. A wearer's app that started over has older revisions too, but that's not soon.
    final now = DateTime.now().millisecondsSinceEpoch;
    if (s.snapshot && v.known && revNewer(v.stateRev, s.rev) && now - v.stateAtMs < staleSnapshotMs) return;
    v.stateAtMs = now;
    v.stateRev = s.rev;
    v.known = true;
    if (!s.echo) {
      v.body = s.body;
      onBody?.call(s.cls, s.body);
    }
    notifyListeners();
  }

  void onAccess(ShareAccess a) {
    if (_disposed) return;
    _heardSomething();
    final v = of(a.cls);
    // Not being allowed holds whatever the revision (it has none), and ends with the next state
    if (a.standing != Standing.denied && v.known && !revNewer(a.rev, v.accessRev) && a.rev != v.accessRev) return;
    v.accessRev = a.rev;
    v.known = true;
    v.standing = a.standing;
    v.holders = a.holders;
    if (a.standing != Standing.denied) requested.remove(a.cls);
    notifyListeners();
  }
}
