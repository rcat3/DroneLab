/// The Guide's toys in a HiveSight session: one Vessel at a time, by the
/// channels (V1 to V6) their toys (on their unit, or run by their phone) are mapped to, the same Vibe
/// commands HiveMind Control sends (others.h 0x41 set, 0x45 pattern parts,
/// 0x40 stop), and the E-stim ones (0x51 set, 0x50 stop; see below). They go Guide, sender, the Vessel's phone, their unit or the phone's own toys, and
/// are only done as that Vessel's permissions say; what they let us do
/// comes back as [VesselToysInfo]. The unit stops every toy by itself if
/// the Vessel's phone stops keeping up its lease (hivesight_vessel_toys.dart).
library;

import 'dart:async';
import 'dart:convert';

import 'board_protocol.dart';
import 'hivesight_guide.dart';
import 'patterns.dart';

/// Who runs a Vessel's toys.
enum ToyHost { none, unit, phone }

/// What a Vessel's phone says about its E-stim box.
class VesselEstimInfo {
  final bool ready; // the box is connected and calibrated
  final bool allowed; // and we may drive it now
  final String why; // if not: ignored, off, not allowed, no box, calibrating, not calibrated, stopped
  final int battery; // the box's, percent; -1 not known
  const VesselEstimInfo(this.ready, this.allowed, this.why, [this.battery = -1]);

  static VesselEstimInfo? of(Object? j) =>
      j is Map<String, dynamic>
          ? VesselEstimInfo(j['ready'] == true, j['allowed'] == true, j['why'] as String? ?? '',
              (j['battery'] as num?)?.toInt() ?? -1)
          : null;
}

/// One of a Vessel's toys and its battery.
class VesselToyBattery {
  final String name;
  final int channels; // the ones it follows, a bit each
  final int battery; // percent
  const VesselToyBattery(this.name, this.channels, this.battery);

  static VesselToyBattery? of(Object? j) => j is Map<String, dynamic> && j['battery'] is num
      ? VesselToyBattery(j['name'] as String? ?? 'Toy', ((j['channels'] as num?)?.toInt() ?? 0) & OthersCommand.allChannels,
          (j['battery'] as num).toInt())
      : null;
}

/// What a Vessel's phone says about their toys.
class VesselToysInfo {
  final ToyHost host; // their unit if it's connected and new enough, else their phone if it has toys
  final int mapped; // the channels their toys are on, a bit each
  final bool allowed; // they let us
  final String why; // if not: off, not allowed, ignored
  final VesselEstimInfo? estim; // their E-stim box, if their app says (a recording's player doesn't)
  final List<VesselToyBattery> batteries; // of the toys that say
  const VesselToysInfo(this.host, this.mapped, this.allowed, this.why, [this.estim, this.batteries = const []]);

  static VesselToysInfo? of(Object? j) => j is Map<String, dynamic>
      ? VesselToysInfo(
          ToyHost.values.asNameMap()[j['host']] ?? ToyHost.none,
          ((j['mapped'] as num?)?.toInt() ?? 0) & OthersCommand.allChannels,
          j['allowed'] == true,
          j['why'] as String? ?? '',
          VesselEstimInfo.of(j['estim']),
          [for (final b in j['batteries'] as List? ?? const []) ?VesselToyBattery.of(b)],
        )
      : null;

  bool get ready => host != ToyHost.none && allowed && mapped != 0;

  /// Whether their box takes our commands now.
  bool get estimReady => estim?.allowed ?? false;
}

/// A pattern playing: a built-in one by its name, or a custom one.
class ToyPattern {
  final String? builtIn;
  final VibePattern? custom;
  const ToyPattern.builtIn(String this.builtIn) : custom = null;
  const ToyPattern.custom(VibePattern this.custom) : builtIn = null;

  String get name => builtIn ?? custom!.name;
  bool same(ToyPattern? o) => o != null && o.builtIn == builtIn && o.custom?.hashHex == custom?.hashHex;
}

class GuideToys {
  GuideToys(this.g) : send = g.sendToys;
  final HiveSightGuide g;

  /// Where commands go: the Guide's link to the sender (replaced in tests).
  void Function(GuideVessel v, List<int> what) send;

  /// How often a held slider's level is sent, and how long after a stop it's sent again.
  static const _dragEvery = Duration(milliseconds: 300);
  static const _stopAgainAfter = Duration(milliseconds: 1500);

  /// The Vessel being driven (the sender's id for them).
  String? target;
  final List<int> levels = List.filled(OthersCommand.vibeChannels, 0);

  /// The channels the pattern plays on; the others are held at their level.
  int active = OthersCommand.allChannels;
  ToyPattern? playing;
  int speed = 100;

  /// The Vessel's E-stim box: two levels (0 to 100, a share of what its wearer accepts), the preset by its
  /// MK-312 mode number, and the effect (0 to 255). While either level is above zero the set is said again
  /// every [estimRefreshEvery], for the Vessel's phone stops the box if it goes quiet for 6 seconds.
  int estimA = 0, estimB = 0, estimPreset = 0x76, estimEffect = 128;
  Duration estimRefreshEvery = const Duration(seconds: 2);
  Timer? _estimDrag, _estimRefresh;
  bool _estimLater = false;

  final Map<int, Timer> _drag = {};
  final Set<int> _dragLater = {};
  Timer? _partsAgain;

  GuideVessel? get vessel {
    for (final v in g.vessels) {
      if (v.id == target) return v;
    }
    return null;
  }

  VesselToysInfo? get info => vessel?.toys;
  int get mapped => info?.mapped ?? 0;
  bool get ready => info?.ready ?? false;

  /// Whether their box takes our commands now.
  bool get estimReady => info?.estimReady ?? false;

  /// Drive [id], having stopped whoever was.
  void pick(String? id) {
    if (id == target) return;
    stop();
    target = id;
  }

  /// The second stop each Vessel is sent a moment after the first, for one that missed it; it's
  /// dropped if anything's set for them since, or it would stop what was just started.
  final Map<String, Timer> _stopAgain = {};

  void _tx(GuideVessel v, OthersCommand c) {
    if (c.what.isNotEmpty && c.what[0] != OthersCommand.vibeStop && c.what[0] != OthersCommand.estimStop) _stopAgain.remove(v.id)?.cancel();
    send(v, c.what);
  }

  /// Both stops, the toys' and the box's (each stops only its own class on their phone), and both again a moment later.
  void _stopTwice(GuideVessel v) {
    _stopAgain.remove(v.id)?.cancel();
    send(v, OthersCommand.stopAll().what);
    send(v, OthersCommand.stopEstim().what);
    _stopAgain[v.id] = Timer(_stopAgainAfter, () {
      _stopAgain.remove(v.id);
      send(v, OthersCommand.stopAll().what);
      send(v, OthersCommand.stopEstim().what);
    });
  }

  void _sendParts(GuideVessel v, VibePattern p) {
    final def = p.encode();
    for (final part in OthersCommand.patternParts(def, VibePattern.hashOf(def))) {
      _tx(v, part);
    }
  }

  /// Set [channels] (those mapped): each as its level, on the pattern if
  /// it's one of those it plays on, steady otherwise.
  void _send(int channels) {
    final v = vessel;
    if (v == null || !ready) return;
    final mask = channels & mapped;
    if (mask == 0) return;
    final p = playing;
    final patterned = p == null ? 0 : mask & active;
    if (patterned != 0) {
      if (p!.custom != null) _sendParts(v, p.custom!);
      _tx(v, OthersCommand.setVibe(patterned, levels, speed: speed, builtIn: p.builtIn, hash: p.custom?.hash));
    }
    if (mask & ~patterned != 0) _tx(v, OthersCommand.setVibe(mask & ~patterned, levels));
    _keepParts();
  }

  /// A custom pattern's parts again now and then, for a unit that's lost them.
  void _keepParts() {
    _partsAgain?.cancel();
    final p = playing?.custom;
    if (p == null) {
      _partsAgain = null;
      return;
    }
    _partsAgain = Timer.periodic(const Duration(seconds: 30), (_) {
      final v = vessel;
      if (v != null && playing?.custom != null) _sendParts(v, playing!.custom!);
    });
  }

  /// A slider moved: sent now, then at most every [_dragEvery] with the last
  /// value sent last.
  void setLevel(int channel, int level) {
    levels[channel] = level.clamp(0, OthersCommand.levelTop);
    if (_drag.containsKey(channel)) {
      _dragLater.add(channel);
      return;
    }
    _send(1 << channel);
    _drag[channel] = Timer(_dragEvery, () {
      _drag.remove(channel);
      if (_dragLater.remove(channel)) setLevel(channel, levels[channel]);
    });
  }

  /// Play [p] on the channels it's on (or nothing, to hold them steady).
  void play(ToyPattern? p) {
    playing = p;
    if (p != null) _startDriving(active & mapped);
    _send(mapped);
  }

  void setSpeed(int percent) {
    speed = percent.clamp(25, 300);
    if (playing != null) _send(active & mapped);
  }

  void toggleActive(int channel) {
    active ^= 1 << channel;
    if (playing != null) {
      if (active & (1 << channel) != 0) _startDriving(1 << channel);
      _send(1 << channel);
    }
  }

  /// Channels starting a pattern while off go three quarters of the way up,
  /// for it to drive up to.
  void _startDriving(int mask) {
    for (var c = 0; c < OthersCommand.vibeChannels; c++) {
      if (mask & (1 << c) != 0 && levels[c] == 0) levels[c] = (OthersCommand.levelTop * 3 / 4).round();
    }
  }

  /// A level, the preset or the effect changed: sent now, then at most every [_dragEvery] with the last
  /// value sent last. Nothing goes while their box isn't taking commands.
  void setEstim({int? a, int? b, int? preset, int? effect}) {
    if (!estimReady) return;
    estimA = (a ?? estimA).clamp(0, 100);
    estimB = (b ?? estimB).clamp(0, 100);
    estimPreset = (preset ?? estimPreset).clamp(0, 255);
    estimEffect = (effect ?? estimEffect).clamp(0, 255);
    if (_estimDrag != null) {
      _estimLater = true;
      return;
    }
    _sendEstim();
    _estimDrag = Timer(_dragEvery, () {
      _estimDrag = null;
      if (_estimLater) {
        _estimLater = false;
        _sendEstim();
        _estimDrag = Timer(_dragEvery, () => _estimDrag = null);
      }
    });
  }

  void _sendEstim() {
    final v = vessel;
    if (v == null || !estimReady) return;
    _stopAgain.remove(v.id)?.cancel();
    send(v, OthersCommand.setEstim(levelA: estimA, levelB: estimB, preset: estimPreset, effect: estimEffect).what);
    if (estimA == 0 && estimB == 0) {
      _estimRefresh?.cancel();
      _estimRefresh = null;
    } else {
      _estimRefresh ??= Timer.periodic(estimRefreshEvery, (_) {
        if (estimReady) {
          _sendEstim();
        } else {
          _estimLost();
        }
      });
    }
  }

  /// Their box stopped taking commands (the wearer's STOP, a permission, the box going): our levels go to zero
  /// and nothing is said again, so it can't start up by itself if they allow it once more.
  void _estimLost() {
    final was = estimA != 0 || estimB != 0;
    _estimLevelsOff();
    if (was) g.toysChanged();
  }

  /// What the Vessels' phones last said: if the box we're driving isn't taking commands, let go of it.
  void vesselChanged() {
    if (!estimReady && (estimA != 0 || estimB != 0)) _estimLost();
  }

  void _estimLevelsOff() {
    _estimDrag?.cancel();
    _estimDrag = null;
    _estimLater = false;
    _estimRefresh?.cancel();
    _estimRefresh = null;
    estimA = estimB = 0;
  }

  /// Stop every Vessel's toys, not only the one being driven: the top bar's STOP TOYS.
  void stopAll() {
    stop();
    for (final v in g.vessels) {
      if (v.id == target) continue;
      _stopTwice(v);
    }
  }

  /// Stop everything on the Vessel's toys, always, whatever's shown.
  void stop() {
    for (final t in _drag.values) {
      t.cancel();
    }
    _drag.clear();
    _dragLater.clear();
    _partsAgain?.cancel();
    _partsAgain = null;
    _estimLevelsOff();
    levels.fillRange(0, levels.length, 0);
    playing = null;
    final v = vessel;
    if (v == null) return;
    _stopTwice(v);
  }
}

/// The base64 of a command's bytes, as the sender relays it.
String toysWire(List<int> what) => base64Encode(what);
