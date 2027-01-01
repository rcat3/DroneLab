import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../comm/board_protocol.dart';
import '../comm/board_link.dart';
import '../comm/capabilities.dart';
import '../comm/comm_controller.dart';
import '../comm/conversations.dart';
import '../comm/hivesight_toy_cue.dart';
import '../comm/patterns.dart';
import '../toys/channel_state.dart';
import '../toys/share_host.dart';
import '../toys/share_battery.dart';
import '../toys/share_view.dart';
import '../toys/estim_generator.dart';
import 'capabilities_ui.dart';
import 'channel_note.dart';
import 'estim_control.dart';
import '../toys/phone_estim.dart';
import 'estim_setup_page.dart';
import 'estim_stop_overlay.dart';
import 'patterns_page.dart';
import 'theme.dart';
import 'turn_note.dart';
import 'widgets.dart';

/// HiveMind Control's Toys, for everyone in a conversation, over the server
/// and direct comms (core/app/others.h): a tab for each class of toy, Vibe
/// for now (E-stim and Machines to come), and STOP, always in reach below
/// them. Each board only does them as its wearer allows, on its
/// Permissions.
///
/// Vibe toys are run by channel, V1 to V6: everyone maps their own toys'
/// outputs to channels (Setup → Toys → Pairing and Mapping), so what V1 drives is up to them. A
/// level for each channel, or one for several together (ganged, sent as
/// one command); patterns and their speed; and reactions; each on the
/// channels picked. The channels can be split into two groups, each with a
/// pattern, speed and reaction of its own.
///
/// With Follow along, the sender's own unit's toys do as theirs are told,
/// on the channels they mapped: channels only theirs follow can be moved
/// still, greyed out, when the one sent to has nothing on them.
class ToysPage extends StatefulWidget {
  final CommController comm;
  /// Who to send to; null for this phone's own toys, which it runs itself (no unit needed).
  final Conversation? target;

  /// The kind to show first (Capabilities.*): Vibe, or E-stim.
  final int kind;
  const ToysPage({super.key, required this.comm, this.target, this.kind = Capabilities.vibe});

  @override
  State<ToysPage> createState() => _ToysPageState();
}

/// The reactions, as reactive_mode_t: to the wearer's own voice or movement.
const _reactions = [(1, 'VOICE'), (2, 'MOVING'), (3, 'STILL'), (4, 'MOTION'), (5, 'TILT')];

/// How many channels show to start with: the usual most. The rest come
/// with More, or by themselves when someone's toys follow them.
const _usualChannels = 4;

/// How often a level's sent while its slider's dragged: about as fast as
/// direct comms sends them (each three times, 100 ms apart), and well within
/// what Mumble servers pass on by default.
const _dragEvery = Duration(milliseconds: 300);

/// The last command's sent again this long after, in case it was lost.
const _againAfter = Duration(milliseconds: 1500);

/// How long after our own last command what someone else did is held back: our command has reached the wearer and
/// come back as a change by then, and an older change would only put the controls back as they were.
const _holdFor = Duration(milliseconds: 500);

enum _ToyClass { vibe, estim, machine }

enum _Section { levels, patterns, react }

/// A pattern playing: a built-in one, by its name, or a custom one.
class _Playing {
  final String? builtIn;
  final VibePattern? custom;
  _Playing.builtIn(String this.builtIn) : custom = null;
  _Playing.custom(VibePattern this.custom) : builtIn = null;

  late final String? _hash = custom?.hashHex;
  String get name => builtIn ?? custom!.name;

  bool same(_Playing? other) => other != null && other.builtIn == builtIn && other._hash == _hash;
}

/// Channels that play a pattern and follow a reaction together.
class _Group {
  int? mask;              // null for every channel shown (the first group, unsplit)
  _Playing? playing;
  int reacting = 0;
  int speed = 100;
  _Group([this.mask]);
}

class _ToysPageState extends State<ToysPage> {
  CommController get comm => widget.comm;

  /// Whether these are the phone's own toys, not someone's.
  bool get _own => widget.target == null;

  /// Whether this is for a whole channel: no wearer to watch, only what was last commanded to it.
  bool get _channel => widget.target != null && widget.target!.kind != ConversationKind.person;
  final Map<int, int> _channelSeen = {};   // by class: how many commands to the channel this page has taken in

  /// What was commanded to the channel by someone else, shown (never sent); our own is already on the page.
  void _onChannel() {
    final t = widget.target;
    if (t == null) return;
    for (final cls in ChannelStates.classes) {
      final s = comm.channelStates.of(t.key, cls);
      if (s.count == (_channelSeen[cls] ?? 0)) continue;
      _channelSeen[cls] = s.count;
      if (!s.mine) _onBody(cls, s.body);
    }
  }

  /// A command to whoever it's for: sent to them, or played here.
  void _sendTo(OthersCommand cmd, {bool log = true}) {
    if (log) _lastSent = DateTime.now();
    final t = widget.target;
    t == null ? comm.runOnPhone(cmd) : comm.sendCommandTo(t, cmd, log: log);
  }

  _Section _section = _Section.levels;
  late _ToyClass _class = widget.kind == Capabilities.estim ? _ToyClass.estim : _ToyClass.vibe;

  // E-stim: what's been set and sent, in its own tab (estim_control.dart)
  late final EstimSender _estim = EstimSender(
    make: comm.newCommand,
    send: (cmd, {bool log = true}) => _sendTo(cmd, log: log),
  );
  final List<double> _levels = List.filled(OthersCommand.vibeChannels, 0);
  final Map<int, DateTime> _sentAt = {};  // by the channels sent to
  bool _more = false;
  int _gangMask = 0;                      // the channels picked to move together
  final List<_Group> _groups = [_Group(), _Group(0)];
  bool _split = false;                    // two groups
  int _group = 0;                         // the group shown
  bool _stopped = false;
  final Map<int, Timer> _again = {};      // by group
  final Map<int, Timer> _dragLater = {};  // a level held back while dragged, by the channels

  /// What the wearer tells us of their toys and who may send, while this page is open (one person's, not a group's).
  ShareView? _share;
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<int, Uint8List> _held = {};     // what came while we were at the controls, to show after
  Timer? _heldTimer;

  @override
  void initState() {
    super.initState();
    _stopEpoch = comm.stopEpoch;
    comm.addListener(_onComm);
    final t = widget.target;
    if (_channel) {
      comm.channelStates.addListener(_onChannel);
      // What's already known of the channel, heard before the page was opened
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final cls in ChannelStates.classes) {
          final s = comm.channelStates.of(t!.key, cls);
          _channelSeen[cls] = s.count;
          if (s.known) _onBody(cls, s.body);
        }
      });
    }
    if (t != null && t.kind == ConversationKind.person) {
      _share = comm.watchShared(CommController.personOf(t))
        ?..onBody = _onBody;
      // What's already known of them, if another page for them was open
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final cls in [Capabilities.vibe, Capabilities.estim]) {
          final v = _share?.of(cls);
          if (v != null && v.known && v.body.isNotEmpty) _onBody(cls, v.body);
        }
      });
    }
  }

  @override
  void dispose() {
    final share = _share;
    if (share != null) {
      share.onBody = null;
      comm.unwatchShared(share);
    }
    _heldTimer?.cancel();
    if (_channel) comm.channelStates.removeListener(_onChannel);
    comm.removeListener(_onComm);
    for (final t in [..._again.values, ..._dragLater.values]) {
      t.cancel();
    }
    _estim.dispose();
    super.dispose();
  }

  /// For one person who's said: the channels their toys follow; 0 if not
  /// known (a group, or they haven't said).
  int get _theirs => _own ? comm.phoneToys.channelsMapped : (_caps?.vibeChannels ?? 0);

  /// What the toys can do, as far as is known: the phone's own, or what they've said.
  Capabilities? get _caps => _own ? null : capabilitiesOfConversation(comm, widget.target!);

  /// Whether the phone's own box is set up to play: connected, with the wearer's limits set.
  /// Why E-stim is greyed out, and the way to fix it: the box isn't connected, or it's connected but the wearer hasn't
  /// set their limits.
  Widget _boxNotReady() {
    final e = comm.phoneEstim;
    final connected = e?.link == EstimLink.connected;
    final why = e == null
        ? 'E-stim is starting up.'
        : !connected
            ? "The E-stim box isn't connected."
            : 'The box is connected, but your limits aren\'t set.  Nothing plays until you set them.';
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Panel(color: Kc.warn.withValues(alpha: 0.15), border: Kc.warn, children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            const Icon(Icons.warning_amber_rounded, color: Kc.warn),
            const SizedBox(width: 10),
            Expanded(child: Text(why, style: const TextStyle(fontWeight: FontWeight.w600))),
            if (e != null)
              FilledButton(
                key: const ValueKey('estim-go-setup'),
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => EstimSetupPage(estim: e, comm: comm))),
                child: Text(connected ? 'SET LIMITS' : 'CONNECT'),
              ),
          ]),
        ),
      ]),
    );
  }

  bool get _boxReady => comm.phoneEstim?.ready ?? false;

  /// Whether their toys can react to their voice or movement: not if they're run by their phone alone.
  bool get _theyReact => !_own && (capabilitiesOfConversation(comm, widget.target!)?.reacts ?? true);

  /// The channels our own toys follow, while they follow along; 0 if not.
  int get _mine => comm.followingAlong ? comm.myVibeChannels : 0;

  /// How many channels show.
  int get _shown =>
      _more || (_theirs | _mine) >> _usualChannels != 0 ? OthersCommand.vibeChannels : _usualChannels;
  int get _shownMask => (1 << _shown) - 1;

  _Group get _g => _groups[_split ? _group : 0];

  /// What the group shown's patterns and reactions go on.
  int get _on => _maskOf(_g);

  int _maskOf(_Group g) => (g.mask ?? _shownMask) & _shownMask;

  void _send(OthersCommand what) {
    final cmd = comm.newCommand(what);
    _sendTo(cmd);
    if (!_own) comm.runOwn(cmd);
  }

  /// A group's channels, as a whole: each one's level, its pattern (a
  /// custom one's definition first, with [parts]), speed and reaction. Sent
  /// again a little later, in case it was lost, unless [again] is false
  /// (while a slider's dragged). Our own toys follow along, if they do;
  /// with [ownOnly], only they're sent it.
  void _sendGroup(int i, {bool again = true, bool parts = false, bool ownOnly = false}) {
    final g = _groups[i];
    final mask = _maskOf(g);
    if (mask == 0) return;
    final custom = g.playing?.custom;
    final cmd = comm.newCommand(OthersCommand.setVibe(mask, [for (final l in _levels) l.round()],
        speed: g.speed, react: g.reacting, builtIn: g.playing?.builtIn, hash: custom?.hash));
    if (ownOnly) {
      if (custom != null) {
        final def = custom.encode();
        for (final part in OthersCommand.patternParts(def, VibePattern.hashOf(def))) {
          comm.runOwn(comm.newCommand(part));
        }
      }
      comm.runOwn(cmd);
      return;
    }
    if (custom != null && parts && !_own) comm.sendPattern(widget.target!, custom, own: true);
    _sendTo(cmd);
    if (!_own) comm.runOwn(cmd);
    _again.remove(i)?.cancel();
    // The phone's own toys don't lose a command on the way
    if (again && !_own) _again[i] = Timer(_againAfter, () => _sendTo(cmd, log: false));
    _playingChanged();
  }

  /// The groups that [mask]'s channels are in.
  Iterable<int> _groupsOf(int mask) sync* {
    for (var i = 0; i < (_split ? 2 : 1); i++) {
      if (_maskOf(_groups[i]) & mask != 0) yield i;
    }
  }

  /// The custom patterns playing, for the app to send again now and then.
  void _playingChanged() => _own ? null : comm.setPlayingPatterns(widget.target!, [
        for (var i = 0; i < (_split ? 2 : 1); i++)
          if (_groups[i].playing?.custom != null && _maskOf(_groups[i]) != 0) _groups[i].playing!.custom!,
      ]);

  /// Channels starting a pattern or a reaction while off go three quarters of
  /// the way up, for it to drive up to.
  void _startDriving(_Group g) {
    if (g.playing != null || g.reacting != 0) return;
    final mask = _maskOf(g);
    for (var c = 0; c < OthersCommand.vibeChannels; c++) {
      if (mask & (1 << c) != 0 && _levels[c] == 0) _levels[c] = (OthersCommand.levelTop * 3 / 4).roundToDouble();
    }
  }

  // ----- What someone else did, as the wearer tells it -----

  /// Whether we're at the controls: a slider held back to be sent, or a command sent a moment ago.
  bool get _atControls => _dragLater.isNotEmpty || DateTime.now().difference(_lastSent) < _holdFor;

  /// A change someone else made to a class's toys: shown, and never sent. While we're at the controls it waits, so
  /// a slider being dragged isn't pulled from under the finger.
  void _onBody(int cls, Uint8List body) {
    if (!mounted) return;
    if (_atControls) {
      debugPrint('page: change to class $cls held, ${DateTime.now().difference(_lastSent).inMilliseconds} ms after our last command'
          '${_dragLater.isNotEmpty ? ' (slider waiting)' : ''}');
      _held[cls] = body;
      _heldTimer ??= Timer(_holdFor + const Duration(milliseconds: 100), () {
        _heldTimer = null;
        final held = Map.of(_held);
        _held.clear();
        if (held.isNotEmpty) debugPrint('page: held change(s) to class ${held.keys.join(', ')} let through after ${_holdFor.inMilliseconds + 100} ms');
        for (final e in held.entries) {
          _onBody(e.key, e.value);
        }
      });
      return;
    }
    _held.remove(cls);
    if (cls == Capabilities.estim) {
      _estim.applyRemote(body);
    } else if (cls == Capabilities.vibe) {
      _applyVibe(body);
    }
  }

  /// The sets the wearer's Vibe toys last had, as this page shows them: one group, or two when there were two.
  void _applyVibe(Uint8List body) {
    final cues = [for (final s in ShareHost.vibeSets(body)) ToyCue.parse(base64Encode(s))]
        .where((c) => c.kind == ToyKind.set)
        .toList();
    if (cues.length > 2) cues.removeRange(0, cues.length - 2);
    setState(() {
      _levels.fillRange(0, _levels.length, 0);
      for (final g in _groups) {
        g
          ..playing = null
          ..reacting = 0
          ..mask = 0;
      }
      if (cues.isEmpty) {
        _groups[0].mask = null;
        _split = false;
        _stopped = true;
        return;
      }
      _split = cues.length > 1 || cues.first.mask & _shownMask != _shownMask;
      for (var i = 0; i < cues.length; i++) {
        final c = cues[i], g = _groups[i];
        for (var ch = 0; ch < OthersCommand.vibeChannels; ch++) {
          if (c.mask & (1 << ch) != 0) _levels[ch] = c.levels[ch].toDouble();
        }
        g
          ..mask = _split ? c.mask : null
          ..speed = c.speed
          ..reacting = c.react;
        if (c.custom) {
          final e = c.hash == null ? null : comm.patterns.byHash(VibePattern.hex(c.hash!));
          g.playing = e == null ? null : _Playing.custom(e.pattern);
        } else if (c.builtIn != null) {
          g.playing = _Playing.builtIn(c.builtIn!);
        }
      }
      _group = 0;
      _stopped = false;
    });
  }

  /// Who's in control, or that it's free or stopped, or that we aren't allowed yet, for the class shown.
  Widget _turnNote() => _channel
      ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ChannelRulesNote(comm: comm, conversation: widget.target!),
          ChannelNote(
              states: comm.channelStates,
              channelKey: widget.target!.key,
              cls: _class == _ToyClass.estim ? Capabilities.estim : Capabilities.vibe),
        ])
      : TurnNote(
          view: _share,
          cls: _class == _ToyClass.estim ? Capabilities.estim : Capabilities.vibe,
          audience: widget.target?.audience ?? '');

  /// Their batteries, for the class on show: only what they've told us, so only what we may control.
  Widget _batteries() {
    final cls = _class == _ToyClass.estim ? Capabilities.estim : Capabilities.vibe;
    final lines = [
      for (final d in _share?.batteries ?? const <DeviceBattery>[])
        if (d.cls == cls)
          [
            d.name,
            for (var c = 0; c < OthersCommand.vibeChannels; c++)
              if (d.channels & (1 << c) != 0) 'V${c + 1}',
            'battery ${d.battery}%',
          ].join(' · '),
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(lines.join('\n'), style: const TextStyle(color: Kc.muted, fontSize: 13)),
    );
  }

  /// Whether the wearer's app says we can't send in [cls] just now.
  bool _lockedOut(int cls) => _inSession || (_share?.locked(cls) ?? false);

  /// A HiveSight session's view is open: our own toys are the Guide's, not ours or anyone else's to run.
  bool get _inSession => _own && comm.inVesselView;

  /// The levels on this screen back to 0, with nothing playing: nothing is sent.
  void _clearLevels() {
    setState(() {
      _levels.fillRange(0, _levels.length, 0);
      for (final g in _groups) {
        g
          ..playing = null
          ..reacting = 0;
      }
      _stopped = true;
    });
    for (final t in _again.values) {
      t.cancel();
    }
    _again.clear();
    _estim.reset();
  }

  /// STOP stops every toy they have, vibes and E-stim alike.
  void _stop() {
    _clearLevels();
    if (_own) {
      // Ours: the same STOP as the floating one and the buttons, which also holds commands until allowed
      comm.stopEverything();
      return;
    }
    _send(OthersCommand.stopAll());
    comm.setPlayingPatterns(widget.target!, const []);
    // A channel's members haven't said what they have: STOP goes to every class, as it does for one person
    if (_channel || (_caps?.has(Capabilities.estim) ?? false)) _estim.stop();
  }

  /// Our own STOP or allow was pressed somewhere else (the floating button, a remote): the levels here go to 0 too,
  /// so the next change starts from nothing.
  int _stopEpoch = 0;
  void _onComm() {
    if (comm.stopEpoch == _stopEpoch) return;
    _stopEpoch = comm.stopEpoch;
    if (_own && mounted) _clearLevels();
  }

  /// A level for [mask]'s channels, together.
  void _level(int mask, double v, {required bool done}) {
    if (mask == 0) return;
    setState(() {
      for (var c = 0; c < OthersCommand.vibeChannels; c++) {
        if (mask & (1 << c) != 0) _levels[c] = v;
      }
      _stopped = false;
    });
    // While it's dragged, no more often than [_dragEvery], but whatever
    // it's at when that's up goes then, held still or not
    final now = DateTime.now();
    final last = _sentAt[mask];
    final wait = last == null ? Duration.zero : _dragEvery - now.difference(last);
    _dragLater.remove(mask)?.cancel();
    if (!done && wait > Duration.zero) {
      _dragLater[mask] = Timer(wait, () {
        _dragLater.remove(mask);
        if (mounted) _sendLevels(mask, again: true);
      });
      return;
    }
    _sendLevels(mask, again: done);
  }

  void _sendLevels(int mask, {required bool again}) {
    _sentAt[mask] = DateTime.now();
    for (final i in _groupsOf(mask).toList()) {
      _sendGroup(i, again: again);
    }
  }

  int get _gi => _split ? _group : 0;

  void _play(_Playing? p) {
    setState(() {
      if (p != null) _startDriving(_g);
      _g.playing = p;
      _stopped = false;
      if (p == null && _g.reacting == 0) _zero(_on);
    });
    _sendGroup(_gi, parts: true);
  }

  void _react(int mode) {
    setState(() {
      if (mode != 0) _startDriving(_g);
      _g.reacting = mode;
      _stopped = false;
      if (mode == 0 && _g.playing == null) _zero(_on);
    });
    _sendGroup(_gi);
  }

  /// Channels with neither a pattern nor a reaction left go off, as the
  /// board has them.
  void _zero(int mask) {
    for (var c = 0; c < OthersCommand.vibeChannels; c++) {
      if (mask & (1 << c) != 0) _levels[c] = 0;
    }
  }

  /// The channels [mask] move to group [to], from the other: they take on
  /// its pattern and reaction, so each group's channels do what it shows.
  void _moveTo(int to, int mask) {
    final g = _groups[to], from = _groups[1 - to];
    final fromMask = _maskOf(from);
    final moved = mask & fromMask;
    if (moved != 0) from.mask = fromMask & ~moved;
    if (moved == 0) return;
    if (g.playing == null && g.reacting == 0 && (from.playing != null || from.reacting != 0)) _zero(moved);
    // The channels moved take on the group's state, with the rest of it
    final newPattern = g.playing != null && !g.playing!.same(from.playing);
    g.mask = (g.mask ?? 0) | moved;
    _sendGroup(to, parts: newPattern);
  }

  void _setOn(int mask) => setState(() {
        if (_split) _moveTo(_group, mask & ~_on);
        _g.mask = mask;
      });

  void _setSplit(bool on) => setState(() {
        if (on) {
          _groups[0].mask = _maskOf(_groups[0]);
          _groups[1]
            ..mask = 0
            ..playing = null
            ..reacting = 0
            ..speed = _groups[0].speed;
          _group = 0;
        } else {
          _moveTo(0, _maskOf(_groups[1]));
          _groups[0].mask = null;
        }
        _split = on;
      });

  /// Our own toys following along, or not: they start at what's playing
  /// now, and stop when they're let go.
  void _setFollow(bool on) {
    if (!on) comm.runOwn(comm.newCommand(OthersCommand.stopAll()));
    comm.setFollowAlong(on);
    final going = _levels.any((l) => l > 0) || _groups.any((g) => g.playing != null || g.reacting != 0);
    if (on && going) {
      for (var i = 0; i < (_split ? 2 : 1); i++) {
        _sendGroup(i, ownOnly: true);
      }
    }
  }

  void _setSpeed(int percent) {
    setState(() => _g.speed = percent.clamp(25, 300));
    _sendGroup(_gi);
  }

  Widget _chip(String label, bool selected, VoidCallback? onTap) => ChoiceChip(
        label: SizedBox(width: double.infinity, child: Text(label, textAlign: TextAlign.center)),
        labelStyle: Kc.term(16, color: selected ? Kc.pink : Kc.text),
        selected: selected,
        onSelected: onTap == null ? null : (_) => onTap(),
      );

  Widget _grid(int columns, List<Widget> children) => LayoutBuilder(
        builder: (context, box) {
          final w = (box.maxWidth - 8 * (columns - 1)) / columns;
          return Wrap(spacing: 8, runSpacing: 8, children: [for (final c in children) SizedBox(width: w, child: c)]);
        },
      );

  /// A chip for each channel shown, to pick some of them.
  Widget _channelPicker(int mask, ValueChanged<int> onChanged, {required bool enabled}) => Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (var c = 0; c < _shown; c++)
            FilterChip(
              label: Text('V${c + 1}'),
              labelStyle: Kc.term(15, color: mask & (1 << c) != 0 ? Kc.pink : _unmapped(c) ? Kc.dim : Kc.text),
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              selected: mask & (1 << c) != 0,
              onSelected: enabled ? (on) => onChanged(on ? mask | (1 << c) : mask & ~(1 << c)) : null,
            ),
        ],
      );

  /// Whether we know nothing of theirs follows channel [c].
  bool _unmapped(int c) => _theirs != 0 && _theirs & (1 << c) == 0;

  /// Whether moving channel [c] would do nothing: nothing of theirs, nor of
  /// ours following along, is on it.
  bool _unmovable(int c) => _unmapped(c) && _mine & (1 << c) == 0;

  /// The channels ganged: those picked that are shown and can be moved.
  int get _ganged {
    var m = _gangMask & _shownMask;
    for (var c = 0; c < OthersCommand.vibeChannels; c++) {
      if (_unmovable(c)) m &= ~(1 << c);
    }
    return m;
  }

  /// A channel's slider, its name a button to gang it: moving any ganged
  /// slider moves them all, together, in one command.
  Widget _slider(int c, {required bool canSend}) {
    final name = 'V${c + 1}';
    final value = _levels[c];
    // Nothing of theirs follows it: shown greyed out, and not to be moved
    // unless ours, following along, do
    final dim = _unmapped(c);
    final still = _unmovable(c);
    if (still) canSend = false;
    final ganged = !still && _ganged & (1 << c) != 0;
    final mask = ganged ? _ganged : 1 << c;
    final row = Container(
      color: ganged ? Kc.pink.withValues(alpha: 0.08) : null,
      padding: const EdgeInsets.fromLTRB(12, 4, 16, 4),
      child: Row(children: [
        SizedBox(
          width: 72,
          child: FilterChip(
            label: Text(name),
            labelStyle: Kc.term(16, color: ganged ? Kc.pink : Kc.text),
            tooltip: ganged ? 'Ungang $name' : 'Gang $name with the others picked',
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            selected: ganged,
            onSelected: still ? null : (on) => setState(() => _gangMask = on ? _gangMask | (1 << c) : _gangMask & ~(1 << c)),
          ),
        ),
        Expanded(
          child: Slider(
            value: value,
            max: OthersCommand.levelTop.toDouble(),
            divisions: OthersCommand.levelTop,
            label: '${value.round()}',
            semanticFormatterCallback: (v) => '$name${ganged ? ' and those ganged with it' : ''} ${v.round()}',
            onChanged: canSend ? (v) => _level(mask, v, done: false) : null,
            onChangeEnd: canSend ? (v) => _level(mask, v, done: true) : null,
          ),
        ),
        SizedBox(
          width: 32,
          child: Text('${value.round()}', textAlign: TextAlign.end, style: Kc.term(16, color: Kc.pink)),
        ),
      ]),
    );
    return dim ? Opacity(opacity: 0.5, child: row) : row;
  }

  Widget _moreButton() => Align(
        alignment: Alignment.centerLeft,
        child: (_theirs | _mine) >> _usualChannels != 0
            ? const SizedBox.shrink()
            : TextButton(
                onPressed: () => setState(() => _more = !_more),
                child: Text(_more ? 'Fewer channels' : 'More channels (V5, V6)'),
              ),
      );

  List<Widget> _vibe(bool canSend) {
    const small = TextStyle(color: Kc.muted, fontSize: 13);
    return switch (_section) {
      _Section.levels => [
          Explained(
            help: 'Tap channel names to gang them: moving any ganged slider moves them all to the same level, '
                'sent as one command, so they change at the same moment. Tap a name again to take it out.',
            helpPadding: const EdgeInsets.only(bottom: 6),
            builder: (context, info) => Row(children: [
              Expanded(
                child: Text(
                    _ganged == 0 ? 'Tap channel names to gang them' : '${channelNames(_ganged)} move together',
                    style: small),
              ),
              if (_ganged != 0)
                TextButton(onPressed: () => setState(() => _gangMask = 0), child: const Text('Ungang all')),
              info,
            ]),
          ),
          Panel(children: [
            for (var c = 0; c < _shown; c++) _slider(c, canSend: canSend),
          ]),
          _moreButton(),
          Explained(
            help: "Each person chooses which of their toys' outputs follow which channel, so V1 may be a "
                "vibrator for one and a rotator for another. Levels are scaled to each output's own range, and "
                'also set how high Patterns and React go.',
            helpPadding: EdgeInsets.zero,
            builder: (context, info) => Row(children: [
              Expanded(
                child: Text(
                    _theirs == 0
                        ? 'Each toy runs on the channels its owner chose'
                        : _mine & ~_theirs & _shownMask != 0
                            ? 'Their toys follow ${channelNames(_theirs)}; greyed out: nothing of theirs on it, '
                                'only yours'
                            : "Their toys follow ${channelNames(_theirs)}; greyed out: nothing on it, so it can't be moved",
                    style: small),
              ),
              info,
            ]),
          ),
        ],
      _Section.patterns => [
          _onPicker(canSend),
          const SizedBox(height: 12),
          _grid(2, [
            for (final name in builtInPatterns) _patternChip(_Playing.builtIn(name), canSend),
          ]),
          if (_yours.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('YOURS', style: Kc.term(14, color: Kc.muted)),
            const SizedBox(height: 6),
            _grid(2, [for (final e in _yours) _patternChip(_Playing.custom(e.pattern), canSend)]),
          ],
          const SizedBox(height: 12),
          Panel(children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                    tooltip: 'Slower',
                    color: Kc.pink,
                    onPressed: canSend && _g.speed > 25 ? () => _setSpeed(_g.speed - 25) : null,
                    icon: const Icon(Icons.remove)),
                SizedBox(width: 150, child: Text('SPEED ${_g.speed}%', textAlign: TextAlign.center, style: Kc.term(16))),
                IconButton(
                    tooltip: 'Faster',
                    color: Kc.pink,
                    onPressed: canSend && _g.speed < 300 ? () => _setSpeed(_g.speed + 25) : null,
                    icon: const Icon(Icons.add)),
              ],
            ),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            const Expanded(child: Text('Plays in step on the channels picked. Yours are sent along with it', style: small)),
            TextButton.icon(
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => PatternsPage(comm: comm))),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Patterns'),
            ),
          ]),
        ],
      _Section.react => [
          _onPicker(canSend),
          const SizedBox(height: 12),
          _grid(3, [
            for (final (mode, name) in _reactions)
              _chip(name, _g.reacting == mode,
                  canSend && _on != 0 ? () => _react(_g.reacting == mode ? 0 : mode) : null),
          ]),
          const SizedBox(height: 8),
          const Text('The channels picked follow their own voice or movement', style: small),
        ],
    };
  }

  /// Which channels patterns and reactions go on: one group, or two, each
  /// with its own.
  Widget _onPicker(bool canSend) => Panel(children: [
        Explained(
          help: 'Split the channels into two groups, each with its own pattern, speed and reaction: pick a group, '
              'then its channels. A channel is in one group at a time.',
          builder: (context, info) => PanelRow(
            title: 'Two groups',
            trailing: [info, Switch(value: _split, onChanged: _setSplit)],
          ),
        ),
        if (_split)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                for (final (i, name) in const [(0, 'A'), (1, 'B')])
                  ButtonSegment(value: i, label: Text('GROUP $name${_summary(_groups[i])}')),
              ],
              selected: {_group},
              onSelectionChanged: (sel) => setState(() => _group = sel.first),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Text('ON', style: Kc.term(16, color: Kc.muted)),
            const SizedBox(width: 12),
            Expanded(child: _channelPicker(_on, _setOn, enabled: true)),
          ]),
        ),
        _moreButton(),
      ]);

  /// Our own patterns, and the favourites of those sent us.
  List<PatternEntry> get _yours => [
        ...comm.patterns.mine,
        ...comm.patterns.received.where((e) => e.favourite),
      ];

  Widget _patternChip(_Playing p, bool canSend) {
    final on = p.same(_g.playing);
    return _chip(p.name.toUpperCase(), on, canSend && _on != 0 ? () => _play(on ? null : p) : null);
  }

  /// Follow along: our own toys do as theirs are told.
  Widget _followRow() => Explained(
        help: 'Your own toys do what you send, on the channels you mapped them to (Setup → Toys). '
            "Channels the one you're sending to has nothing on can still be moved for yours; "
            'they stay greyed out. Your rules for others make no difference to it.',
        helpPadding: const EdgeInsets.only(bottom: 6),
        builder: (context, info) => Row(children: [
          Checkbox(value: comm.followAlong, onChanged: (v) => _setFollow(v ?? false)),
          Expanded(
            child: GestureDetector(
              onTap: () => _setFollow(!comm.followAlong),
              child: Text('Follow along on my toys (${channelNames(comm.myVibeChannels)})'),
            ),
          ),
          info,
        ]),
      );

  /// A dot on a group's tab while it plays or reacts.
  String _summary(_Group g) => g.playing != null || g.reacting != 0 ? ' ●' : '';

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([comm, comm.patterns, _estim, ?_share, if (_channel) comm.channelStates, if (_own) ...[comm.phoneToys, ?comm.phoneEstim]]),
      builder: (context, _) {
        final reachable = _own || comm.isOnline(widget.target!);
        // A server channel whose commanders don't include us, or that takes no commands: nothing to send
        final ruled = _channel && widget.target!.kind == ConversationKind.server && !comm.mayCommandServerChannel;
        final canSend = reachable && !ruled;
        final caps = _caps;
        const small = TextStyle(color: Kc.muted, fontSize: 13);
        return Scaffold(
          appBar: AppBar(title: const Text('Toys')),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Explained(
                      help: _own
                          ? "These are the toys this phone runs itself, from Setup → Toys and Setup → E-stim. "
                              "A unit isn't needed, and nobody has to allow you."
                          : "Their toys only do it if they allow you. If not, your first command asks them for permission.",
                      helpPadding: const EdgeInsets.only(bottom: 6),
                      builder: (context, info) => SectionHeader(_own ? 'On this phone' : 'To ${widget.target!.audience}', trailing: info),
                    ),
                    if (_inSession)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 4),
                        child: Text('In a HiveSight session: the Guide runs your toys, STOP still stops them', style: small),
                      )
                    else if (_own && _class == _ToyClass.estim && !_boxReady)
                      _boxNotReady()
                    else if (!reachable)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 4),
                        child: Text("They can't be reached just now", style: small),
                      )
                    else if (!canControl(caps, _class == _ToyClass.estim ? Capabilities.estim : Capabilities.vibe))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                            _class == _ToyClass.estim
                                ? "They don't let others control E-stim, or haven't set it up"
                                : "They don't let others control Vibe toys, or have none connected",
                            style: small),
                      ),
                    const SizedBox(height: 6),
                    // The classes of toy: Vibe and E-stim so far
                    SegmentedButton<_ToyClass>(
                      showSelectedIcon: false,
                      segments: [
                        // With a unit connected, the phone's own Vibe toys aren't the ones it runs: Remote → Toys is
                        ButtonSegment(
                            value: _ToyClass.vibe,
                            label: const Text('VIBE'),
                            enabled: !(_own && comm.board.state == BoardState.connected)),
                        ButtonSegment(
                            value: _ToyClass.estim,
                            label: const Text('E-STIM'),
                            enabled: canControl(caps, Capabilities.estim)),
                        const ButtonSegment(value: _ToyClass.machine, label: Text('MACHINE'), enabled: false),
                      ],
                      selected: {_class},
                      onSelectionChanged: (sel) => setState(() => _class = sel.first),
                    ),
                    _turnNote(),
                    _batteries(),
                    if (_class == _ToyClass.vibe && !_own && comm.canFollowAlong) _followRow(),
                  ],
                ),
              ),
              // STOP, for every toy, below the classes
              // After the wearer's STOP, commands are refused until they tap it again: here, when it's their own box
              HasStopButton(
                active: _own,
                child: _own && comm.stopLocked
                    ? StopBar(
                        onPressed: comm.allowCommands,
                        label: 'TAP TO ALLOW',
                        icon: Icons.lock_open_rounded,
                        color: Kc.warn)
                    : StopBar(
                        onPressed: canSend ? _stop : null,
                        label: (_class == _ToyClass.estim ? _estim.stopped : _stopped) ? 'STOPPED' : 'STOP'),
              ),
              if (_class == _ToyClass.vibe)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<_Section>(
                      showSelectedIcon: false,
                      segments: [
                        const ButtonSegment(value: _Section.levels, label: Text('LEVELS')),
                        const ButtonSegment(value: _Section.patterns, label: Text('PATTERNS')),
                        ButtonSegment(value: _Section.react, label: const Text('REACT'), enabled: _theyReact),
                      ],
                      selected: {_theyReact || _section != _Section.react ? _section : _Section.levels},
                      onSelectionChanged: (sel) => setState(() => _section = sel.first),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SafeArea(
                  top: false,
                  child: _class == _ToyClass.estim
                      ? EstimControlTab(
                          sender: _estim,
                          presets: [
                            for (final p in comm.estimLibrary?.presets ?? const <EstimPreset>[])
                              if (p.mk312Mode != null) p
                          ],
                          canSend: canSend &&
                              !_lockedOut(Capabilities.estim) &&
                              (_own ? _boxReady : canControl(caps, Capabilities.estim)))
                      : ListView(
                          padding: const EdgeInsets.all(16), children: _vibe(canSend && !_lockedOut(Capabilities.vibe))),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
