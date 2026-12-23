/// Pairing a board on Windows. Android pairs by itself when the app first
/// uses what's encrypted, and Linux has its own agent (linux_pairing.dart);
/// Windows doesn't pair on use: the first encrypted read just fails. So the
/// app asks for it, through universal_ble: Windows 11 shows its own pairing
/// dialog, and Windows 10 a small window to type the code the board shows
/// (the board has to be allowing it: Settings, Paired Phones, Pair a phone).
library;

import 'package:flutter/foundation.dart';
import 'package:universal_ble/universal_ble.dart';

class WindowsPairing {
  /// Whether [id] is paired now, waiting for it if it isn't: false if it
  /// didn't come. The board asks for security the moment it's connected, and
  /// Windows answers with its own pairing (a notification to tap, then the
  /// code to type). A second pairing started from here by UniversalBle.pair
  /// only collides with that one, and fails with no code asked for.
  Future<bool> pair(String id, {Duration wait = const Duration(seconds: 90)}) async {
    final end = DateTime.now().add(wait);
    while (true) {
      try {
        if (await UniversalBle.isPaired(id) ?? false) return true;
      } catch (e) {
        debugPrint('pairing: $e');
      }
      if (DateTime.now().isAfter(end)) return false;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }
}
