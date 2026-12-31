import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;

import '../comm/comm_controller.dart';
import '../toys/coyote_driver.dart' show coyoteFreqBalance, coyoteWidthBalance;
import '../toys/estim_calibration.dart';
import '../toys/phone_estim.dart';
import '../toys/virtual_coyote.dart';
import 'estim_control.dart' show StepButtons;
import 'estim_safety_page.dart';
import 'estim_stop_overlay.dart';
import 'remote_button_page.dart';
import 'theme.dart';
import 'widgets.dart';

/// Setup → E-stim: find the Coyote box, then set what the wearer feels: for each channel where they first feel
/// it (the minimum) and their limit (the maximum, the only safety limit), found by raising a steady wave from
/// 0 at the ramp limit. Until this is done in a session, nothing anyone sends plays (toys/phone_estim.dart).
class EstimSetupPage extends StatefulWidget {
  /// The phone's box; null if the presets couldn't be loaded.
  final PhoneEstim? estim;

  /// For the unit's talk button as a STOP; null without (tests).
  final CommController? comm;
  const EstimSetupPage({super.key, required this.estim, this.comm});

  @override
  State<EstimSetupPage> createState() => _EstimSetupPageState();
}

class _EstimSetupPageState extends State<EstimSetupPage> {
  PhoneEstim? get _e => widget.estim;

  /// The ceilings a test can reach: the usual, and all the box does.
  static const _usual = 100, _most = 200;
  bool _higher = false;
  final List<double> _now = [0, 0];
  final List<int?> _min = [null, null], _max = [null, null];
  int _ramp = 20;
  bool _looking = false;

  int get _ceiling => _higher ? _most : _usual;

  /// The virtual box is for trying things on a computer.
  bool get _desktop => const {TargetPlatform.linux, TargetPlatform.windows, TargetPlatform.macOS}
      .contains(defaultTargetPlatform);

  @override
  void dispose() {
    // Leaving mid-test ends it with nothing kept
    _e?.cancelTest();
    super.dispose();
  }

  Future<void> _find() async {
    setState(() => _looking = true);
    await _e?.find();
    if (mounted) setState(() => _looking = false);
  }

  Future<void> _start() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Before you start'),
        content: const SingleChildScrollView(
          child: Text(
            'Pads only where e-stim is safe for you: never on the head, neck, throat or chest, or anywhere the current '
            'could cross the heart, and never with a pacemaker, a heart condition or on broken skin. Not asleep, '
            'driving, or in or near water.\n\n'
            'The strength starts at 0. Raise it a step at a time and stop well before it is uncomfortable: your limit '
            'is the most this box will ever be sent, by you or anyone else.\n\n'
            'STOP, or leaving this page, sets it to 0 at once. Take the pads off if anything feels wrong.',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Start')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _now.fillRange(0, 2, 0);
      _min.fillRange(0, 2, null);
      _max.fillRange(0, 2, null);
    });
    _e?.rampUpPerSec = _ramp;
    _e?.beginTest(ceiling: _ceiling);
  }

  void _set(int ch, double v) {
    setState(() => _now[ch] = v);
    _e?.testStrength(_now[0].round(), _now[1].round());
  }

  void _stop() {
    setState(() => _now.fillRange(0, 2, 0));
    _e?.testStrength(0, 0);
    // STOP is for every toy, and holds commands until they're allowed
    final c = widget.comm;
    c == null ? _e?.stopAll() : c.stopEverything();
  }

  void _done() {
    EstimCalibration of(int ch) {
      final hi = _max[ch];
      if (hi == null || hi <= 0) return const EstimCalibration();
      return EstimCalibration(min: (_min[ch] ?? 0).clamp(0, hi), max: hi);
    }

    _e?.finishTest(of(0), of(1), rampUp: _ramp);
  }

  bool get _canFinish => [for (var c = 0; c < 2; c++) _max[c] != null && _max[c]! > 0].any((x) => x);

  Widget _feelRow(PhoneEstim e, String name, int value, ValueChanged<int> set) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: const TextStyle(color: Kc.muted, fontSize: 13)),
          const SizedBox(height: 4),
          StepButtons(keyPrefix: 'estim-feel-${name.startsWith('Low') ? 'freq' : 'width'}', value: value, max: 255, big: 10, onChanged: set),
        ]),
      );

  /// Nothing else is offered until the safety notes have been read and agreed to.
  Widget _agreeFirst(PhoneEstim e) => ListView(padding: const EdgeInsets.all(16), children: [
        const SectionHeader('Safety first'),
        Panel(children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
                'E-stim can hurt you if it is used carelessly, and some people must not use it at all. Read the '
                'safety notes before you connect a box. It takes a few minutes.'),
          ),
          PanelRow(
            leading: const Icon(Icons.health_and_safety_outlined, color: Kc.pink),
            title: 'Safety notes',
            subtitle: 'Who should not use it, where the pads never go, and how to use it',
            trailing: [
              FilledButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => EstimSafetyPage(estim: e))),
                child: const Text('Read'),
              ),
            ],
          ),
        ]),
      ]);

  Widget _channel(int ch) {
    final name = ch == 0 ? 'Channel A' : 'Channel B';
    final v = _now[ch].round();
    return Column(children: [
      PanelRow(
        title: name,
        subtitle: 'Strength $v of $_ceiling'
            '${_min[ch] == null ? '' : ' · feel it at ${_min[ch]}'}${_max[ch] == null ? '' : ' · limit ${_max[ch]}'}',
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: StepButtons(keyPrefix: 'estim-test-$ch', value: v, max: _ceiling, fives: false, onChanged: (x) => _set(ch, x.toDouble())),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
        child: Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: v > 0 ? () => setState(() => _min[ch] = v) : null,
              child: const Text('I FEEL IT'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              onPressed: v > 0
                  ? () {
                      setState(() {
                        _max[ch] = v;
                        if (_min[ch] != null && _min[ch]! > v) _min[ch] = v;
                        _now[ch] = 0;
                      });
                      _e?.testStrength(_now[0].round(), _now[1].round());
                    }
                  : null,
              child: const Text('THIS IS MY LIMIT'),
            ),
          ),
        ]),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    const small = TextStyle(color: Kc.muted, fontSize: 13);
    final e = _e;
    return Scaffold(
      appBar: AppBar(title: const Text('E-stim')),
      body: e == null
          ? const Padding(padding: EdgeInsets.all(16), child: Text("E-stim isn't available", style: small))
          : ListenableBuilder(
              listenable: e,
              builder: (context, _) {
                if (!e.safetyAgreed) return _agreeFirst(e);
                final up = e.link == EstimLink.connected;
                return ListView(
                    // Clear of the system navigation bar, which the page draws under
                    padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
                    children: [
                  Explained(
                    help: 'A DG-LAB Coyote 3 box, run by this phone. Others can only play it if you have allowed them '
                        'in Permissions → E-stim, and only after you set your own limits here each time you turn it on. '
                        'They send a share of your range, never a strength: your limit is the most the box is ever sent.',
                    builder: (context, info) => SectionHeader('Box', trailing: info),
                  ),
                  Panel(children: [
                    PanelRow(
                      leading: Icon(Icons.bolt, color: up ? Kc.pink : Kc.muted),
                      title: up && e.isVirtual ? 'Virtual Coyote' : 'Coyote 3',
                      subtitle: switch (e.link) {
                        EstimLink.connected => e.battery < 0 ? 'Connected' : 'Connected · battery ${e.battery}%',
                        EstimLink.connecting => 'Connecting…',
                        EstimLink.looking => e.remembered == null ? 'Looking for it… it must be in pairing mode to be seen' : 'Looking for it…',
                        EstimLink.off => e.error ??
                            (e.seen.length > 1
                                ? 'Several Coyotes found'
                                : e.remembered == null
                                    ? 'Turn it on and close the DG-LAB app. Put it in pairing mode: pull both wheels down '
                                        'until the shoulder lights flash yellow and blue. Then look for it'
                                    : 'Not connected'),
                      },
                      trailing: [
                        if (up)
                          TextButton(onPressed: e.disable, child: const Text('Turn off'))
                        else
                          TextButton(
                            onPressed: _looking || e.link != EstimLink.off ? null : _find,
                            child: const Text('Look for it'),
                          ),
                      ],
                    ),
                  ]),
                  if (_desktop && e.link == EstimLink.off)
                    Panel(children: [
                      PanelRow(
                        leading: const Icon(Icons.computer, color: Kc.muted),
                        title: 'Virtual Coyote',
                        subtitle: 'A pretend Coyote, for trying E-stim without one. It shows what it would put out',
                        trailing: [
                          TextButton(
                            key: const ValueKey('estim-virtual'),
                            onPressed: _looking ? null : () => e.connect(virtualCoyoteId),
                            child: const Text('Use it'),
                          ),
                        ],
                      ),
                    ]),
                  Panel(children: [
                    PanelRow(
                      leading: const Icon(Icons.health_and_safety_outlined, color: Kc.muted),
                      title: 'Safety notes',
                      subtitle: 'Read them again whenever you like',
                      trailing: [
                        TextButton(
                          onPressed: () =>
                              Navigator.of(context).push(MaterialPageRoute(builder: (_) => EstimSafetyPage(estim: e))),
                          child: const Text('Read'),
                        ),
                      ],
                    ),
                  ]),
                  if (!up && e.link == EstimLink.off && e.seen.length > 1) ...[
                    const SectionHeader('Which one?'),
                    Panel(children: [
                      for (final id in e.seen)
                        PanelRow(
                          leading: const Icon(Icons.bolt, color: Kc.muted),
                          title: 'Coyote …${id.length > 5 ? id.substring(id.length - 5) : id}',
                          subtitle: 'Turn the others off to be sure which this is',
                          trailing: [TextButton(onPressed: () => e.connect(id), child: const Text('Use this'))],
                        ),
                    ]),
                  ],
                  if (up && !e.testing) ...[
                    const SectionHeader('Your limits'),
                    Panel(children: [
                      PanelRow(
                        leading: Icon(e.calibrated ? Icons.check_circle_outline : Icons.warning_amber_outlined,
                            color: e.calibrated ? Kc.pink : Kc.muted),
                        title: e.calibrated ? 'Set for this time' : 'Not set',
                        subtitle: e.calibrated
                            ? 'A: feel ${e.calA.min}, limit ${e.calA.max}   B: feel ${e.calB.min}, limit ${e.calB.max}'
                            : 'Nothing plays until you have set them',
                        trailing: [TextButton(onPressed: _start, child: Text(e.calibrated ? 'Redo' : 'Set them'))],
                      ),
                      PanelRow(
                        title: 'Fastest rise',
                        subtitle: 'How fast the strength may climb, in steps a second',
                        trailing: [
                          DropdownButton<int>(
                            value: _ramp,
                            underline: const SizedBox.shrink(),
                            dropdownColor: Kc.raised,
                            onChanged: (v) {
                              if (v == null) return;
                              setState(() => _ramp = v);
                              e.rampUpPerSec = v;
                            },
                            items: [for (final r in const [5, 10, 20, 40]) DropdownMenuItem(value: r, child: Text('$r'))],
                          ),
                        ],
                      ),
                    ]),
                    if (widget.comm case final comm?) ...[
                      const SectionHeader('STOP button'),
                      Panel(children: [
                        PanelRow(
                          title: "The unit's remote button",
                          subtitle: 'Pair it and choose which button stops E-stim, and which talks',
                          trailing: const [Icon(Icons.chevron_right, color: Kc.muted)],
                          onTap: () => Navigator.of(context)
                              .push(MaterialPageRoute(builder: (_) => RemoteButtonPage(comm: comm))),
                        ),
                          if (defaultTargetPlatform == TargetPlatform.android)
                            PanelRow(
                              title: "Use a controller's button as STOP",
                              subtitle: 'A gamepad or a keyboard-mode remote paired with this phone, the one used for HiveSight. '
                                  'Pick the button under E-stim STOP. It works on any screen, with or without a unit.',
                              trailing: [
                                TextButton(
                                  key: const ValueKey('estim-controller-stop'),
                                  onPressed: () => const MethodChannel('dronelab/hivesight').invokeMethod('controllerSetup'),
                                  child: const Text('Choose'),
                                ),
                              ],
                            ),
                      ]),
                    ],
                    const SectionHeader('Feel'),
                    Panel(children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Text(
                            "How the box's pulses feel, kept in the box. Lower values are smoother, higher ones throb "
                            'and thump more at the slow settings.',
                            style: small),
                      ),
                      _feelRow(e, 'Low-rate throb', e.feelFreq, (v) => e.setFeel(v, e.feelWidth)),
                      _feelRow(e, 'Pulse width', e.feelWidth, (v) => e.setFeel(e.feelFreq, v)),
                      PanelRow(
                        title: "The box's usual",
                        subtitle: '$coyoteFreqBalance and $coyoteWidthBalance',
                        trailing: [
                          TextButton(
                              onPressed: () => e.setFeel(coyoteFreqBalance, coyoteWidthBalance),
                              child: const Text('Reset')),
                        ],
                      ),
                    ]),
                    const SizedBox(height: 8),
                    Text(
                        e.calibrated
                            ? 'On. People you have allowed in Permissions → E-stim can play it, up to your limits.'
                            : 'Off until your limits are set.',
                        style: small),
                  ],
                  if (e.testing) ...[
                    const SectionHeader('Find your limits'),
                    Panel(children: [
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                            'A steady wave plays on both channels. Raise a channel slowly until you first feel it and press '
                            'I FEEL IT, then on to your limit, the most you would want, and press THIS IS MY LIMIT. '
                            'A channel with no limit stays off.',
                            style: small),
                      ),
                      _channel(0),
                      const Divider(height: 1),
                      _channel(1),
                      PanelRow(
                        title: 'Allow up to the box maximum',
                        subtitle: 'The strength goes to 200 instead of 100. Most people never need it.',
                        trailing: [
                          Switch(
                            value: _higher,
                            onChanged: (on) {
                              setState(() => _higher = on);
                              _now.fillRange(0, 2, 0);
                              e.beginTest(ceiling: _ceiling);
                            },
                          ),
                        ],
                      ),
                    ]),
                    HasStopButton(child: StopBar(onPressed: _stop, label: 'STOP')),
                    Row(children: [
                      TextButton(
                        onPressed: () {
                          _stop();
                          e.cancelTest();
                        },
                        child: const Text('Cancel'),
                      ),
                      const Spacer(),
                      FilledButton(onPressed: _canFinish ? _done : null, child: const Text('Done')),
                    ]),
                  ],
                ]);
              },
            ),
    );
  }
}
