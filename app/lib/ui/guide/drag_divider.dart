import 'package:flutter/material.dart';

import '../theme.dart';

/// A divider between two panels that the pointer can drag. [vertical] is a vertical line (between panels side by side);
/// [onDrag] hears how far it moved along the axis it moves on, and a double click calls [onReset].
class DragDivider extends StatelessWidget {
  final bool vertical;
  final void Function(double delta) onDrag;
  final VoidCallback? onReset;
  const DragDivider({super.key, required this.vertical, required this.onDrag, this.onReset});

  @override
  Widget build(BuildContext context) {
    final line = Container(color: Kc.line, width: vertical ? 1 : null, height: vertical ? null : 1);
    return MouseRegion(
      cursor: vertical ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onDoubleTap: onReset,
        onHorizontalDragUpdate: vertical ? (d) => onDrag(d.delta.dx) : null,
        onVerticalDragUpdate: vertical ? null : (d) => onDrag(d.delta.dy),
        child: SizedBox(width: vertical ? 5 : null, height: vertical ? null : 3, child: Center(child: line)),
      ),
    );
  }
}
