import 'dart:io';

import 'package:flutter/material.dart';

import '../comm/comm_controller.dart';

/// The Mumble server to join, and how much to buffer what comes back.
class ServerPage extends StatefulWidget {
  final CommController comm;
  const ServerPage({super.key, required this.comm});

  @override
  State<ServerPage> createState() => _ServerPageState();
}

class _ServerPageState extends State<ServerPage> {
  late final _name = TextEditingController(text: widget.comm.server.name);
  late final _host = TextEditingController(text: widget.comm.server.host);
  late final _port = TextEditingController(text: '${widget.comm.server.port}');
  late final _password = TextEditingController(text: widget.comm.server.password);
  late double _buffer = widget.comm.bufferMs.toDouble();
  bool _showPassword = false;

  @override
  void dispose() {
    for (final c in [_name, _host, _port, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _hostError, _portError;

  /// An IPv4 or IPv6 address, or a host name; nothing with spaces or stray characters.
  static bool validHost(String h) {
    if (h.isEmpty || h.length > 253) return false;
    if (InternetAddress.tryParse(h) != null) return true;
    if (RegExp(r'^[\d.]+$').hasMatch(h)) return false;     // looks like an IPv4 address, but isn't one
    return RegExp(r'^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$').hasMatch(h);
  }

  Future<void> _save() async {
    final host = _host.text.trim();
    final portText = _port.text.trim();
    final port = portText.isEmpty ? 64738 : int.tryParse(portText);
    setState(() {
      _hostError = host.isEmpty || validHost(host) ? null : 'Not a valid IP address or host name';
      _portError = port != null && port >= 1 && port <= 65535 ? null : 'A port is 1 to 65535';
    });
    if (_hostError != null || _portError != null) return;
    final s = ServerSettings(
      host: host,
      port: port!,
      username: widget.comm.server.username,     // set under Identity
      password: _password.text,
      name: _name.text.trim(),
    );
    final changed = s.host != widget.comm.server.host ||
        s.port != widget.comm.server.port ||
        s.password != widget.comm.server.password;
    await widget.comm.saveServer(s, _buffer.round());
    if (changed && widget.comm.serverWanted) {
      await widget.comm.disconnectServer();
      await widget.comm.connectServer();
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _switch(ServerSettings s) async {
    final why = await widget.comm.switchServer(s);
    if (!mounted) return;
    if (why != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
    } else {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Server'),
        actions: [TextButton(onPressed: _save, child: const Text('Save'))],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: [
          const Text('The Mumble server everyone joins. Anyone can join it from the Mumble app too.'),
          const SizedBox(height: 16),
          ..._saved(context),
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. Friends, Event (optional)'),
            textCapitalization: TextCapitalization.sentences,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _host,
            decoration: InputDecoration(labelText: 'Address', hintText: 'e.g. 192.168.1.10', errorText: _hostError),
            keyboardType: TextInputType.url,
            autocorrect: false,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _port,
            decoration: InputDecoration(labelText: 'Port', errorText: _portError),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            obscureText: !_showPassword,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Server password',
              suffixIcon: IconButton(
                tooltip: _showPassword ? 'Hide' : 'Show',
                icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _showPassword = !_showPassword),
              ),
            ),
          ),
          const SizedBox(height: 24),
          Text('Buffer: ${_buffer.round()} ms', style: Theme.of(context).textTheme.titleSmall),
          Slider(
            value: _buffer,
            min: 20,
            max: 300,
            divisions: 28,
            label: '${_buffer.round()} ms',
            onChanged: (v) => setState(() => _buffer = v),
          ),
          const Text('How long the others\' voices wait before playing, to ride out an uneven connection. '
              'Less is quicker; more is smoother on mobile data.'),
        ],
      ),
    );
  }

  /// The servers kept, to switch between.
  List<Widget> _saved(BuildContext context) {
    final c = widget.comm;
    return [
      Text('Saved servers', style: Theme.of(context).textTheme.titleSmall),
      for (final s in c.savedServers)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(s.sameServer(c.server) ? Icons.check_circle : Icons.circle_outlined),
          title: Text(s.label),
          subtitle: s.name.isEmpty ? null : Text(s.host),
          onTap: s.sameServer(c.server) ? null : () => _switch(s),
          trailing: s.sameServer(c.server)
              ? null
              : IconButton(
                  tooltip: 'Forget',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    await c.forgetSavedServer(s);
                    if (mounted) setState(() {});
                  },
                ),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          icon: const Icon(Icons.add),
          label: const Text('Add another server'),
          onPressed: () => setState(() {
            for (final t in [_name, _host, _password]) {
              t.clear();
            }
            _port.text = '64738';
          }),
        ),
      ),
      const Text('Tap a saved server to switch to it. To add one, fill in the details below and tap Save: '
          'that joins it and keeps the others in this list.'),
      const SizedBox(height: 16),
    ];
  }
}
