/// The wearer's devices' batteries, told to the senders watching their toys (0x5D, beside share_messages.dart's
/// state and access). The phone says it itself, whoever arbitrates the toys, and only of the classes a sender may
/// control. Pure logic: the clock is passed in and [BatteryHost.tick] is called now and then.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../comm/board_protocol.dart';
import 'arbiter.dart';
import 'share_messages.dart';

class DeviceBattery {
  final int cls; // Capabilities.vibe or estim
  final int channels; // the Vibe channels it follows, a bit each
  final int battery; // percent
  final String name;
  const DeviceBattery(this.cls, this.name, this.battery, [this.channels = 0]);

  @override
  bool operator ==(Object other) =>
      other is DeviceBattery &&
      other.cls == cls &&
      other.channels == channels &&
      other.battery == battery &&
      other.name == name;

  @override
  int get hashCode => Object.hash(cls, channels, battery, name);
}

/// `[0x5D][how many]`, then each: class, channels, percent, the name's length and the name. An empty list takes
/// back what was said.
class ShareBattery {
  final List<DeviceBattery> devices;
  const ShareBattery(this.devices);

  Uint8List encode({int maxLen = OthersCommand.whatMax - 1}) {
    final out = <int>[OthersCommand.shareBattery, 0];
    for (final d in devices) {
      final name = ShareAccess.cutName(d.name);
      if (out.length + 4 + name.length > maxLen) break;
      out.addAll([d.cls, d.channels, d.battery, name.length, ...name]);
      out[1]++;
    }
    return Uint8List.fromList(out);
  }

  static ShareBattery? parse(Uint8List what) {
    if (what.length < 2 || what[0] != OthersCommand.shareBattery) return null;
    final devices = <DeviceBattery>[];
    var at = 2;
    for (var i = 0; i < what[1]; i++) {
      if (at + 4 > what.length || at + 4 + what[at + 3] > what.length || what[at + 2] > 100) return null;
      final name = utf8.decode(what.sublist(at + 4, at + 4 + what[at + 3]), allowMalformed: true);
      devices.add(DeviceBattery(what[at], name, what[at + 2], what[at + 1]));
      at += 4 + what[at + 3];
    }
    return ShareBattery(devices);
  }
}

class _Watcher {
  final String handle;
  int lastKeepalive;
  Uint8List? sent; // null: nothing told yet
  int sentAt = 0;
  _Watcher(this.handle, this.lastKeepalive);
}

class BatteryHost {
  BatteryHost({required this.send, required this.clock, required this.devices, required this.allowed});

  final void Function(String handle, Uint8List what) send;
  final int Function() clock;

  /// Every device of ours with a battery to tell of.
  final List<DeviceBattery> Function() devices;

  /// Whether the sender with [key] may control [cls] now.
  final bool Function(String key, int cls) allowed;

  /// Said again this often, to a watcher still there, in case it was lost.
  static const sayAgainMs = 60000;

  final Map<String, _Watcher> _watchers = {};

  void onWatch(String key, String handle, ShareWatch w) {
    if (w.have.isEmpty) {
      _watchers.remove(key);
      return;
    }
    final now = clock();
    final wt = _watchers.putIfAbsent(key, () => _Watcher(handle, now))..lastKeepalive = now;
    // A page that has nothing yet (just opened), or it's been a while
    if (w.have.values.any((rev) => rev == 0) || now - wt.sentAt >= sayAgainMs) wt.sent = null;
    tick();
  }

  void tick() {
    final now = clock();
    _watchers.removeWhere((_, w) => now - w.lastKeepalive >= Arbiter.graceMs);
    if (_watchers.isEmpty) return;
    final all = devices();
    for (final e in _watchers.entries) {
      final w = e.value;
      final what = ShareBattery([for (final d in all) if (allowed(e.key, d.cls)) d]).encode();
      // Nothing to say, and nothing said before to take back
      if (w.sent == null && what[1] == 0) continue;
      if (w.sent != null && _same(w.sent!, what)) continue;
      w
        ..sent = what
        ..sentAt = now;
      send(w.handle, what);
    }
  }

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
