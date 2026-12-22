/// Scripts: who may drive the session from a program (the Guide API), the
/// tokens they use, who is connected now, and what they did. The sender holds
/// the truth; this shows it and sends the Guide's commands.
library;

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../comm/hivesight_api.dart';
import '../../comm/hivesight_guide.dart';
import '../../comm/windows_firewall.dart';
import '../theme.dart';

Future<void> showScripts(BuildContext context, HiveSightGuide g) =>
    showDialog<void>(context: context, builder: (_) => ScriptsDialog(g));

class ScriptsDialog extends StatelessWidget {
  final HiveSightGuide g;
  const ScriptsDialog(this.g, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: g,
      builder: (context, _) {
        final s = g.scripts;
        return AlertDialog(
          title: const Text('Scripts'),
          content: SizedBox(
            width: 600,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Let a program on this computer, or another, run the session: it sends the same cues you do, '
                    'within limits. Everything it does is recorded if you are recording.',
                    style: TextStyle(color: Kc.muted),
                  ),
                  const SizedBox(height: 14),
                  _Mode(g, s),
                  if (s.error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(s.error, style: const TextStyle(color: Kc.softRed)),
                    ),
                  if (s.mode != ScriptsMode.off) ...[const SizedBox(height: 12), _Where(g, s)],
          if (Platform.isWindows && s.mode == ScriptsMode.network) ...[const SizedBox(height: 8), const _Firewall()],
                  for (final h in s.held) _Held(g, h),
                  if (g.newToken != null) _NewToken(g, g.newToken!),
                  const SizedBox(height: 16),
                  _Section('Connected now'),
                  if (s.clients.isEmpty) const _Faint('Nobody.'),
                  for (final c in s.clients) _Client(g, c),
                  const SizedBox(height: 16),
                  _Section('Tokens'),
                  if (s.tokens.isEmpty) const _Faint('None yet. A script needs one to connect.'),
                  for (final t in s.tokens) _Token(g, s, t),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => _makeToken(context, g, s),
                      icon: const Icon(Icons.add),
                      label: const Text('New token…'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _Limits(s),
                  if (s.log.isNotEmpty)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('What scripts did'),
                      children: [
                        for (final e in s.log.reversed.take(40))
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 1),
                            child: Text(
                              '${e.origin.replaceFirst('api:', '')}  ${e.type}${e.ok ? '' : '  — ${e.error}'}',
                              style: TextStyle(color: e.ok ? Kc.muted : Kc.softRed, fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
        );
      },
    );
  }

  static Future<void> _makeToken(BuildContext context, HiveSightGuide g, ScriptsState s) async {
    final name = TextEditingController();
    final scopes = {...s.defaultScopes};
    int? days;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setState) => AlertDialog(
          title: const Text('New token'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: name,
                  autofocus: true,
                  maxLength: 40,
                  decoration: const InputDecoration(labelText: 'Name', hintText: 'Breathing script'),
                ),
                const SizedBox(height: 4),
                const Text('It may', style: TextStyle(color: Kc.muted)),
                for (final e in s.scopes.entries)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: scopes.contains(e.key),
                    onChanged: (v) => setState(() => v == true ? scopes.add(e.key) : scopes.remove(e.key)),
                    title: Text(e.value),
                    subtitle: switch (e.key) {
                      'light_pulse' => const Text(
                        'Flashing light can trigger seizures in some people.',
                        style: TextStyle(color: Kc.warn),
                      ),
                      'camera' => const Text(
                        'Vessels see what your camera sees, whenever the script chooses.',
                        style: TextStyle(color: Kc.warn),
                      ),
                      _ => null,
                    },
                  ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int?>(
                  initialValue: days,
                  decoration: const InputDecoration(labelText: 'Works for'),
                  items: const [
                    DropdownMenuItem(value: null, child: Text('Until I delete it')),
                    DropdownMenuItem(value: 1, child: Text('A day')),
                    DropdownMenuItem(value: 7, child: Text('A week')),
                    DropdownMenuItem(value: 30, child: Text('A month')),
                  ],
                  onChanged: (v) => setState(() => days = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => name.text.trim().isEmpty ? null : Navigator.pop(d, true),
              child: const Text('Make token'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) g.makeToken(name.text.trim(), scopes.toList(), days: days);
  }
}

class _Section extends StatelessWidget {
  final String text;
  const _Section(this.text);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(text, style: const TextStyle(fontSize: 15)),
  );
}

class _Faint extends StatelessWidget {
  final String text;
  const _Faint(this.text);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Text(text, style: const TextStyle(color: Kc.dim)),
  );
}

class _Mode extends StatelessWidget {
  final HiveSightGuide g;
  final ScriptsState s;
  const _Mode(this.g, this.s);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final m in ScriptsMode.values)
              ChoiceChip(
                label: Text(m.label),
                selected: s.mode == m,
                onSelected: g.state == SenderState.running ? (_) => _pick(context, m) : null,
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(s.mode.hint, style: const TextStyle(color: Kc.muted)),
        ),
      ],
    );
  }

  Future<void> _pick(BuildContext context, ScriptsMode m) async {
    if (m == s.mode) return;
    if (s.mode == ScriptsMode.off && m != ScriptsMode.off) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Let scripts connect: ${m.label}?'),
          content: const Text(
            'A script with a token can change what Vessels see and hear, and send toy commands (each Vessel’s own '
            'Permissions still apply). Only give tokens to programs you trust. BLACKOUT and STOP TOYS always work, '
            'and switching this off cuts every script off at once.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Allow')),
          ],
        ),
      );
      if (ok != true) return;
    }
    g.setScripts(m);
  }
}

class _Where extends StatelessWidget {
  final HiveSightGuide g;
  final ScriptsState s;
  const _Where(this.g, this.s);

  @override
  Widget build(BuildContext context) {
    final lines = <(String, String)>[
      if (s.port > 0) ('This computer', 'http://127.0.0.1:${s.port}'),
      if (s.mode == ScriptsMode.network && s.tlsPort > 0)
        for (final a in g.addrs) ('Network', 'https://$a:${s.tlsPort}'),
      if (s.mode == ScriptsMode.network && s.fingerprint.isNotEmpty) ('Fingerprint', s.fingerprint),
    ];
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: Kc.raised, borderRadius: BorderRadius.circular(8)),
      child: Column(
        children: [
          for (final (label, value) in lines)
            Row(
              children: [
                SizedBox(
                  width: 100,
                  child: Text(label, style: const TextStyle(color: Kc.muted)),
                ),
                Expanded(
                  child: SelectableText(value, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                ),
                IconButton(
                  tooltip: 'Copy',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.copy, size: 16),
                  onPressed: () => Clipboard.setData(ClipboardData(text: value)),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _Held extends StatelessWidget {
  final HiveSightGuide g;
  final ScriptHeld h;
  const _Held(this.g, this.h);

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: Kc.warn),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.link_off, color: Kc.warn),
          const SizedBox(width: 10),
          Expanded(child: Text('${h.name} dropped. The session faded out and its toys stopped.')),
          TextButton(onPressed: () => g.leaveScript(h.id), child: const Text('Leave it')),
          FilledButton(onPressed: () => g.resumeScript(h.id), child: const Text('Resume')),
        ],
      ),
    );
  }
}

class _NewToken extends StatelessWidget {
  final HiveSightGuide g;
  final NewScriptToken t;
  const _NewToken(this.g, this.t);

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: Kc.green),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Token for ${t.name}', style: const TextStyle(fontSize: 15)),
          const SizedBox(height: 4),
          const Text('Copy it now: it is not shown again.', style: TextStyle(color: Kc.warn)),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: SelectableText(t.token, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              ),
              IconButton(
                tooltip: 'Copy',
                icon: const Icon(Icons.copy, size: 18),
                onPressed: () => Clipboard.setData(ClipboardData(text: t.token)),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: g.dismissNewToken, child: const Text('I have copied it')),
          ),
        ],
      ),
    );
  }
}

class _Client extends StatelessWidget {
  final HiveSightGuide g;
  final ScriptClient c;
  const _Client(this.g, this.c);

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.terminal, color: Kc.green),
      title: Text(c.name),
      subtitle: Text(
        '${c.addr} · ${c.cues} cues${c.last.isEmpty ? '' : ', last ${c.last}'}${c.rate > 0 ? ' · ${c.rate}/s' : ''}',
        style: const TextStyle(color: Kc.muted),
      ),
      trailing: OutlinedButton(onPressed: () => g.disconnectScript(c.id), child: const Text('Disconnect')),
    );
  }
}

class _Token extends StatelessWidget {
  final HiveSightGuide g;
  final ScriptsState s;
  final ScriptToken t;
  const _Token(this.g, this.s, this.t);

  @override
  Widget build(BuildContext context) {
    final used = t.lastUsed == null ? 'never used' : 'used ${_ago(t.lastUsed!)}';
    final until = t.expires == null ? '' : ' · ends ${t.expires!.toLocal().toString().substring(0, 16)}';
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(t.name),
      subtitle: Text(
        '${t.scopes.map((x) => x.replaceAll('_', ' ')).join(', ')} · $used$until',
        style: const TextStyle(color: Kc.muted),
      ),
      trailing: IconButton(
        tooltip: 'Delete this token and cut its script off',
        icon: const Icon(Icons.delete_outline),
        onPressed: () => g.revokeToken(t.id),
      ),
    );
  }
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return '${d.inDays} days ago';
}

class _Limits extends StatelessWidget {
  final ScriptsState s;
  const _Limits(this.s);

  @override
  Widget build(BuildContext context) {
    final l = s.limits;
    if (l.isEmpty) return const SizedBox.shrink();
    String n(String k) => (l[k] ?? 0).toStringAsFixed(0);
    return Text(
      'Limits for scripts: ${n('rate_per_s')} cues a second; the picture changes at most ${n('visual_per_s')} times '
      'a second; light pulses never faster than ${(l['photic_max_hz'] ?? 0)} Hz. If a script drops, the session '
      'fades out and its toys stop, and you choose whether it resumes.',
      style: const TextStyle(color: Kc.dim, fontSize: 12),
    );
  }
}

/// Windows only: lets other computers reach the Network port through the Windows Firewall (one rule for this program).
class _Firewall extends StatefulWidget {
  const _Firewall();

  @override
  State<_Firewall> createState() => _FirewallState();
}

class _FirewallState extends State<_Firewall> {
  bool? _allowed;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    firewallRuleExists().then((v) {
      if (mounted) setState(() => _allowed = v);
    });
  }

  Future<void> _allow() async {
    setState(() => _busy = true);
    final ok = await allowThroughFirewall();
    if (mounted) {
      setState(() {
        _busy = false;
        _allowed = ok;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_allowed == null) return const SizedBox.shrink();
    if (_allowed!) {
      return const Text('Allowed in Windows Firewall.', style: TextStyle(color: Kc.muted, fontSize: 12));
    }
    return Row(
      children: [
        const Expanded(
          child: Text(
            "Windows may stop other computers reaching this address. Allow this program in Windows Firewall (asks for administrator rights).",
            style: TextStyle(color: Kc.muted, fontSize: 12),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton(onPressed: _busy ? null : _allow, child: Text(_busy ? 'Waiting…' : 'Allow in Firewall')),
      ],
    );
  }
}
