import 'package:flutter/material.dart';

import '../comm/comm_controller.dart';
import '../comm/hivesight_recording.dart';
import '../comm/hivesight_share.dart';
import 'hivesight_recordings_page.dart' show recordingClock, recordingUses;
import 'hivesight_scan_page.dart';
import 'theme.dart';

/// Scans a recording's code and gets what it points at, telling the person how it went. True if one was added.
Future<bool> scanForRecording(BuildContext context, CommController comm) async {
  final messenger = ScaffoldMessenger.of(context);
  final link = await Navigator.of(context)
      .push<RecordingLink>(MaterialPageRoute(builder: (_) => const HiveSightScanPage(forRecording: true)));
  if (link == null || !context.mounted) return false;
  final said = await getRecordingFromLink(context, comm, link);
  if (said != null) messenger.showSnackBar(SnackBar(content: Text(said)));
  return said != null && said.startsWith('Added');
}

/// Gets the recording a code points at: looks at it first (who made it, how long, what it uses and
/// how big it is) and downloads it only when the person says to. It's checked in full as it's kept,
/// like any import. A failure is shown here, to stay until it's read. Returns what to tell the person,
/// or null if there's nothing more to say.
Future<String?> getRecordingFromLink(BuildContext context, CommController comm, RecordingLink link) async {
  final nav = Navigator.of(context, rootNavigator: true);
  // Looking at it
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const AlertDialog(
      content: Row(
        children: [
          CircularProgressIndicator(),
          SizedBox(width: 20),
          Expanded(child: Text('Looking at the recording…')),
        ],
      ),
    ),
  );
  Recording? looked;
  RecordingException? why;
  try {
    looked = await previewRecording(link);
  } on RecordingException catch (e) {
    why = e;
  } catch (_) {
    // the connection can drop part way through a piece: the dialog must still end
    why = const RecordingException("That link can't be read", unreachable: true);
  }
  if (!context.mounted) return null;
  nav.pop(); // the looking dialog
  // A server that can't be looked at can still be downloaded from, if the person says so
  final blind = why != null && why.message.contains('part of a file');
  if (why != null && !blind) {
    await _failed(context, link, why);
    return null;
  }
  final have = looked != null && (await Recording.imported()).any((r) => r.id == looked!.id);
  if (!context.mounted) return null;
  final go = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(
        looked == null ? 'Download a recording?' : 'Download "${looked.title.isEmpty ? 'Untitled' : looked.title}"?',
      ),
      content: SingleChildScrollView(child: looked == null ? _blind(link) : _about(comm, looked, have)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(have ? 'Download again' : 'Download')),
      ],
    ),
  );
  if (go != true || !context.mounted) return null;
  final dl = Download(link);
  final progress = ValueNotifier<int>(0);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (d) => AlertDialog(
      title: const Text('Downloading'),
      content: ValueListenableBuilder<int>(
        valueListenable: progress,
        builder: (_, n, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(value: _fraction(dl)),
            const SizedBox(height: 8),
            Text(_what(dl)),
            if (!dl.checking && dl.bytesPerSecond > 0) ...[
              const SizedBox(height: 4),
              Text(_speed(dl), style: const TextStyle(color: Kc.muted)),
            ],
          ],
        ),
      ),
      actions: [TextButton(onPressed: dl.cancel, child: const Text('Cancel'))],
    ),
  );
  Recording? got;
  RecordingException? failed;
  try {
    got = await dl.run(() => progress.value++);
  } on RecordingException catch (e) {
    failed = e;
  } catch (_) {
    failed = const RecordingException("The download couldn't be finished");
  }
  progress.dispose();
  if (context.mounted) nav.pop(); // the downloading dialog
  if (failed != null) {
    if (failed.message != 'Cancelled' && context.mounted) await _failed(context, link, failed);
    return null;
  }
  return 'Added "${got!.title}". Play it from HiveSight → Recordings.';
}

Future<void> _failed(BuildContext context, RecordingLink link, RecordingException why) => showDialog<void>(
  context: context,
  builder: (d) => AlertDialog(
    title: const Text("Couldn't get the recording"),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${why.message} (${link.url.host}).'),
        if (why.unreachable) ...[
          const SizedBox(height: 8),
          Text(
            isLocalAddress(link.url.host)
                ? 'This code only works on the same network. Check that both devices are on the same Wi-Fi '
                      'and that the code is still showing on the other one, then scan it again.'
                : 'Check your internet connection, then scan the code again.',
          ),
        ],
      ],
    ),
    actions: [FilledButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
  ),
);

Widget _blind(RecordingLink link) => Column(
  mainAxisSize: MainAxisSize.min,
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Text('From ${link.url.host}.'),
    const SizedBox(height: 8),
    const Text(
      "That link can't be looked at first, so you'd be downloading it without knowing what it is. "
      "It's checked when it arrives, and nothing plays until you agree to what it uses.",
    ),
  ],
);

Widget _about(CommController comm, Recording r, bool have) {
  final known = comm.people[r.authorId]?.name ?? '';
  final author = known.isNotEmpty
      ? known
      : r.authorName.isNotEmpty
      ? r.authorName
      : r.authorShort;
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(known.isEmpty ? 'From $author (${r.authorShort}), someone you don\'t know.' : 'From $author.'),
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
      Text('${recordingClock(r.length)} long, ${_size(r.bytes)}. It uses: ${recordingUses(r)}.'),
      const SizedBox(height: 8),
      Text(
        have ? 'You already have this one.' : 'The signature is right. Nothing plays until you agree to what it uses.',
        style: const TextStyle(color: Kc.muted),
      ),
      if (r.usesLightPulse) ...[
        const SizedBox(height: 8),
        const Text('It has a flashing light pulse.', style: TextStyle(color: Kc.warn)),
      ],
    ],
  );
}

/// How far along the bar is: the download, then the check; null if the length isn't known.
double? _fraction(Download dl) {
  if (dl.checking) return dl.checkTotal <= 0 ? null : (dl.checked / dl.checkTotal).clamp(0.0, 1.0);
  return dl.total <= 0 ? null : (dl.received / dl.total).clamp(0.0, 1.0);
}

String _percent(double? f) => f == null ? '' : ' (${(f * 100).floor()}%)';

String _what(Download dl) => dl.checking
    ? 'Got all ${_size(dl.received)}. Checking the files…${_percent(_fraction(dl))}'
    : dl.total > 0
    ? '${_size(dl.received)} of ${_size(dl.total)}${_percent(_fraction(dl))}'
    : _size(dl.received);

String _speed(Download dl) {
  final mb = dl.bytesPerSecond / (1 << 20);
  final rate = mb >= 1 ? '${mb.toStringAsFixed(1)} MB/s' : '${(dl.bytesPerSecond / 1024).round()} KB/s';
  final left = dl.timeLeft;
  if (left == null) return rate;
  final s = left.inSeconds;
  final t = s >= 3600
      ? '${s ~/ 3600} h ${(s % 3600) ~/ 60} min'
      : s >= 60
      ? '${s ~/ 60} min ${s % 60} s'
      : '$s s';
  return '$rate · about $t left';
}

String _size(int b) => b < 1 << 20
    ? '${(b / 1024).ceil()} KB'
    : b < 1 << 30
    ? '${(b / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(b / (1 << 30)).toStringAsFixed(2)} GB';
