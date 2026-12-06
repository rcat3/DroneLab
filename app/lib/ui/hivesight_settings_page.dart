import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme.dart';

/// HiveSight's settings on this phone (as a Vessel).
abstract final class HiveSightSettings {
  static const _delayKey = 'hiveSightStartDelay';

  /// How long a recording waits, with a countdown, before it starts playing (seconds).
  static const defaultStartDelay = 30;
  static const startDelays = [0, 15, 30, 60, 120, 300];

  static Future<int> startDelay() async =>
      (await SharedPreferences.getInstance()).getInt(_delayKey) ??
      defaultStartDelay;

  static Future<void> setStartDelay(int seconds) async =>
      (await SharedPreferences.getInstance()).setInt(_delayKey, seconds);

  static const _loopKey = 'hiveSightLoop';
  static const _loopGapKey = 'hiveSightLoopGap';

  /// What to do when a recording that stops at its end gets there: wait ("Stop and wait", as it always has),
  /// or begin again after [loopGap] seconds. A recording its author made to loop starts again at once, with
  /// no gap, whatever this says.
  /// The view's transport controls change this too (in the same file, from Kotlin), so it is read afresh.
  static Future<SharedPreferences> _fresh() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    return p;
  }

  static Future<bool> loopAtEnd() async => (await _fresh()).getBool(_loopKey) ?? false;

  static Future<void> setLoopAtEnd(bool on) async => (await SharedPreferences.getInstance()).setBool(_loopKey, on);

  static const defaultLoopGap = 5;
  static const loopGaps = [2, 5, 10, 20, 30, 60];

  static Future<int> loopGap() async => (await _fresh()).getInt(_loopGapKey) ?? defaultLoopGap;

  static Future<void> setLoopGap(int seconds) async =>
      (await SharedPreferences.getInstance()).setInt(_loopGapKey, seconds);

  static String delayLabel(int s) => s == 0
      ? 'No wait'
      : s < 60
      ? '$s seconds'
      : s == 60
      ? '1 minute'
      : '${s ~/ 60} minutes';
}

class HiveSightSettingsPage extends StatefulWidget {
  const HiveSightSettingsPage({super.key});

  @override
  State<HiveSightSettingsPage> createState() => _HiveSightSettingsPageState();
}

class _HiveSightSettingsPageState extends State<HiveSightSettingsPage> {
  int? _delay;
  bool _loop = false;
  int _gap = HiveSightSettings.defaultLoopGap;

  @override
  void initState() {
    super.initState();
    HiveSightSettings.loopAtEnd().then((v) => mounted ? setState(() => _loop = v) : null);
    HiveSightSettings.loopGap().then((v) => mounted ? setState(() => _gap = v) : null);
    HiveSightSettings.startDelay().then(
      (v) => mounted ? setState(() => _delay = v) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final delay = _delay;
    // The stop nearest what's kept
    final at = delay == null
        ? 0
        : HiveSightSettings.startDelays.indexOf(
            HiveSightSettings.startDelays.reduce(
              (a, b) => (a - delay).abs() <= (b - delay).abs() ? a : b,
            ),
          );
    return Scaffold(
      appBar: AppBar(title: const Text('HiveSight settings')),
      body: delay == null
          ? const SizedBox.shrink()
          : ListView(
              // Clear of the system navigation buttons at the bottom
              padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
              children: [
                const Text(
                  'Wait before a recording starts',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Time to put the phone in the headset, put the headset on and settle. The view shows what is about to '
                  'play with a countdown; when it ends the text fades and the recording begins a few seconds later.',
                  style: TextStyle(color: Kc.muted),
                ),
                const SizedBox(height: 12),
                const SizedBox(height: 16),
                Center(
                  child: Text(
                    HiveSightSettings.delayLabel(
                      HiveSightSettings.startDelays[at],
                    ),
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      color: Kc.pink,
                    ),
                  ),
                ),
                // A bar with a stop for each choice
                Slider(
                  value: at.toDouble(),
                  min: 0,
                  max: (HiveSightSettings.startDelays.length - 1).toDouble(),
                  divisions: HiveSightSettings.startDelays.length - 1,
                  label: HiveSightSettings.delayLabel(
                    HiveSightSettings.startDelays[at],
                  ),
                  onChanged: (v) => setState(
                    () => _delay = HiveSightSettings.startDelays[v.round()],
                  ),
                  onChangeEnd: (v) => HiveSightSettings.setStartDelay(
                    HiveSightSettings.startDelays[v.round()],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: const [
                      Text(
                        'No wait',
                        style: TextStyle(color: Kc.muted, fontSize: 12),
                      ),
                      Text(
                        '5 minutes',
                        style: TextStyle(color: Kc.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 28),
                const Text(
                  'When a recording ends',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                const Text(
                  'For recordings that stop at their end. One its author made to loop starts again at once, with no gap, '
                  'whatever this says.',
                  style: TextStyle(color: Kc.muted),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<bool>(
                  initialValue: _loop,
                  decoration: const InputDecoration(labelText: 'At the end'),
                  items: const [
                    DropdownMenuItem(value: false, child: Text('Stop and wait')),
                    DropdownMenuItem(value: true, child: Text('Loop')),
                  ],
                  onChanged: (v) {
                    setState(() => _loop = v ?? _loop);
                    HiveSightSettings.setLoopAtEnd(_loop);
                  },
                ),
                if (_loop) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    initialValue: HiveSightSettings.loopGaps.contains(_gap) ? _gap : HiveSightSettings.defaultLoopGap,
                    decoration: const InputDecoration(
                      labelText: 'Gap before it starts again',
                      helperText: 'The picture fades to black and the toys stop during the gap.',
                    ),
                    items: [
                      for (final g in HiveSightSettings.loopGaps)
                        DropdownMenuItem(value: g, child: Text('$g seconds')),
                    ],
                    onChanged: (v) {
                      setState(() => _gap = v ?? _gap);
                      HiveSightSettings.setLoopGap(_gap);
                    },
                  ),
                ],
                if (Platform.isAndroid) ...[
                  const SizedBox(height: 28),
                  const Text(
                    'Controller',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    "A Bluetooth gamepad or remote can pick the options a recording puts to you and work the player's controls. "
                    "Pair it in Android's Bluetooth settings first, then choose which button does what.",
                    style: TextStyle(color: Kc.muted),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => const MethodChannel('dronelab/hivesight').invokeMethod('controllerSetup'),
                    icon: const Icon(Icons.gamepad),
                    label: const Text('Controller buttons…'),
                  ),
                ],
              ],
            ),
    );
  }
}
