import 'dart:async';

import 'package:flutter/material.dart';

import '../comm/board_protocol.dart';
import '../comm/comm_controller.dart';
import '../comm/conversations.dart';
import '../comm/phone_mic.dart' show thisDevice;
import '../toys/phone_toys.dart';
import '../toys/toy_driver.dart';
import 'theme.dart';
import 'widgets.dart';

/// The toys the phone runs itself (toys/phone_toys.dart), for when there's no
/// unit: look for them, connect, choose which channel (V1 to V6) each output
/// follows, and try them with a slider. The mapping is kept in the app's
/// rules, by toy, as for a unit's toys, so what a Guide or anyone else sends
/// on a channel drives what you choose.
class PhoneToysPage extends StatefulWidget {
  final CommController comm;
  const PhoneToysPage({super.key, required this.comm});

  @override
  State<PhoneToysPage> createState() => _PhoneToysPageState();
}

class _PhoneToysPageState extends State<PhoneToysPage> {
  PhoneToys get _toys => widget.comm.phoneToys;
  final List<int> _levels = List.filled(OthersCommand.vibeChannels, 0);

  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    // What's been seen lately changes without a notice
    _refresh = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    // Looking stops with the page; connected toys stay connected
    _toys.stopScan();
    super.dispose();
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _toggle(Toy t) async {
    if (!await _toys.toggle(t)) _toast('Disconnect one first: up to ${PhoneToys.maxConnected} at a time.');
  }

  void _map(Toy t, int output, int channel) {
    widget.comm.permissions.mapOutput(t.key, [for (final o in t.outputs) o.channel], output, channel);
  }

  void _setLevel(int channel, int level) {
    setState(() => _levels[channel] = level);
    _toys.apply(OthersCommand.setVibe(1 << channel, _levels).what);
  }

  void _stop() {
    setState(() => _levels.fillRange(0, _levels.length, 0));
    // STOP is for every toy, the box too, and holds commands until they're allowed
    widget.comm.stopEverything();
  }

  Widget _toyPanel(Toy t) {
    final connected = t.state == ToyState.connected;
    return Panel(children: [
      PanelRow(
        leading: Icon(Icons.vibration, color: connected ? Kc.pink : Kc.muted),
        title: t.model,
        subtitle: switch (t.state) {
          ToyState.connected => '${t.name == t.model ? 'Connected' : '${t.name} · Connected'}'
              '${t.battery >= 0 ? ' · Battery ${t.battery}%' : ''} · Controlled through this $thisDevice',
          ToyState.connecting => 'Connecting…',
          ToyState.lost || ToyState.failed || ToyState.found when _toys.waiting(t) =>
            'Not seen: turned off, out of range, or connected elsewhere',
          ToyState.lost => 'Lost the connection',
          ToyState.failed => "Couldn't connect",
          ToyState.found => 'Found',
        },
        trailing: [
          TextButton(
            onPressed: () => _toggle(t),
            child: Text(connected || t.state == ToyState.connecting ? 'Disconnect' : 'Connect'),
          ),
        ],
      ),
      for (var o = 0; o < t.outputs.length; o++)
        PanelRow(
          title: t.outputs.length > 1 ? '${t.outputs[o].kind.label} (output ${o + 1})' : t.outputs[o].kind.label,
          trailing: [
            DropdownButton<int>(
              value: t.outputs[o].channel >= 0 && t.outputs[o].channel < OthersCommand.vibeChannels
                  ? t.outputs[o].channel
                  : -1,
              underline: const SizedBox.shrink(),
              dropdownColor: Kc.raised,
              onChanged: (c) => _map(t, o, c ?? -1),
              items: [
                const DropdownMenuItem(value: -1, child: Text('None')),
                for (var c = 0; c < OthersCommand.vibeChannels; c++)
                  DropdownMenuItem(value: c, child: Text('V${c + 1}', style: Kc.term(16))),
              ],
            ),
          ],
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    const small = TextStyle(color: Kc.muted, fontSize: 13);
    return ListenableBuilder(
      listenable: _toys,
      builder: (context, _) {
        final mapped = _toys.channelsMapped;
        return Scaffold(
          appBar: AppBar(title: const Text('Pairing and Mapping')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Explained(
                help: 'With no Display unit, your $thisDevice runs your toys itself, over Bluetooth, up to '
                    '${PhoneToys.maxConnected} at a time. Others (a HiveSight Guide, say) control them by channel, '
                    "V1 to V6: choose which channel each of your toys' outputs follows. None leaves an output to "
                    'your own controls. With a unit connected, its toys are used instead.',
                builder: (context, info) => SectionHeader('Channels', trailing: info),
              ),
              if (_toys.error != null) Text(_toys.error!, style: const TextStyle(color: Kc.pink, fontSize: 13)),
              if (_toys.toys.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('No toys found yet. Turn one on near your $thisDevice, then look for it.', style: small),
                ),
              for (final t in _toys.toys) ...[_toyPanel(t), const SizedBox(height: 8)],
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: _toys.scanning
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.bluetooth_searching),
                  label: Text(_toys.scanning ? 'Stop looking' : 'Look for toys'),
                  onPressed: () => _toys.scanning ? _toys.stopScan() : _toys.startScan(),
                ),
              ),
              Text(
                  mapped == 0
                      ? 'No connected toy follows a channel: nothing can control your toys.'
                      : 'Others can control ${channelNames(mapped)}.',
                  style: small),
              const SizedBox(height: 8),
              Panel(children: [
                Explained(
          help: 'Toys you have connected come back by themselves when you turn them on, as with their '
              "maker's app: while one's missing, your $thisDevice looks for it for a few seconds every 15 seconds or so. "
              'Turn this off to save battery; you can still connect them by hand. Disconnecting a toy by hand '
              'makes it forget it either way.',
          builder: (context, info) => PanelRow(
            leading: const Icon(Icons.autorenew, color: Kc.muted),
            title: 'Reconnect toys automatically',
            subtitle: 'When you turn a connected toy back on',
            trailing: [info, Switch(value: widget.comm.autoReconnectToys, onChanged: widget.comm.setAutoReconnectToys)],
          ),
        ),
              ]),
              if (mapped != 0) ...[
                const SectionHeader('Try them'),
                Panel(children: [
                  for (var c = 0; c < OthersCommand.vibeChannels; c++)
                    if (mapped & (1 << c) != 0)
                      PanelRow(
                        title: 'V${c + 1}',
                        subtitle: _levels[c] == 0 ? 'Off' : '${_levels[c]} of ${OthersCommand.levelTop}',
                        trailing: [
                          SizedBox(
                            width: 180,
                            child: Slider(
                              value: _levels[c].toDouble(),
                              max: OthersCommand.levelTop.toDouble(),
                              divisions: OthersCommand.levelTop,
                              onChanged: (v) => _setLevel(c, v.round()),
                            ),
                          ),
                        ],
                      ),
                ]),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(icon: const Icon(Icons.stop_circle_outlined), label: const Text('Stop all'), onPressed: _stop),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
