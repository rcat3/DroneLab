import 'dart:async';

import 'package:flutter/material.dart';

import '../comm/board_protocol.dart';
import '../toys/estim_generator.dart';
import 'theme.dart';
import 'widgets.dart';

/// How often a level's sent while its slider's dragged, and how long after the last command it's sent again,
/// in case it was lost: as the Vibe tab does.
const estimDragEvery = Duration(milliseconds: 300);
const estimAgainAfter = Duration(milliseconds: 1500);

/// What the E-STIM tab has set, and what it sends: the levels (a share of the wearer's range, 0 to 100), the
/// preset by its MK-312 mode number and the effect (0 to 255). [send] puts a command on its way (log: false
/// for the one sent again); [make] numbers a command.
class EstimSender extends ChangeNotifier {
  EstimSender({required this.make, required this.send, DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final OthersCommand Function(OthersCommand what) make;
  final void Function(OthersCommand cmd, {bool log}) send;
  final DateTime Function() _clock;

  final List<double> levels = [0, 0];
  int preset = 0x76;
  double effect = 128;
  bool stopped = false;

  DateTime? _sentAt;
  Timer? _later, _again;
  bool _disposed = false;

  /// The levels, preset and effect as they are, sent: while a slider's dragged no more often than
  /// [estimDragEvery], and again a little after it's let go.
  void changed({required bool done}) {
    stopped = false;
    notifyListeners();
    _later?.cancel();
    final last = _sentAt;
    final wait = last == null ? Duration.zero : estimDragEvery - _clock().difference(last);
    if (!done && wait > Duration.zero) {
      _later = Timer(wait, () {
        if (!_disposed) _send(again: true);
      });
      return;
    }
    _send(again: done);
  }

  void _send({required bool again}) {
    _sentAt = _clock();
    final cmd = make(OthersCommand.setEstim(
        levelA: levels[0].round(), levelB: levels[1].round(), preset: preset, effect: effect.round()));
    send(cmd);
    _again?.cancel();
    if (again) _again = Timer(estimAgainAfter, () => send(cmd, log: false));
  }

  /// STOP: the levels to 0 and the box told, sent again in a moment in case it was lost.
  void stop() {
    levels.fillRange(0, 2, 0);
    stopped = true;
    _later?.cancel();
    _again?.cancel();
    final cmd = make(OthersCommand.stopEstim());
    send(cmd);
    _again = Timer(estimAgainAfter, () => send(cmd, log: false));
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _later?.cancel();
    _again?.cancel();
    super.dispose();
  }
}

/// The E-STIM tab of the Toys page: a slider for each channel, the presets, and the effect.
class EstimControlTab extends StatelessWidget {
  final EstimSender sender;
  final List<EstimPreset> presets;
  final bool canSend;
  const EstimControlTab({super.key, required this.sender, required this.presets, required this.canSend});

  @override
  Widget build(BuildContext context) {
    const small = TextStyle(color: Kc.muted, fontSize: 13);
    return ListenableBuilder(
      listenable: sender,
      builder: (context, _) {
        Widget level(int c) => Container(
              padding: const EdgeInsets.fromLTRB(12, 4, 16, 4),
              child: Row(children: [
                SizedBox(width: 72, child: Text(c == 0 ? 'A' : 'B', style: Kc.term(16))),
                Expanded(
                  child: Slider(
                    key: ValueKey('estim-level-$c'),
                    value: sender.levels[c],
                    max: 100,
                    divisions: 100,
                    label: '${sender.levels[c].round()} %',
                    onChanged: canSend
                        ? (v) {
                            sender.levels[c] = v;
                            sender.changed(done: false);
                          }
                        : null,
                    onChangeEnd: canSend ? (_) => sender.changed(done: true) : null,
                  ),
                ),
                SizedBox(
                    width: 48,
                    child: Text('${sender.levels[c].round()}%', textAlign: TextAlign.end, style: Kc.term(16, color: Kc.pink))),
              ]),
            );
        return ListView(padding: const EdgeInsets.all(16), children: [
          Explained(
            help: 'A share of what they accept, never a strength: 100 % is the most they set for themselves. '
                'The level climbs at their own limit, so a high level takes a moment to arrive.',
            helpPadding: const EdgeInsets.only(bottom: 6),
            builder: (context, info) => Row(children: [
              const Expanded(child: Text('Level, as a share of their range', style: small)),
              info,
            ]),
          ),
          Panel(children: [level(0), level(1)]),
          const SizedBox(height: 12),
          Text('PRESET', style: Kc.term(14, color: Kc.muted)),
          const SizedBox(height: 6),
          LayoutBuilder(
            builder: (context, box) {
              final w = (box.maxWidth - 8) / 2;
              return Wrap(spacing: 8, runSpacing: 8, children: [
                for (final p in presets)
                  SizedBox(
                    width: w,
                    child: ChoiceChip(
                      label: SizedBox(width: double.infinity, child: Text(p.name.toUpperCase(), textAlign: TextAlign.center)),
                      labelStyle: Kc.term(16, color: sender.preset == p.mk312Mode ? Kc.pink : Kc.text),
                      selected: sender.preset == p.mk312Mode,
                      onSelected: canSend
                          ? (_) {
                              sender.preset = p.mk312Mode!;
                              sender.changed(done: true);
                            }
                          : null,
                    ),
                  ),
              ]);
            },
          ),
          const SizedBox(height: 12),
          Panel(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Row(children: [
                const SizedBox(width: 72, child: Text('EFFECT')),
                Expanded(
                  child: Slider(
                    key: const ValueKey('estim-effect'),
                    value: sender.effect,
                    max: 255,
                    divisions: 255,
                    label: '${sender.effect.round()}',
                    onChanged: canSend
                        ? (v) {
                            sender.effect = v;
                            sender.changed(done: false);
                          }
                        : null,
                    onChangeEnd: canSend ? (_) => sender.changed(done: true) : null,
                  ),
                ),
              ]),
            ),
          ]),
          const SizedBox(height: 8),
          const Text("The effect is the preset's speed (the MK-312's multi-adjust), 128 as it is by default", style: small),
        ]);
      },
    );
  }
}
