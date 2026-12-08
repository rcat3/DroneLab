import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'device_info.dart';

/// The Seal Test's results, as the unit's state gives them (core/app/remote.c,
/// "seal"): kept on the phone, the last few, to step through, average and put
/// in a report.

/// The unit's modes (seal_mode_t): the quick test (0) is no longer run from here, and its runs are dropped.
const sealFull = 1, sealFeedback = 2;

/// How far over full volume the feedback check goes (SEAL_FEEDBACK_TOP_DB).
const sealFeedbackTop = 20.0;
const sealGradeNames = ['Good', 'Fair', 'Check', 'Skipped'];

/// How many runs are kept: enough for an average to mean something.
const sealKeep = 10;

class SealRun {
  final DateTime at;
  final Map<String, dynamic> data;

  /// What the unit said about itself (GET /api/about) when it finished, with
  /// "name" added: its firmware, MAC addresses, battery.
  final Map<String, dynamic>? about;
  SealRun(this.at, this.data, [this.about]);

  int get mode => data['mode'] as int? ?? sealFull;
  bool get isFeedback => mode == sealFeedback;
  String get modeName => isFeedback ? 'Feedback check' : 'Full test';

  /// The feedback check: dB over full volume where Natural fed back, or null if it didn't by the top.
  double? get feedbackDb => (data['feedback'] as num?)?.toDouble();

  /// As a number to compare and average: the top if it never fed back.
  double get feedbackValue => feedbackDb ?? sealFeedbackTop;
  List<int> get grades => [for (final g in (data['grades'] as List? ?? const [])) g as int];

  /// Couldn't be measured (the speaker's not connected, say): only the advice.
  bool get skipped => !isFeedback && (grades.isEmpty || grades[0] == 3);
  String get advice => data['advice'] as String? ?? '';

  double? num_(String key) => (data[key] as num?)?.toDouble();

  Map<String, dynamic> toJson() => {'t': at.toIso8601String(), 'd': data, if (about != null) 'a': about};
  static SealRun? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = DateTime.tryParse('${j['t']}');
    final d = j['d'];
    final a = j['a'];
    return t == null || d is! Map
        ? null
        : SealRun(t, Map<String, dynamic>.from(d), a is Map ? Map<String, dynamic>.from(a) : null);
  }
}

/// What a set of runs of one mode comes to.
class SealAverage {
  final int mode;
  final int runs;
  final Map<String, double> values;     // spare, leak, echo, mics, room, loud_echo; feedback
  final List<double?> bandSpare;        // the full test's, per band
  final List<double> bandHz;
  final Map<String, List<int>> gradeCounts;   // spare: [good, fair, check]
  final int none;                       // feedback checks that never fed back
  SealAverage(this.mode, this.runs, this.values, this.bandSpare, this.bandHz, this.gradeCounts, [this.none = 0]);

  bool get isFeedback => mode == sealFeedback;
  String get modeName => isFeedback ? 'Feedback check' : 'Full test';
}

List<SealAverage> sealAverages(List<SealRun> runs) {
  final out = <SealAverage>[];
  final checks = [for (final r in runs) if (r.isFeedback) r];
  if (checks.isNotEmpty) {
    final v = [for (final r in checks) r.feedbackValue];
    out.add(SealAverage(sealFeedback, checks.length, {'feedback': v.reduce((a, b) => a + b) / v.length}, const [],
        const [], const {}, checks.where((r) => r.feedbackDb == null).length));
  }
  final of = [for (final r in runs) if (r.mode == sealFull && !r.skipped) r];
  if (of.isNotEmpty) {
    final values = <String, double>{};
    void mean(String key, double? Function(SealRun) get) {
      final v = [for (final r in of) ?get(r)];
      if (v.isNotEmpty) values[key] = v.reduce((a, b) => a + b) / v.length;
    }

    mean('spare', (r) => r.num_('spare'));
    mean('leak', (r) => r.num_('leak'));
    mean('echo', (r) => r.num_('echo'));
    mean('mics', (r) => r.grades.length > 2 && r.grades[2] == 3 ? null : r.num_('mics'));
    mean('room', (r) => r.num_('room'));
    mean('loud_echo', (r) => ((r.data['loud'] as Map?)?['echo'] as num?)?.toDouble());
    final bandHz = <double>[];
    final bandSpare = <double?>[];
    final firstBands = (of.first.data['bands'] as List?) ?? const [];
    for (var i = 0; i < firstBands.length; i++) {
      bandHz.add(((firstBands[i] as Map)['hz'] as num).toDouble());
      final v = <double>[];
      for (final r in of) {
        final bands = r.data['bands'] as List?;
        if (bands != null && i < bands.length && (bands[i] as Map)['noisy'] != 1) {
          v.add(((bands[i] as Map)['spare'] as num).toDouble());
        }
      }
      bandSpare.add(v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length);
    }
    final counts = <String, List<int>>{};
    for (final (key, at) in const [('leak', 0), ('echo', 1), ('mics', 2), ('spare', 3)]) {
      final c = [0, 0, 0];
      for (final r in of) {
        if (r.grades.length > at && r.grades[at] < 3) c[r.grades[at]]++;
      }
      counts[key] = c;
    }
    out.add(SealAverage(sealFull, of.length, values, bandSpare, bandHz, counts));
  }
  return out;
}

/// One display unit's results, kept apart from every other's so their
/// numbers are never averaged together. [id] is the unit's Bluetooth MAC.
class SealUnit {
  final String id;
  String name;
  String comment;
  List<SealRun> runs;       // newest first, at most [sealKeep]
  SealUnit(this.id, this.name, {this.comment = '', List<SealRun>? runs}) : runs = runs ?? [];

  /// The name, and the end of the MAC to tell two of the same name apart.
  String get label {
    final tail = id.length >= 5 && id.contains(':') ? id.substring(id.length - 5) : '';
    return tail.isEmpty ? name : '$name ($tail)';
  }

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'comment': comment, 'runs': [for (final r in runs) r.toJson()]};
  static SealUnit? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String) return null;
    return SealUnit(j['id'] as String, '${j['name'] ?? j['id']}',
        comment: '${j['comment'] ?? ''}',
        runs: [for (final r in (j['runs'] as List? ?? const [])) if (SealRun.fromJson(r) case final run? when run.mode != 0) run]);
  }
}

/// The units tested from this phone, kept in the app's settings.
class SealHistory {
  static const _key = 'sealTestUnits';

  static Future<List<SealUnit>> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return [];
    try {
      return [for (final j in jsonDecode(raw) as List) ?SealUnit.fromJson(j)];
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<SealUnit> units) async {
    for (final u in units) {
      if (u.runs.length > sealKeep) u.runs = u.runs.take(sealKeep).toList();
    }
    await (await SharedPreferences.getInstance()).setString(_key, jsonEncode([for (final u in units) u.toJson()]));
  }
}

String dbText(num v, {int digits = 1}) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(digits)} dB';

String gradeText(int g) => g >= 0 && g < sealGradeNames.length ? sealGradeNames[g] : '?';

String _clock(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// What a report says about the app and the phone it was made on.
class SealReportApp {
  final String version, os, device;
  SealReportApp(this.version, this.os, this.device);
}

/// One unit in a report: its results, and its About facts, fresh if it's the
/// one connected and as of its last run if not.
class SealReportUnit {
  final SealUnit unit;
  final Map<String, dynamic>? about;      // GET /api/about
  final String? firmware, board;          // from the link, if the about didn't come
  final int? statusBattery;
  final bool? statusCharging;
  SealReportUnit(this.unit, {this.about, this.firmware, this.board, this.statusBattery, this.statusCharging});
}

/// A plain text report: the app and phone, then each unit's details, comment,
/// every kept run and its averages, for someone to read in an email.
String sealReport(SealReportApp app, List<SealReportUnit> units) {
  final b = StringBuffer();
  b.writeln('DroneLab Seal Test report');
  b.writeln('Made ${_clock(DateTime.now())}');
  b.writeln();
  b.writeln('APP');
  b.writeln('  Version:        ${app.version}');
  b.writeln('  OS:             ${app.os}');
  if (app.device.isNotEmpty) b.writeln('  Device:         ${app.device}');
  for (var n = 0; n < units.length; n++) {
    b.writeln();
    if (units.length > 1) b.writeln('======== UNIT ${n + 1} OF ${units.length} ========');
    _unitLines(b, units[n]);
  }
  return b.toString();
}

void _unitLines(StringBuffer b, SealReportUnit i) {
  final unit = i.unit, runs = unit.runs;
  final u = i.about;
  final battery = u?['battery'] as Map?;
  final percent = (battery?['percent'] as num?)?.toInt() ?? i.statusBattery;
  final volts = (battery?['volts'] as num?)?.toDouble();
  final charging = battery != null ? battery['charging'] == 1 : i.statusCharging;
  final board = (u?['board'] as String?) ?? i.board;
  final uptime = (u?['uptime'] as num?)?.toInt();
  b.writeln('DISPLAY UNIT');
  b.writeln('  Name:           ${unit.name}');
  if (unit.comment.trim().isNotEmpty) b.writeln('  Comments:       ${unit.comment.trim().replaceAll('\n', '\n                  ')}');
  b.writeln('  Firmware:       ${(u?['firmware'] as String?) ?? i.firmware ?? 'unknown'}');
  if (u?['built'] != null) b.writeln('  Built:          ${u!['built']}');
  if (board != null) b.writeln('  Board:          ${boardDisplayName(board)}');
  if (u?['bt_mac'] != null) b.writeln('  Bluetooth MAC:  ${u!['bt_mac']}');
  if (u?['wifi_mac'] != null) b.writeln('  WiFi MAC:       ${u!['wifi_mac']}');
  if (u?['housing'] != null) b.writeln('  Enclosure:      ${u!['housing'] == 'low-profile' ? 'Low-profile' : 'Speaker'}');
  if (uptime != null) b.writeln('  Uptime:         ${uptimeText(uptime)}');
  if (percent != null) b.writeln('  Battery:        $percent%');
  if (volts != null) b.writeln('  Voltage:        ${volts.toStringAsFixed(2)} V');
  if (charging != null) b.writeln('  Charge:         ${charging ? 'Charging' : 'Not charging'}');
  b.writeln();
  b.writeln('RESULTS (${runs.length}, newest first)');
  for (var n = 0; n < runs.length; n++) {
    b.writeln();
    final fw = runs[n].about?['firmware'];
    b.writeln('Run ${n + 1}: ${runs[n].modeName}, ${_clock(runs[n].at)}${fw != null ? ', firmware $fw' : ''}');
    _runLines(b, runs[n]);
  }
  for (final a in sealAverages(runs)) {
    b.writeln();
    b.writeln('AVERAGE of ${a.runs} ${a.modeName.toLowerCase()}${a.runs == 1 ? '' : 's'}');
    _averageLines(b, a);
  }
}

String _feedbackText(SealRun r) =>
    r.feedbackDb == null ? 'did not feed back by ${dbText(sealFeedbackTop, digits: 0)}' : 'fed back at ${dbText(r.feedbackDb!, digits: 0)}';

void _runLines(StringBuffer b, SealRun r) {
  if (r.isFeedback) {
    b.writeln('  Natural ${_feedbackText(r)} over full volume');
    if (r.advice.isNotEmpty) b.writeln('  Advice: ${r.advice.replaceAll('\n', ' ')}');
    return;
  }
  if (r.skipped) {
    b.writeln('  Could not be measured.');
    if (r.advice.isNotEmpty) b.writeln('  ${r.advice}');
    return;
  }
  final g = r.grades;
  String line(String label, String key, int at) =>
      '  $label ${dbText(r.num_(key) ?? 0)} ${g.length > at ? gradeText(g[at]) : ''}'.trimRight();
  b.writeln(line('Spare (headroom before feedback):', 'spare', 3));
  b.writeln(line('Leak (speaker in the microphones):', 'leak', 0));
  b.writeln(line('Echo (left after cancelling):      ', 'echo', 1));
  b.writeln(g.length > 2 && g[2] == 3 ? '  Mics (balance): not measured' : line('Mics (balance):                    ', 'mics', 2));
  b.writeln('  Room noise: ${dbText(r.num_('room') ?? 0)}');
  final lr = r.data['leak_range'] as List?, er = r.data['echo_range'] as List?;
  if (lr != null) b.writeln('  Leak range: ${dbText(lr[0] as num)} to ${dbText(lr[1] as num)}');
  if (er != null) b.writeln('  Echo range: ${dbText(er[0] as num)} to ${dbText(er[1] as num)}');
  final loud = r.data['loud'] as Map?;
  if (loud != null) {
    b.writeln('  Loud: leak ${dbText(loud['leak'] as num)}, echo ${dbText(loud['echo'] as num)} ${gradeText(loud['grade'] as int)}');
  }
  final bands = r.data['bands'] as List?;
  if (bands != null) {
    b.writeln('  Spare by band:');
    for (final band in bands) {
      final m = band as Map;
      b.writeln('    ${(m['hz'] as num).round().toString().padLeft(5)} Hz  ${dbText(m['spare'] as num)}'
          '${m['noisy'] == 1 ? '  (room too loud)' : ''}');
    }
  }
  if (r.advice.isNotEmpty) b.writeln('  Advice: ${r.advice.replaceAll('\n', ' ')}');
}

void _averageLines(StringBuffer b, SealAverage a) {
  if (a.isFeedback) {
    b.writeln('  Natural fed back at ${dbText(a.values['feedback']!)} over full volume'
        '${a.none > 0 ? ' (${a.none} never did by ${dbText(sealFeedbackTop, digits: 0)}, counted as that)' : ''}');
    return;
  }
  String v(String label, String key) =>
      a.values.containsKey(key) ? '  $label ${dbText(a.values[key]!)}' : '  $label -';
  b.writeln(v('Spare:     ', 'spare'));
  b.writeln(v('Leak:      ', 'leak'));
  b.writeln(v('Echo:      ', 'echo'));
  b.writeln(v('Mics:      ', 'mics'));
  b.writeln(v('Room noise:', 'room'));
  b.writeln(v('Loud echo: ', 'loud_echo'));
  for (var i = 0; i < a.bandHz.length; i++) {
    final s = a.bandSpare[i];
    b.writeln('    ${a.bandHz[i].round().toString().padLeft(5)} Hz  ${s == null ? '-' : dbText(s)}');
  }
  final c = a.gradeCounts['spare']!;
  b.writeln('  Spare grades: ${c[0]} good, ${c[1]} fair, ${c[2]} check');
}
