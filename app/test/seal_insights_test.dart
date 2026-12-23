import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:dronelab/comm/seal_insights.dart';
import 'package:dronelab/comm/seal_results.dart';

// Full-test runs from two units (2026-12-07): DD75 grades Good, N862 Fair
// because its 1.4 kHz band has a spare of about 2 dB.
SealRun _run(String json) => SealRun(DateTime(2026, 12, 7), jsonDecode(json) as Map<String, dynamic>);

void main() {
  final good = SealUnit('c4:9e:7e:0d:06:ba', 'DroneLab-DD75', runs: [_run('{"mode": 1, "room": -63.4, "leak": 2.4, "echo": -21.1, "mics": 2.5, "spare": 8.3, "grades": [0, 0, 0, 0], "leak_range": [2.2, 2.6], "echo_range": [-21.2, -20.8], "loud": {"leak": 2.2, "echo": -20.7, "grade": 0}, "broadband_spare": 6.2, "bands": [{"hz": 250, "leak": -25.4, "echo": -43.7, "spare": 31.8, "noisy": 1}, {"hz": 354, "leak": -20.9, "echo": -41.2, "spare": 27.7, "noisy": 0}, {"hz": 500, "leak": -15.8, "echo": -40.2, "spare": 26.0, "noisy": 0}, {"hz": 707, "leak": -9.0, "echo": -36.0, "spare": 21.9, "noisy": 0}, {"hz": 1000, "leak": -1.3, "echo": -30.4, "spare": 16.4, "noisy": 0}, {"hz": 1414, "leak": 6.7, "echo": -24.2, "spare": 10.5, "noisy": 0}, {"hz": 2000, "leak": 9.3, "echo": -21.1, "spare": 8.3, "noisy": 0}, {"hz": 2828, "leak": 1.5, "echo": -22.5, "spare": 11.3, "noisy": 0}, {"hz": 4000, "leak": -4.1, "echo": -18.0, "spare": 9.7, "noisy": 0}, {"hz": 5657, "leak": -4.0, "echo": -12.6, "spare": 9.8, "noisy": 0}], "advice": ""}')]);
  final bad = SealUnit('c4:9e:7e:0d:5f:3e', 'DroneLab-N862', runs: [_run('{"mode": 1, "room": -60.6, "leak": 1.6, "echo": -20.5, "mics": 0.5, "spare": 2.7, "grades": [0, 0, 0, 1], "leak_range": [1.5, 1.8], "echo_range": [-21.1, -20.2], "loud": {"leak": 1.9, "echo": -19.4, "grade": 0}, "broadband_spare": 5.6, "bands": [{"hz": 250, "leak": -23.7, "echo": -42.2, "spare": 30.1, "noisy": 1}, {"hz": 354, "leak": -19.1, "echo": -34.4, "spare": 20.8, "noisy": 0}, {"hz": 500, "leak": -14.3, "echo": -35.9, "spare": 21.7, "noisy": 0}, {"hz": 707, "leak": -7.5, "echo": -33.9, "spare": 19.6, "noisy": 0}, {"hz": 1000, "leak": 1.4, "echo": -27.7, "spare": 13.5, "noisy": 0}, {"hz": 1414, "leak": 8.3, "echo": -16.4, "spare": 2.7, "noisy": 0}, {"hz": 2000, "leak": 4.6, "echo": -21.4, "spare": 8.5, "noisy": 0}, {"hz": 2828, "leak": 1.3, "echo": -23.3, "spare": 11.9, "noisy": 0}, {"hz": 4000, "leak": -1.0, "echo": -17.7, "spare": 9.3, "noisy": 0}, {"hz": 5657, "leak": -4.0, "echo": -13.8, "spare": 10.8, "noisy": 0}], "advice": ""}'), _run('{"mode": 1, "room": -63.0, "leak": 1.5, "echo": -21.2, "mics": 0.5, "spare": 0.3, "grades": [0, 0, 0, 1], "leak_range": [1.4, 1.7], "echo_range": [-21.6, -20.3], "loud": {"leak": 1.7, "echo": -19.1, "grade": 0}, "broadband_spare": 6.2, "bands": [{"hz": 250, "leak": -23.3, "echo": -42.7, "spare": 30.6, "noisy": 1}, {"hz": 354, "leak": -19.3, "echo": -41.5, "spare": 27.8, "noisy": 0}, {"hz": 500, "leak": -14.1, "echo": -41.1, "spare": 26.8, "noisy": 0}, {"hz": 707, "leak": -7.2, "echo": -34.6, "spare": 20.3, "noisy": 0}, {"hz": 1000, "leak": 1.3, "echo": -24.5, "spare": 10.3, "noisy": 0}, {"hz": 1414, "leak": 8.5, "echo": -14.0, "spare": 0.3, "noisy": 0}, {"hz": 2000, "leak": 4.4, "echo": -19.4, "spare": 6.5, "noisy": 0}, {"hz": 2828, "leak": 1.5, "echo": -22.6, "spare": 11.3, "noisy": 0}, {"hz": 4000, "leak": -0.9, "echo": -16.8, "spare": 8.4, "noisy": 0}, {"hz": 5657, "leak": -3.5, "echo": -13.3, "spare": 10.3, "noisy": 0}], "advice": ""}')]);
  final all = [good, bad];

  test('the spare names the narrow weak spot', () {
    final e = explainSeal('spare', bad.runs.first, bad, all)!;
    final text = e.insights.join('\n');
    expect(text, contains('1.4 kHz'));
    expect(text, contains('narrow weak spot'));
    expect(text, contains('well graded units measured so far'));
  });

  test('a lone unit is compared against the built-in reference, not other units', () {
    final lone = [bad];
    expect(explainSeal('spare', bad.runs.first, bad, lone)!.insights.join('\n'), isNot(contains('Against your other')));
    final band = explainBand(5, bad.runs.first, bad, lone)!.insights.join('\n');
    expect(band, contains('canceller is failing'));
    expect(band, contains('Typical units'));
  });

  test('the weak band says the canceller is failing there', () {
    final e = explainBand(5, bad.runs.first, bad, all)!;
    expect(e.insights.join('\n'), contains('canceller is failing'));
    expect(e.insights.join('\n'), isNot(contains('N862')));
    expect(explainBand(5, good.runs.first, good, all)!.insights.join('\n'), isNot(contains('canceller is failing')));
  });

  test('a healthy unit has no band flagged against the reference', () {
    for (var i = 0; i < 10; i++) {
      final t = explainBand(i, good.runs.first, good, [good])!.insights.join('\n');
      expect(t, isNot(contains('canceller is failing')), reason: 'band $i');
      expect(t, isNot(contains('resonance')), reason: 'band $i');
    }
  });

  test('every result has an explanation', () {
    for (final k in ['spare', 'leak', 'echo', 'loud', 'mics', 'room']) {
      final e = explainSeal(k, bad.runs.first, bad, all);
      expect(e, isNotNull, reason: k);
      expect(e!.what, isNotEmpty);
    }
  });

  group('feedback check', () {
    SealRun check(num? db) => SealRun(DateTime(2026, 12, 7, 23), {'mode': 2, 'feedback': db, 'advice': 'x'});

    test('is explained against the reference and the unit\'s own full test', () {
      final u = SealUnit('aa:bb', 'Unit', runs: [check(12), good.runs.first]);
      final e = explainSeal('feedback', u.runs.first, u, [u])!;
      expect(e.grade, 0);
      final text = e.insights.join('\n');
      expect(text, contains('full test'));
      expect(text, contains('checked so far'));
    });

    test('one that never fed back counts as the top, one below full volume is Check', () {
      expect(check(null).feedbackValue, sealFeedbackTop);
      final u = SealUnit('aa:bb', 'Unit', runs: [check(-4)]);
      expect(explainSeal('feedback', u.runs.first, u, [u])!.grade, 2);
      expect(explainSeal('feedback', u.runs.first, u, [u])!.insights.join(), contains('Effect Volume 92%'));
    });

    test('averages apart from the full test, and the report has both, for one unit or all', () {
      final u = SealUnit('aa:bb', 'Unit', comment: 'Sealed.', runs: [check(null), check(10), bad.runs.first]);
      final avgs = sealAverages(u.runs);
      expect(avgs.map((a) => a.modeName), ['Feedback check', 'Full test']);
      expect(avgs.first.values['feedback'], 15);
      final app = SealReportApp('0.10.5', 'Android', 'Phone');
      final one = sealReport(app, [SealReportUnit(u)]);
      expect(one, contains('did not feed back by +20 dB'));
      expect(one, contains('fed back at +10 dB'));
      expect(one, contains('Spare by band'));
      expect(one, contains('Sealed.'));
      final both = sealReport(app, [SealReportUnit(u), SealReportUnit(bad)]);
      expect(both, contains('UNIT 2 OF 2'));
    });

    test('quick test runs from before are dropped', () {
      final unit = SealUnit.fromJson({
        'id': 'aa',
        'runs': [
          {'t': '2026-12-07T10:00:00', 'd': {'mode': 0}},
          {'t': '2026-12-07T10:01:00', 'd': {'mode': 2, 'feedback': 11}},
        ]
      })!;
      expect(unit.runs.length, 1);
      expect(unit.runs.first.isFeedback, isTrue);
    });
  });
}
