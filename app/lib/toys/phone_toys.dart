/// The toys the phone runs itself, over Bluetooth LE, each through the
/// driver for its maker: for someone with no Display unit, or whose unit is
/// away. With a unit connected, its toys are the unit's and nothing here
/// runs (see [ToyHost]); this is core/app/toys.c's job done in the app.
///
/// Commands (others.h, the bytes of a 0x40 stop or 0x41 set) go to the
/// [ToyEngine], which works out each channel's level every [tickEvery]; the
/// toys' outputs follow their channels, and each toy's driver sends what
/// changed.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:universal_ble/universal_ble.dart';

import '../comm/board_protocol.dart';
import 'kiiroo_driver.dart';
import 'lovense_driver.dart';
import 'magic_motion_driver.dart';
import 'toy_driver.dart';
import 'toy_engine.dart';
import 'wevibe_driver.dart';

/// The drivers, by maker.
const toyDrivers = <ToyDriver>[LovenseDriver(), WeVibeDriver(), MagicMotionDriver(), KiirooDriver()];

/// How a connection to a toy is made, for tests to stand in for Bluetooth.
abstract class ToyRadio {
  /// Start looking: [onFound] for each device (its id, advertised name). With
  /// [ask] false it doesn't ask for Bluetooth permission, and throws without it.
  Future<void> scan(void Function(String id, String name) onFound, {bool ask = true});
  Future<void> stopScan();

  /// Connect to [toy] and find its service with [driver]; [onData] gets what
  /// it sends; [onDropped] says the link's gone. Throws if it can't.
  Future<ToyLink> connect(Toy toy, void Function(Uint8List) onData, void Function() onDropped);
  Future<void> disconnect(Toy toy);
}

class BleToyRadio implements ToyRadio {
  StreamSubscription<BleDevice>? _scan;
  final _subs = <String, List<StreamSubscription<dynamic>>>{};

  @override
  Future<void> scan(void Function(String id, String name) onFound, {bool ask = true}) async {
    if (!await UniversalBle.hasPermissions()) {
      if (!ask) throw StateError('Bluetooth permission is needed');
      await UniversalBle.requestPermissions();
      if (!await UniversalBle.hasPermissions()) throw StateError('Bluetooth permission is needed');
    }
    final avail = await UniversalBle.getBluetoothAvailabilityState();
    if (avail != AvailabilityState.poweredOn) {
      throw StateError(avail == AvailabilityState.poweredOff ? 'Bluetooth is off' : 'Bluetooth is not available');
    }
    await _scan?.cancel();
    _scan = UniversalBle.scanStream.listen((d) {
      final name = d.name ?? d.rawName;
      if (name != null && name.isNotEmpty) onFound(d.deviceId, name);
    });
    await UniversalBle.startScan();
  }

  @override
  Future<void> stopScan() async {
    await _scan?.cancel();
    _scan = null;
    try {
      await UniversalBle.stopScan();
    } catch (_) {}
  }

  @override
  Future<ToyLink> connect(Toy toy, void Function(Uint8List) onData, void Function() onDropped) async {
    final id = toy.id;
    final subs = _subs[id] = [];
    subs.add(UniversalBle.connectionChangeStream(id).listen((c) {
      if (!c.isConnected) onDropped();
    }));
    // Linux (BlueZ) connects only while looking, as the board's connect does (BleTransport)
    final linux = defaultTargetPlatform == TargetPlatform.linux;
    var scanned = false;
    if (linux && _scan == null) {
      try {
        await UniversalBle.startScan();
        scanned = true;
      } catch (_) {}
    }
    try {
      await UniversalBle.connect(id, timeout: Duration(seconds: linux ? 30 : 15));
    } finally {
      if (scanned && _scan == null) {
        try {
          await UniversalBle.stopScan();
        } catch (_) {}
      }
    }
    final services = await UniversalBle.discoverServices(id).timeout(const Duration(seconds: 15));
    // BlueZ gives the services it kept from before at once, before they're checked
    final ready = servicesReady;
    if (ready != null && !await ready(id, const Duration(seconds: 15))) throw StateError("Couldn't connect to it");
    BleService? service;
    for (final s in services) {
      if (toy.driver.service(s.uuid)) {
        service = s;
        break;
      }
    }
    if (service == null) throw StateError("It has no service we know how to talk to");
    final chars = toy.driver.characteristics(service.uuid);
    BleCharacteristic? out, notify;
    for (final c in service.characteristics) {
      final canWrite = c.properties.contains(CharacteristicProperty.write) ||
          c.properties.contains(CharacteristicProperty.writeWithoutResponse);
      final canNotify =
          c.properties.contains(CharacteristicProperty.notify) || c.properties.contains(CharacteristicProperty.indicate);
      if (chars != null) {
        if (BleUuidParser.compareStrings(c.uuid, chars.send)) out = c;
        if (chars.receive.isNotEmpty && BleUuidParser.compareStrings(c.uuid, chars.receive)) notify = c;
      } else {
        if (out == null && canWrite) out = c;
        if (notify == null && canNotify) notify = c;
      }
    }
    if (out == null) throw StateError('It has nothing to send commands on');
    if (notify != null) {
      subs.add(UniversalBle.characteristicValueStream(id, notify.uuid).listen(onData));
      try {
        await UniversalBle.subscribeNotifications(id, service.uuid, notify.uuid).timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('toys: no notifications from ${toy.name}: $e');
      }
    }
    final noResponse = !out.properties.contains(CharacteristicProperty.write);
    return _BleLink(id, service.uuid, out.uuid, noResponse);
  }

  @override
  Future<void> disconnect(Toy toy) async {
    for (final s in _subs.remove(toy.id) ?? const <StreamSubscription<dynamic>>[]) {
      await s.cancel();
    }
    try {
      await UniversalBle.disconnect(toy.id);
    } catch (_) {}
    await letGo?.call(toy.id);
  }

  /// Linux's (linux_pairing.dart): wait for BlueZ to have the services, and let go of a link that's
  /// connecting or up, which UniversalBle's disconnect doesn't while a connect is pending.
  Future<bool> Function(String id, Duration timeout)? servicesReady;
  Future<void> Function(String id)? letGo;
}

class _BleLink implements ToyLink {
  _BleLink(this.id, this.service, this.characteristic, this.noResponse);
  final String id, service, characteristic;
  final bool noResponse;
  bool _busy = false;

  @override
  bool send(List<int> data) {
    // One at a time: a command that finds the last still going is skipped,
    // and the driver sends it again with the next poll.
    if (_busy) return false;
    _busy = true;
    UniversalBle.write(id, service, characteristic, Uint8List.fromList(data), withoutResponse: noResponse)
        .catchError((Object e) => debugPrint('toys: write failed: $e'))
        .whenComplete(() => _busy = false);
    return true;
  }
}

class _Slot {
  _Slot(this.toy);
  final Toy toy;
  ToyLink? link;
  ToySession? session;
  int connectedAt = 0;

  /// When it was told to stop before disconnecting, or 0.
  int stopAt = 0;

  /// Being connected to because it was seen after being remembered.
  bool auto = false;

  /// Not before this (ms) is another go made at a remembered toy that didn't connect.
  int retryAt = 0;
}

/// The phone's toys: found, connected, and run by commands.
class PhoneToys extends ChangeNotifier {
  PhoneToys({ToyRadio? radio, ToyEngine? engine, int Function()? clock})
      : _radio = radio ?? BleToyRadio(),
        engine = engine ?? ToyEngine(),
        _clock = clock ?? _wallClock;

  /// For Linux: what BlueZ needs beyond UniversalBle (see BleToyRadio).
  void useBluez({required Future<bool> Function(String, Duration) servicesReady, required Future<void> Function(String) letGo}) {
    final r = _radio;
    if (r is BleToyRadio) {
      r.servicesReady = servicesReady;
      r.letGo = letGo;
    }
  }

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;
  static const maxConnected = 3;
  static const tickEvery = Duration(milliseconds: 50);
  static const stopSettleMs = 200; // time for the stop to go out before disconnecting

  final ToyRadio _radio;
  final ToyEngine engine;
  final int Function() _clock;
  final List<_Slot> _slots = [];
  Timer? _timer;
  bool _scanning = false;
  bool _disposed = false;
  String? error;

  /// Toys connected by hand come back by themselves when they're turned on, as
  /// with their makers' apps: by [Toy.key]. Disconnecting one by hand
  /// forgets it. [onRememberedChanged] keeps them.
  final Set<String> remembered = {};
  void Function(Set<String>)? onRememberedChanged;

  /// Whether remembered toys come back by themselves: a look for them costs some battery.
  bool autoReconnect = true;

  /// Whether a unit's connected: its toys are used, and ours let go so it can have them.
  bool Function() unitUp = () => false;

  /// Whether the Bluetooth radio's free for a look: not while the unit's being found or connected.
  bool Function() radioFree = () => true;

  /// How often a look for remembered toys is made, and how long it lasts.
  static const slowEvery = Duration(seconds: 3);
  static const autoEveryTicks = 5;
  static const autoScanFor = Duration(seconds: 4);
  Timer? _slow;
  int _slowTicks = 0;
  bool _windowing = false;

  /// A toy's channels by its key (12 hex digits): the wearer's mapping, from
  /// the rules. A toy not in it has the usual one: its first output V1, its
  /// second V2, and so on.
  Map<String, List<int>> Function() mapping = () => const {};

  /// Start with the toys remembered from before.
  void loadRemembered(Iterable<String> ids) {
    remembered
      ..clear()
      ..addAll(ids.where((k) => RegExp(r'^[0-9a-f]{12}$').hasMatch(k))); // (not the ids kept before there were keys)
    _startSlow();
  }

  void _remember(String key) {
    if (remembered.add(key)) onRememberedChanged?.call(remembered);
    _startSlow();
  }

  void _forget(String key) {
    if (remembered.remove(key)) onRememberedChanged?.call(remembered);
  }

  /// A toy connected on the unit (by its key, as the unit says it) is ours to
  /// take over once the unit's gone, and one the wearer disconnected there isn't.
  void rememberFromUnit(String key) => _remember(key);
  void forgetFromUnit(String key) => _forget(key);

  void _startSlow() {
    if (remembered.isEmpty || _disposed) return;
    _slow ??= Timer.periodic(slowEvery, (_) => _slowTick());
  }

  void _slowTick() {
    if (_disposed) return;
    if (unitUp()) {
      if (inUse) releaseAll();
      return;
    }
    if (++_slowTicks % autoEveryTicks == 0) autoWindow(autoScanFor);
  }

  /// A unit's here: our toys let go, still remembered, for it to find.
  Future<void> releaseAll() async {
    stopAll();
    for (final s in List.of(_slots)) {
      if (s.toy.state == ToyState.connected || s.toy.state == ToyState.connecting) await _drop(s, ToyState.found);
    }
  }

  bool get _missing => remembered.any(
      (key) => !_slots.any((s) => s.toy.key == key && (s.toy.state == ToyState.connected || s.toy.state == ToyState.connecting)));

  /// Whether a remembered toy isn't there to be had: not seen advertising lately, so it's off, out
  /// of range, or connected to something else (the unit, say).
  bool waiting(Toy t) =>
      remembered.contains(t.key) &&
      (t.state == ToyState.found || t.state == ToyState.lost || t.state == ToyState.failed) &&
      _clock() - t.seenAt > 8000;

  /// Look for remembered toys in a moment, as after the unit hands them over.
  void lookSoon() {
    Future<void>.delayed(const Duration(seconds: 2), () => autoWindow(autoScanFor));
  }

  /// Look for remembered toys for [window], connecting to those that are
  /// turned on; nothing if they're all here, or the radio's wanted.
  Future<void> autoWindow(Duration window) async {
    if (!autoReconnect) return;
    if (_windowing || _scanning || _disposed || unitUp() || !radioFree() || !_missing) {
      if (remembered.isNotEmpty && _missing) {
        debugPrint('toys: no look for remembered toys (windowing $_windowing, scanning $_scanning, unit ${unitUp()}, '
            'radio ${radioFree()})');
      }
      return;
    }
    debugPrint('toys: looking for ${remembered.length} remembered toys');
    _windowing = true;
    try {
      await _radio.scan(_found, ask: false);
    } catch (e) {
      debugPrint('toys: the look failed: $e');
      _windowing = false;
      return;
    }
    await Future<void>.delayed(window);
    if (_windowing && !_scanning) await _radio.stopScan();
    _windowing = false;
  }

  bool get scanning => _scanning;
  List<Toy> get toys => [for (final s in _slots) s.toy];
  List<Toy> get connected => [for (final s in _slots) if (s.toy.state == ToyState.connected) s.toy];

  int get _linked => _slots.where((s) => s.toy.state == ToyState.connecting || s.toy.state == ToyState.connected).length;

  /// The channels (a bit for each) a connected toy's output follows.
  int get channelsMapped {
    var mask = 0;
    for (final t in connected) {
      for (final o in t.outputs) {
        if (o.channel >= 0 && o.channel < ToyEngine.channelCount) mask |= 1 << o.channel;
      }
    }
    return mask;
  }

  /// Whether any toy's connected or on its way.
  bool get inUse => _linked > 0;

  ToyDriver? _driverFor(String name) {
    for (final d in toyDrivers) {
      if (d.claims(name)) return d;
    }
    return null;
  }

  // ----- Looking, connecting -----

  Future<void> startScan() async {
    if (_scanning) return;
    error = null;
    _slots.removeWhere((s) => s.link == null && s.toy.state != ToyState.connecting);
    _scanning = true;
    notifyListeners();
    try {
      await _radio.scan(_found);
    } catch (e) {
      _scanning = false;
      error = '$e'.replaceFirst('Bad state: ', '');
      notifyListeners();
    }
  }

  Future<void> stopScan() async {
    if (!_scanning) return;
    _scanning = false;
    await _radio.stopScan();
    if (!_disposed) notifyListeners();
  }

  void _found(String id, String name) {
    var s = _slots.where((s) => s.toy.id == id).firstOrNull;
    if (s == null) {
      // A look for remembered toys keeps to them
      if (_windowing && !_scanning && !remembered.contains(Toy(id, name, const LovenseDriver()).key)) return;
      final driver = _driverFor(name);
      if (driver == null) return;
      s = _Slot(Toy(id, name, driver));
      _slots.add(s);
      notifyListeners();
    }
    s.toy.seenAt = _clock();
    if (remembered.contains(s.toy.key)) _autoConnect(s);
  }

  /// A remembered toy's been seen: connect.
  Future<void> _autoConnect(_Slot s) async {
    final st = s.toy.state;
    if (!autoReconnect || s.auto || unitUp() || (st != ToyState.found && st != ToyState.failed && st != ToyState.lost)) return;
    if (_linked >= maxConnected || _slots.any((o) => o.toy.state == ToyState.connecting)) return;
    final now = _clock();
    if (now < s.retryAt) return;
    s.retryAt = now + 5000;
    s.auto = true;
    debugPrint('toys: ${s.toy.name} is back: connecting');
    try {
      // Not while looking: connecting's easier without
      if (_windowing && !_scanning) await _radio.stopScan();
      if (s.toy.state == ToyState.found || s.toy.state == ToyState.failed || s.toy.state == ToyState.lost) {
        await _connect(s);
      }
    } finally {
      s.auto = false;
    }
  }

  /// Connect to a found toy, or stop and disconnect a connected one. False if
  /// it can't now: too many connected.
  Future<bool> toggle(Toy toy) async {
    final s = _slots.where((s) => s.toy == toy).firstOrNull;
    if (s == null) return false;
    switch (toy.state) {
      case ToyState.connecting:
        _forget(toy.key);
        await _drop(s, ToyState.found);
        return true;
      case ToyState.connected:
        _forget(toy.key);
        if (s.stopAt == 0) {
          s.session?.stop();
          for (final o in toy.outputs) {
            o.level = 0;
          }
          s.stopAt = _clock() | 1;
        }
        return true;
      case ToyState.found || ToyState.failed || ToyState.lost:
        if (_linked >= maxConnected) return false;
        _remember(toy.key);
        _connect(s);
        return true;
    }
  }

  Future<void> _connect(_Slot s) async {
    final toy = s.toy;
    toy
      ..state = ToyState.connecting
      ..battery = -1
      ..model = toy.name;
    toy.outputs.clear();
    s.stopAt = 0;
    notifyListeners();
    _ensureTimer();
    try {
      ToySession? session;
      final link = await _radio.connect(toy, (d) => session?.onData(d), () => _dropped(s));
      if (toy.state != ToyState.connecting) {
        // Cancelled while it was connecting
        await _radio.disconnect(toy);
        return;
      }
      s.link = link;
      session = s.session = toy.driver.start(toy, link);
      s.connectedAt = _clock();
    } catch (e) {
      debugPrint('toys: ${toy.name} failed: $e');
      if (toy.state == ToyState.connecting) {
        toy.state = ToyState.failed;
        s.link = null;
        s.session = null;
        await _radio.disconnect(toy);
        if (!_disposed) notifyListeners();
      }
    }
  }

  void _dropped(_Slot s) {
    if (s.toy.state == ToyState.connected || s.toy.state == ToyState.connecting) {
      debugPrint('toys: ${s.toy.name} dropped');
      s.link = null;
      s.session = null;
      s.stopAt = 0;
      s.toy.state = ToyState.lost;
      for (final o in s.toy.outputs) {
        o.level = 0;
      }
      // Let go of the dead link (Android keeps its connection object till it's closed, and
      // a new connection to the same toy can fail while it's there)
      _radio.disconnect(s.toy);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _drop(_Slot s, ToyState to) async {
    s.link = null;
    s.session = null;
    s.stopAt = 0;
    s.toy.state = to;
    for (final o in s.toy.outputs) {
      o.level = 0;
    }
    await _radio.disconnect(s.toy);
    if (!_disposed) notifyListeners();
  }

  // ----- Commands -----

  /// A Vibe command's bytes (0x40 stop, 0x41 set). Whether it was one.
  bool apply(Uint8List what) {
    if (rejects(what)) return false;
    final ok = engine.apply(what);
    if (ok) {
      _ensureTimer();
      if (what[0] == OthersCommand.vibeSet && engine.active) {
        _played = true;
        // The first command after an allow comes up from 0: the sender's screen may still show the old levels
        if (_soft) {
          _soft = false;
          engine.softStart();
        }
      }
    }
    return ok;
  }

  /// The wearer pressed a STOP: commands from others don't play until they say so ([allow]).
  bool locked = false;
  bool _wasActive = false;

  /// Something's played since the app started or commands were last allowed: only then does a STOP lock.
  bool _played = false;
  bool _soft = false;

  /// Whether [what] is a set that's refused: the wearer stopped and hasn't allowed commands again.
  bool rejects(Uint8List what) => locked && what.isNotEmpty && what[0] == OthersCommand.vibeSet;

  /// Playing, or about to be.
  bool get active => engine.active;

  /// The wearer's STOP: everything off, and no new command plays until [allow]. Someone else's stop doesn't lock.
  void stopByWearer() {
    if (_played || active) locked = true;
    stopAll();
    if (!_disposed) notifyListeners();
  }

  /// The wearer allows commands again.
  void allow() {
    if (!locked) return;
    locked = false;
    _played = false;
    _soft = true;
    if (!_disposed) notifyListeners();
  }

  /// Everything stops, at once: the channels, and the toys themselves.
  void stopAll() {
    engine.stopAll();
    for (final s in _slots) {
      if (s.toy.state == ToyState.connected) {
        s.session?.stop();
        for (final o in s.toy.outputs) {
          o.level = 0;
        }
      }
    }
  }

  // ----- Running it -----

  void _ensureTimer() {
    _timer ??= Timer.periodic(tickEvery, (_) => tick());
  }

  /// One round: the channels advance, and each toy follows them.
  void tick([int? now]) {
    final t = now ?? _clock();
    engine.tick(t);
    var changed = false;
    // Starting or stopping tells the floating STOP
    final on = active;
    if (on != _wasActive) {
      _wasActive = on;
      if (on) _played = true;
      changed = true;
    }
    for (final s in _slots) {
      changed |= _pollToy(s, t);
    }
    if (changed && !_disposed) notifyListeners();
    if (!_scanning && _slots.every((s) => s.toy.state != ToyState.connected && s.toy.state != ToyState.connecting)) {
      _timer?.cancel();
      _timer = null;
    }
  }

  bool _pollToy(_Slot s, int now) {
    final toy = s.toy;
    switch (toy.state) {
      case ToyState.connecting:
        final session = s.session;
        if (session == null || !session.identify(now)) return false;
        if (toy.outputs.length > 4) toy.outputs.removeRange(4, toy.outputs.length);
        _applyMap(toy);
        toy.state = ToyState.connected;
        return true;
      case ToyState.connected:
        if (s.stopAt != 0) {
          // Its zeros go out again if one was refused, till it lets go
          s.session?.poll(now);
          if (now - s.stopAt >= stopSettleMs) {
            _drop(s, ToyState.found);
          }
          return false;
        }
        final before = (toy.battery, [for (final o in toy.outputs) o.level].join(','));
        engine.setOutputs(toy);
        s.session?.poll(now);
        return before != (toy.battery, [for (final o in toy.outputs) o.level].join(','));
      default:
        return false;
    }
  }

  /// A toy's outputs take on its mapping, or the usual one.
  void _applyMap(Toy toy) {
    final m = mapping()[toy.key];
    for (var i = 0; i < toy.outputs.length; i++) {
      final c = m != null && i < m.length ? m[i] : (i < ToyEngine.channelCount ? i : -1);
      toy.outputs[i].channel = c >= 0 && c < ToyEngine.channelCount ? c : -1;
    }
  }

  /// The wearer's mapping changed: connected toys take it at once.
  void remap() {
    for (final t in connected) {
      _applyMap(t);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stopAll();
    _timer?.cancel();
    _slow?.cancel();
    for (final s in _slots) {
      if (s.link != null) _radio.disconnect(s.toy);
    }
    super.dispose();
  }
}

/// The Vibe commands that are ours to run: a stop or a set.
bool isVibeCommand(Uint8List what) =>
    what.isNotEmpty && (what[0] == OthersCommand.vibeStop || what[0] == OthersCommand.vibeSet);
