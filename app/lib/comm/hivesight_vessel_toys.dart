/// The Vessel's side of a Guide's toys in a HiveSight session: the Guide's
/// commands (the bytes of an others.h Vibe command, relayed by the sender)
/// go to our unit as our own, or, with no unit, to the toys the phone runs
/// itself (toys/phone_toys.dart), but only as the Vibe class's permissions
/// and the HiveSight "Ignore toys" option say: Vibe not off, the Guide
/// allowed there by their key, and toys not ignored.
///
/// Toys must never outlast the session. With a unit, it holds a lease on them
/// (comm message 0x1E): kept up from here every couple of seconds while
/// the Guide has anything playing, and if it lapses, the unit stops every
/// toy itself, whether the app, the phone or the Bluetooth link is what's
/// gone. The phone's own toys have no such lease: if the app dies, its
/// toys' links drop, and what they do then is up to each toy. Leaving, being
/// removed, the session ending and the link to the Guide dropping all stop
/// them at once as well (hivesight/HiveSightActivity.kt).
///
/// E-stim (0x50 stop, 0x51 set) is only taken in a live session ([estim]), under
/// the E-stim class's rules: not off, the Guide on the wearer's list by key, the
/// box connected and calibrated, and no STOP of the wearer's standing. It goes
/// straight to the box (PhoneEstim.apply), so the wearer's calibration, maximum
/// and ramp limit hold, and it has a lease of its own here: the Guide says again
/// what it's set every couple of seconds while anything's above zero, and the
/// box is stopped if that goes quiet for [estimLeaseSeconds].
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../toys/estim_command.dart';
import '../toys/phone_estim.dart';
import 'board_link.dart';
import 'board_protocol.dart';
import 'comm_controller.dart';
import 'hivesight_toys.dart' show ToyHost;
import 'rules.dart';

class VesselToys {
  VesselToys(this.comm, this.guideKey, this._channel,
      {this.estim = false, this.estimLease = const Duration(seconds: estimLeaseSeconds)}) {
    comm.addListener(_report);
    comm.phoneToys.addListener(_report);
    _estimBox = comm.phoneEstim?..addListener(_report);
    _report();
  }

  /// Whether the Guide may drive the E-stim box: a live session, not a recording.
  final bool estim;
  final Duration estimLease;
  PhoneEstim? _estimBox;

  final CommController comm;
  final String guideKey; // the Guide's identity key, hex
  final MethodChannel _channel;

  /// How long the unit waits for the lease to be kept up, and how often it is.
  static const leaseSeconds = 6;
  static const refreshEvery = Duration(seconds: 2);
  static const estimLeaseSeconds = 6;

  Timer? _lease;
  Timer? _estimTimer;
  bool _estimPlaying = false;
  bool _disposed = false;
  String? _lastReport;

  /// Whether the unit's here and new enough to hold a lease.
  bool get hasUnit => comm.board.state == BoardState.connected && (comm.board.status?.version ?? 0) >= commVersionLease;

  /// Who runs the toys: the unit when it's here and new enough, else the
  /// phone's own, if it has any connected.
  ToyHost get host => hasUnit
      ? ToyHost.unit
      : comm.phoneToys.connected.isNotEmpty
          ? ToyHost.phone
          : ToyHost.none;

  bool _phonePlaying = false;

  /// Whether the Guide's toys play now: running a command.
  bool get playing => _lease != null || _phonePlaying;

  /// Whether the Guide may use our toys, and if not, why.
  (bool, String) get permission {
    final r = comm.permissions.rules;
    if (r.rule(RuleClass.hiveSight).ignore & ignoreToys != 0) return (false, 'ignored');
    if (r.policy(RuleClass.vibe) == Policy.off) return (false, 'off');
    if (!r.allows(guideKey, RuleClass.vibe)) return (false, 'not allowed');
    return (true, '');
  }

  /// Whether the Guide may drive our E-stim box now, and if not, why: ignored, off, not allowed, no box,
  /// calibrating, not calibrated, or stopped (the wearer's STOP, until they allow it again).
  (bool, String) get estimPermission {
    final r = comm.permissions.rules;
    if (r.rule(RuleClass.hiveSight).ignore & ignoreToys != 0) return (false, 'ignored');
    if (r.policy(RuleClass.estim) == Policy.off) return (false, 'off');
    if (!r.allows(guideKey, RuleClass.estim)) return (false, 'not allowed');
    final e = comm.phoneEstim;
    if (e == null || e.link != EstimLink.connected) return (false, 'no box');
    if (e.testing) return (false, 'calibrating');
    if (!e.ready) return (false, 'not calibrated');
    if (e.locked) return (false, 'stopped');
    return (true, '');
  }

  /// What the Guide sees: our unit's channels, and whether it may use them.
  void _report() {
    if (_disposed) return;
    final (ok, why) = permission;
    final host = this.host;
    if (playing && (!ok || host == ToyHost.none)) _stopToys();
    final (eok, ewhy) = estim ? estimPermission : (false, 'off');
    if (_estimPlaying && !eok) _stopEstim();
    final json = jsonEncode({
      'host': host.name,
      'mapped': switch (host) {
        ToyHost.unit => comm.myVibeChannels,
        ToyHost.phone => comm.phoneToys.channelsMapped,
        ToyHost.none => 0,
      },
      'allowed': ok,
      'why': why,
      if (estim) 'estim': {'ready': comm.phoneEstim?.ready ?? false, 'allowed': eok, 'why': ewhy},
    });
    if (json == _lastReport) return;
    _lastReport = json;
    _channel.invokeMethod<void>('toysState', json).catchError((_) {});
  }

  /// A command from the Guide, as base64.
  void onCommand(String b64) {
    if (_disposed) return;
    final Uint8List what;
    try {
      what = base64Decode(b64);
    } catch (_) {
      return;
    }
    if (what.isEmpty || what.length > OthersCommand.whatMax) return;
    switch (what[0]) {
      case OthersCommand.vibeStop || OthersCommand.estimStop:
        // One STOP stops every class, always, whatever's allowed
        _stopToys();
        comm.phoneEstim?.stopAll();
        _stopEstim();
      case OthersCommand.estimSet:
        _estimSet(what);
      case OthersCommand.vibeSet || OthersCommand.vibePart:
        if (!permission.$1) return;
        switch (host) {
          case ToyHost.unit:
            comm.board.send(commandOwn(what));
            if (what[0] == OthersCommand.vibeSet) _keepLease();
          case ToyHost.phone:
            if (what[0] == OthersCommand.vibePart) {
              // A custom pattern's part: kept once it's all here, for the sets that play it
              comm.patterns.heardPart(Uint8List.sublistView(what, 1), guideKey);
            } else if (comm.phoneToys.apply(what)) {
              _phonePlaying = true;
            }
          case ToyHost.none:
            return;
        }
    }
  }

  /// A set for the box: played through PhoneEstim, which clamps it to the wearer's limits. Kept going by the
  /// Guide saying it again: a lease of [estimLease] from each set with a level above zero.
  void _estimSet(Uint8List what) {
    if (!estim || !estimPermission.$1) return;
    final box = comm.phoneEstim;
    if (box == null || !box.apply(what)) return;
    final c = EstimCommand.parse(what);
    final on = c != null && (c.levelA > 0 || c.levelB > 0);
    _estimTimer?.cancel();
    _estimTimer = null;
    _estimPlaying = on;
    if (on) _estimTimer = Timer(estimLease, _stopEstim);
  }

  /// The box stops, if it's the Guide that has it playing (not the wearer's own preset).
  void _stopEstim() {
    _estimTimer?.cancel();
    _estimTimer = null;
    if (!_estimPlaying) return;
    _estimPlaying = false;
    comm.phoneEstim?.stopAll();
  }

  void _keepLease() {
    if (_lease != null) return;
    comm.board.send(toyLeaseMessage(leaseSeconds));
    _lease = Timer.periodic(refreshEvery, (_) => comm.board.send(toyLeaseMessage(leaseSeconds)));
  }

  /// Everything the Guide has playing stops, toys and box: the view closing, the Guide going, the link dropping.
  void stop() {
    _stopToys();
    _stopEstim();
  }

  /// The Vibe toys the Guide has playing stop, on the unit, and the lease ends.
  void _stopToys() {
    if (_phonePlaying) {
      _phonePlaying = false;
      comm.phoneToys.stopAll();
    }
    if (_lease == null) return;
    _lease!.cancel();
    _lease = null;
    comm.board.send(commandOwn([OthersCommand.vibeStop]));
    comm.board.send(toyLeaseMessage(0));
  }

  void dispose() {
    if (_disposed) return;
    stop();
    _disposed = true;
    comm.removeListener(_report);
    comm.phoneToys.removeListener(_report);
    _estimBox?.removeListener(_report);
  }
}
