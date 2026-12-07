/// The Vessel view's power saving experiments (Setup > Developer options). The view is native
/// (HiveSightActivity.kt, PowerOptions.kt) and reads these from the saved settings as it opens;
/// the defaults are how it has always worked.
library;

import 'package:shared_preferences/shared_preferences.dart';

class HiveSightPower {
  /// The screen's refresh rate: highest, 60 or 30 (the nearest mode the screen has).
  final String refresh;

  /// About 10 draws a second while nothing on the screen moves.
  final bool slowWhenStill;

  /// Android's sustained performance mode.
  final bool sustained;

  /// How often the head sensor reports: fastest, 100 or 50 Hz.
  final String head;

  /// The live stream's video decoder: realtime or relaxed.
  final String decoder;

  /// The Wi-Fi lock held while the view is in front: low-latency, high-perf or none.
  final String wifi;

  const HiveSightPower({
    this.refresh = 'highest',
    this.slowWhenStill = false,
    this.sustained = true,
    this.head = 'fastest',
    this.decoder = 'realtime',
    this.wifi = 'low-latency',
  });

  HiveSightPower copyWith({
    String? refresh,
    bool? slowWhenStill,
    bool? sustained,
    String? head,
    String? decoder,
    String? wifi,
  }) =>
      HiveSightPower(
        refresh: refresh ?? this.refresh,
        slowWhenStill: slowWhenStill ?? this.slowWhenStill,
        sustained: sustained ?? this.sustained,
        head: head ?? this.head,
        decoder: decoder ?? this.decoder,
        wifi: wifi ?? this.wifi,
      );

  // The keys are read by PowerOptions.read in Kotlin, with the "flutter." prefix.
  factory HiveSightPower.load(SharedPreferences p) => HiveSightPower(
        refresh: p.getString('powerHsRefresh') ?? 'highest',
        slowWhenStill: p.getBool('powerHsStill') ?? false,
        sustained: p.getBool('powerHsSustained') ?? true,
        head: p.getString('powerHsHead') ?? 'fastest',
        decoder: p.getString('powerHsDecoder') ?? 'realtime',
        wifi: p.getString('powerHsWifi') ?? 'low-latency',
      );

  Future<void> save(SharedPreferences p) async {
    await p.setString('powerHsRefresh', refresh);
    await p.setBool('powerHsStill', slowWhenStill);
    await p.setBool('powerHsSustained', sustained);
    await p.setString('powerHsHead', head);
    await p.setString('powerHsDecoder', decoder);
    await p.setString('powerHsWifi', wifi);
  }
}
