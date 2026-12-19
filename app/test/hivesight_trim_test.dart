// The Dart trim rules must give what the sender's trim.py gives: the cases in
// tools/hivesight-sender/tests/trim_cases.json were made by running it.
import 'dart:convert';
import 'dart:io';

import 'package:dronelab/comm/hivesight_trim.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _m(Object? o) => (o as Map).cast<String, dynamic>();

void _same(Map<String, (double, double)?> got, Map<String, dynamic> want) {
  expect(got.keys.toSet(), want.keys.toSet());
  for (final e in want.entries) {
    final g = got[e.key];
    if (e.value == null) {
      expect(g, isNull, reason: e.key);
    } else {
      expect(g, isNotNull, reason: e.key);
      expect(g!.$1, closeTo((e.value as List)[0] as num, 1e-9), reason: e.key);
      expect(g.$2, closeTo((e.value as List)[1] as num, 1e-9), reason: e.key);
    }
  }
}

void main() {
  final data = _m(jsonDecode(File('../tools/hivesight-sender/tests/trim_cases.json').readAsStringSync()));
  for (final c in (data['cases'] as List).map(_m)) {
    test(c['name'] as String, () {
      if (c.containsKey('spans')) {
        _same(trimSpans(_m(c['timeline']), tail: (c['tail'] as num?)?.toDouble()), _m(c['spans']));
      } else {
        final starts = {for (final e in _m(c['starts']).entries) e.key: (e.value as num).toDouble()};
        expect(shiftTimeline(_m(c['timeline']), starts), _m(c['shifted']));
      }
    });
  }
  for (final c in (data['merged'] as List).map(_m)) {
    test('merged ${c['name']}', () {
      final scenes = {for (final e in _m(c['scenes']).entries) e.key: _m(e.value)};
      _same(mergedTrimSpans(scenes, c['graph'] == null ? null : _m(c['graph'])), _m(c['spans']));
    });
  }
}
