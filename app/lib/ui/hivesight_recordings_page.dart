import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../comm/comm_controller.dart';
import '../comm/hivesight_recording.dart';
import '../comm/hivesight_vessel_facts.dart' show VesselFacts;
import '../comm/hivesight_vessel_toys.dart';
import '../comm/permissions.dart';
import '../comm/rules.dart' show RuleClass;
import 'hivesight_button.dart' show hiveSightSupported, joinEstimLine, offerHiveSightQuiet;
import 'hivesight_get_recording.dart' show scanForRecording;
import 'hivesight_settings_page.dart';
import 'hivesight_share_dialog.dart';
import 'pick_big_files.dart';
import 'theme.dart';

const _channel = MethodChannel('dronelab/hivesight');

/// The recordings imported on this phone, to play in the Vessel's view
/// with no Guide and no network. Experimental.
class HiveSightRecordingsPage extends StatefulWidget {
  final CommController comm;
  const HiveSightRecordingsPage({super.key, required this.comm});

  @override
  State<HiveSightRecordingsPage> createState() => _HiveSightRecordingsPageState();
}

class _HiveSightRecordingsPageState extends State<HiveSightRecordingsPage> {
  List<Recording>? _all;
  
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await Recording.imported();
    if (mounted) setState(() => _all = r);
  }

  /// What an import is doing, for the panel at the top: null when idle.
  String? _stage;
  String _what = '';

  /// How far along the stage is, 0 to 1; null when it can't say.
  double? _fraction;
  DateTime _shown = DateTime.fromMillisecondsSinceEpoch(0);

  /// Shows [stage] at once, and its progress at most every 100 ms.
  void _progress(String stage, double? fraction, {String? what}) {
    final now = DateTime.now();
    final changed = stage != _stage;
    if (!mounted || (!changed && now.difference(_shown).inMilliseconds < 100)) return;
    _shown = now;
    setState(() {
      _stage = stage;
      _fraction = fraction;
      if (what != null) _what = what;
    });
  }

  Future<void> _import() async {
    final messenger = ScaffoldMessenger.of(context);
    final String? path;
    try {
      path = await _pick();
    } on PlatformException catch (e) {
      if (mounted) setState(() => _stage = null);
      messenger.showSnackBar(SnackBar(content: Text("Can't read that file: ${e.message}")));
      return;
    }
    if (path == null) {
      if (mounted) setState(() => _stage = null);
      return;
    }
    final name = path.split(Platform.pathSeparator).last;
    _progress('Checking', 0, what: name);
    try {
      final r = await Recording.import(
        path,
        onProgress: (done, total) =>
            _progress(done >= total ? 'Saving' : 'Checking', total == 0 ? null : done / total),
      );
      messenger.showSnackBar(SnackBar(content: Text('Imported "${r.title}"')));
    } on RecordingException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text("Can't import that: $e")));
    } finally {
      // On Android the picked file is a copy in the cache, and can be gigabytes
      if (Platform.isAndroid) await File(path).parent.delete(recursive: true);
      if (mounted) setState(() => _stage = null);
    }
    await _load();
  }

  /// A path to read the chosen file from. On Android the system's file picker hands over the file by
  /// copying it into the cache in pieces (the file_selector plugin holds a whole file in memory, so
  /// recordings of a few hundred MB crash it).
  Future<String?> _pick() async {
    final r = await pickBigFiles(
      groups: const [XTypeGroup(label: 'Any file')],
      // The copy into the cache is the first wait, and the longest for a big file
      onCopy: (name, done, total) => _progress('Copying', total > 0 ? done / total : null, what: name),
    );
    return r.isEmpty ? null : r.first;
  }

  Future<void> _remove(Recording r) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Remove "${r.title}"?'),
        content: const Text('It is taken off this phone. Import it again to have it back.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Remove')),
        ],
      ),
    );
    if (go != true) return;
    await r.remove();
    await _load();
  }

  bool get _busy => _stage != null;

  /// Where an import has got to: what it's doing to which file, with a bar.
  Widget _importStatus() => Material(
    color: Kc.panel,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_stage == 'Copying'
                ? 'Copying'
                : _stage == 'Saving'
                ? 'Saving'
                : 'Checking'}${_what.isEmpty ? '' : ' $_what'}'
            '${_fraction == null ? '…' : ' (${(_fraction! * 100).floor()}%)'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: _stage == 'Saving' ? null : _fraction),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final all = _all;
    return Scaffold(
      appBar: AppBar(
        title: const Text('HiveSight recordings'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'scan') {
                if (await scanForRecording(context, widget.comm)) await _load();
              } else {
                await showLinkCodeDialog(context);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'scan', child: Text('Get one from a code…')),
              PopupMenuItem(value: 'link', child: Text('Make a code from a link…')),
            ],
          ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton.extended(
            heroTag: 'scanRecording',
            onPressed: _busy
                ? null
                : () async {
                    if (await scanForRecording(context, widget.comm)) await _load();
                  },
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Scan QR Code'),
          ),
          const SizedBox(width: 12),
          FloatingActionButton.extended(
            heroTag: 'importRecording',
            onPressed: _busy ? null : _import,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.file_open_outlined),
            label: Text(_busy ? '${_stage ?? 'Checking'}…' : 'Import…'),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_busy) _importStatus(),
          Expanded(child: _list(all)),
        ],
      ),
    );
  }

  Widget _list(List<Recording>? all) {
    return all == null
          ? const Center(child: CircularProgressIndicator())
          : all.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Experimental. A recording is a HiveSight experience that plays on this phone by itself: '
                'no Guide, no network. Import a .hivesight file, or scan a QR code for one, to have it here.',
                style: TextStyle(color: Kc.muted),
              ),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [for (final r in all) _card(r)],
            );
  }

  Widget _card(Recording r) {
    final who = widget.comm.people[r.authorId]?.name ?? '';
    return ListTile(
      title: Text(r.title.isEmpty ? 'Untitled' : r.title),
      subtitle: Text(
        '${who.isNotEmpty ? who : r.authorName.isNotEmpty ? r.authorName : 'Unknown'}'
        '${who.isEmpty ? ' (${r.authorShort}, someone you don\'t know)' : ''}\n'
        '${_clock(r.length)} · ${_size(r.bytes)} · ${_uses(r)}',
      ),
      isThreeLine: true,
      onTap: () => _play(r),
      trailing: PopupMenuButton<String>(
        onSelected: (v) => switch (v) {
          'remove' => _remove(r),
          'share' => showShareDialog(context, r),
          'sharefile' => _shareFile(r),
          _ => _play(r),
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'play', child: Text('Play')),
          PopupMenuItem(value: 'share', child: Text('Share with a code…')),
          PopupMenuItem(value: 'sharefile', child: Text('Share the file…')),
          PopupMenuItem(value: 'remove', child: Text('Remove')),
        ],
      ),
    );
  }

  /// Hands the file to the system's share panel (mail, Drive, Dropbox, a messenger...), under its title: the
  /// stored file is named by the recording's id, which means nothing to the person who gets it. A copy is shared,
  /// and the last one is cleared away first.
  Future<void> _shareFile(Recording r) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/shared_recordings');
      if (await dir.exists()) await dir.delete(recursive: true);
      await dir.create(recursive: true);
      final title = r.title
          .trim()
          .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
          .replaceAll(RegExp(r'\s+'), ' ');
      final name = title.isEmpty ? 'Recording' : (title.length > 80 ? title.substring(0, 80) : title);
      final copy = '${dir.path}/$name.hivesight';
      messenger.showSnackBar(const SnackBar(content: Text('Getting it ready to share…')));
      await File(r.path).copy(copy);
      messenger.hideCurrentSnackBar();
      await SharePlus.instance.share(
        // The subject is what Drive and mail name the file by, so it carries the extension too
        ShareParams(
          files: [XFile(copy, mimeType: 'application/octet-stream')],
          title: '$name.hivesight',
          subject: '$name.hivesight',
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text("Couldn't share it: $e")));
    }
  }

  Future<void> _play(Recording r) async {
    final messenger = ScaffoldMessenger.of(context);
    final why = await playRecording(context, widget.comm, r);
    if (why != null) messenger.showSnackBar(SnackBar(content: Text(why)));
  }
}

String recordingClock(double s) => _clock(s);

String recordingUses(Recording r) => _uses(r);

String _clock(double s) {
  final n = s.round();
  return '${n ~/ 60}:${(n % 60).toString().padLeft(2, '0')}';
}

String _size(int b) => b < 1 << 20 ? '${(b / 1024).ceil()} KB' : '${(b / (1 << 20)).toStringAsFixed(1)} MB';

String _uses(Recording r) {
  final u = [
    if (r.features.contains('words')) 'words',
    if (r.features.contains('video')) 'video',
    if (r.features.contains('images')) 'pictures',
    if (r.features.contains('voice')) 'voice',
    if (r.features.contains('music')) 'music',
    if (r.features.contains('toys')) 'toys',
    if (r.features.contains('estim')) 'E-stim',
    if (r.usesLightPulse) 'light pulse',
  ];
  return u.isEmpty ? 'settings only' : u.join(', ');
}

/// Play [r] in the Vessel's view, after the person has agreed to what it
/// uses. Returns why not, or null once it's open or was left.
Future<String?> playRecording(BuildContext context, CommController comm, Recording r) async {
  if (!await hiveSightSupported()) return 'HiveSight needs an Android phone with Android 11 or newer';
  final rules = comm.permissions.rules;
  if (rules.policy(RuleClass.hiveSight) == Policy.off) {
    return 'HiveSight is set to Nobody in Setup → Permissions';
  }
  final known = comm.people[r.authorId]?.name ?? '';
  final author = known.isNotEmpty ? known : r.authorName.isNotEmpty ? r.authorName : r.authorShort;
  final stranger = known.isEmpty;
  final allowed = rules.allows(r.authorHex, RuleClass.hiveSight);
  final pulseOk = r.usesLightPulse && rules.rule(RuleClass.hiveSight).ignore & ignoreLightPulse == 0;
  if (!context.mounted) return null;
  final usesVibe = r.features.contains('toys');
  final usesEstim = r.features.contains('estim');
  final usesToys = usesVibe || usesEstim;
  final toysIgnored = rules.rule(RuleClass.hiveSight).ignore & ignoreToys != 0;
  final vibeOff = rules.policy(RuleClass.vibe) == Policy.off;
  final estimOff = rules.policy(RuleClass.estim) == Policy.off;
  final vibePossible = usesVibe && !toysIgnored && !vibeOff;
  final estimPossible = usesEstim && !toysIgnored && !estimOff;
  final toysPossible = vibePossible || estimPossible;
  // Why the box would or wouldn't play it: the same reasons as in a live session (E-stim is never granted by ticking)
  final estimWhy = VesselToys.estimWhy(rules, r.authorHex, comm.phoneEstim).$2;
  // Ticked to begin with for an author already allowed on what it uses (anyone who's been given it before)
  var withToys = (vibePossible && rules.allows(r.authorHex, RuleClass.vibe)) ||
      (estimPossible && rules.allows(r.authorHex, RuleClass.estim));
  // null: cancel; otherwise whether the light pulse is shown
  final choice = await showDialog<bool>(
    context: context,
    builder: (d) => StatefulBuilder(builder: (d, setState) => AlertDialog(
      title: Text(r.title.isEmpty ? 'Play this recording?' : 'Play "${r.title}"?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              stranger
                  ? 'From $author (${r.authorShort}), someone you don\'t know.'
                  : 'From $author.',
            ),
            const SizedBox(height: 8),
            if (r.description.trim().isNotEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: Kc.raised, borderRadius: BorderRadius.circular(8)),
                child: Text(r.description.trim()),
              ),
              const SizedBox(height: 8),
            ],
            Text('${_clock(r.length)} long. It uses: ${_uses(r)}.'),
            if (!allowed) ...[
              const SizedBox(height: 8),
              Text('Playing it allows $author on HiveSight in Setup → Permissions.'),
            ],
            if (r.usesLightPulse) ...[
              const SizedBox(height: 8),
              Text(
                pulseOk
                    ? 'It has a flashing light pulse. Flashing lights can trigger seizures in people with '
                          'photosensitive epilepsy. Don\'t play it with the light pulse if that might be you.'
                    : 'It has a flashing light pulse, but "Ignore light pulses" is on in Setup → Permissions → '
                          'HiveSight, so it won\'t be shown.',
                style: TextStyle(color: pulseOk ? Kc.warn : Kc.muted),
              ),
            ],
            if (usesToys) ...[
              const SizedBox(height: 8),
              if (toysPossible)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: withToys,
                  onChanged: (v) => setState(() => withToys = v ?? false),
                  title: const Text('Use my toys'),
                  subtitle: Text(
                    '${vibePossible ? 'It drives toys on your unit. Ticking this allows $author on Vibe in Setup → Permissions. ' : ''}'
                    'Whatever it has playing stops when it ends or you leave.',
                  ),
                )
              else
                Text(
                  toysIgnored
                      ? 'It uses toys, but "Ignore toys" is on in Setup → Permissions → HiveSight, so they won\'t play.'
                      : usesVibe
                      ? 'It uses toys, but Vibe is set to Nobody in Setup → Permissions, so they won\'t play.'
                      : 'It uses your E-stim box, but E-stim is set to Nobody in Setup → Permissions, so it won\'t play.',
                  style: const TextStyle(color: Kc.muted),
                ),
              if (usesEstim && !toysIgnored) ...[
                const SizedBox(height: 4),
                const Text('E-stim', style: TextStyle(fontWeight: FontWeight.bold)),
                Text(
                  estimWhy == ''
                      ? 'It runs your E-stim box if you tick Use my toys: $author is on your E-stim list. Your own maximum '
                          'and ramp limit still apply, and STOP stops it.'
                      : '${joinEstimLine(estimWhy, author)} It will not run your E-stim box.',
                  style: TextStyle(color: estimWhy == '' ? Kc.warn : Kc.muted),
                ),
              ],
            ],
            const SizedBox(height: 8),
            const Text('Long-press for the controls, which include leaving.', style: TextStyle(color: Kc.muted)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        if (pulseOk) TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Play without the pulse')),
        FilledButton(
          onPressed: () => Navigator.pop(d, pulseOk),
          child: Text(pulseOk ? 'Play with the pulse' : 'Play'),
        ),
      ],
    )),
  );
  if (choice == null || !context.mounted) return null;
  // Left part way before: carry on from there, or begin again
  var from = 0.0;
  try {
    final saved = await _channel.invokeMethod<double>('resumePosition', {'id': r.id}) ?? 0.0;
    if (saved > 5 && saved < r.length - 5 && context.mounted) {
      final go = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Carry on?'),
          content: Text('You left this at ${_clock(saved)} of ${_clock(r.length)}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Start again')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: Text('Carry on from ${_clock(saved)}')),
          ],
        ),
      );
      if (go == null) return null;
      if (go) from = saved;
    }
  } on PlatformException {
    // no saved place
  }
  if (!context.mounted) return null;
  if (!await offerHiveSightQuiet(context)) return null;
  if (!allowed) await comm.permissions.grant(r.authorHex, known.isNotEmpty ? known : r.authorShort, {RuleClass.hiveSight});
  withToys = withToys && toysPossible;
  if (withToys && vibePossible && !rules.allows(r.authorHex, RuleClass.vibe)) {
    await comm.permissions.grant(r.authorHex, known.isNotEmpty ? known : r.authorShort, {RuleClass.vibe});
  }
  // Toys go to our unit as this author's, under the Vibe permissions, with the unit's lease
  final toys = withToys ? VesselToys(comm, r.authorHex, _channel, estim: true) : null;
  final facts = VesselFacts(comm, _channel, toys);
  // The wearer's STOP (screen, unit or controller button) stops every toy and also pauses the recording
  var stopsSeen = comm.wearerStops;
  void onWearerStop() {
    if (comm.wearerStops == stopsSeen) return;
    stopsSeen = comm.wearerStops;
    _channel.invokeMethod<void>('pauseNow').catchError((_) {});
  }

  comm.addListener(onWearerStop);
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'closed':
        comm.removeListener(onWearerStop);
        toys?.dispose();
        facts.dispose();
        comm.setVesselView(false);
      case 'toys':
        toys?.onCommand(call.arguments as String);
      case 'toysStop':
        toys?.stop();
    }
  });
  try {
    await _channel.invokeMethod<void>('play', {
      'timeline': await r.stageTimeline(),
      'story': r.isStory,
      'id': r.id,
      'from': from,
      'file': r.path,
      'media': jsonEncode(r.mediaRanges),
      'title': r.title,
      'author': author,
      'name': comm.server.username,
      'lightPulse': choice,
      'toys': withToys,
      'description': r.description.trim(),
      'length': r.length.round(),
      // The wait before it starts, with a countdown
      'delay': await HiveSightSettings.startDelay(),
      // What to do at the end of one that stops there: wait, or begin again after a gap (in seconds, 0: wait)
      'loopGap': await HiveSightSettings.loopAtEnd() ? await HiveSightSettings.loopGap() : 0,
    });
    comm.setVesselView(true);
  } on PlatformException catch (e) {
    toys?.dispose();
    facts.dispose();
    return e.message ?? "Couldn't open HiveSight";
  }
  return null;
}
