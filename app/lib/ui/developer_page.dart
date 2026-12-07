import 'package:flutter/material.dart';

import '../comm/board_link.dart';
import '../comm/background.dart' show holdWakeLock, holdWifiLock;
import '../comm/board_protocol.dart';
import '../comm/comm_controller.dart';
import '../comm/text_responder.dart';
import 'theme.dart';
import 'widgets.dart';

/// Switch off after a while of nothing, for an app left running.
class AutoOffRow extends StatelessWidget {
  final CommController comm;
  const AutoOffRow({super.key, required this.comm});

  static const _choices = [(0, 'Never'), (60, '1 hour'), (120, '2 hours'), (240, '4 hours'), (480, '8 hours')];

  @override
  Widget build(BuildContext context) => Explained(
        help: 'Switches HiveMind off (the server and the board) after this long with the app off screen, '
            'nobody talking and no texts. For when it gets left running: it uses the battery all that time.',
        builder: (context, info) => PanelRow(
          title: 'Switch off when idle',
          trailing: [
            info,
            DropdownButton<int>(
              value: _choices.any((c) => c.$1 == comm.autoOffMinutes) ? comm.autoOffMinutes : 0,
              underline: const SizedBox.shrink(),
              dropdownColor: Kc.raised,
              onChanged: (m) {
                if (m != null) comm.setAutoOffMinutes(m);
              },
              items: [for (final c in _choices) DropdownMenuItem(value: c.$1, child: Text(c.$2))],
            ),
          ],
        ),
      );
}

/// Developer options: shown in Setup once the app's version on the About
/// page has been tapped ten times, and hidden again from here.
class DeveloperPage extends StatelessWidget {
  final CommController comm;
  const DeveloperPage({super.key, required this.comm});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: comm,
      builder: (context, _) {
        final t = comm.talkTo.kind;
        final boardUp = comm.board.state == BoardState.connected;
        final directOld = t == TalkTo.direct && boardUp && !comm.boardTakesDirectVoice;
        return Scaffold(
          appBar: AppBar(title: const Text('Developer options')),
          body: ListView(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
            children: [
              const SectionHeader('Power saving (experimental)'),
              Panel(children: [
                Explained(
                  help: 'Plays silence between voices for a minute, then stops the sound output until the next '
                      'voice or tone. Off keeps it playing the whole time the server is connected: it wakes the '
                      'phone 50 times a second. With Bluetooth headphones, the first moment of the next voice '
                      'might be clipped while they wake up.',
                  builder: (context, info) => PanelRow(
                    title: 'Stop idle sound output',
                    trailing: [info, Switch(value: comm.stopAudioWhenIdle, onChanged: comm.setStopAudioWhenIdle)],
                  ),
                ),
                Explained(
                  help: 'Keeps the phone\'s CPU awake while HiveMind is on, so voices and texts arrive with the '
                      'screen off. Costs battery. Restarts the background service when changed.',
                  builder: (context, info) => PanelRow(
                    title: 'Hold CPU wake lock',
                    trailing: [info, Switch(value: holdWakeLock, onChanged: comm.setHoldWakeLock)],
                  ),
                ),
                Explained(
                  help: 'Keeps the Wi-Fi radio fully awake while HiveMind is on, for the lowest delay. Costs '
                      'battery. Restarts the background service when changed.',
                  builder: (context, info) => PanelRow(
                    title: 'Hold Wi-Fi lock',
                    trailing: [info, Switch(value: holdWifiLock, onChanged: comm.setHoldWifiLock)],
                  ),
                ),
                AutoOffRow(comm: comm),
              ]),
              const SectionHeader('HiveSight view power saving (experimental)'),
              Panel(children: [
                _HsChoice(
                  title: 'Screen refresh rate',
                  help: 'The refresh rate the screen is held at while a recording or session is in front. Highest '
                      '(120 Hz on most phones that have it) is how it has always been; 60 or 30 use the nearest '
                      'rate the screen offers. Applies when the view next opens.',
                  value: comm.hsPower.refresh,
                  choices: const [('highest', 'Highest'), ('60', '60 Hz'), ('30', '30 Hz')],
                  onChanged: (v) => comm.setHiveSightPower(comm.hsPower.copyWith(refresh: v)),
                ),
                Explained(
                  help: 'Off draws the picture every frame, even while nothing moves. On draws about 10 times a '
                      'second while the picture is black, a colour or a still with no effects, words or choices '
                      'up, and goes back to every frame as soon as anything changes. Applies when the view next '
                      'opens.',
                  builder: (context, info) => PanelRow(
                    title: 'Draw less while nothing moves',
                    trailing: [
                      info,
                      Switch(
                        value: comm.hsPower.slowWhenStill,
                        onChanged: (v) => comm.setHiveSightPower(comm.hsPower.copyWith(slowWhenStill: v)),
                      ),
                    ],
                  ),
                ),
                Explained(
                  help: 'On keeps the phone at a speed it can hold for ever (Android\'s sustained performance '
                      'mode): steady, but it stops the phone clocking down. Off lets it idle down, and heat can '
                      'make it slow down later. Applies when the view next opens.',
                  builder: (context, info) => PanelRow(
                    title: 'Sustained performance mode',
                    trailing: [
                      info,
                      Switch(
                        value: comm.hsPower.sustained,
                        onChanged: (v) => comm.setHiveSightPower(comm.hsPower.copyWith(sustained: v)),
                      ),
                    ],
                  ),
                ),
                _HsChoice(
                  title: 'Head sensor rate',
                  help: 'How often the head sensor reports while a 360 picture shows. Fastest is how it has always '
                      'been; 100 or 50 Hz ask for less. Too low and the picture lags behind the head. Applies when '
                      'the view next opens.',
                  value: comm.hsPower.head,
                  choices: const [('fastest', 'Fastest'), ('100', '100 Hz'), ('50', '50 Hz')],
                  onChanged: (v) => comm.setHiveSightPower(comm.hsPower.copyWith(head: v)),
                ),
                _HsChoice(
                  title: 'Live video decoder',
                  help: 'For a live session\'s video, not recordings. Realtime is how it has always been: the '
                      'fastest clocks, the lowest delay. Relaxed asks for normal priority and half the rate, which '
                      'might add some delay or dropped frames. Applies when the view next opens.',
                  value: comm.hsPower.decoder,
                  choices: const [('realtime', 'Realtime'), ('relaxed', 'Relaxed')],
                  onChanged: (v) => comm.setHiveSightPower(comm.hsPower.copyWith(decoder: v)),
                ),
                _HsChoice(
                  title: 'Wi-Fi lock in a live session',
                  help: 'The Wi-Fi mode held while a live session is in front (a recording plays from the phone and '
                      'holds none). Low latency is how it has always been. High performance keeps the radio awake '
                      'but without the latency tuning; None lets Wi-Fi power save, which may add jitter to a live '
                      'stream. Applies when the view next opens.',
                  value: comm.hsPower.wifi,
                  choices: const [('low-latency', 'Low latency'), ('high-perf', 'High performance'), ('none', 'None')],
                  onChanged: (v) => comm.setHiveSightPower(comm.hsPower.copyWith(wifi: v)),
                ),
              ]),
              const SectionHeader('Auto responders'),
              Panel(children: [
                Explained(
                  help: 'Each transmission heard on the channel you talk to is recorded and sent back as a '
                      'transmission of yours, the same way it came (server or direct), 1 second after it ends: '
                      'at most 30 seconds of it, and the recording is discarded once it\'s sent. Not in a call, '
                      'and not while you talk. A transmission that starts while one is sent back, or just after, '
                      'isn\'t answered, so two responders don\'t answer each other for ever.',
                  builder: (context, info) => PanelRow(
                    title: 'Voice responder',
                    subtitle: !comm.voiceResponder.on
                        ? 'Off'
                        : t == TalkTo.person
                            ? 'Paused: talking to one person'
                            : directOld
                                ? "Paused: the unit's firmware can't send it over direct"
                                : comm.voiceResponder.playing
                                    ? 'Sending one back'
                                    : 'Listening on ${t == TalkTo.direct ? 'the direct channel' : 'the server channel'}',
                    trailing: [
                      info,
                      Switch(value: comm.voiceResponder.on, onChanged: comm.setVoiceResponder),
                    ],
                  ),
                ),
                Explained(
                  help: 'Each text received is echoed back to the conversation it came in, on every channel, '
                      'the ways a text there goes, a second after it comes. A text sent to you privately that '
                      'starts with / is a command instead, answered privately; /help lists them. A text typed on '
                      'this phone in the last minute isn\'t echoed, nor the same text twice within 5 seconds, so '
                      'two responders don\'t echo each other for ever. Over adb too: see text_responder.dart.',
                  builder: (context, info) => PanelRow(
                    title: 'Text responder',
                    subtitle: !comm.textResponder.on
                        ? 'Off'
                        : comm.textResponder.echo
                            ? 'Echoing texts, taking commands'
                            : 'Taking commands, not echoing',
                    trailing: [
                      info,
                      Switch(value: comm.textResponder.on, onChanged: comm.setTextResponder),
                    ],
                  ),
                ),
                if (comm.textResponder.on)
                  PanelRow(
                    title: 'Echo texts',
                    subtitle: 'Off leaves only the commands',
                    trailing: [Switch(value: comm.textResponder.echo, onChanged: comm.setTextEcho)],
                  ),
              ]),
              if (comm.textResponder.on) ...[
                const SectionHeader('Commands'),
                Panel(children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SelectableText(TextResponder.help, style: Kc.term(14)),
                  ),
                ]),
              ],
              const SectionHeader('Hide'),
              Panel(children: [
                PanelRow(
                  title: 'Show developer options',
                  subtitle: 'Off hides them again, and turns the responders off',
                  trailing: [
                    Switch(
                      value: comm.developerOptions,
                      onChanged: (on) {
                        comm.setDeveloperOptions(on);
                        if (!on) Navigator.of(context).pop();
                      },
                    ),
                  ],
                ),
              ]),
            ],
          ),
        );
      },
    );
  }
}

/// One of the HiveSight view's power choices, in a dropdown.
class _HsChoice extends StatelessWidget {
  final String title;
  final String help;
  final String value;
  final List<(String, String)> choices;
  final ValueChanged<String> onChanged;
  const _HsChoice({
    required this.title,
    required this.help,
    required this.value,
    required this.choices,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => Explained(
        help: help,
        builder: (context, info) => PanelRow(
          title: title,
          trailing: [
            info,
            DropdownButton<String>(
              value: choices.any((c) => c.$1 == value) ? value : choices.first.$1,
              underline: const SizedBox.shrink(),
              dropdownColor: Kc.raised,
              onChanged: (v) {
                if (v != null) onChanged(v);
              },
              items: [for (final c in choices) DropdownMenuItem(value: c.$1, child: Text(c.$2))],
            ),
          ],
        ),
      );
}
