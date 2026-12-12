import 'dart:async';

import 'package:flutter/material.dart';

import '../comm/board_protocol.dart';
import '../toys/estim_generator.dart';
import 'theme.dart';
import 'widgets.dart';

/// How often the effect's sent while its slider's dragged, and how long after the last command it's sent again,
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

  /// What someone else did to the toys, as the wearer says it (`[levelA, levelB, preset, effect]`): shown here,
  /// never sent. Not while this sender is at its own controls (a command sent a moment ago, or one waiting).
  bool applyRemote(List<int> body) {
    if (body.length < 4 || _later?.isActive == true) return false;
    levels[0] = body[0].clamp(0, 100).toDouble();
    levels[1] = body[1].clamp(0, 100).toDouble();
    if (body[2] != 0) preset = body[2];
    effect = body[3].toDouble();
    stopped = body[0] == 0 && body[1] == 0;
    _later?.cancel();
    _again?.cancel();
    notifyListeners();
    return true;
  }

  /// The levels to 0 and nothing sent: the box was stopped some other way.
  void reset() {
    levels.fillRange(0, 2, 0);
    stopped = true;
    _later?.cancel();
    _again?.cancel();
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

/// A strength set by buttons, not a slider: one slip of a finger on a slider can jump it far past what was meant.
/// Minus 5, minus 1, the value, plus 1, plus 5 (just the 1s with [fives] off, for finding limits); each press is one step and stays within 0 and [max].
class StepButtons extends StatelessWidget {
  final String keyPrefix;
  final int value;
  final int max;
  final String unit;
  final bool fives;
  final int big;
  final ValueChanged<int>? onChanged;   // null: disabled
  const StepButtons(
      {super.key, required this.keyPrefix, required this.value, required this.max, this.unit = '', this.fives = true, this.big = 5, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    Widget step(int d) {
      final to = (value + d).clamp(0, max);
      return Expanded(
        child: SizedBox(
          height: 48,
          child: FilledButton.tonal(
            key: ValueKey('$keyPrefix${d > 0 ? '+' : ''}$d'),
            style: FilledButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: onChanged == null || to == value ? null : () => onChanged!(to),
            child: Text(d > 0 ? '+$d' : '$d', style: Kc.term(16)),
          ),
        ),
      );
    }

    return Row(children: [
      if (fives) ...[step(-big), const SizedBox(width: 6)],
      step(-1),
      SizedBox(
        width: 80,
        child: Text('$value$unit',
            key: ValueKey('${keyPrefix}value'),
            textAlign: TextAlign.center,
            style: Kc.term(22, color: Kc.pink)),
      ),
      step(1),
      if (fives) ...[const SizedBox(width: 6), step(big)],
    ]);
  }
}

/// The E-STIM tab of the Toys page: buttons for each channel's level, the presets, and the effect.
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
        Widget level(int c) => Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Row(children: [
                SizedBox(width: 28, child: Text(c == 0 ? 'A' : 'B', style: Kc.term(16))),
                Expanded(
                  child: StepButtons(
                    keyPrefix: 'estim-level-$c',
                    value: sender.levels[c].round(),
                    max: 100,
                    unit: '%',
                    onChanged: canSend
                        ? (v) {
                            sender.levels[c] = v.toDouble();
                            sender.changed(done: true);
                          }
                        : null,
                  ),
                ),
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
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Row(children: [
                const SizedBox(width: 60, child: Text('EFFECT')),
                Expanded(
                  child: StepButtons(
                    keyPrefix: 'estim-effect',
                    value: sender.effect.round(),
                    max: 255,
                    big: 10,
                    onChanged: canSend
                        ? (v) {
                            sender.effect = v.toDouble();
                            sender.changed(done: true);
                          }
                        : null,
                  ),
                ),
              ]),
            ),
          ]),
          const SizedBox(height: 8),
          const Text("The effect is the preset's speed, like the MK-312's multi-adjust dial turned clockwise: more is faster. "
              'It rests at 128, the middle of 0 to 255.', style: small),
        ]);
      },
    );
  }
}
