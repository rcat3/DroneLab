import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme.dart';

/// HiveSight's settings on this phone (as a Vessel).
abstract final class HiveSightSettings {
  static const _delayKey = 'hiveSightStartDelay';

  /// How long a recording waits, with a countdown, before it starts playing (seconds).
  static const defaultStartDelay = 60;
  static const startDelays = [0, 15, 30, 60, 120, 300];

  static Future<int> startDelay() async =>
      (await SharedPreferences.getInstance()).getInt(_delayKey) ?? defaultStartDelay;

  static Future<void> setStartDelay(int seconds) async =>
      (await SharedPreferences.getInstance()).setInt(_delayKey, seconds);

  static String delayLabel(int s) => s == 0 ? 'No wait' : s < 60 ? '$s seconds' : s == 60 ? '1 minute' : '${s ~/ 60} minutes';
}

class HiveSightSettingsPage extends StatefulWidget {
  const HiveSightSettingsPage({super.key});

  @override
  State<HiveSightSettingsPage> createState() => _HiveSightSettingsPageState();
}

class _HiveSightSettingsPageState extends State<HiveSightSettingsPage> {
  int? _delay;

  @override
  void initState() {
    super.initState();
    HiveSightSettings.startDelay().then((v) => mounted ? setState(() => _delay = v) : null);
  }

  @override
  Widget build(BuildContext context) {
    final delay = _delay;
    return Scaffold(
      appBar: AppBar(title: const Text('HiveSight settings')),
      body: delay == null
          ? const SizedBox.shrink()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('Wait before a recording starts', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                const Text(
                  'Time to put the phone in the headset, put the headset on and settle. The view shows what is about to '
                  'play with a countdown; when it ends the text fades and the recording begins a few seconds later.',
                  style: TextStyle(color: Kc.muted),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in HiveSightSettings.startDelays)
                      ChoiceChip(
                        label: Text(HiveSightSettings.delayLabel(s)),
                        selected: s == delay,
                        onSelected: (_) {
                          setState(() => _delay = s);
                          HiveSightSettings.setStartDelay(s);
                        },
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}
