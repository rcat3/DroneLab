// The app and the firmware agree on the message version: the newest
// commVersion* the app knows is the COMM_VERSION the firmware reports.
//
// If this fails after a firmware change that bumps COMM_VERSION, add the
// matching commVersion<Feature> constant to board_protocol.dart (and gate the
// feature on it, so an older unit still works). If it fails the other way,
// a constant was added without the firmware bump.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // flutter test runs with app/ as the working directory
  final header = File('../core/app/comm.h');
  final dart = File('lib/comm/board_protocol.dart');

  int firmwareVersion() {
    final m = RegExp(r'#define\s+COMM_VERSION\s+(\d+)').firstMatch(header.readAsStringSync());
    expect(m, isNotNull, reason: 'COMM_VERSION not found in core/app/comm.h');
    return int.parse(m!.group(1)!);
  }

  List<MapEntry<String, int>> appVersions() => RegExp(r'^const (commVersion\w*)\s*=\s*(\d+);', multiLine: true)
      .allMatches(dart.readAsStringSync())
      .map((m) => MapEntry(m.group(1)!, int.parse(m.group(2)!)))
      .toList();

  test('the app knows the firmware\'s newest message version', () {
    final newest = appVersions().map((e) => e.value).reduce((a, b) => a > b ? a : b);
    expect(newest, firmwareVersion(),
        reason: 'COMM_VERSION in core/app/comm.h and the newest commVersion* in board_protocol.dart differ');
  });

  test('no feature is gated on a version the firmware never reports', () {
    final fw = firmwareVersion();
    for (final e in appVersions()) {
      expect(e.value, lessThanOrEqualTo(fw), reason: '${e.key} is newer than COMM_VERSION $fw');
    }
  });
}
