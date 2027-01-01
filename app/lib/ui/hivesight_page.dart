import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../comm/comm_controller.dart';
import '../comm/hivesight_invite.dart';
import '../comm/hivesight_recording.dart';
import '../comm/hivesight_guide.dart' show HiveSightGuide;
import 'guide/recordings_manager.dart' show RecordingsManagerPage;
import 'hivesight_button.dart' show joinHiveSight;
import 'hivesight_guide_page.dart' show HiveSightGuidePage;
import 'hivesight_recordings_page.dart';
import 'hivesight_get_recording.dart';
import 'hivesight_scan_page.dart';
import 'hivesight_settings_page.dart';
import 'theme.dart';

/// The tab's own icon before its name, as on the other tabs
const _title = Row(children: [
  Icon(Icons.visibility_outlined, color: Kc.green, size: 22),
  SizedBox(width: 10),
  Text('HiveSight'),
]);

/// HiveSight on a Vessel's phone: the way into everything it does. Each
/// function is a [_Entry] in a section; add one to the lists in [build].
class HiveSightPage extends StatefulWidget {
  final CommController comm;
  const HiveSightPage({super.key, required this.comm});

  @override
  State<HiveSightPage> createState() => _HiveSightPageState();
}

class _HiveSightPageState extends State<HiveSightPage> {
  /// The last session joined: who, from, and the invitation, while it lasts.
  ({String who, String from, HiveSightInvite invite})? _last;
  int? _recordings;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final parts = prefs.getString('hiveSightLast')?.split('\n');
    final i = parts == null || parts.length < 3 ? null : HiveSightInvite.parse(parts.sublist(2).join('\n'));
    final n = (await Recording.imported()).length;
    if (!mounted) return;
    setState(() {
      _last = i == null || i.expired ? null : (who: parts![0], from: parts[1], invite: i);
      _recordings = n;
    });
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    _load();
  }

  Future<void> _join(HiveSightInvite i, {String who = '', String from = '', bool fromCode = false}) async {
    final messenger = ScaffoldMessenger.of(context);
    final why = await joinHiveSight(context, widget.comm, i, who: who, from: from, fromCode: fromCode);
    if (why != null) messenger.showSnackBar(SnackBar(content: Text(why)));
  }

  /// The scanner (mobile_scanner) has no desktop plugin.
  static final _canScan = Platform.isAndroid || Platform.isIOS;

  Future<void> _scan() async {
    final scanned = await Navigator.of(context).push<HiveSightInvite>(MaterialPageRoute(builder: (_) => const HiveSightScanPage()));
    if (scanned == null || !mounted) return;
    await _join(scanned, fromCode: true);
  }

  @override
  Widget build(BuildContext context) {
    final last = _last;
    return Scaffold(
      appBar: AppBar(title: _title),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Experimental. Put the phone in a headset and be guided: live by a Guide, or by a recording that plays on its own.',
              style: TextStyle(color: Kc.muted),
            ),
          ),
          const _Heading('Be Guided (Live Sessions)'),
          _Entry(
            icon: Icons.login,
            title: last == null ? 'Join a session' : 'Join the last session again',
            subtitle: last == null
                ? "Open an invitation: it comes as a text, with a Join button"
                : 'From ${last.from.isEmpty ? 'your Guide' : last.from}, until ${HiveSightInvite.clock(last.invite.expires)}',
            onTap: last == null ? null : () => _join(last.invite, who: last.who, from: last.from, fromCode: last.who.isEmpty),
          ),
          if (_canScan)
          _Entry(
            icon: Icons.qr_code_scanner,
            title: "Scan a Guide's code",
            subtitle: 'Join a session on this network from the code on the Guide\'s screen',
            onTap: _scan,
          ),
          const _Heading('Recordings'),
          _Entry(
            icon: Icons.play_circle_outline,
            title: 'Recordings',
            subtitle: switch (_recordings) {
              null => '',
              0 => 'Import a .hivesight file to play it here',
              1 => '1 recording on this phone',
              final n => '$n recordings on this phone',
            },
            onTap: () => _open(HiveSightRecordingsPage(comm: widget.comm)),
          ),
          if (_canScan)
          _Entry(
            icon: Icons.qr_code_scanner,
            title: 'Get a recording from a code',
            subtitle: "Scan someone's code to download their recording",
            onTap: () async {
              await scanForRecording(context, widget.comm);
              _load();
            },
          ),
          const _Heading('This phone'),
          _Entry(
            icon: Icons.tune,
            title: 'Settings',
            subtitle: 'How long a recording waits before it starts',
            onTap: () => _open(const HiveSightSettingsPage()),
          ),
        ],
      ),
    );
  }
}

/// HiveSight on a computer, where the phone's menu has its Vessel entries: the Guide's, which are a live session
/// and the recordings to make and manage.
class HiveSightDesktopPage extends StatelessWidget {
  final CommController comm;
  const HiveSightDesktopPage({super.key, required this.comm});

  void _open(BuildContext context, Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: _title),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Experimental. Guide people wearing a headset: live, or with a recording you make that plays on its own.',
            style: TextStyle(color: Kc.muted),
          ),
        ),
        const _Heading('Live'),
        _Entry(
          icon: Icons.podcasts,
          title: 'Start a live session',
          subtitle: 'Guide people live: pictures, words, sound and toys, with an invitation to send',
          onTap: () => _open(context, HiveSightGuidePage(comm: comm)),
        ),
        const _Heading('Recordings'),
        _Entry(
          icon: Icons.movie_creation_outlined,
          title: 'Create and manage recordings',
          subtitle: 'Open one in the editor, make a new one, trim, share or export',
          onTap: () => _open(context, RecordingsManagerPage(g: HiveSightGuide.of(comm))),
        ),
      ],
    ),
  );
}

class _Heading extends StatelessWidget {
  final String text;
  const _Heading(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
    child: Text(text.toUpperCase(), style: const TextStyle(color: Kc.pink, fontSize: 12, letterSpacing: 1.2)),
  );
}

class _Entry extends StatelessWidget {
  final IconData icon;
  final String title, subtitle;
  final VoidCallback? onTap;
  const _Entry({required this.icon, required this.title, required this.subtitle, this.onTap});

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.symmetric(vertical: 4),
    child: ListTile(
      enabled: onTap != null,
      leading: Icon(icon, color: onTap == null ? Kc.off : Kc.pink),
      title: Text(title),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      trailing: onTap == null ? null : const Icon(Icons.chevron_right),
      onTap: onTap,
    ),
  );
}
