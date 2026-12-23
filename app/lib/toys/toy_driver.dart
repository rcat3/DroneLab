/// What the phone's toy host needs from the driver for a maker's toys, as
/// core/app/toy_driver.h has it for the unit: which of the Bluetooth devices
/// found are theirs, how to find out which model one is (its outputs), and
/// how to send it its outputs' levels. The host finds and connects to them,
/// keeps the levels, and stops and disconnects them; a driver only speaks
/// their language.
///
/// Everything is called from the host's tick, so a driver needs no timers.
library;

import 'dart:typed_data';

/// What an output does.
enum OutputKind {
  vibrate('Vibrate'),
  rotate('Rotate'),
  air('Air'),
  oscillate('Thrust');

  const OutputKind(this.label);
  final String label;
}

class ToyOutput {
  ToyOutput(this.kind, this.max);
  final OutputKind kind;

  /// Its levels run from 0 to this.
  final int max;

  /// What it's running at now.
  int level = 0;

  /// The channel it follows (0 for V1), or -1 for none.
  int channel = -1;
}

enum ToyState { found, connecting, connected, failed, lost }

/// A toy, as the host and its drivers see it.
class Toy {
  Toy(this.id, this.name, this.driver);

  /// Its Bluetooth id, whatever the platform calls it.
  final String id;

  /// What it advertises, e.g. "LVS-Edge".
  final String name;
  final ToyDriver driver;
  ToyState state = ToyState.found;

  /// e.g. "Edge", once known; the advertised name before.
  late String model = name;
  int battery = -1;

  /// When it was last seen advertising (ms), or 0.
  int seenAt = 0;
  final List<ToyOutput> outputs = [];

  String get maker => driver.maker;

  /// Its key: 12 hex digits, as the rules keep them and the unit says them, so what's set for a toy
  /// holds whichever of them runs it. The unit has a Bluetooth address's bytes the low one first;
  /// where there's no address (an iPhone's UUID), the last 12 digits of the id.
  String get key {
    final mac = RegExp(r'^([0-9a-fA-F]{2}):([0-9a-fA-F]{2}):([0-9a-fA-F]{2}):([0-9a-fA-F]{2}):([0-9a-fA-F]{2}):([0-9a-fA-F]{2})$')
        .firstMatch(id);
    if (mac != null) return [for (var i = 6; i >= 1; i--) mac.group(i)!].join().toLowerCase();
    final hex = id.replaceAll(RegExp(r'[^0-9a-fA-F]'), '').toLowerCase();
    return hex.length <= 12 ? hex.padLeft(12, '0') : hex.substring(hex.length - 12);
  }
}

/// The way to a connected toy.
abstract class ToyLink {
  /// Writes to its command characteristic. Whether it could be sent.
  bool send(List<int> data);
}

/// A connected toy's conversation with its driver.
abstract class ToySession {
  /// Called each tick until it returns true: ask which model it is, and fill
  /// in [Toy.model] and [Toy.outputs].
  bool identify(int nowMs);

  /// Connected and known: send the outputs' levels that have changed, as
  /// fast as it takes them.
  void poll(int nowMs);

  /// Set every output to 0 straight away, ahead of disconnecting.
  void stop();

  /// What it sent us.
  void onData(Uint8List data);
}

abstract class ToyDriver {
  const ToyDriver();

  String get maker;

  /// Whether a device found by its advertised name is one of theirs.
  bool claims(String name);

  /// Whether a GATT service (a UUID as 36 characters) is the one to talk to
  /// it on.
  bool service(String uuid);

  /// Which of the service's characteristics to send on and receive on, for
  /// a service with more than the two: null for the first that can be
  /// written to and the first that notifies.
  ({String send, String receive})? characteristics(String service) => null;

  ToySession start(Toy toy, ToyLink link);
}

/// Whether an advertised name is one of a maker's, as the Buttplug project's
/// device configuration lists them: the whole name, or with a '*' at the end
/// of the pattern, just how it starts.
bool toyNameMatches(String name, String pattern) =>
    pattern.endsWith('*') ? name.startsWith(pattern.substring(0, pattern.length - 1)) : name == pattern;

/// A UUID's 16 bytes, from its 36 characters (or 4 or 8 for a short one).
Uint8List uuidBytes(String uuid) {
  var hex = uuid.replaceAll('-', '').toLowerCase();
  if (hex.length == 4) hex = '0000${hex}00001000800000805f9b34fb';
  if (hex.length == 8) hex = '${hex}00001000800000805f9b34fb';
  final out = Uint8List(16);
  if (hex.length != 32) return out;
  for (var i = 0; i < 16; i++) {
    out[i] = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16) ?? 0;
  }
  return out;
}
