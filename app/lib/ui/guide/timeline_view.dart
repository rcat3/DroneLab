/// The timeline at the bottom of the editor: a ruler, the tracks with their names on the left, a clip as a
/// coloured bar as long as it lasts, and the playhead through it all. See [ClipDoc] for how a clip's
/// length comes from the cues.
library;

import 'dart:math' as math;

import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Clip;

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

  const TimelineView({
    super.key,
    required this.doc,
    required this.selected,
    required this.t,
    required this.zoom,
    required this.scroll,
    required this.onSelect,
    required this.onSeek,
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
        return SingleChildScrollView(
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
        );
      },
    );
  }

  Widget _label(int i) => Container(
    height: timelineRowHeight,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    decoration: const BoxDecoration(
      color: Kc.panel,
      border: Border(bottom: BorderSide(color: Kc.line), right: BorderSide(color: Kc.line)),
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

  Widget _clip(int i, double length) {
    final c = doc.clips[i];
    final point = c.length == 0;
    final open = c.length == null;
    final w = point ? 14.0 : math.max(((c.length ?? math.max(length - c.start, 1)) * zoom), 8.0);
    final selectedNow = i == selected;
    final color = clipColor(c.kind);
    return Positioned(
      left: c.start * zoom,
      top: timelineRulerHeight + c.track * timelineRowHeight + 4,
      width: w,
      height: timelineRowHeight - 8,
      child: Tooltip(
        message: '${clock(c.start)}${c.length == null ? '' : ' for ${clock(c.length!)}'}\n${cueSummary(c.cue)}',
        waitDuration: const Duration(milliseconds: 600),
        child: GestureDetector(
          onTap: () => onSelect(i),
          child: Container(
            clipBehavior: ui.Clip.antiAlias,
            padding: EdgeInsets.symmetric(horizontal: point ? 0 : 6),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: color.withValues(alpha: selectedNow ? 1 : 0.85),
              borderRadius: BorderRadius.circular(point ? 7 : 4),
              border: Border.all(color: selectedNow ? Colors.white : Colors.black26, width: selectedNow ? 2 : 1),
            ),
            child: point
                ? const Center(child: Icon(Icons.flag, size: 10, color: Colors.white))
                : Row(
                    children: [
                      Expanded(
                        child: Text(
                          cueSummary(c.cue),
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          softWrap: false,
                          style: const TextStyle(color: Colors.white, fontSize: 11),
                        ),
                      ),
                      if (open) const Icon(Icons.arrow_right_alt, size: 14, color: Colors.white70),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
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
