import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Draws a clear outline around whatever a controller or keyboard has selected, on any screen and whatever the widget is
/// (not every one shows its own focus). Nothing shows while the app is used by touch.
class FocusOutline extends StatefulWidget {
  final Widget child;
  const FocusOutline({super.key, required this.child});

  @override
  State<FocusOutline> createState() => _FocusOutlineState();
}

class _FocusOutlineState extends State<FocusOutline> with SingleTickerProviderStateMixin {
  late final Ticker _tick = createTicker((_) => _measure());
  Rect? _rect;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_changed);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_changed);
    _tick.dispose();
    super.dispose();
  }

  void _changed() {
    final show = FocusManager.instance.highlightMode == FocusHighlightMode.traditional &&
        FocusManager.instance.primaryFocus != null;
    if (show && !_tick.isActive) _tick.start();
    if (!show && _tick.isActive) {
      _tick.stop();
      if (_rect != null) setState(() => _rect = null);
    }
  }

  // Every frame while something is selected: the thing may be scrolling
  void _measure() {
    final node = FocusManager.instance.primaryFocus;
    final mine = context.findRenderObject();
    Rect? r;
    if (node != null && node is! FocusScopeNode && mine is RenderBox && mine.hasSize) {
      final box = node.context?.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        final o = mine.globalToLocal(box.localToGlobal(Offset.zero));
        r = o & box.size;
        // A whole-screen focus (a page's own) is not a selection
        if (r.width > mine.size.width * 0.9 && r.height > mine.size.height * 0.85) r = null;
      }
    }
    if (r != _rect) setState(() => _rect = r);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        if (_rect != null)
          Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _Ring(_rect!)))),
      ],
    );
  }
}

class _Ring extends CustomPainter {
  final Rect rect;
  _Ring(this.rect);

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(rect.inflate(3), const Radius.circular(10));
    canvas.drawRRect(r.inflate(1.5), Paint()..style = PaintingStyle.stroke..strokeWidth = 6..color = const Color(0xCC000000));
    canvas.drawRRect(r, Paint()..style = PaintingStyle.stroke..strokeWidth = 3..color = const Color(0xFFFF40C0));
  }

  @override
  bool shouldRepaint(_Ring old) => old.rect != rect;
}
