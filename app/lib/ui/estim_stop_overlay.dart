import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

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
    // Kept alive but out of sight (a tab that isn't showing) doesn't count: its tickers are off
    final want = widget.active && (ModalRoute.of(context)?.isCurrent ?? true) && TickerMode.of(context);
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

/// A STOP that floats over every screen while a toy is playing (and the app's in front), for something to press
/// if anything's wrong. It can be dragged out of the way. After a STOP it stays as "tap to allow commands", as
/// commands from others don't play until the wearer says so.
class EstimStopOverlay extends StatefulWidget {
  /// Tells when the things [listen] gives may have appeared (the app's controller: the box is made once it has
  /// started).
  final Listenable changes;

  /// What to rebuild on: the toys and the box, as they are now.
  final Listenable Function() listen;

  /// Whether a toy's playing, and whether commands are held back.
  final bool Function() active, locked;

  /// The wearer's STOP, and allowing commands again.
  final VoidCallback stop, allow;
  final Widget child;
  const EstimStopOverlay({
    super.key,
    required this.changes,
    required this.listen,
    required this.active,
    required this.locked,
    required this.stop,
    required this.allow,
    required this.child,
  });

  @override
  State<EstimStopOverlay> createState() => _EstimStopOverlayState();
}

class _EstimStopOverlayState extends State<EstimStopOverlay> {
  /// From the right and bottom edges, kept while the app runs.
  static Offset _from = const Offset(16, 130);

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      widget.child,
      ListenableBuilder(
        listenable: widget.changes,
        builder: (context, _) => ListenableBuilder(
          listenable: Listenable.merge([widget.listen(), _stopsOnScreen]),
          builder: (context, _) => _button(),
        ),
      ),
    ]);
  }

  Widget _button() {
    final active = widget.active(), held = widget.locked();
    if (_stopsOnScreen.value > 0 || !(active || held)) return const SizedBox.shrink();
    final locked = held && !active;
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
                onTap: locked ? widget.allow : widget.stop,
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
  }
}
