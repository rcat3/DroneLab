import 'dart:math' as math;

import 'seal_results.dart';

/// What each Seal Test result measures, and what this run's numbers say:
/// against the grading lines, against the unit's other runs, against the
/// other units tested from this phone, and band by band. The grading lines
/// are the ones in core/audio/seal_test.c (SPARE_*, SEAL_REF_*, LEAK_*,
/// CANCELLED_*, LOUD_*, BALANCE_*); keep them in step with it.

const _spareGood = 6.0, _spareFair = 0.0;
const _refLeak = 2.5, _leakGood = 2.5, _leakFair = 5.0, _leakMissing = -15.0;
const _refEcho = -21.8, _echoGood = 3.0, _echoFair = 6.0;
const _loudGood = 3.0, _loudFair = 6.0;
const _balanceGood = 3.0, _balanceFair = 4.0;

/// The units the project has measured so far that grade Good, worn, with
/// firmware 0.10.5 or later (the speaker was turned up 3 dB in that): what a
/// typical unit reads, to compare a result against whoever's running it and
/// however many units they have. A small group, so said so. Each figure is
/// the mean of the units' own means, with the lowest and highest unit; the
/// bands (250 Hz to 5.7 kHz, a half octave each) have the mean and the
/// spread between units. Update as more units are measured.
class SealReference {
  static const units = 4, runs = 12;
  // key: (mean, lowest unit, highest unit)
  static const overall = <String, (double, double, double)>{
    'spare': (8.1, 7.3, 8.7),
    'leak': (2.4, 0.8, 3.6),
    'echo': (-21.9, -23.2, -21.2),
    'mics': (2.3, 1.2, 3.8),        // either way
    'loud': (0.5, -0.5, 1.6),       // loud echo less quiet echo
  };
  // The feedback check: two units measured before the speaker was turned up 3 dB (the build guide: +13 to +16 dB, less that),
  // and one with the app's check (+10, +9, +10)
  static const feedback = (10.9, 9.7, 13.0);
  static const feedbackUnits = 3;
  // per band: (mean, spread between units)
  static const leak = <(double, double)>[
    (-21.9, 3.4), (-19.1, 3.4), (-13.3, 3.8), (-6.7, 4.1), (1.9, 5.0), (8.9, 4.5), (4.7, 7.4), (0.1, 3.2), (-2.1, 4.4), (-2.5, 6.3)
  ];
  static const echo = <(double, double)>[
    (-40.3, 3.9), (-39.5, 2.9), (-36.0, 3.7), (-34.3, 4.0), (-28.9, 3.5), (-23.5, 3.0), (-24.4, 4.5), (-23.0, 1.2), (-17.1, 1.8), (-12.8, 1.3)
  ];
  static const spare = <(double, double)>[
    (28.4, 4.0), (26.0, 3.1), (21.8, 3.9), (20.0, 4.5), (14.7, 3.7), (9.7, 3.1), (11.4, 4.4), (11.6, 1.3), (8.6, 2.1), (9.6, 1.6)
  ];
}

class SealExplanation {
  final String title;
  final String value;           // "+2.7 dB"
  final int? grade;             // 0 good, 1 fair, 2 check
  final String what;            // what it measures
  final String scale;           // how it's graded
  final List<String> insights;  // what these numbers say
  SealExplanation(this.title, this.value, this.grade, this.what, this.scale, this.insights);
}

String _db(num v, [int digits = 1]) => dbText(v, digits: digits);

String _khz(num hz) => hz >= 1000 ? '${(hz / 1000).toStringAsFixed(hz % 1000 == 0 ? 0 : 1)} kHz' : '${hz.round()} Hz';

double _mean(List<double> v) => v.reduce((a, b) => a + b) / v.length;

List<Map> _bands(SealRun r) => [for (final b in (r.data['bands'] as List? ?? const [])) b as Map];

/// The number a result key stands for in a run, or null.
double? _metric(SealRun r, String key) {
  if (r.skipped) return null;
  switch (key) {
    case 'spare' || 'leak' || 'echo' || 'room':
      return r.num_(key);
    case 'feedback':
      return r.isFeedback ? r.feedbackValue : null;
    case 'mics':
      return r.grades.length > 2 && r.grades[2] == 3 ? null : r.num_('mics')?.abs();
    case 'loud':
      final loud = r.data['loud'] as Map?;
      final echo = r.num_('echo');
      return loud == null || echo == null ? null : (loud['echo'] as num).toDouble() - echo;
  }
  return null;
}

/// How the other units' runs of the same kind (full test or feedback check) came out: a
/// mean for each unit with some, so a unit with many runs doesn't count more.
class _Others {
  final List<double> unitMeans;
  _Others(this.unitMeans);
  bool get any => unitMeans.isNotEmpty;
  double get mean => _mean(unitMeans);
  double get min => unitMeans.reduce(math.min);
  double get max => unitMeans.reduce(math.max);
}

_Others _others(String key, SealRun run, SealUnit unit, List<SealUnit> all, {double? Function(SealRun)? metric}) {
  final means = <double>[];
  for (final u in all) {
    if (u.id == unit.id) continue;
    final v = [for (final r in u.runs) if (r.mode == run.mode) ?(metric ?? (x) => _metric(x, key))(r)];
    if (v.isNotEmpty) means.add(_mean(v));
  }
  return _Others(means);
}

/// This unit's other runs of the same kind, including [run].
List<double> _siblings(String key, SealRun run, SealUnit unit, {double? Function(SealRun)? metric}) =>
    [for (final r in unit.runs) if (r.mode == run.mode) ?(metric ?? (x) => _metric(x, key))(r)];

void _vsOthers(List<String> out, String label, double value, _Others o, {required bool higherIsBetter, String unitText = 'dB'}) {
  if (!o.any) return;
  final diff = value - o.mean;
  final n = o.unitMeans.length;
  final spread = o.unitMeans.length > 1 ? ', from ${_db(o.min)} to ${_db(o.max)}' : '';
  final better = higherIsBetter ? diff > 0 : diff < 0;
  final how = diff.abs() < 0.75
      ? 'about the same as'
      : '${diff.abs().toStringAsFixed(1)} $unitText ${better ? 'better than' : 'worse than'}';
  out.add('Against your other ${n == 1 ? 'unit' : '$n units'}: $how the average of ${_db(o.mean)}$spread.');
}

/// Against the reference units, built in, for whoever's testing and however many units they have.
void _vsReference(List<String> out, String key, double value, {required bool higherIsBetter}) {
  final r = SealReference.overall[key];
  if (r == null) return;
  final (mean, lo, hi) = r;
  final diff = value - mean;
  final better = higherIsBetter ? diff > 0 : diff < 0;
  final how = diff.abs() < 0.75
      ? 'about the same as'
      : '${diff.abs().toStringAsFixed(1)} dB ${better ? 'better than' : 'worse than'}';
  out.add('Against the ${SealReference.units} well graded units measured so far (a small group): $how their average of '
      '${dbText(mean)}, which ran from ${dbText(lo)} to ${dbText(hi)} unit to unit.');
}

void _runToRun(List<String> out, List<double> sib, double value) {
  if (sib.length < 2) return;
  final lo = sib.reduce(math.min), hi = sib.reduce(math.max);
  final spread = hi - lo;
  out.add('This unit\'s ${sib.length} runs of this kind range from ${_db(lo)} to ${_db(hi)}: '
      '${spread < 1.5 ? 'steady' : spread < 3 ? 'a little unsteady' : 'wandering a lot, which is a sign of something loose or a noisy room'}.');
}

SealExplanation? explainSeal(String key, SealRun run, SealUnit unit, List<SealUnit> all) {
  if (run.skipped) return null;
  final g = run.grades;
  int? gr(int at) => g.length > at && g[at] < 3 ? g[at] : null;
  final bands = _bands(run);
  final insights = <String>[];

  switch (key) {
    case 'spare':
      {
        final v = run.num_('spare')!;
        Map? worst;
        for (final b in bands) {
          if (b['noisy'] == 1) continue;
          if (worst == null || (b['spare'] as num) < (worst['spare'] as num)) worst = b;
        }
        insights.add(v >= _spareGood
            ? '${_db(v - _spareGood)} above the Good line.'
            : v >= _spareFair
                ? '${_db(_spareGood - v)} short of the Good line, but it doesn\'t feed back at full volume.'
                : 'It feeds back below full volume.');
        if (worst != null) {
          final others = [for (final b in bands) if (b['noisy'] != 1 && !identical(b, worst)) (b['spare'] as num).toDouble()]..sort();
          final w = (worst['spare'] as num).toDouble();
          insights.add('The weakest band is ${_khz(worst['hz'] as num)}, at ${_db(w)}.');
          if (others.isNotEmpty && others.first - w >= 3) {
            insights.add('That is one narrow weak spot: the next weakest band is ${_db(others.first)}, '
                '${(others.first - w).toStringAsFixed(1)} dB higher, so the rest of the unit is healthy. '
                'A single weak pitch usually means something buzzing or resonating at it: a loose speaker or wire, a screw, '
                'the battery, a panel. Tap that band below to compare it with your other units.');
          } else if (others.isNotEmpty) {
            insights.add('The next weakest is ${_db(others.first)}, so no single band stands out.');
          }
        }
        // The feedback check is the real thing, where the spare is worked out
        final checks = [for (final r in unit.runs) if (r.isFeedback) r.feedbackValue];
        if (checks.isNotEmpty) {
          final mean = _mean(checks);
          insights.add('This unit\'s feedback check${checks.length == 1 ? '' : 's'} (the real thing) ${checks.length == 1 ? 'came' : 'averaged'} '
              '${_db(mean, 0)}, ${mean >= v ? '${(mean - v).toStringAsFixed(1)} dB above' : '${(v - mean).toStringAsFixed(1)} dB below'} '
              'this spare, which is an estimate.');
        }
        _vsReference(insights, 'spare', v, higherIsBetter: true);
        _vsOthers(insights, 'spare', v, _others('spare', run, unit, all), higherIsBetter: true);
        _runToRun(insights, _siblings('spare', run, unit), v);
        return SealExplanation(
          'Spare',
          _db(v, 0),
          gr(3),
          'How many dB louder than full volume the Natural voice effect (the one that feeds back first) could be '
              'turned up before it howls. The speaker\'s sound reaches the microphones (the leak), the echo canceller '
              'takes most of it out (the echo), and what\'s left is added to how much Natural turns your voice up at '
              'each pitch. Where the two add up to more than nothing, it feeds back.\n\n'
              'The full test works that out for ten half-octave bands from 250 Hz to 5.7 kHz, and the spare is the weakest band.',
          'Good: ${_db(_spareGood, 0)} or more.  Fair: 0 to ${_db(_spareGood, 0)}.  Check: below 0 (feeds back below '
              'full volume). A reflective place, like a corner or a mirror in front of the mask, takes some of it away.',
          insights,
        );
      }
    case 'feedback':
      {
        if (!run.isFeedback) return null;
        final v = run.feedbackValue;
        final none = run.feedbackDb == null;
        insights.add(none
            ? 'It never fed back, up to ${_db(sealFeedbackTop, 0)} over full volume, the most the check tries. That is a lot of margin.'
            : v >= _spareGood
                ? '${_db(v - _spareGood)} above the Good line.'
                : v >= _spareFair
                    ? '${_db(_spareGood - v)} short of the Good line, but it doesn\'t feed back at full volume.'
                    : 'It fed back below full volume.');
        // Effect Volume goes to 100% at 0 dB, a step is half a dB
        if (!none && v < 0) insights.add('That is Effect Volume ${(100 + v * 2).round()}% in the voice effect\'s settings.');
        final full = [for (final r in unit.runs) if (r.mode == sealFull && !r.skipped && r.num_('spare') != null) r.num_('spare')!];
        if (full.isNotEmpty) {
          final spare = _mean(full);
          insights.add('This unit\'s full test${full.length == 1 ? '' : 's'} estimated ${_db(spare, 0)} spare: '
              '${v >= spare ? '${(v - spare).toStringAsFixed(1)} dB more' : '${(spare - v).toStringAsFixed(1)} dB less'} than that here. '
              'The estimate is cautious, so a check coming in a few dB above it is normal.');
        }
        final (rm, rlo, rhi) = SealReference.feedback;
        final d = v - rm;
        insights.add('Against the ${SealReference.feedbackUnits} units checked so far (a very small group): '
            '${d.abs() < 1 ? 'about the same as' : '${d.abs().toStringAsFixed(1)} dB ${d > 0 ? 'better than' : 'worse than'}'} '
            'their average of ${_db(rm, 0)}, which ran from ${_db(rlo, 0)} to ${_db(rhi, 0)}.');
        _vsOthers(insights, 'feedback', v, _others('feedback', run, unit, all), higherIsBetter: true);
        _runToRun(insights, _siblings('feedback', run, unit), v);
        return SealExplanation(
          'Feedback',
          none ? 'none by ${_db(sealFeedbackTop, 0)}' : _db(v, 0),
          none ? 0 : v >= _spareGood ? 0 : v >= _spareFair ? 1 : 2,
          'The real thing, where the full test works the spare out. It plays your microphones through Natural, the voice effect that '
              'feeds back first, without the gate that keeps it quiet between words, and turns it up half a dB at a time from '
              '${_db(-10, 0)} under full volume until it feeds back (a squeal), then stops. The number is how far over full volume '
              'it had got when it did. It squeals briefly, and you should stay quiet for it.',
          'Not graded by the unit. Here it is read by the spare\'s lines: Good at ${_db(_spareGood, 0)} or more, Fair from 0 to '
              '${_db(_spareGood, 0)}, Check below 0. It stops at ${_db(sealFeedbackTop, 0)} if it never feeds back.',
          insights,
        );
      }
    case 'leak':
      {
        final v = run.num_('leak')!;
        final lr = run.data['leak_range'] as List?;
        insights.add(v < _refLeak + _leakMissing
            ? 'So low the speaker may not be connected.'
            : v <= _refLeak
                ? '${(_refLeak - v).toStringAsFixed(1)} dB under the reference build\'s ${_db(_refLeak)}, so no more than a good build.'
                : '${(v - _refLeak).toStringAsFixed(1)} dB over the reference build\'s ${_db(_refLeak)}.');
        if (lr != null) insights.add('Across the five plays of the noise it ran from ${_db(lr[0] as num)} to ${_db(lr[1] as num)}.');
        _vsReference(insights, 'leak', v, higherIsBetter: false);
        _vsOthers(insights, 'leak', v, _others('leak', run, unit, all), higherIsBetter: false);
        _runToRun(insights, _siblings('leak', run, unit), v);
        if (bands.length > 4) {
          final peak = bands.reduce((a, b) => (a['leak'] as num) >= (b['leak'] as num) ? a : b);
          insights.add('It peaks at ${_khz(peak['hz'] as num)} (${_db(peak['leak'] as num)}): the pitch the mask and housing carry best. '
              'Every unit has one; where it falls differs from unit to unit.');
        }
        return SealExplanation(
          'Leak',
          _db(v, 0),
          gr(0),
          'How much of the speaker\'s own signal the two microphones pick up, in dB against the signal sent to the speaker. '
              'Lower is better. Nearly all of it goes round the outside of the housing, through the mask, so what shows up here is the '
              'path the sound takes, not the housing\'s seal.',
          'Good: up to ${_db(_refLeak + _leakGood)}.  Fair: up to ${_db(_refLeak + _leakFair)}.  Check: higher, or '
              'under ${_db(_refLeak + _leakMissing)} (barely heard: is the speaker plugged in?). Measured worn; on a desk it reads about 1.5 dB higher.',
          insights,
        );
      }
    case 'echo':
      {
        final v = run.num_('echo')!;
        final leak = run.num_('leak')!;
        final er = run.data['echo_range'] as List?;
        insights.add('The canceller took out ${(leak - v).toStringAsFixed(1)} dB of the leak (${_db(leak)} down to ${_db(v)}).');
        insights.add(v <= _refEcho
            ? '${(_refEcho - v).toStringAsFixed(1)} dB better than the reference build\'s ${_db(_refEcho)}.'
            : '${(v - _refEcho).toStringAsFixed(1)} dB worse than the reference build\'s ${_db(_refEcho)}.');
        if (er != null) insights.add('Across the five plays it ran from ${_db(er[0] as num)} to ${_db(er[1] as num)}.');
        _vsReference(insights, 'echo', v, higherIsBetter: false);
        _vsOthers(insights, 'echo', v, _others('echo', run, unit, all), higherIsBetter: false);
        _runToRun(insights, _siblings('echo', run, unit), v);
        return SealExplanation(
          'Echo',
          _db(v, 0),
          gr(1),
          'What is left of the speaker\'s sound in the microphones after the board\'s echo canceller has taken out what it can, '
              'in dB against the signal sent to the speaker. Lower is better. The canceller learns the path from the speaker to the '
              'microphones, so it removes a steady, predictable path well, and does poorly on anything that rattles, buzzes or changes.',
          'Good: up to ${_db(_refEcho + _echoGood)}.  Fair: up to ${_db(_refEcho + _echoFair)}.  Check: higher.',
          insights,
        );
      }
    case 'loud':
      {
        final loud = run.data['loud'] as Map?;
        if (loud == null) return null;
        final echo = (loud['echo'] as num).toDouble();
        final delta = echo - run.num_('echo')!;
        insights.add(delta <= 0.5
            ? 'No worse loud than quiet: nothing rattles.'
            : delta <= _loudGood
                ? 'Loud leaves ${delta.toStringAsFixed(1)} dB more than quiet, within what is normal.'
                : 'Loud leaves ${delta.toStringAsFixed(1)} dB more than quiet. Something may be rattling.');
        _vsReference(insights, 'loud', delta, higherIsBetter: false);
        _vsOthers(insights, 'loud', delta, _others('loud', run, unit, all), higherIsBetter: false);
        _runToRun(insights, _siblings('loud', run, unit), delta);
        return SealExplanation(
          'Loud',
          _db(echo, 0),
          loud['grade'] as int,
          'The echo again, with the noise played near full volume (about as loud as the voice effect gets). The grade is how much '
              'more is left than in the quiet test. A speaker that distorts when loud, or a loose screw, battery or panel that rattles, '
              'makes sounds the echo canceller can\'t predict, so the echo gets worse.',
          'Good: no more than ${_db(_loudGood, 0)} worse than quiet.  Fair: up to ${_db(_loudFair, 0)}.  Check: more than that.',
          insights,
        );
      }
    case 'mics':
      {
        final v = run.num_('mics')!;
        insights.add(v.abs() <= _balanceGood
            ? 'Within the Good line of ${_balanceGood.toStringAsFixed(0)} dB.'
            : '${(v.abs() - _balanceGood).toStringAsFixed(1)} dB past the Good line.');
        insights.add('A unit with both microphones sealed to the board with foam, or neither, reads 1 to 2 dB. '
            'With only one sealed it read 5 dB. In between usually means the two microphones\' foam and wind screens differ a little.');
        _vsReference(insights, 'mics', v.abs(), higherIsBetter: false);
        _vsOthers(insights, 'mics', v.abs(), _others('mics', run, unit, all), higherIsBetter: false);
        _runToRun(insights, _siblings('mics', run, unit), v.abs());
        return SealExplanation(
          'Mics',
          _db(v, 0),
          gr(2),
          'How much louder one microphone hears your voice than the other, in dB. Two microphones that don\'t match make the '
              'voice effects sound off and the echo canceller work less well. It needs your voice at least 15 dB over the room, '
              'so it\'s skipped if you didn\'t say "aaah" or the room was too loud.',
          'Good: within ${_db(_balanceGood, 0)} either way.  Fair: within ${_db(_balanceFair, 0)}.  Check: more.',
          insights,
        );
      }
    case 'room':
      {
        final v = run.num_('room')!;
        final noisy = [for (final b in bands) if (b['noisy'] == 1) b];
        insights.add(v > -55
            ? 'A noisy room: fans, traffic or a nearby voice show up here, and quiet pitches can\'t be measured.'
            : 'Quiet enough to measure properly.');
        if (noisy.isNotEmpty) {
          insights.add('${noisy.length} band${noisy.length == 1 ? ' was' : 's were'} too close to the room\'s noise to count '
              '(${noisy.map((b) => _khz(b['hz'] as num)).join(', ')}) and left out of the spare. The low pitches go first, because the speaker plays them quietest.');
        }
        _vsOthers(insights, 'room', v, _others('room', run, unit, all), higherIsBetter: false);
        return SealExplanation(
          'Room',
          _db(v, 0),
          null,
          'How loud the room was in the microphones, in dB of full scale, in the quiet three seconds before the noise plays. '
              'It isn\'t graded, but everything else is measured against it: if the test noise isn\'t at least 10 dB above the room, '
              'that band is left out, and a very loud room stops the test altogether.',
          'Lower is quieter: about -60 dB or lower is a quiet room.',
          insights,
        );
      }
  }
  return null;
}

/// One band of a full test: its pitch, and why it matters.
SealExplanation? explainBand(int index, SealRun run, SealUnit unit, List<SealUnit> all) {
  final bands = _bands(run);
  if (index >= bands.length) return null;
  final b = bands[index];
  final hz = (b['hz'] as num).toDouble();
  final spare = (b['spare'] as num).toDouble();
  final leak = (b['leak'] as num).toDouble();
  final echo = (b['echo'] as num).toDouble();
  final insights = <String>[];

  if (b['noisy'] == 1) {
    insights.add('The room was too loud at this pitch to measure it, so it was left out of the spare. Try somewhere quieter.');
  }
  // The same band in the unit's other runs, and in the other units
  final mine = [for (final r in unit.runs) if (r.mode == sealFull && !r.skipped && _bands(r).length > index && _bands(r)[index]['noisy'] != 1) (_bands(r)[index]['spare'] as num).toDouble()];
  if (mine.length > 1) {
    insights.add('In this unit\'s ${mine.length} full runs this band\'s spare ranges from ${_db(mine.reduce(math.min))} to ${_db(mine.reduce(math.max))}.');
  }
  // Against the reference units at this pitch: is it the leak that's different, or the canceller?
  if (b['noisy'] != 1 && index < SealReference.leak.length) {
    final (refLeak, spreadLeak) = SealReference.leak[index];
    final (refEcho, spreadEcho) = SealReference.echo[index];
    final (refSpare, _) = SealReference.spare[index];
    final dLeak = leak - refLeak, dEcho = echo - refEcho;
    insights.add('Typical units read ${_db(refSpare, 0)} spare at this pitch, ${_db(refLeak, 0)} leak and ${_db(refEcho, 0)} echo; '
        'this one ${_db(spare, 0)}, ${_db(leak, 0)} and ${_db(echo, 0)}.');
    if (dEcho >= math.max(4, 2 * spreadEcho) && dLeak < math.max(3, 2 * spreadLeak)) {
      insights.add('The speaker\'s sound reaches the microphones about as it does in a typical unit, '
          'but ${dEcho.toStringAsFixed(1)} dB more of it is left after echo cancelling. '
          'The canceller is failing at this pitch: something at about ${_khz(hz)} makes a sound it can\'t predict, '
          'like a part that buzzes or rattles (the speaker or its wire, a screw, the battery, a loose panel). '
          'Try pressing on each part while it plays, then run the full test again.');
    } else if (dLeak >= math.max(4, 2 * spreadLeak)) {
      insights.add('${dLeak.toStringAsFixed(1)} dB more of the speaker reaches the microphones at this pitch than in a typical unit: '
          'a resonance in the path round the housing or through the mask. '
          'The canceller ${dEcho <= 1 ? 'copes' : 'copes only in part'}.');
    }
  }
  // The same band in the phone's other units
  final others = <double>[];
  for (final u in all) {
    if (u.id == unit.id) continue;
    final v = [for (final r in u.runs) if (r.mode == sealFull && !r.skipped && _bands(r).length > index && _bands(r)[index]['noisy'] != 1) (_bands(r)[index]['spare'] as num).toDouble()];
    if (v.isNotEmpty) others.add(_mean(v));
  }
  if (others.isNotEmpty) {
    final m = _mean(others);
    final diff = spare - m;
    insights.add('Your other ${others.length == 1 ? 'unit reads' : '${others.length} units average'} ${_db(m)} here: '
        '${diff.abs() < 1 ? 'about the same' : '${diff.abs().toStringAsFixed(1)} dB ${diff > 0 ? 'more' : 'less'} spare in this one'}.');
  }
  return SealExplanation(
    '${_khz(hz)} band',
    _db(spare, 0),
    null,
    'One half-octave of the full test: the noise played filtered to this pitch alone, to see how much of it gets through. '
        'Spare is how far over full volume Natural could go at this pitch before it feeds back; leak ${_db(leak)} and echo ${_db(echo)} '
        'are what the microphones hear before and after the echo canceller. The whole test\'s spare is the weakest band.',
    'No grade of its own: the spare grade uses the weakest band, Good at ${_db(_spareGood, 0)} or more.',
    insights,
  );
}
