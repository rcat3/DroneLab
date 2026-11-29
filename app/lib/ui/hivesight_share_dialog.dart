import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../comm/hivesight_recording.dart';
import '../comm/hivesight_share.dart';
import 'theme.dart';

/// This computer's or phone's addresses on a local network, for a link the other phone can reach.
Future<List<String>> _localAddresses() async {
  try {
    final out = <String>{};
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in i.addresses) {
        final x = a.address;
        if (isLocalAddress(x) && !x.startsWith('127.') && !x.startsWith('172.17.')) out.add(x);
      }
    }
    return out.toList()..sort();
  } on SocketException {
    return const [];
  }
}

Widget _qr(BuildContext context, String data) {
  final side = min(MediaQuery.sizeOf(context).shortestSide - 120, 380.0);
  // White round it, as cameras need a quiet zone to find it
  return Container(
    color: Colors.white,
    padding: const EdgeInsets.all(12),
    child: QrImageView(
      data: data,
      size: max(side, 220),
      backgroundColor: Colors.white,
      errorCorrectionLevel: QrErrorCorrectLevel.M,
    ),
  );
}

/// Shows a code for [r] that another phone's HiveSight scans to download it from this one over the
/// same Wi-Fi: it's served while the code is showing, from a link nobody could guess.
Future<void> showShareDialog(BuildContext context, Recording r) async {
  final share = await RecordingShare.start(r);
  final addrs = await _localAddresses();
  if (!context.mounted) {
    await share.stop();
    return;
  }
  try {
    await showDialog<void>(context: context, builder: (_) => _ShareDialog(r, share, addrs));
  } finally {
    await share.stop();
  }
}

class _ShareDialog extends StatefulWidget {
  final Recording recording;
  final RecordingShare share;
  final List<String> addrs;
  const _ShareDialog(this.recording, this.share, this.addrs);

  @override
  State<_ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<_ShareDialog> {
  late String _host = widget.addrs.isEmpty ? '' : widget.addrs.first;

  @override
  void initState() {
    super.initState();
    widget.share.onSent = () {
      if (mounted) setState(() {});
    };
  }

  @override
  void dispose() {
    widget.share.onSent = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.recording;
    final sent = widget.share.sent;
    return AlertDialog(
      title: Text('Share "${r.title.isEmpty ? 'Untitled' : r.title}"'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_host.isEmpty)
              const Text("This isn't on a Wi-Fi or other local network, so there's nowhere to share from. Join one and try again.")
            else ...[
              _qr(context, widget.share.link(_host)),
              const SizedBox(height: 10),
              if (widget.addrs.length > 1)
                DropdownButton<String>(
                  value: _host,
                  items: [for (final a in widget.addrs) DropdownMenuItem(value: a, child: Text(a))],
                  onChanged: (v) => setState(() => _host = v ?? _host),
                ),
              const Text(
                "On the other phone: HiveSight → Get a recording from a code. It has to be on the same Wi-Fi.",
                textAlign: TextAlign.center,
                style: TextStyle(color: Kc.muted, fontSize: 13),
              ),
              const SizedBox(height: 4),
              const Text(
                'Anyone who sees this code can download it until you close this.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Kc.muted, fontSize: 12),
              ),
              if (sent > 1 << 20) ...[
                const SizedBox(height: 8),
                Text('Sent ${(sent / (1 << 20)).toStringAsFixed(1)} MB', style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
            ],
          ],
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    );
  }
}

/// A code for a link to a recording hosted somewhere (https): paste the link, and the code is made.
Future<void> showLinkCodeDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _LinkDialog());

class _LinkDialog extends StatefulWidget {
  const _LinkDialog();

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final link = RecordingLink.parse(_text.text);
    return AlertDialog(
      title: const Text('Make a code from a link'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _text,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'Link to a .hivesight file',
                hintText: 'https://…',
                errorText: _text.text.trim().isEmpty || link != null ? null : RecordingLink.problem(_text.text),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            if (link != null) ...[
              _qr(context, link.url.toString()),
              const SizedBox(height: 8),
              const Text(
                "Anyone with DroneLab scans it in HiveSight → Get a recording from a code. They see who made it and what it uses before it downloads.",
                textAlign: TextAlign.center,
                style: TextStyle(color: Kc.muted, fontSize: 13),
              ),
            ] else
              const Text(
                'Put the file somewhere that gives a link straight to it, and that can send part of a file (most can). '
                'Paste the link here.',
                style: TextStyle(color: Kc.muted, fontSize: 13),
              ),
          ],
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    );
  }
}
