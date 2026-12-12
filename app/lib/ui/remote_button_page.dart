import 'dart:async';

import 'package:flutter/material.dart';

import '../comm/board_link.dart' show BoardState;
import '../comm/board_protocol.dart';
import '../comm/comm_controller.dart';
import 'theme.dart';
import 'widgets.dart';

/// Waits for a press on the unit's remote and makes that button STOP, or the talk button; [forStop] says which.
Future<void> learnRemoteButton(BuildContext context, CommController comm, {required bool forStop}) async {
  final done = comm.learnButton(forStop: forStop);
  var closed = false;
  unawaited(done.then((_) {
    if (!closed && context.mounted) Navigator.of(context, rootNavigator: true).pop();
  }));
  final what = forStop ? 'STOP' : 'talk button';
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text('Press the $what'),
      content: Text('Press the button on your remote that should be the $what. '
          '${forStop ? 'It stops E-stim and no longer talks. ' : ''}The remote must be awake and connected to your unit.'),
      actions: [TextButton(onPressed: comm.cancelLearn, child: const Text('Cancel'))],
    ),
  );
  closed = true;
  final key = await done;
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(key == 0 ? 'No button was pressed' : 'That button is the $what now')));
  }
}

/// Setup → Display Unit → Remote button: pair the unit's Bluetooth camera remote from the app, and say what each of
/// its buttons does: talk, or STOP for E-stim.
class RemoteButtonPage extends StatelessWidget {
  final CommController comm;
  const RemoteButtonPage({super.key, required this.comm});

  static String _status(RemoteButton? b) {
    switch (b?.state) {
      case null:
      case RemoteButtonState.none:
        return 'None paired';
      case RemoteButtonState.off:
        return 'Paired. It works while the Phone App is on';
      case RemoteButtonState.waiting:
        return 'Paired, asleep: press it to wake it';
      case RemoteButtonState.connecting:
        return 'Connecting…';
      case RemoteButtonState.connected:
        return 'Connected';
      case RemoteButtonState.finding:
        return 'Looking… put the remote in pairing mode: switch it on, or hold its button down';
      case RemoteButtonState.pairing:
        return 'Pairing…';
      case RemoteButtonState.notFound:
        return 'No remote found. Is it in pairing mode?';
      case RemoteButtonState.failed:
        return "Pairing didn't work. Try again from pairing mode";
    }
  }

  @override
  Widget build(BuildContext context) {
    const small = TextStyle(color: Kc.muted, fontSize: 13);
    return Scaffold(
      appBar: AppBar(title: const Text('Remote button')),
      body: ListenableBuilder(
        listenable: comm,
        builder: (context, _) {
          final up = comm.board.state == BoardState.connected;
          final b = comm.board.button;
          final supported = (comm.board.status?.version ?? 0) >= commVersionButtonStop;
          final ready = up && supported;
          Widget key(String title, String subtitle, int value, bool stop) => PanelRow(
                title: title,
                subtitle: subtitle,
                trailing: [
                  if (value != 0)
                    TextButton(onPressed: () => comm.forgetButtonKey(stop: stop), child: const Text('Any')),
                  TextButton(
                    key: ValueKey('remote-choose-${stop ? 'stop' : 'talk'}'),
                    onPressed: ready && (b?.paired ?? false) ? () => learnRemoteButton(context, comm, forStop: stop) : null,
                    child: const Text('Choose'),
                  ),
                ],
              );
          return ListView(padding: const EdgeInsets.all(16), children: [
            const Text(
                'A Bluetooth camera shutter remote paired with your unit, to hold to talk, or to stop E-stim at once. '
                'The unit does the pairing; this just asks it to, as its own Talk Button page does.',
                style: small),
            if (!ready)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(up ? 'Update your unit to use this' : 'Connect your unit first', style: small),
              ),
            const SectionHeader('Remote'),
            Panel(children: [
              PanelRow(
                leading: const Icon(Icons.bluetooth, color: Kc.muted),
                title: b != null && b.name.isNotEmpty && b.state != RemoteButtonState.none ? b.name : 'Remote',
                subtitle: _status(b),
                trailing: [
                  if (b == null || b.state == RemoteButtonState.none || b.state == RemoteButtonState.notFound ||
                      b.state == RemoteButtonState.failed)
                    TextButton(
                        key: const ValueKey('remote-pair'),
                        onPressed: ready ? () => comm.remoteButton(RemoteButtonAction.pair) : null,
                        child: const Text('Pair'))
                  else if (b.pairing)
                    TextButton(onPressed: () => comm.remoteButton(RemoteButtonAction.cancel), child: const Text('Cancel'))
                  else
                    TextButton(
                        key: const ValueKey('remote-forget'),
                        onPressed: ready ? () => comm.remoteButton(RemoteButtonAction.forget) : null,
                        child: const Text('Forget')),
                ],
              ),
            ]),
            const SectionHeader('Buttons'),
            Panel(children: [
              key(
                  'Talk button',
                  comm.buttonTalkKey == 0
                      ? 'Any button talks. Choose one if only one should.'
                      : 'The one you chose talks; no other does.',
                  comm.buttonTalkKey,
                  false),
              PanelRow(
                title: 'STOP for E-stim',
                subtitle: "A button that stops E-stim when it's pressed, and doesn't talk. After any STOP, commands wait "
                    'until you tap to allow them on screen.',
                trailing: [
                  Switch(
                    key: const ValueKey('estim-button-stop'),
                    value: comm.buttonStopsEstim,
                    onChanged: ready ? comm.setButtonStopsEstim : null,
                  ),
                ],
              ),
              if (comm.buttonStopsEstim)
                key(
                    'Which button stops',
                    comm.buttonStopKey != 0
                        ? 'The one you chose stops.'
                        : comm.buttonTalkKey != 0
                            ? 'Every button but the talk button stops.'
                            : 'Every button stops, and none talks. Choose one for each to use both.',
                    comm.buttonStopKey,
                    true),
            ]),
            const SizedBox(height: 8),
            const Text(
                'Pair the remote first, then Choose and press the button on it. The remote sleeps after a minute or so: '
                'press it to wake it before choosing.',
                style: small),
          ]);
        },
      ),
    );
  }
}
