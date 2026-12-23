import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'windows_file_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../comm/board_link.dart';
import '../comm/comm_controller.dart';
import '../comm/device_info.dart';
import '../comm/remote_model.dart';
import '../comm/seal_insights.dart';
import '../comm/seal_results.dart';
import 'theme.dart';
import 'widgets.dart';

/// Setup → Display unit → General Setup → Seal Test: runs the unit's seal
/// test (core/audio/seal_test.c) from the app, says what to do as the
/// display does, shows the results, keeps the last few to step through and
/// average, and makes a report to save or send, with what About shows.
class SealTestPage extends StatefulWidget {
  final CommController comm;
  const SealTestPage({super.key, required this.comm});

  @override
  State<SealTestPage> createState() => _SealTestPageState();
}

// The unit's phases (seal_phase_t)
const _idle = 0, _quiet = 1, _noise = 2, _voice = 3, _done = 4, _bands = 5, _loud = 6, _feedback = 7;

const _device = MethodChannel('dronelab/device');

class _SealTestPageState extends State<SealTestPage> {
  late final RemoteModel _model;
  BoardLink get _board => widget.comm.board;

  int _mode = sealFull;       // what Start runs: the full test or the feedback check
  bool _reportAll = false;    // the report is of every unit, not the one showing
  List<SealUnit> _units = [];
  String? _viewId;            // the unit whose results show
  Map<String, dynamic>? _about;     // the connected unit's GET /api/about, with "name"
  final _comment = TextEditingController();
  int _shown = 0;             // which run, newest first
  bool _average = false;
  int? _prev;                 // the phase last time, to see a test finish
  bool _sharing = false;

  Map<String, dynamic>? get _seal => _model.state['seal'] as Map<String, dynamic>?;
  int get _phase => (_seal?['phase'] as int?) ?? _idle;
  bool get _running => _phase != _idle && _phase != _done;
  bool get _up => _board.state == BoardState.connected && _board.status != null;

  /// The connected unit's id: its Bluetooth MAC, or its name on firmware that doesn't say.
  String? get _currentId {
    final mac = _about?['bt_mac'] as String?;
    if (mac != null) return mac;
    final n = _board.name;
    return n == null ? null : 'name:$n';
  }

  SealUnit? get _unit {
    for (final u in _units) {
      if (u.id == _viewId) return u;
    }
    return null;
  }

  List<SealRun> get _runs => _unit?.runs ?? const [];

  /// The unit tested most recently.
  String? get _latestId {
    SealUnit? best;
    for (final u in _units) {
      if (u.runs.isEmpty) continue;
      if (best == null || u.runs.first.at.isAfter(best.runs.first.at)) best = u;
    }
    return best?.id ?? _units.firstOrNull?.id;
  }

  @override
  void initState() {
    super.initState();
    _model = RemoteModel(_board)
      ..active = true
      ..addListener(_changed);
    _board.addListener(_onBoard);
    SealHistory.load().then((r) {
      if (!mounted) return;
      setState(() => _units = r);
      _identify();
    });
  }

  void _onBoard() {
    if (!_up) {
      _about = null;
    } else if (_about == null) {
      _identify();
    }
  }

  /// Who's connected, so the results go under the right unit.
  Future<void> _identify() async {
    if (!_up) return;
    final about = await _fetchAbout();
    if (!mounted) return;
    setState(() {
      _about = about;
      // Look at the connected unit's results to begin with, or, if it has none yet, the last unit tested
      if (_viewId == null || _unit == null) {
        _viewId = _units.any((u) => u.id == _currentId) ? _currentId : _latestId;
        _comment.text = _unit?.comment ?? '';
      }
    });
  }

  Future<Map<String, dynamic>> _fetchAbout() async {
    Map<String, dynamic> about = {};
    try {
      final a = await _board.request('GET', '/api/about');
      if (a.status == 200) about = jsonDecode(a.body) as Map<String, dynamic>;
    } catch (_) {}
    about['name'] = _board.name ?? 'Display unit';
    return about;
  }

  @override
  void dispose() {
    _board.removeListener(_onBoard);
    _comment.dispose();
    _model.removeListener(_changed);
    _model.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final p = _seal == null ? null : _phase;
    // A test's finished when the phase gets to Done from one that ran, however it was started
    if (p == _done && _prev != null && _prev != _done && _prev != _idle) _record();
    _prev = p;
    setState(() {});
  }

  Future<void> _record() async {
    final data = Map<String, dynamic>.from(_seal!)
      ..remove('phase')
      ..remove('left')
      ..remove('gain');
    if (data['mode'] == 0) return;      // the quick test, started on the unit: not kept
    final about = await _fetchAbout();
    if (!mounted) return;
    final id = (about['bt_mac'] as String?) ?? _currentId;
    if (id == null) return;
    setState(() {
      _about = about;
      var unit = _units.where((u) => u.id == id).firstOrNull;
      if (unit == null) {
        unit = SealUnit(id, about['name'] as String);
        _units = [..._units, unit];
      }
      unit.name = about['name'] as String;
      unit.runs = [SealRun(DateTime.now(), data, about), ...unit.runs].take(sealKeep).toList();
      _viewId = id;
      _comment.text = unit.comment;
      _shown = 0;
      _average = false;
    });
    SealHistory.save(_units);
  }

  void _say(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<void> _start() async {
    await _model.command('seal', {'start': _mode + 1});
  }

  Future<void> _stop() async {
    await _model.command('seal', {'start': 0});
  }

  Future<void> _deleteUnit() async {
    final unit = _unit;
    if (unit == null) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete ${unit.label}?'),
        content: Text('Its ${unit.runs.length} result${unit.runs.length == 1 ? '' : 's'} and its comment go from this '
            'phone. Test it again and it starts afresh.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() {
      _units = [for (final u in _units) if (u.id != unit.id) u];
      _viewId = _units.any((u) => u.id == _currentId) ? _currentId : _latestId;
      _comment.text = _unit?.comment ?? '';
      _shown = 0;
      _average = false;
    });
    SealHistory.save(_units);
  }

  Future<void> _deleteRun(SealRun run) async {
    final unit = _unit;
    if (unit == null) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this run?'),
        content: Text('The ${run.modeName.toLowerCase()} test of ${_when(run.at)} goes from this phone, and from the '
            "unit's averages and report."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() {
      unit.runs = [for (final r in unit.runs) if (!identical(r, run)) r];
      _shown = _shown.clamp(0, unit.runs.isEmpty ? 0 : unit.runs.length - 1);
      _average = false;
    });
    SealHistory.save(_units);
  }

  void _pick(String id) {
    setState(() {
      _viewId = id;
      _comment.text = _unit?.comment ?? '';
      _shown = 0;
      _average = false;
    });
  }

  void _commentChanged(String text) {
    final u = _unit;
    if (u == null) return;
    u.comment = text;
    SealHistory.save(_units);
  }

  // ----- The report -----

  /// A unit's part of a report: as it is now if it's the one connected, else as it was at its last run.
  Future<SealReportUnit> _reportUnit(SealUnit unit) async {
    final connected = _up && unit.id == _currentId;
    final st = connected ? _board.status : null;
    return SealReportUnit(
      unit,
      about: connected ? await _fetchAbout() : unit.runs.firstOrNull?.about,
      firmware: connected ? _board.firmware : null,
      board: connected ? _board.model : null,
      statusBattery: st?.battery,
      statusCharging: st?.charging,
    );
  }

  Future<String> _report() async {
    final (os, device) = await readPhoneInfo();
    final app = await PackageInfo.fromPlatform();
    final units = _reportAll && _units.length > 1 ? _units : [_unit!];
    return sealReport(SealReportApp(app.version, os, device), [for (final u in units) await _reportUnit(u)]);
  }

  String get _fileName {
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${_reportAll && _units.length > 1 ? 'dronelab-seal-tests' : 'dronelab-seal-test'}-${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}.txt';
  }

  /// Hand the report to the share panel: mail, Drive, a messenger, Save to files.
  Future<void> _share() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      final text = await _report();
      final name = _fileName;
      if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
        await _saveAs(text, name);
      } else {
        final dir = await getTemporaryDirectory();
        final file = File('${dir.path}/$name');
        await file.writeAsString(text);
        await SharePlus.instance.share(ShareParams(
          files: [XFile(file.path, mimeType: 'text/plain')],
          subject: 'DroneLab Seal Test report',
          text: 'My DroneLab Seal Test report.',
        ));
      }
    } catch (e) {
      if (mounted) _say("Couldn't make the report: $e");
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  /// Save it on this phone (Downloads) or computer.
  Future<void> _save() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      final text = await _report();
      final name = _fileName;
      if (Platform.isAndroid) {
        final where = await _device.invokeMethod<String>('saveDownload', {
          'name': name,
          'mime': 'text/plain',
          'bytes': Uint8List.fromList(utf8.encode(text)),
        });
        if (where != null) {
          if (mounted) _say('Saved to $where');
        } else {
          // Android before 10 has no easy way: the share panel has Save too
          await _share();
        }
      } else {
        await _saveAs(text, name);
      }
    } catch (e) {
      if (mounted) _say("Couldn't save it: $e");
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _saveAs(String text, String name) async {
    final where = await saveLocationSafe(
      suggestedName: name,
      groups: const [XTypeGroup(label: 'Text', extensions: ['txt'])],
    );
    if (where == null) return;
    await File(where).writeAsString(text);
    if (mounted) _say('Saved ${where.split(Platform.pathSeparator).last}');
  }

  // ----- Page -----

  @override
  Widget build(BuildContext context) {
    final speaker = widget.comm.boardSettings?.hasSpeaker ?? true;
    final seal = _seal;
    Widget body;
    if (!_up) {
      body = const Panel(children: [PanelRow(title: 'Connect to the unit to run the test')]);
    } else if (!speaker || (_model.hasState && seal == null)) {
      body = const Panel(children: [
        PanelRow(
          title: 'This unit has no seal test',
          subtitle: 'It needs the speaker housing, and the firmware to match',
        ),
      ]);
    } else if (!_model.hasState) {
      body = const Panel(children: [PanelRow(title: 'Asking the unit...')]);
    } else {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader('Run the test'),
        if (_about != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('On ${_about!['name']}${_about!['bt_mac'] != null ? '  (${_about!['bt_mac']})' : ''}',
                style: const TextStyle(color: Kc.muted, fontSize: 13)),
          ),
        _controls(),
      ]);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Seal Test')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 8, bottom: 4),
            child: Text(
              "Checks how loud the unit's voice effects can go before they feed back. "
              'It plays a hiss through the speaker and listens with the microphones, as the unit does on its own '
              'Seal Test page. If someone has trouble with the sound, run it a few times and send the report.',
              style: TextStyle(color: Kc.muted, fontSize: 13),
            ),
          ),
          body,
          // What's kept stays here to look at, and send, with no unit connected
          if (_unit != null && !_running) ...[
            const SectionHeader('Results'),
            _results(),
          ],
        ],
      ),
    );
  }

  Widget _controls() {
    final phase = _phase;
    if (_running) return _progress(phase);
    final full = _mode == sealFull;
    return Panel(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: SegmentedButton<int>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: sealFull, label: Text('Full test')),
            ButtonSegment(value: sealFeedback, label: Text('Feedback check')),
          ],
          selected: {_mode},
          onSelectionChanged: (s) => setState(() => _mode = s.first),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Text(
          full
              ? 'Five times over, band by band, then loud: about a minute. It shows how far over full volume the voice can go before it feeds back, and which pitch would go first.'
              : 'The real thing: it turns Natural up until it actually feeds back, then stops. About 15 seconds, and it squeals briefly.',
          style: const TextStyle(color: Kc.muted, fontSize: 13),
        ),
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Text(
          'Put the mask on, as it is worn, somewhere quiet, and stay quiet until it asks you to speak. '
          'The speaker makes a noise, and the sound player and the voice effect stop meanwhile.',
          style: TextStyle(color: Kc.muted, fontSize: 13),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: FilledButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.play_arrow),
          label: Text(_runs.isEmpty ? 'Start the test' : 'Run it again'),
        ),
      ),
    ]);
  }

  /// What the display shows while it runs, as big: what to do, and the seconds left.
  Widget _progress(int phase) {
    final left = (_seal?['left'] as int?) ?? 0;
    final speak = phase == _voice;
    final (title, about) = switch (phase) {
      _quiet => ('Quiet', 'Listening to the room.'),
      _noise => ('Quiet', 'Playing the test noise.'),
      _voice => ('Say\n"aaah"', 'Hold it steady, as you talk, until the count ends.'),
      _bands => ('Quiet', 'Playing the noise one band of pitches at a time.'),
      _loud => ('Quiet', 'Playing the noise loud, to hear rattles.'),
      _feedback => ('Quiet', 'Turning the voice up until it feeds back.'),
      _ => ('', ''),
    };
    return Panel(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Column(children: [
          Text(phase == _feedback || _mode == sealFeedback ? 'FEEDBACK CHECK' : 'FULL TEST', style: Kc.term(13, color: Kc.muted)),
          const SizedBox(height: 8),
          Text(title,
              textAlign: TextAlign.center,
              style: Kc.term(34, color: speak ? Kc.pink : Colors.white)),
          const SizedBox(height: 4),
          Text(phase == _feedback ? '${(_seal?['gain'] as num?)?.round() ?? 0} dB' : '$left',
              style: Kc.term(44, color: speak ? Kc.pink : Colors.white)),
          const SizedBox(height: 8),
          Text(about, textAlign: TextAlign.center, style: const TextStyle(color: Kc.muted)),
          const SizedBox(height: 16),
          const LinearProgressIndicator(color: Kc.green, backgroundColor: Kc.line),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: OutlinedButton.icon(onPressed: _stop, icon: const Icon(Icons.stop), label: const Text('Stop')),
      ),
    ]);
  }

  Widget _results() {
    final avg = _average;
    final unit = _unit!;
    final noRuns = unit.runs.isEmpty;
    final run = noRuns ? null : _runs[_shown.clamp(0, _runs.length - 1)];
    if (run == null) {
      // Every run's been deleted, but the unit and its comment are kept
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Panel(children: [
          PanelRow(title: unit.label, subtitle: 'No results kept. Run the test to add some.'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: TextField(
              controller: _comment,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              onChanged: _commentChanged,
              decoration: const InputDecoration(labelText: 'Comments', border: OutlineInputBorder()),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Center(
          child: OutlinedButton.icon(
            onPressed: _deleteUnit,
            icon: const Icon(Icons.delete_outline, color: Kc.softRed),
            label: const Text('Delete this unit'),
          ),
        ),
      ]);
    }
    // The connected unit has none of its own yet: say so, as the list is of the others
    final fresh = _up && _currentId != null && !_units.any((u) => u.id == _currentId);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (fresh)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('No results for ${_about?['name'] ?? 'this unit'} yet. These are the units tested before: pick one below.',
              style: const TextStyle(color: Kc.muted, fontSize: 13)),
        ),
      Panel(children: [
        if (_units.length > 1 || unit.id != _currentId)
          PanelRow(
            title: 'Unit',
            trailing: [
              Flexible(
                child: DropdownButton<String>(
                  value: unit.id,
                  isExpanded: true,
                  underline: const SizedBox.shrink(),
                  dropdownColor: Kc.raised,
                  onChanged: (id) {
                    if (id != null) _pick(id);
                  },
                  items: [
                    for (final u in _units)
                      DropdownMenuItem(
                        value: u.id,
                        child: Text('${u.label}${u.id == _currentId ? '  \u00B7 connected' : ''}',
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                ),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: TextField(
            controller: _comment,
            minLines: 1,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            onChanged: _commentChanged,
            decoration: const InputDecoration(
              labelText: 'Comments',
              hintText: 'Sealed or not, who it is for...',
              border: OutlineInputBorder(),
            ),
          ),
        ),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        IconButton(
          tooltip: 'Newer',
          icon: const Icon(Icons.chevron_left),
          onPressed: avg || _shown <= 0 ? null : () => setState(() => _shown--),
        ),
        Expanded(
          child: Text(
            avg
                ? 'Average of ${_runs.length} run${_runs.length == 1 ? '' : 's'}'
                : 'Run ${_shown + 1} of ${_runs.length}  ·  ${run.modeName}  ·  ${_when(run.at)}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        IconButton(
          tooltip: 'Older',
          icon: const Icon(Icons.chevron_right),
          onPressed: avg || _shown >= _runs.length - 1 ? null : () => setState(() => _shown++),
        ),
      ]),
      if (avg) ..._averagePanels() else _runPanel(run),
      const SizedBox(height: 12),
      Wrap(alignment: WrapAlignment.center, spacing: 12, runSpacing: 8, children: [
        if (_runs.length > 1)
          OutlinedButton.icon(
            onPressed: () => setState(() => _average = !_average),
            icon: Icon(avg ? Icons.list : Icons.functions),
            label: Text(avg ? 'Back to the runs' : 'Average of all'),
          ),
        if (!avg)
          OutlinedButton.icon(
            onPressed: () => _deleteRun(run),
            icon: const Icon(Icons.delete_outline, color: Kc.softRed),
            label: const Text('Delete this run'),
          ),
        OutlinedButton.icon(
          onPressed: _deleteUnit,
          icon: const Icon(Icons.delete_outline, color: Kc.softRed),
          label: const Text("Delete this unit's results"),
        ),
      ]),
      const SectionHeader('Report'),
      Panel(children: [
        if (_units.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: false, label: Text(unit.name, overflow: TextOverflow.ellipsis)),
                ButtonSegment(value: true, label: Text('All ${_units.length} units')),
              ],
              selected: {_reportAll},
              onSelectionChanged: (s) => setState(() => _reportAll = s.first),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            'A text file with ${_reportAll && _units.length > 1 ? 'every unit\'s' : 'this unit\'s'} results and comments, the app and phone, and the unit: '
            'its firmware, board, MAC addresses, uptime and battery. Send it with the share panel (email, a messenger, Drive), '
            'or keep it on the phone.',
            style: const TextStyle(color: Kc.muted, fontSize: 13),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Wrap(spacing: 12, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: _sharing ? null : _share,
              icon: const Icon(Icons.ios_share),
              label: Text(Platform.isAndroid || Platform.isIOS ? 'Share the report' : 'Save the report'),
            ),
            if (Platform.isAndroid)
              OutlinedButton.icon(
                onPressed: _sharing ? null : _save,
                icon: const Icon(Icons.download_outlined),
                label: const Text('Save to Downloads'),
              ),
          ]),
        ),
      ]),
    ]);
  }

  static String _when(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }

  Color _gradeColor(int g) => switch (g) { 0 => Kc.green, 1 => Colors.amber, 2 => Kc.softRed, _ => Kc.muted };

  Widget _row(String title, String value, {int? grade, String? subtitle, VoidCallback? onTap}) => PanelRow(
        title: title,
        subtitle: subtitle,
        onTap: onTap,
        trailing: [
          Text(value, style: Kc.term(16)),
          if (grade != null && grade < 3) ...[
            const SizedBox(width: 10),
            SizedBox(
              width: 52,
              child: Text(gradeText(grade),
                  style: TextStyle(color: _gradeColor(grade), fontWeight: FontWeight.w700)),
            ),
          ],
          if (onTap != null) const Icon(Icons.chevron_right, color: Kc.muted, size: 20) else const SizedBox(width: 8),
        ],
      );

  /// What a result measures, and what this run's says: a sheet from the bottom.
  void _explain(SealExplanation? e) {
    if (e == null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Kc.panel,
      builder: (sheet) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        builder: (context, scroll) => ListView(
          controller: scroll,
          padding: EdgeInsets.fromLTRB(20, 16, 20, 24 + MediaQuery.paddingOf(context).bottom),
          children: [
            Row(children: [
              Expanded(child: Text(e.title, style: Kc.term(20, color: Kc.green))),
              Text(e.value, style: Kc.term(20)),
              if (e.grade != null) ...[
                const SizedBox(width: 10),
                Text(gradeText(e.grade!), style: TextStyle(color: _gradeColor(e.grade!), fontWeight: FontWeight.w700)),
              ],
            ]),
            const SizedBox(height: 14),
            const Text('What it measures', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(e.what, style: const TextStyle(color: Kc.muted)),
            const SizedBox(height: 14),
            const Text('How it is graded', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(e.scale, style: const TextStyle(color: Kc.muted)),
            if (e.insights.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text('What this run says', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              for (final line in e.insights)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Padding(padding: EdgeInsets.only(top: 2, right: 8), child: Icon(Icons.circle, size: 6, color: Kc.green)),
                    Expanded(child: Text(line)),
                  ]),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _runPanel(SealRun r) {
    if (r.isFeedback) {
      final none = r.feedbackDb == null;
      final v = r.feedbackValue;
      return Panel(children: [
        _row('Feedback', none ? 'none by ${dbText(sealFeedbackTop, digits: 0)}' : dbText(v, digits: 0),
            grade: none ? 0 : v >= 6 ? 0 : v >= 0 ? 1 : 2,
            subtitle: none ? 'It never fed back' : 'Natural fed back at this level over full volume',
            onTap: () => _explain(explainSeal('feedback', r, _unit!, _units))),
        if (r.advice.isNotEmpty) _advice(r.advice),
      ]);
    }
    if (r.skipped) {
      return Panel(children: [
        const PanelRow(title: 'It could not be measured'),
        if (r.advice.isNotEmpty) _advice(r.advice),
      ]);
    }
    final g = r.grades;
    int? gr(int at) => g.length > at ? g[at] : null;
    final lr = r.data['leak_range'] as List?, er = r.data['echo_range'] as List?;
    final loud = r.data['loud'] as Map?;
    final bands = (r.data['bands'] as List?)?.cast<Map>();
    final worst = bands == null || bands.isEmpty
        ? null
        : bands.cast<Map>().reduce((a, b) => (a['spare'] as num) <= (b['spare'] as num) ? a : b);
    return Panel(children: [
      _row('Spare', dbText(r.num_('spare') ?? 0, digits: 0),
          grade: gr(3),
          onTap: () => _explain(explainSeal('spare', r, _unit!, _units)),
          subtitle: worst == null
              ? 'How far over full volume it can go before it feeds back'
              : 'Feeds back first at ${((worst['hz'] as num) / 1000).toStringAsFixed(1)} kHz'),
      _row('Leak', dbText(r.num_('leak') ?? 0, digits: 0),
          grade: gr(0),
          onTap: () => _explain(explainSeal('leak', r, _unit!, _units)),
          subtitle: lr == null ? 'The speaker in the microphones' : 'Between ${dbText(lr[0] as num, digits: 0)} and ${dbText(lr[1] as num, digits: 0)}'),
      _row('Echo', dbText(r.num_('echo') ?? 0, digits: 0),
          grade: gr(1),
          onTap: () => _explain(explainSeal('echo', r, _unit!, _units)),
          subtitle: er == null ? 'What is left after echo cancelling' : 'Between ${dbText(er[0] as num, digits: 0)} and ${dbText(er[1] as num, digits: 0)}'),
      if (loud != null)
        _row('Loud', dbText(loud['echo'] as num, digits: 0),
            grade: loud['grade'] as int,
            subtitle: 'Echo with the noise near full volume',
            onTap: () => _explain(explainSeal('loud', r, _unit!, _units))),
      if (g.length > 2 && g[2] == 3)
        const PanelRow(title: 'Mics', subtitle: 'Not measured')
      else
        _row('Mics', dbText(r.num_('mics') ?? 0, digits: 0),
            grade: gr(2),
            subtitle: 'One microphone against the other, on your voice',
            onTap: () => _explain(explainSeal('mics', r, _unit!, _units))),
      _row('Room', dbText(r.num_('room') ?? 0, digits: 0),
          subtitle: 'How loud the room was', onTap: () => _explain(explainSeal('room', r, _unit!, _units))),
      if (bands != null && bands.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
          child: Text('Spare, band by band', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
        for (var i = 0; i < bands.length; i++)
          InkWell(
            onTap: () => _explain(explainBand(i, r, _unit!, _units)),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
              child: Row(children: [
                SizedBox(width: 70, child: Text('${(bands[i]['hz'] as num).round()} Hz', style: const TextStyle(color: Kc.muted))),
                Expanded(child: Text(dbText(bands[i]['spare'] as num, digits: 0), style: Kc.term(14))),
                if (bands[i]['noisy'] == 1) const Text('room too loud  ', style: TextStyle(color: Kc.muted, fontSize: 12)),
                const Icon(Icons.chevron_right, color: Kc.muted, size: 20),
              ]),
            ),
          ),
        const SizedBox(height: 8),
      ],
      if (r.advice.isNotEmpty) _advice(r.advice),
    ]);
  }

  Widget _advice(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
        child: Text(text, style: const TextStyle(color: Kc.muted)),
      );

  List<Widget> _averagePanels() {
    final avgs = sealAverages(_runs);
    if (avgs.isEmpty) return const [Panel(children: [PanelRow(title: 'Nothing that was measured to average')])];
    return [
      for (final a in avgs)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Panel(children: [
            PanelRow(title: a.modeName, subtitle: '${a.runs} run${a.runs == 1 ? '' : 's'} measured'),
            if (a.isFeedback)
              _row('Feedback', dbText(a.values['feedback']!, digits: 1),
                  subtitle: a.none > 0 ? '${a.none} never fed back by ${dbText(sealFeedbackTop, digits: 0)}, counted as that' : null),
            for (final (label, key) in const [
              ('Spare', 'spare'),
              ('Leak', 'leak'),
              ('Echo', 'echo'),
              ('Mics', 'mics'),
              ('Room', 'room'),
            ])
              if (a.values[key] != null)
                _row(label, dbText(a.values[key]!), subtitle: _counts(a, key)),
            if (a.values['loud_echo'] != null) _row('Loud', dbText(a.values['loud_echo']!)),
            if (a.mode == sealFull && a.bandHz.isNotEmpty) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
                child: Text('Spare, band by band', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
              for (var i = 0; i < a.bandHz.length; i++)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
                  child: Row(children: [
                    SizedBox(width: 70, child: Text('${a.bandHz[i].round()} Hz', style: const TextStyle(color: Kc.muted))),
                    Text(a.bandSpare[i] == null ? '-' : dbText(a.bandSpare[i]!), style: Kc.term(14)),
                  ]),
                ),
              const SizedBox(height: 8),
            ],
          ]),
        ),
    ];
  }

  String? _counts(SealAverage a, String key) {
    final c = a.gradeCounts[key];
    if (c == null || c.every((n) => n == 0)) return null;
    return '${c[0]} good, ${c[1]} fair, ${c[2]} check';
  }
}
