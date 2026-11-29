/// The timeline at the bottom of the editor: a ruler, the tracks with their names on the left, a clip as a
/// coloured bar as long as it lasts, and the playhead through it all. See [ClipDoc] for how a clip's
/// length comes from the cues.
library;

import 'dart:math' as math;

import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';

import '../../comm/hivesight_clips.dart';
import '../theme.dart';
import 'timeline_util.dart';

const timelineLabelWidth = 112.0;
const timelineRulerHeight = 26.0;
const timelineRowHeight = 40.0;

/// The colour of a kind of clip.
Color clipColor(ClipKind k) => switch (k) {
  ClipKind.look => const Color(0xFF4A6FA5),
  ClipKind.visual => const Color(0xFF1E8C8C),
  ClipKind.words => const Color(0xFFB8860B),
  ClipKind.music => const Color(0xFF7E57C2),
  ClipKind.voice => const Color(0xFFAD4FA0),
  ClipKind.toys => const Color(0xFFC2185B),
};

IconData clipIcon(ClipKind k) => switch (k) {
  ClipKind.look => Icons.tune,
  ClipKind.visual => Icons.image_outlined,
  ClipKind.words => Icons.text_fields,
  ClipKind.music => Icons.music_note,
  ClipKind.voice => Icons.mic_none,
  ClipKind.toys => Icons.vibration,
};

/// What a drag on a clip does.
enum DragKind { move, trimStart, trimEnd, fadeIn, fadeOut }

/// Declines the wheel while Ctrl is held, so the timeline can zoom with it instead of scrolling.
class _CtrlPhysics extends ScrollPhysics {
  const _CtrlPhysics({super.parent});

  @override
  _CtrlPhysics applyTo(ScrollPhysics? ancestor) => _CtrlPhysics(parent: buildParent(ancestor));

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) =>
      !HardwareKeyboard.instance.isControlPressed && super.shouldAcceptUserOffset(position);
}

class TimelineView extends StatelessWidget {
  final ClipDoc doc;

  /// Which clip is selected (an index into [ClipDoc.clips]).
  final int? selected;

  /// The playhead, seconds.
  final double t;

  /// Pixels a second.
  final double zoom;
  final ScrollController scroll;
  final void Function(int? clip) onSelect;
  final void Function(double t) onSeek;

  /// A drag of a clip (or of one of its edges or fade handles) begins, goes on (with how far it has gone in seconds
  /// and in tracks since it began) and ends.
  final void Function(int clip, DragKind kind) onDragStart;
  final void Function(int clip, DragKind kind, double seconds, int tracks) onDrag;
  final VoidCallback onDragEnd;

  /// The picture whose transition (the overlap with the one before) is selected, an index into [ClipDoc.clips].
  final int? selectedTransition;
  final void Function(int clip) onSelectTransition;

  /// A right click on a transition.
  final void Function(int clip, Offset at) onTransitionMenu;

  /// Zoom by [factor] with the time at [dx] pixels in staying where it is (Ctrl and the wheel).
  final void Function(double factor, double dx) onZoom;

  const TimelineView({
    super.key,
    required this.doc,
    required this.selected,
    required this.t,
    required this.zoom,
    required this.scroll,
    required this.onSelect,
    required this.onSeek,
    required this.onDragStart,
    required this.onDrag,
    required this.onDragEnd,
    required this.onZoom,
    this.selectedTransition,
    required this.onSelectTransition,
    required this.onTransitionMenu,
  });

  /// How far apart the ruler's labels are, seconds, for [zoom] pixels a second.
  static double labelStep(double zoom) {
    for (final s in const [1.0, 2.0, 5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 300.0, 600.0]) {
      if (s * zoom >= 64) return s;
    }
    return 1800;
  }

  @override
  Widget build(BuildContext context) {
    final rows = doc.tracks.length;
    return LayoutBuilder(
      builder: (context, box) {
        final length = doc.length;
        final width = math.max(box.maxWidth - timelineLabelWidth, (length + 15) * zoom);
        return Listener(
          onPointerSignal: (e) {
            if (e is PointerScrollEvent && HardwareKeyboard.instance.isControlPressed) {
              GestureBinding.instance.pointerSignalResolver.register(e, (_) {
                onZoom(e.scrollDelta.dy < 0 ? 1.15 : 1 / 1.15, e.localPosition.dx - timelineLabelWidth);
              });
            }
          },
          child: SingleChildScrollView(
            physics: const _CtrlPhysics(),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: timelineLabelWidth,
                  child: Column(
                    children: [
                      const SizedBox(height: timelineRulerHeight),
                      for (var i = 0; i < rows; i++) _label(i),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    controller: scroll,
                    physics: const _CtrlPhysics(),
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: width,
                      height: timelineRulerHeight + rows * timelineRowHeight,
                      child: Stack(
                        clipBehavior: ui.Clip.none,
                        children: [
                          _ruler(width),
                          for (var i = 0; i < rows; i++) _rowBackground(i, width),
                          for (var i = 0; i < doc.clips.length; i++) _clip(i, length),
                          for (var i = 0; i < doc.clips.length; i++) ..._transition(i),
                          Positioned(
                            left: t * zoom - 6,
                            top: 0,
                            bottom: 0,
                            child: IgnorePointer(
                              child: SizedBox(
                                width: 12,
                                child: Stack(
                                  alignment: Alignment.topCenter,
                                  children: [
                                    Positioned.fill(
                                      child: Center(child: Container(width: 2, color: Kc.softRed)),
                                    ),
                                    Container(
                                      width: 12,
                                      height: 12,
                                      decoration: const BoxDecoration(
                                        color: Kc.softRed,
                                        borderRadius: BorderRadius.vertical(bottom: Radius.circular(6)),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _label(int i) => Container(
    height: timelineRowHeight,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    decoration: const BoxDecoration(
      color: Kc.panel,
      border: Border(
        bottom: BorderSide(color: Kc.line),
        right: BorderSide(color: Kc.line),
      ),
    ),
    child: Row(
      children: [
        Icon(clipIcon(doc.tracks[i].kind), size: 16, color: clipColor(doc.tracks[i].kind)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            doc.trackName(i),
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Kc.muted, fontSize: 12),
          ),
        ),
      ],
    ),
  );

  Widget _rowBackground(int i, double width) => Positioned(
    left: 0,
    top: timelineRulerHeight + i * timelineRowHeight,
    width: width,
    height: timelineRowHeight,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onSelect(null),
      child: Container(
        decoration: BoxDecoration(
          color: i.isEven ? Kc.bg : Kc.dock,
          border: const Border(bottom: BorderSide(color: Kc.line)),
        ),
      ),
    ),
  );

  Widget _ruler(double width) {
    final step = labelStep(zoom);
    final minor = step / (step >= 10 ? 5 : (step >= 5 ? 5 : 2));
    return Positioned(
      left: 0,
      top: 0,
      width: width,
      height: timelineRulerHeight,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) => onSeek(d.localPosition.dx / zoom),
        onHorizontalDragUpdate: (d) => onSeek(d.localPosition.dx / zoom),
        child: CustomPaint(painter: _RulerPainter(zoom, step, minor, width)),
      ),
    );
  }

  /// The transition into picture [i]: where it overlaps the one before. A click selects it, a right click offers
  /// what to change, and its two edges drag (the left one moves where [i] starts, the right one where the earlier
  /// picture ends), which makes it longer or shorter.
  List<Widget> _transition(int i) {
    final b = doc.clips[i];
    final t = doc.transitionAt(b);
    if (t == null) return const [];
    final dissolve = b.transition == 'dissolve';
    final sel = selectedTransition == i;
    final w = math.max(t.length * zoom, 14.0);
    final h = timelineRowHeight - 8;
    final from = doc.clips.indexOf(t.from);
    return [
      Positioned(
        left: b.start * zoom,
        top: timelineRowHeight * b.track + timelineRulerHeight + 4,
        width: w,
        height: h,
        child: Tooltip(
          message:
              '${dissolve ? 'Dissolve' : 'Fade'}, ${clock(t.length)}\nClick to change it, drag an edge to resize it',
          waitDuration: const Duration(milliseconds: 600),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onSelectTransition(i),
            onSecondaryTapDown: (d) => onTransitionMenu(i, d.globalPosition),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: (dissolve ? const Color(0xFFFF9F43) : const Color(0xFF2B2B3A)).withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(3),
                      border: Border.all(color: sel ? Colors.white : Colors.black45, width: sel ? 2 : 1),
                    ),
                    child: CustomPaint(painter: _TransitionPainter(dissolve)),
                  ),
                ),
                if (w >= 24) ...[
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 6,
                    child: _DragZone(
                      cursor: SystemMouseCursors.resizeLeftRight,
                      onStart: () {
                        onSelectTransition(i);
                        onDragStart(i, DragKind.trimStart);
                      },
                      onUpdate: (d) => onDrag(i, DragKind.trimStart, d.dx / zoom, 0),
                      onEnd: onDragEnd,
                      child: const SizedBox.expand(),
                    ),
                  ),
                  Positioned(
                    right: 0,
                    top: 0,
                    bottom: 0,
                    width: 6,
                    child: _DragZone(
                      cursor: SystemMouseCursors.resizeLeftRight,
                      onStart: () {
                        onSelectTransition(i);
                        onDragStart(from, DragKind.trimEnd);
                      },
                      onUpdate: (d) => onDrag(from, DragKind.trimEnd, d.dx / zoom, 0),
                      onEnd: onDragEnd,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ];
  }

  Widget _clip(int i, double length) {
    final c = doc.clips[i];
    final point = c.length == 0;
    final open = c.length == null;
    final w = point ? 14.0 : math.max(((c.length ?? math.max(length - c.start, 1)) * zoom), 8.0);
    final sel = i == selected;
    final color = clipColor(c.kind);
    final overlap = doc.transitionAt(c) != null;
    final fi = overlap ? null : c.fadeIn, fo = c.canFadeOut ? c.fadeOut : null;
    final fiW = ((fi ?? 0) * zoom).clamp(0.0, w).toDouble();
    final foW = ((fo ?? 0) * zoom).clamp(0.0, w).toDouble();
    final trim = !point && w >= 24;
    final h = timelineRowHeight - 8;
    Widget handle(double left, DragKind kind) => Positioned(
      left: left,
      top: 1,
      child: _DragZone(
        cursor: SystemMouseCursors.resizeColumn,
        onStart: () => onDragStart(i, kind),
        onUpdate: (d) => onDrag(i, kind, d.dx / zoom, 0),
        onEnd: onDragEnd,
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.black54),
          ),
        ),
      ),
    );
    return Positioned(
      left: c.start * zoom,
      top: timelineRowHeight * c.track + timelineRulerHeight + 4,
      width: w,
      height: h,
      child: Stack(
        clipBehavior: ui.Clip.none,
        children: [
          Positioned.fill(
            child: Tooltip(
              message: '${clock(c.start)}${c.length == null ? '' : ' for ${clock(c.length!)}'}\n${cueSummary(c.cue)}',
              waitDuration: const Duration(milliseconds: 800),
              child: _DragZone(
                cursor: SystemMouseCursors.grab,
                onTap: () => onSelect(i),
                onStart: () => onDragStart(i, DragKind.move),
                onUpdate: (d) => onDrag(i, DragKind.move, d.dx / zoom, (d.dy / timelineRowHeight).round()),
                onEnd: onDragEnd,
                child: Container(
                  clipBehavior: ui.Clip.antiAlias,
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: sel ? 1 : 0.85),
                    borderRadius: BorderRadius.circular(point ? 7 : 4),
                    border: Border.all(color: sel ? Colors.white : Colors.black26, width: sel ? 2 : 1),
                  ),
                  child: point
                      ? const Center(child: Icon(Icons.flag, size: 10, color: Colors.white))
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            CustomPaint(painter: _FadePainter(fiW, foW, c.transition == 'dissolve')),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Padding(
                                      padding: EdgeInsets.only(left: 6 + math.min(fiW, 40)),
                                      child: Text(
                                        cueSummary(c.cue),
                                        maxLines: 1,
                                        overflow: TextOverflow.clip,
                                        softWrap: false,
                                        style: const TextStyle(color: Colors.white, fontSize: 11),
                                      ),
                                    ),
                                  ),
                                  if (open) const Icon(Icons.arrow_right_alt, size: 14, color: Colors.white70),
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ),
          if (trim)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 7,
              child: _DragZone(
                cursor: SystemMouseCursors.resizeLeftRight,
                onStart: () => onDragStart(i, DragKind.trimStart),
                onUpdate: (d) => onDrag(i, DragKind.trimStart, d.dx / zoom, 0),
                onEnd: onDragEnd,
                child: const SizedBox.expand(),
              ),
            ),
          if (trim && c.kind != ClipKind.voice)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: 7,
              child: _DragZone(
                cursor: SystemMouseCursors.resizeLeftRight,
                onStart: () => onDragStart(i, DragKind.trimEnd),
                onUpdate: (d) => onDrag(i, DragKind.trimEnd, d.dx / zoom, 0),
                onEnd: onDragEnd,
                child: const SizedBox.expand(),
              ),
            ),
          if (sel && trim && fi != null) handle(math.max(fiW, 8) - 5, DragKind.fadeIn),
          if (sel && trim && fo != null) handle(w - math.max(foW, 8) - 5, DragKind.fadeOut),
        ],
      ),
    );
  }
}

/// The X (or the pinch, for a fade through black) between two pictures that overlap, drawn over both.
class _TransitionPainter extends CustomPainter {
  final bool dissolve;
  _TransitionPainter(this.dissolve);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = Colors.white.withValues(alpha: 0.9)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    final w = size.width, h = size.height;
    if (dissolve) {
      canvas.drawLine(Offset.zero, Offset(w, h), line);
      canvas.drawLine(Offset(0, h), Offset(w, 0), line);
    } else {
      canvas.drawPath(
        Path()
          ..moveTo(0, 0)
          ..lineTo(w / 2, h / 2)
          ..lineTo(0, h),
        line,
      );
      canvas.drawPath(
        Path()
          ..moveTo(w, 0)
          ..lineTo(w / 2, h / 2)
          ..lineTo(w, h),
        line,
      );
    }
  }

  @override
  bool shouldRepaint(_TransitionPainter o) => o.dissolve != dissolve;
}

/// Something dragged with the mouse: it keeps where the drag began, so it still knows when the timeline around it
/// is rebuilt as it moves.
class _DragZone extends StatefulWidget {
  final Widget child;
  final MouseCursor cursor;
  final VoidCallback? onTap;
  final VoidCallback onStart;

  /// How far the pointer has gone since the drag began, pixels.
  final void Function(Offset) onUpdate;
  final VoidCallback onEnd;
  const _DragZone({
    required this.child,
    required this.cursor,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    this.onTap,
  });

  @override
  State<_DragZone> createState() => _DragZoneState();
}

class _DragZoneState extends State<_DragZone> {
  Offset? _down;
  Offset? _from;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.cursor,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      // measured from where the pointer went down, so the clip doesn't lag behind it by the slop
      onPanDown: (d) => _down = d.globalPosition,
      onPanStart: (d) {
        _from = _down ?? d.globalPosition;
        widget.onStart();
      },
      onPanUpdate: (d) {
        final f = _from;
        if (f != null) widget.onUpdate(d.globalPosition - f);
      },
      onPanEnd: (_) {
        _from = null;
        widget.onEnd();
      },
      onPanCancel: () {
        if (_from != null) {
          _from = null;
          widget.onEnd();
        }
      },
      child: widget.child,
    ),
  );
}

/// The shapes of a clip's fades: a wedge across the top for a fade, a cross for a dissolve.
class _FadePainter extends CustomPainter {
  final double inW, outW;
  final bool dissolve;
  _FadePainter(this.inW, this.outW, this.dissolve);

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    final shade = Paint()..color = Colors.black.withValues(alpha: 0.35);
    final line = Paint()
      ..color = Colors.white.withValues(alpha: 0.75)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    if (inW > 1) {
      if (dissolve) {
        canvas.drawLine(Offset.zero, Offset(inW, h), line);
        canvas.drawLine(Offset(0, h), Offset(inW, 0), line);
      } else {
        canvas.drawPath(
          Path()
            ..moveTo(0, 0)
            ..lineTo(inW, 0)
            ..lineTo(0, h)
            ..close(),
          shade,
        );
        canvas.drawLine(Offset(0, h), Offset(inW, 0), line);
      }
    }
    if (outW > 1) {
      final x = size.width;
      canvas.drawPath(
        Path()
          ..moveTo(x, 0)
          ..lineTo(x - outW, 0)
          ..lineTo(x, h)
          ..close(),
        shade,
      );
      canvas.drawLine(Offset(x - outW, 0), Offset(x, h), line);
    }
  }

  @override
  bool shouldRepaint(_FadePainter o) => o.inW != inW || o.outW != outW || o.dissolve != dissolve;
}

class _RulerPainter extends CustomPainter {
  final double zoom, step, minor, width;
  _RulerPainter(this.zoom, this.step, this.minor, this.width);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Kc.panel);
    final line = Paint()..color = Kc.line;
    canvas.drawLine(Offset(0, size.height - 0.5), Offset(size.width, size.height - 0.5), line);
    final tick = Paint()..color = Kc.dim;
    for (var s = 0.0; s * zoom <= width; s += minor) {
      final x = s * zoom;
      final major = ((s / step) - (s / step).round()).abs() < 1e-6;
      canvas.drawLine(Offset(x, size.height - (major ? 10 : 5)), Offset(x, size.height), major ? tick : line);
      if (major) {
        final tp = TextPainter(
          text: TextSpan(
            text: '${(s ~/ 60)}:${(s % 60).round().toString().padLeft(2, '0')}',
            style: const TextStyle(color: Kc.dim, fontSize: 10),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(x + 3, 2));
      }
    }
  }

  @override
  bool shouldRepaint(_RulerPainter o) => o.zoom != zoom || o.width != width;
}
