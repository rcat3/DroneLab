import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../comm/comm_controller.dart';
import '../comm/conversations.dart';
import '../comm/hivesight_guide.dart';
import '../comm/hivesight_invite.dart';
import '../comm/hivesight_join.dart';
import '../comm/hivesight_vessel_facts.dart' show VesselFacts;
import '../comm/hivesight_vessel_toys.dart';
import '../comm/permissions.dart';
import '../comm/rules.dart' show RuleClass;
import 'hivesight_code.dart';
import 'guide/recordings_manager.dart' show RecordingsManagerPage;
import 'hivesight_guide_page.dart';
import 'hivesight_page.dart';
import 'estim_setup_page.dart' show EstimSetupPage;
import 'people.dart' show appTab, tabHiveSight;
import 'permissions_page.dart' show PermissionsPage;
import 'theme.dart';

/// HiveSight on the Vessel's side: joining a Guide's invitation, and the
/// way back into the last one. The view itself is the Android app's
/// HiveSightActivity; this checks the invitation and the Guide's
/// permissions, signs for who we are, and hands it the session.

const _channel = MethodChannel('dronelab/hivesight');

/// Whether this phone can be a Vessel (Android 11 or newer).
Future<bool> hiveSightSupported() async {
  if (!Platform.isAndroid) return false;
  try {
    return await _channel.invokeMethod<bool>('supported') ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// Join [i]: from a text, [from] who sent it and [who] who they are as the
/// text came; or [fromCode], a scanned QR code, which nobody sent, so the
/// Guide is named from the people we know. Checked, allowed (asked first if
/// they aren't yet), and opened. Returns why not, or null once it's open or
/// was left.
Future<String?> joinHiveSight(
  BuildContext context,
  CommController comm,
  HiveSightInvite i, {
  String from = '',
  String who = '',
  bool fromCode = false,
  VoidCallback? beforeOpen,
}) async {
  if (!await hiveSightSupported()) return 'HiveSight needs an Android phone with Android 11 or newer';
  final me = comm.identity;
  final d = await decideJoin(
    i,
    rules: comm.permissions.rules,
    people: comm.people,
    who: who,
    from: from,
    fromCode: fromCode,
  );
  if (d.refusal != null) {
    // Set to Nobody: offer the setting itself
    if (d.refusal == hiveSightOffMessage && context.mounted) {
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text("HiveSight is set to Nobody"),
          content: const Text("You've turned HiveSight off in Permissions, so no Guide can start a session with you."),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Close')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Open HiveSight permissions')),
          ],
        ),
      );
      if (go == true && context.mounted) {
        final navigator = Navigator.of(context);
        beforeOpen?.call();
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => PermissionsPage(comm: comm, feature: RuleClass.hiveSight),
          ),
        );
      }
      return null;
    }
    return d.refusal;
  }
  if (me == null) return "This phone's identity isn't ready";
  from = d.from;
  final keyHex = _hex(i.guideKey);
  final rules = comm.permissions.rules;
  if (!context.mounted) return null;
  if (d.ask) {
    if (!await _askAllow(context, from, fromCode: fromCode)) return null;
    await comm.permissions.grant(keyHex, d.savedName, {RuleClass.hiveSight});
  } else {
    if (!context.mounted || !await _notice(context)) return null;
  }
  final sig = await me.sign(HiveSightInvite.joinMessage(i.token, i.fingerprint));
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('hiveSightLast', '${fromCode ? '' : who}\n$from\n${i.link}');
  if (!context.mounted) return null;
  // Off to Android's settings to give it: back here, join again
  if (!await offerHiveSightQuiet(context)) return null;
  if (!context.mounted) return null;
  // What the Guide could do with our toys, said before it can: use them, don't, or set up E-stim first
  final choice = await _askToys(context, comm, keyHex, from);
  if (choice == _ToysChoice.cancel) return null;
  if (choice == _ToysChoice.setUpEstim) {
    final e = comm.phoneEstim;
    if (e != null && context.mounted) {
      final navigator = Navigator.of(context);
      beforeOpen?.call();
      // Back from setting it up, join again
      navigator.push(MaterialPageRoute<void>(builder: (_) => EstimSetupPage(estim: e, comm: comm)));
    }
    return null;
  }
  // Toys the Guide drives go to our unit under these rules, and stop with the view
  final toys = VesselToys(comm, keyHex, _channel, estim: true, toysOff: choice == _ToysChoice.without);
  final facts = VesselFacts(comm, _channel, toys);
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'closed':
        toys.dispose();
        facts.dispose();
        comm.setVesselView(false);
      case 'toys':
        toys.onCommand(call.arguments as String);
      case 'toysStop':
        toys.stop();
    }
  });
  // Whatever the view opens over (a sheet this was started from) is closed now, not before: the
  // dialogs above need their context
  beforeOpen?.call();
  try {
    await _channel.invokeMethod<void>('open', {
      'hosts': i.hosts,
      'port': i.port,
      'fingerprint': i.fingerprint,
      'token': i.token,
      'expires': i.expires.millisecondsSinceEpoch,
      'guide': from,
      'key': _hex(me.publicKey),
      'sig': _hex(sig),
      // The light pulse is a switch of its own in Permissions (set to begin with)
      'lightPulse': rules.rule(RuleClass.hiveSight).ignore & ignoreLightPulse == 0,
      'name': comm.server.username,
    });
    // HiveMind voice waits while the view is open; the view says when it's closed
    comm.setVesselView(true);
  } on PlatformException catch (e) {
    toys.dispose();
    facts.dispose();
    return e.message ?? "Couldn't open HiveSight";
  }
  return null;
}

/// Other apps' notifications are held back while the view's in front, if
/// Android's Do Not Disturb access is given. Offered once, to give it.
/// False if they went to the settings for it, so the view isn't opened over them.
Future<bool> offerHiveSightQuiet(BuildContext context) async {
  try {
    if (await _channel.invokeMethod<bool>('quietAccess') ?? true) return true;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('hiveSightQuietAsked') ?? false) return true;
    await prefs.setBool('hiveSightQuietAsked', true);
    if (!context.mounted) return true;
    final go = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Keep notifications out?'),
        content: const Text(
          "Other apps' notifications can pop up over the view. To hold them back while a session is open, "
          'allow DroneLab Do Not Disturb access in Android\'s settings. It puts your settings back when '
          'you leave the view. You can allow it later there too.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Open settings')),
        ],
      ),
    );
    if (go == true) {
      await _channel.invokeMethod<void>('quietSettings');
      return false;
    }
    return true;
  } on PlatformException {
    return true;
  } on MissingPluginException {
    return true;
  }
}

enum _ToysChoice { cancel, with_, without, setUpEstim }

/// What a Guide could do with our toys, said once before the view opens, when there's anything to say: each
/// kind of toy that's there, whether [from] could use it, and what to change if not. E-stim is never silently
/// available: if it is, the dialog says why, and that the wearer's own limits and STOP still hold.
Future<_ToysChoice> _askToys(BuildContext context, CommController comm, String keyHex, String from) async {
  final t = JoinToys.of(comm, keyHex);
  if (!t.any || !context.mounted) return _ToysChoice.with_;
  final setUp = t.estim == 'no box' || t.estim == 'not calibrated' || t.estim == 'calibrating';
  return await showDialog<_ToysChoice>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Your toys with $from'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (t.vibe != null) ...[
                  const Text('Vibe toys', style: TextStyle(fontWeight: FontWeight.bold)),
                  Text(joinVibeLine(t.vibe!, from), style: TextStyle(color: t.vibe == '' ? Kc.text : Kc.muted)),
                  const SizedBox(height: 10),
                ],
                if (t.estim != null) ...[
                  const Text('E-stim', style: TextStyle(fontWeight: FontWeight.bold)),
                  Text(joinEstimLine(t.estim!, from), style: TextStyle(color: t.estim == '' ? Kc.warn : Kc.muted)),
                  const SizedBox(height: 10),
                ],
                const Text('"Join without toys" disables toy control for this session only.',
                    style: TextStyle(color: Kc.muted)),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, _ToysChoice.cancel), child: const Text('Cancel')),
            if (setUp && comm.phoneEstim != null)
              TextButton(onPressed: () => Navigator.pop(d, _ToysChoice.setUpEstim), child: const Text('Set up E-stim')),
            if (t.usable)
              TextButton(onPressed: () => Navigator.pop(d, _ToysChoice.without), child: const Text('Join without toys')),
            FilledButton(
              onPressed: () => Navigator.pop(d, _ToysChoice.with_),
              child: Text(t.usable ? 'Join with toys' : 'Join'),
            ),
          ],
        ),
      ) ??
      _ToysChoice.cancel;
}

/// What the join dialog says of Vibe toys: [why] is JoinToys.vibe.
String joinVibeLine(String why, String guide) => switch (why) {
      '' => '$guide can operate your toys.',
      'ignored' => 'Off: "Ignore toys" is on (Setup → Permissions → HiveSight).',
      'off' => 'Off: Vibe is set to Nobody (Setup → Permissions → Vibe).',
      _ => "Off: $guide isn't allowed on Vibe (Setup → Permissions → Vibe).",
    };

/// What it says of E-stim: [why] is JoinToys.estim.
String joinEstimLine(String why, String guide) => switch (why) {
      '' => '$guide is on your E-stim list, so they can run your box. Your own maximum and ramp limit still '
          'apply, and STOP stops it.',
      'ignored' => 'Off: "Ignore toys" is on (Setup → Permissions → HiveSight).',
      'off' => 'Off: E-stim is set to Nobody (Setup → Permissions → E-stim).',
      'not allowed' => "Off: $guide isn't on your E-stim list (Setup → Permissions → E-stim).",
      'no box' => "Off: your E-stim box isn't connected.",
      'calibrating' => "Off: you're setting your E-stim limits.",
      'not calibrated' => "Off: you haven't set your E-stim limits yet.",
      _ => 'Off: you pressed STOP on your E-stim, so it stays off until you allow it again.',
    };

/// Ask whether [from] may guide us.
Future<bool> _askAllow(BuildContext context, String from, {bool fromCode = false}) async =>
    await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Let $from guide you?'),
        content: Text(
          '${fromCode ? 'This came from a code you scanned, which can be shown by anyone. ' : ''}'
          'Experimental. In a HiveSight session your Guide controls what you see and hear through the '
          'headset. Back leaves the view. The flashing light pulse is only shown if you turn off '
          '"Ignore light pulses" in Setup → Permissions → HiveSight. Your toys only answer a Guide '
          'you have allowed on Vibe there, and "Ignore toys" stops that altogether.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Allow and join')),
        ],
      ),
    ) ??
    false;

/// The notice before the view opens, for a Guide already allowed.
Future<bool> _notice(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('HiveSight'),
        content: const Text('Experimental. Your Guide controls what you see and hear. Back leaves the view.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Open as Vessel')),
        ],
      ),
    ) ==
    true;

/// The page the HiveSight button opens on this device (the Guide on a computer that can guide, the recordings on
/// Windows, the Vessel's menu on an Android phone), or null where HiveSight can't run.
Future<Widget?> hiveSightMenuPage(CommController comm) async {
  if (HiveSightGuide.supported) return HiveSightGuidePage(comm: comm);
  if (Platform.isWindows) return RecordingsManagerPage(g: HiveSightGuide.of(comm));
  if (!await hiveSightSupported()) return null;
  return HiveSightPage(comm: comm);
}

/// HiveSight as a tab of the bottom bar. Its page is only built once the tab is first shown (the Guide's
/// does work on starting), then kept, as the other tabs are.
class HiveSightTab extends StatefulWidget {
  final CommController comm;
  const HiveSightTab({super.key, required this.comm});

  @override
  State<HiveSightTab> createState() => _HiveSightTabState();
}

class _HiveSightTabState extends State<HiveSightTab> {
  Future<Widget?>? _page;

  @override
  void initState() {
    super.initState();
    appTab.addListener(_shown);
    _shown();
  }

  @override
  void dispose() {
    appTab.removeListener(_shown);
    super.dispose();
  }

  void _shown() {
    if (_page == null && appTab.value == tabHiveSight) setState(() => _page = hiveSightMenuPage(widget.comm));
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    if (page == null) return const SizedBox.shrink();
    return FutureBuilder<Widget?>(
      future: page,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        return snap.data ?? const Center(child: Text("HiveSight isn't available on this device"));
      },
    );
  }
}

/// HiveSight in the status sheet: back into the last session joined, while
/// it lasts. Experimental, so only with developer options on, and only on a
/// phone that can run it.
class HiveSightButton extends StatefulWidget {
  final CommController comm;

  /// Runs just before the view opens (closes the sheet this sits in).
  final VoidCallback? before;
  const HiveSightButton({super.key, required this.comm, this.before});

  @override
  State<HiveSightButton> createState() => _HiveSightButtonState();
}

class _HiveSightButtonState extends State<HiveSightButton> {
  late final Future<bool> _supported = hiveSightSupported();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.comm,
      builder: (context, _) {
        // On a computer that can guide: the Guide page
        if (HiveSightGuide.supported) {
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(
              onPressed: () {
                final navigator = Navigator.of(context);
                widget.before?.call();
                navigator.push(MaterialPageRoute<void>(builder: (_) => HiveSightGuidePage(comm: widget.comm)));
              },
              child: const Text('HiveSight Guide'),
            ),
          );
        }
        // Windows has no live Guide yet, but its recordings can be opened, edited and trimmed
        if (Platform.isWindows) {
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(
              onPressed: () {
                final navigator = Navigator.of(context);
                widget.before?.call();
                navigator.push(MaterialPageRoute<void>(builder: (_) => RecordingsManagerPage(g: HiveSightGuide.of(widget.comm))));
              },
              child: const Text('HiveSight Recordings'),
            ),
          );
        }
        return FutureBuilder<bool>(
          future: _supported,
          builder: (context, snap) {
            if (snap.data != true) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton(
                onPressed: () {
                  final navigator = Navigator.of(context);
                  widget.before?.call();
                  navigator.push(MaterialPageRoute<void>(builder: (_) => HiveSightPage(comm: widget.comm)));
                },
                child: const Text('HiveSight'),
              ),
            );
          },
        );
      },
    );
  }
}

/// An invitation to a HiveSight session, in its text's bubble: whose, until
/// when, and for one sent us, Join.
class HiveSightInviteCard extends StatefulWidget {
  final CommController comm;
  final HiveSightInvite i;
  final ConversationEntry e;
  final String from;
  final bool ended; // its Guide has said the session's over
  const HiveSightInviteCard(this.comm, this.i, this.e, {super.key, required this.from, this.ended = false});

  @override
  State<HiveSightInviteCard> createState() => _HiveSightInviteCardState();
}

class _HiveSightInviteCardState extends State<HiveSightInviteCard> {
  bool _joining = false;

  // The session's end is in the invitation itself: shown when it comes,
  // whether or not the Guide says so
  Timer? _end;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(HiveSightInviteCard old) {
    super.didUpdateWidget(old);
    if (old.i.expires != widget.i.expires) _schedule();
  }

  void _schedule() {
    _end?.cancel();
    final left = widget.i.expires.difference(DateTime.now());
    if (left > Duration.zero) _end = Timer(left + const Duration(seconds: 1), () => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _end?.cancel();
    super.dispose();
  }

  Future<void> _join() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _joining = true);
    try {
      final why = await joinHiveSight(context, widget.comm, widget.i, from: widget.from, who: widget.e.who);
      if (why != null) messenger.showSnackBar(SnackBar(content: Text(why)));
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.i, mine = widget.e.mine;
    final over = i.expired || widget.ended;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.visibility_outlined, size: 18, color: Kc.pink),
            const SizedBox(width: 6),
            Text(
              mine ? 'You invited them to HiveSight' : 'Invitation to a HiveSight session',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          widget.ended
              ? 'The session has ended'
              : i.expired
              ? 'The session ended at ${HiveSightInvite.clock(i.expires)}'
              : 'As a Vessel, until ${HiveSightInvite.clock(i.expires)}',
          style: const TextStyle(color: Kc.muted, fontSize: 13),
        ),
        if (!mine && !over) ...[
          const SizedBox(height: 8),
          FutureBuilder<bool>(
            future: hiveSightSupported(),
            builder: (context, snap) => snap.data == false
                ? const Text('Join it on an Android phone', style: TextStyle(color: Kc.muted, fontSize: 13))
                : FilledButton.icon(
                    onPressed: _joining || snap.data != true ? null : _join,
                    icon: _joining
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.login),
                    label: const Text('Join as Vessel'),
                  ),
          ),
        ],
      ],
    );
  }
}

/// Whether we can invite people to a HiveSight session: on a computer that
/// can guide one.
bool canInviteToHiveSight(CommController comm) => HiveSightGuide.supported;

/// Invite [c] to our HiveSight session, as a text with a Join button,
/// after asking (the sender and a session are started first if they aren't
/// yet), and then, unless unticked, open the Guide page.
Future<void> inviteToHiveSight(BuildContext context, CommController comm, Conversation c) async {
  final g = HiveSightGuide.of(comm);
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final starting = !g.canInvite;
  var open = true;
  final go = await showDialog<String>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, setState) => AlertDialog(
        title: Text(starting ? 'Start a HiveSight session?' : 'Invite to HiveSight?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${starting ? 'Experimental. ' : ''}'
              '${c.kind == ConversationKind.person ? '${c.title} gets' : 'Everyone in ${c.title} gets'} a text '
              'with a Join button, to join as a Vessel '
              '${starting ? 'for the next ${HiveSightInvite.lifetime.inHours} hours' : 'until ${HiveSightInvite.clock(g.session!.expires)}'}'
              ' or until you end the session.',
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: open,
              onChanged: (on) => setState(() => open = on ?? false),
              title: const Text('Open the Guide page'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(d, 'code'), child: const Text('Show code instead')),
          FilledButton(
            onPressed: () => Navigator.pop(d, 'send'),
            child: Text(starting ? 'Start and invite' : 'Send invitation'),
          ),
        ],
      ),
    ),
  );
  if (go == null) return;
  if (go == 'code') {
    if (!context.mounted) return;
    final why = await showHiveSightCode(context, g);
    if (why != null) messenger.showSnackBar(SnackBar(content: Text(why)));
    return;
  }
  final why = await g.inviteStarting(c);
  messenger.showSnackBar(SnackBar(content: Text(why ?? 'Invitation to HiveSight sent to ${c.audience}')));
  if (why == null && open) {
    navigator.push(MaterialPageRoute<void>(builder: (_) => HiveSightGuidePage(comm: comm)));
  }
}
