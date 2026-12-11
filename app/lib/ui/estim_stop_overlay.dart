import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../toys/phone_estim.dart';
import 'theme.dart';

/// How many screens show a STOP of their own right now: the floating one stays away while there's one.
final ValueNotifier<int> _stopsOnScreen = ValueNotifier(0);

/// Wrap a screen's own STOP in this: while it's the screen in front and [active], the floating STOP isn't shown.
class HasStopButton extends StatefulWidget {
  final bool active;
  final Widget child;
  const HasStopButton({super.key, this.active = true, required this.child});

  @override
  State<HasStopButton> createState() => _HasStopButtonState();
}

class _HasStopButtonState extends State<HasStopButton> {
  bool _counted = false;

  void _sync() {
    final want = widget.active && (ModalRoute.of(context)?.isCurrent ?? true);
    if (want == _counted) return;
    _counted = want;
    final d = want ? 1 : -1;
    SchedulerBinding.instance.addPostFrameCallback((_) => _stopsOnScreen.value += d);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(HasStopButton old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    if (_counted) scheduleMicrotask(() => _stopsOnScreen.value -= 1);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A STOP that floats over every screen while E-stim is playing (and the app's in front), for something to press
/// if anything's wrong. It can be dragged out of the way. After a STOP it stays as "tap to allow commands", as
/// commands from others don't play until the wearer says so.
class EstimStopOverlay extends StatefulWidget {
  final PhoneEstim? Function() estim;
  final Widget child;
  const EstimStopOverlay({super.key, required this.estim, required this.child});

  @override
  State<EstimStopOverlay> createState() => _EstimStopOverlayState();
}

class _EstimStopOverlayState extends State<EstimStopOverlay> {
  /// From the right and bottom edges, kept while the app runs.
  static Offset _from = const Offset(16, 130);

  @override
  Widget build(BuildContext context) {
    final e = widget.estim();
    if (e == null) return widget.child;
    return Stack(children: [
      widget.child,
      ListenableBuilder(
        listenable: Listenable.merge([e, _stopsOnScreen]),
        builder: (context, _) {
          if (_stopsOnScreen.value > 0 || !(e.active || e.locked)) return const SizedBox.shrink();
          final locked = e.locked && !e.active;
          return LayoutBuilder(builder: (context, box) {
            final w = locked ? 190.0 : 76.0, h = 76.0;
            final dx = _from.dx.clamp(0.0, (box.maxWidth - w).clamp(0.0, double.infinity));
            final dy = _from.dy.clamp(0.0, (box.maxHeight - h).clamp(0.0, double.infinity));
            return Stack(children: [
              Positioned(
                right: dx,
                bottom: dy,
                child: GestureDetector(
                  key: const ValueKey('estim-float'),
                  onPanUpdate: (d) => setState(() => _from = Offset(
                      (_from.dx - d.delta.dx).clamp(0.0, box.maxWidth - w), (_from.dy - d.delta.dy).clamp(0.0, box.maxHeight - h))),
                  child: Material(
                    color: locked ? Kc.warn : Kc.red,
                    elevation: 6,
                    shape: locked ? const StadiumBorder() : const CircleBorder(),
                    child: InkWell(
                      customBorder: locked ? const StadiumBorder() : const CircleBorder(),
                      onTap: locked ? e.allow : e.stopByWearer,
                      child: SizedBox(
                        width: w,
                        height: h,
                        child: Center(
                          child: locked
                              ? Row(mainAxisSize: MainAxisSize.min, children: [
                                  const Icon(Icons.lock_open_rounded, color: Colors.black),
                                  const SizedBox(width: 8),
                                  Text('TAP TO ALLOW', style: Kc.term(16, color: Colors.black)),
                                ])
                              : Column(mainAxisSize: MainAxisSize.min, children: [
                                  const Icon(Icons.stop_rounded, size: 34, color: Colors.white),
                                  Text('STOP', style: Kc.term(14, color: Colors.white)),
                                ]),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ]);
          });
        },
      ),
    ]);
  }
}
