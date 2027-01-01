/// The e-stim box the phone runs itself (a Coyote 3): found by its address, as
/// it advertises without a name, connected, armed with the wearer's limits, and
/// played by commands (OthersCommand.estimStop and estimSet) through the
/// [EstimEngine]. Nothing is played until the wearer has set their
/// calibration in this session ([calibrate]); [disable] forgets it, so the
/// next enabling asks again.
///
/// Commands reach it whether or not a unit is connected: units know nothing
/// of e-stim.
library;

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:universal_ble/universal_ble.dart';

import '../comm/board_protocol.dart';
import 'coyote_driver.dart';
import 'estim_calibration.dart';
import 'estim_command.dart';
import 'estim_engine.dart';
import 'estim_generator.dart';
import 'virtual_coyote.dart';

/// How a connection to the box is made, for tests to stand in for Bluetooth.
abstract class EstimRadio {
  /// Start looking: [onFound] for each Coyote seen (its id, which is its address where the platform has one),
  /// and for [also], the one used before: the box advertises without a name and its manufacturer id is not
  /// always the same, so a remembered address is the sure way to it.
  Future<void> scan(void Function(String id) onFound, {bool ask = true, String? also});
  Future<void> stopScan();

  /// Connect, and take its notifications to [onData]; [onDropped] says the link's gone. Throws if it can't.
  Future<CoyoteLink> connect(String id, void Function(Uint8List) onData, void Function() onDropped);
  Future<void> disconnect(String id);

  /// The box's battery, percent; null if it won't say.
  Future<int?> battery(String id);
}

class BleEstimRadio implements EstimRadio {
  StreamSubscription<BleDevice>? _scan;
  final _subs = <String, List<StreamSubscription<dynamic>>>{};

  @override
  Future<void> scan(void Function(String id) onFound, {bool ask = true, String? also}) async {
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
      final isCoyote = d.manufacturerDataList.any((m) => m.companyId == coyoteCompanyId) ||
          d.name == coyoteName ||
          d.rawName == coyoteName ||
          (also != null && d.deviceId.toLowerCase() == also.toLowerCase());
      if (isCoyote) onFound(d.deviceId);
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
  Future<CoyoteLink> connect(String id, void Function(Uint8List) onData, void Function() onDropped) async {
    final subs = _subs[id] = [];
    subs.add(UniversalBle.connectionChangeStream(id).listen((c) {
      if (!c.isConnected) onDropped();
    }));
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
    if (!services.any((x) => BleUuidParser.compareStrings(x.uuid, coyoteService))) {
      throw StateError("That isn't a Coyote");
    }
    subs.add(UniversalBle.characteristicValueStream(id, coyoteNotify).listen(onData));
    await UniversalBle.subscribeNotifications(id, coyoteService, coyoteNotify).timeout(const Duration(seconds: 10));
    return _CoyoteBleLink(id);
  }

  @override
  Future<int?> battery(String id) async {
    try {
      final d = await UniversalBle.read(id, coyoteBatteryService, coyoteBattery).timeout(const Duration(seconds: 5));
      return d.isNotEmpty && d.first <= 100 ? d.first : null;
    } catch (e) {
      debugPrint('estim: battery not read: $e');
      return null;
    }
  }

  @override
  Future<void> disconnect(String id) async {
    for (final s in _subs.remove(id) ?? const <StreamSubscription<dynamic>>[]) {
      await s.cancel();
    }
    try {
      await UniversalBle.disconnect(id);
    } catch (_) {}
  }
}

class _CoyoteBleLink implements CoyoteLink {
  _CoyoteBleLink(this.id);
  final String id;

  @override
  bool write(Uint8List data) {
    UniversalBle.write(id, coyoteService, coyoteWrite, data, withoutResponse: true)
        .catchError((Object e) => debugPrint('estim: write failed: $e'));
    return true;
  }
}

enum EstimLink { off, looking, connecting, connected }

/// Goes up when the safety notes (ui/estim_safety_page.dart) change in a way everyone has to read again.
const estimSafetyVersion = 2;

class PhoneEstim extends ChangeNotifier {
  PhoneEstim(this.library, {EstimRadio? radio, int Function()? clock})
      : _radio = radio ?? BleEstimRadio(),
        _clock = clock ?? _wallClock;

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;
  static const tickEvery = Duration(milliseconds: 25);

  final EstimLibrary library;
  final EstimRadio _radio;
  final int Function() _clock;
  EstimEngine? _engine;
  Timer? _timer;
  bool _disposed = false;

  /// Its address as the platform says it, once chosen: connected to again when seen.
  String? remembered;
  void Function(String?)? onRememberedChanged;

  /// The version of the safety notes the wearer has agreed to (0: none), kept by the app. E-stim isn't set up
  /// before the current one ([estimSafetyVersion]) is agreed.
  int safetyVersion = 0;
  void Function(int version)? onSafetyChanged;
  bool get safetyAgreed => safetyVersion >= estimSafetyVersion;
  void agreeToSafety() {
    safetyVersion = estimSafetyVersion;
    onSafetyChanged?.call(safetyVersion);
    notifyListeners();
  }

  /// How the box's pulses feel (the Coyote's balance parameters, 0..255), kept by the app.
  int feelFreq = coyoteFreqBalance, feelWidth = coyoteWidthBalance;
  void Function(int freq, int width)? onFeelChanged;
  CoyoteBox? _coyote;

  /// The box for trying E-stim without one (desktop: Setup → E-stim), connected with [virtualCoyoteId].
  late final VirtualCoyote virtual = VirtualCoyote(clock: _clock);

  /// What the link is to, or was last.
  String? _id;
  bool get isVirtual => _id == virtualCoyoteId;

  /// Change how the pulses feel; goes to the box at once while it's connected.
  void setFeel(int freq, int width) {
    feelFreq = freq.clamp(0, 255);
    feelWidth = width.clamp(0, 255);
    _coyote?.setBalance(feelFreq, feelWidth);
    onFeelChanged?.call(feelFreq, feelWidth);
    notifyListeners();
  }

  EstimLink link = EstimLink.off;
  String? error;

  /// The box's battery, percent, while connected; -1 if not known.
  int battery = -1;
  static const batteryEveryMs = 30000;
  int _batteryAt = 0;

  Future<void> _readBattery() async {
    final id = _id;
    if (id == null) return;
    _batteryAt = _clock();
    final level = isVirtual ? virtual.battery : await _radio.battery(id);
    // Gone, or another box, while it was being read
    if (_disposed || level == null || link != EstimLink.connected || _id != id || level == battery) return;
    battery = level;
    notifyListeners();
  }
  bool _calibrated = false;
  EstimCalibration calA = const EstimCalibration(), calB = const EstimCalibration();
  int rampUpPerSec = 20;

  /// Whether the wearer has set their calibration since E-stim was enabled: until then, nothing plays.
  bool get calibrated => _calibrated;

  /// Connected and calibrated: commands play.
  bool get ready => link == EstimLink.connected && _calibrated && !testing;

  /// What the engine's doing, for the screens and tests.
  EstimEngine? get engine => _engine;

  /// The wearer's calibration, for this session: the maximum is the only safety limit.
  void calibrate(EstimCalibration a, EstimCalibration b, {int? rampUp}) {
    calA = a;
    calB = b;
    if (rampUp != null) rampUpPerSec = rampUp.clamp(1, 200);
    _calibrated = a.isSet || b.isSet;
    final e = _engine;
    if (e != null) {
      e
        ..calibrationA = calA
        ..calibrationB = calB
        ..rampUpPerSec = rampUpPerSec;
      // Limits changed in a connected box: arm again with them
      if (link == EstimLink.connected) e.connected(_clock());
    }
    notifyListeners();
  }

  // ----- Calibrating -----

  /// Whether the wearer's trying strengths to find their threshold and limit: commands don't play meanwhile.
  bool testing = false;

  /// The most a test can reach, in strength steps (0..200), and what it is now.
  int testCeiling = 0, testA = 0, testB = 0;

  /// Begin a test: a steady wave on both channels at strength 0, which [testStrength] raises (at the ramp
  /// limit, and never past [ceiling]). The box is armed with [ceiling] as its soft limit.
  void beginTest({int ceiling = 100}) {
    final e = _engine;
    if (e == null || link != EstimLink.connected) return;
    testing = true;
    _calibrated = false;
    testCeiling = ceiling.clamp(1, 200);
    testA = testB = 0;
    e
      ..calibrationA = EstimCalibration(min: 0, max: testCeiling)
      ..calibrationB = EstimCalibration(min: 0, max: testCeiling)
      ..rampUpPerSec = rampUpPerSec
      ..setPreset('calibrate')
      ..noFade()
      ..setLevels(0, 0)
      ..connected(_clock());
    notifyListeners();
  }

  /// The strengths to try, 0..[testCeiling]: down at once, up at the ramp limit.
  void testStrength(int a, int b) {
    final e = _engine;
    if (!testing || e == null) return;
    testA = a.clamp(0, testCeiling);
    testB = b.clamp(0, testCeiling);
    e.setLevels(testA / testCeiling, testB / testCeiling);
    notifyListeners();
  }

  /// The test is over, with nothing kept (the wearer left, or STOP).
  void cancelTest() {
    if (!testing) return;
    testing = false;
    testA = testB = 0;
    _engine
      ?..stop(_clock())
      ..setPreset(null);
    notifyListeners();
  }

  /// The test is over and these are the wearer's limits: from now on commands play.
  void finishTest(EstimCalibration a, EstimCalibration b, {int? rampUp}) {
    testing = false;
    testA = testB = 0;
    _engine
      ?..stop(_clock())
      ..setPreset(null);
    calibrate(a, b, rampUp: rampUp);
  }

  /// E-stim is turned off or its wearer leaves it: stop, and forget the calibration.
  Future<void> disable() async {
    stopAll();
    _calibrated = false;
    calA = calB = const EstimCalibration();
    await disconnect();
  }

  // ----- Looking, connecting -----

  /// The Coyotes the last look saw, when there were several and none was remembered: the wearer picks one.
  final List<String> seen = [];

  /// How long to go on looking for more once one is seen and none is remembered.
  Duration gather = const Duration(seconds: 4);

  /// Look for the box for [window]. With [remembered] set, connects to it as soon as it is seen. Without, collects
  /// every Coyote for [gather] more: one is connected to, several are left in [seen] for the wearer to pick from
  /// ([connect]).
  Future<void> find({Duration window = const Duration(seconds: 10)}) async {
    if (link != EstimLink.off || _disposed) return;
    error = null;
    seen.clear();
    link = EstimLink.looking;
    notifyListeners();
    final done = Completer<String>();
    try {
      await _radio.scan((id) {
        if (remembered != null) {
          if (!done.isCompleted && remembered!.toLowerCase() == id.toLowerCase()) done.complete(id);
        } else if (!seen.any((x) => x.toLowerCase() == id.toLowerCase())) {
          seen.add(id);
          if (!_disposed) notifyListeners();
        }
      }, also: remembered);
    } catch (e) {
      link = EstimLink.off;
      error = '$e'.replaceFirst('Bad state: ', '');
      notifyListeners();
      return;
    }
    String? id;
    if (remembered != null) {
      try {
        id = await done.future.timeout(window);
      } on TimeoutException {
        id = null;
      }
    } else {
      // Wait for the first, then a little longer for others
      final end = DateTime.now().add(window);
      while (seen.isEmpty && DateTime.now().isBefore(end) && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (seen.isNotEmpty) await Future<void>.delayed(gather);
      if (seen.length == 1) id = seen.first;
    }
    await _radio.stopScan();
    if (id == null) {
      link = EstimLink.off;
      if (seen.length > 1) {
        error = null;   // the list is the answer
      } else {
        error = remembered == null
            ? "Couldn't find the box. Put it in pairing mode (pull both wheels down until the shoulder lights flash "
                'yellow and blue) and look again'
            : "Couldn't find the box you used before. Is it on, and not connected to another app?";
      }
      if (!_disposed) notifyListeners();
      return;
    }
    seen.clear();
    await connect(id);
  }

  Future<void> connect(String id) async {
    if (_disposed) return;
    link = EstimLink.connecting;
    error = null;
    seen.clear();
    // Limits found on the virtual box mean nothing on a real one, nor the other way round
    if (_id != null && isVirtual != (id == virtualCoyoteId)) {
      _calibrated = false;
      calA = calB = const EstimCalibration();
    }
    _id = id;
    battery = -1;
    notifyListeners();
    try {
      final pending = _PendingLink();
      final box = CoyoteBox(pending)
        ..balanceFreq = feelFreq
        ..balanceWidth = feelWidth;
      _coyote = box;
      final engine = EstimEngine(box, library, rampUpPerSec: rampUpPerSec)
        ..calibrationA = calA
        ..calibrationB = calB;
      engine.onTrace = onTrace;
      _engine = engine;
      void onData(Uint8List d) => engine.onData(d, _clock());
      final l = isVirtual
          ? virtual.connect(onData, () => _dropped(id))
          : await _radio.connect(id, onData, () => _dropped(id));
      pending.target = l;
      link = EstimLink.connected;
      if (!isVirtual && remembered != id) {
        remembered = id;
        onRememberedChanged?.call(id);
      }
      engine.connected(_clock());
      _timer ??= Timer.periodic(tickEvery, (_) => _tick());
      unawaited(_readBattery());
    } catch (e) {
      link = EstimLink.off;
      error = '$e'.replaceFirst('Bad state: ', '');
      _engine = null;
      try {
        await _letGo(id);
      } catch (_) {}
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _letGo(String id) async => id == virtualCoyoteId ? virtual.disconnect() : await _radio.disconnect(id);

  void _dropped(String id) {
    if (link == EstimLink.off) return;
    _engine?.disconnected();
    link = EstimLink.off;
    battery = -1;
    error = 'The box disconnected';
    _timer?.cancel();
    _timer = null;
    if (!_disposed) notifyListeners();
  }

  Future<void> disconnect() async {
    final id = _id;
    final had = link != EstimLink.off;
    _engine?.disconnected();
    _timer?.cancel();
    _timer = null;
    link = EstimLink.off;
    battery = -1;
    if (had && id != null) {
      try {
        await _letGo(id);
      } catch (_) {}
    }
    if (!_disposed) notifyListeners();
  }

  /// What the box runs at, every 100 ms (see [EstimEngine.onTrace]), for the unit's Toy Visualizer.
  void Function(int levelA, int periodA, int levelB, int periodB)? onTrace;

  void _tick() {
    final e = _engine;
    if (e == null || _disposed) return;
    e.tick(_clock());
    if (link == EstimLink.connected && _clock() - _batteryAt >= batteryEveryMs) unawaited(_readBattery());
    final now = e.active;
    if (now != _wasActive) {
      _wasActive = now;
      if (now) _played = true;
      notifyListeners();
    }
  }

  bool _wasActive = false;

  /// Something's played since the app started or commands were last allowed: only then does a STOP lock.
  bool _played = false;
  bool _soft = false;

  /// Playing, or about to: a level above 0. The screens show a STOP of their own while this is so.
  bool get active => _engine?.active ?? false;

  /// The wearer pressed a STOP: commands from others don't play until they say so ([allow]).
  bool locked = false;

  // ----- Commands -----

  /// An e-stim command's bytes: a stop, or a set. Whether it was one of ours and played.
  bool apply(Uint8List what) {
    if (what.isEmpty) return false;
    if (what[0] == OthersCommand.estimStop) {
      stopAll();
      return true;
    }
    if (rejects(what)) return false;
    final c = EstimCommand.parse(what);
    final e = _engine;
    if (c == null || e == null || !ready) return false;
    if (c.preset != 0) {
      final id = [for (final p in library.presets) if (p.mk312Mode == c.preset) p.id].firstOrNull;
      if (id == null) return false; // a preset this app doesn't have
      if (e.presetId != id) e.setPreset(id, effect: c.effect);
    }
    e.effect = c.effect;
    e.setLevels(c.levelA, c.levelB);
    if (e.active) {
      _played = true;
      // The first command after an allow comes up from 0: the sender's screen may still show the old levels
      if (_soft) {
        _soft = false;
        e.softStart();
      }
    }
    return true;
  }

  /// Whether [what] is a set that's refused: the wearer stopped and hasn't allowed commands again.
  bool rejects(Uint8List what) => locked && what.isNotEmpty && what[0] == OthersCommand.estimSet;

  /// STOP now: strength 0 and no pulses.
  void stopAll() {
    _engine?.stop(_clock());
  }

  /// The wearer's STOP (on screen, on the unit's button): everything off, and no new command plays until [allow].
  /// Someone else's stop doesn't lock.
  void stopByWearer() {
    // Nothing has played yet: nothing to lock out, and no reason to ask before the first
    if (_played || active) locked = true;
    stopAll();
    notifyListeners();
  }

  /// The wearer allows commands again.
  void allow() {
    if (!locked) return;
    locked = false;
    _played = false;
    _soft = true;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stopAll();
    _timer?.cancel();
    final id = _id;
    if (id != null && link != EstimLink.off) _letGo(id);
    super.dispose();
  }
}

/// The box is made before its link is: writes wait for it.
class _PendingLink implements CoyoteLink {
  CoyoteLink? target;
  @override
  bool write(Uint8List data) => target?.write(data) ?? false;
}
