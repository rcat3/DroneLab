import 'dart:io';

import 'package:flutter/services.dart';

/// The phone (or computer) the app runs on, and a few ways of saying what the
/// unit reports, shared by the About page and the Seal Test's report.

const _device = MethodChannel('dronelab/device');

/// The OS and the device's make and model, as About shows them.
Future<(String os, String phone)> readPhoneInfo() async {
  if (Platform.isLinux) return _linuxInfo();
  try {
    final m = await _device.invokeMapMethod<String, dynamic>('info');
    final os = 'Android ${m?['release'] ?? ''} (API ${m?['sdk'] ?? '?'})';
    final make = (m?['manufacturer'] as String? ?? '').trim();
    final model = (m?['model'] as String? ?? '').trim();
    return (os, [if (make.isNotEmpty) _capitalised(make), model].join(' '));
  } catch (_) {
    return ('${Platform.isIOS ? 'iOS' : Platform.operatingSystem} ${Platform.operatingSystemVersion}', '');
  }
}

String _capitalised(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// The distribution (os-release), and the computer's model: a Raspberry
/// Pi's device tree says, a PC's firmware (DMI) usually does.
Future<(String, String)> _linuxInfo() async {
  Future<String> read(String path) async {
    try {
      return (await File(path).readAsString()).replaceAll('\x00', '').trim();
    } catch (_) {
      return '';
    }
  }

  final release = await read('/etc/os-release');
  final name = RegExp(r'^PRETTY_NAME="?([^"\n]*)"?', multiLine: true).firstMatch(release)?.group(1);
  var model = await read('/proc/device-tree/model');
  if (model.isEmpty) {
    model = [await read('/sys/devices/virtual/dmi/id/sys_vendor'), await read('/sys/devices/virtual/dmi/id/product_name')]
        .where((s) => s.isNotEmpty)
        .join(' ');
  }
  return (name ?? 'Linux', model);
}

/// The board's component name, as "waveshare_esp32s3_touch_amoled_1_75",
/// shortened to what's on its box.
String boardDisplayName(String board) => switch (board) {
      'waveshare_esp32s3_touch_amoled_1_75' => 'Waveshare ESP32-S3 Touch AMOLED 1.75"',
      'virtual_unit' => 'Virtual unit, on a computer',
      _ => board,
    };

String uptimeText(int seconds) {
  final m = seconds ~/ 60, h = m ~/ 60, d = h ~/ 24;
  if (d > 0) return '${d}d ${h % 24}h ${(m % 60).toString().padLeft(2, '0')}m';
  if (h > 0) return '${h}h ${(m % 60).toString().padLeft(2, '0')}m';
  return '${m}m ${(seconds % 60).toString().padLeft(2, '0')}s';
}
