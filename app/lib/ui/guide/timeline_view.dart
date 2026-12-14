/// The timeline at the bottom of the editor: a ruler, the tracks with their names on the left, a clip as a
/// coloured bar as long as it lasts, and the playhead through it all. See [ClipDoc] for how a clip's
/// length comes from the cues.
library;

import 'dart:math' as math;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';

import '../../comm/hivesight_clips.dart';
import '../../comm/hivesight_media_probe.dart';
import '../../comm/hivesight_story_edit.dart' show storyCueSummary;
import '../../comm/hivesight_timeline.dart' show TimelineDoc;
import '../theme.dart';
import 'eye_box.dart';
import 'story_forms.dart' show storyCueIcon;
import 'timeline_util.dart';

const timelineLabelWidth = 112.0;
const timelineRulerHeight = 26.0;
const timelineRowHeight = 36.0;

/// The colour of a kind of clip.
Color clipColor(ClipKind k) => switch (k) {
  ClipKind.look => const Color(0xFF4A6FA5),
  ClipKind.visual => const Color(0xFF1E8C8C),
  ClipKind.words => const Color(0xFFB8860B),
  ClipKind.effect => const Color(0xFF2E8B57),
  ClipKind.music => const Color(0xFF7E57C2),
  ClipKind.voice => const Color(0xFFAD4FA0),
  ClipKind.toys => const Color(0xFFC2185B),
  ClipKind.estim => const Color(0xFFD84315),
};

IconData clipIcon(ClipKind k) => switch (k) {
  ClipKind.look => Icons.tune,
  ClipKind.visual => Icons.image_outlined,
  ClipKind.words => Icons.text_fields,
  ClipKind.effect => Icons.auto_awesome,
  ClipKind.music => Icons.music_note,
  ClipKind.voice => Icons.mic_none,
  ClipKind.toys => Icons.vibration,
  ClipKind.estim => Icons.bolt,
};

/// What a clip shows behind its label: frames along a video, a still picture repeated, or the shape of a sound.
class ClipArt {
  final Thumbnails? frames;
  final Uint8List? still;
  final Waveform? wave;

  /// Seconds into the file where the clip starts, and how long the file is (frames wrap round for a loop).
  final double from;
  final double? duration;
  final bool loop;

  /// Width over height of one eye's frame, and how the two eyes are laid out in the file.
  final double aspect;
  final String layout;
  const ClipArt({
    this.frames,
    this.still,
    this.wave,
    this.from = 0,
    this.duration,
    this.loop = false,
    this.aspect = 16 / 9,
    this.layout = 'mono',
  });
}

bool get _additive {
  final k = HardwareKeyboard.instance;
  return k.isShiftPressed || k.isControlPressed || k.isMetaPressed;
}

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
  final void Function(int? clip, bool add) onSelect;

  /// The other clips selected with it (indexes into [ClipDoc.clips]).
  final Set<int> picked;

  /// A box is dragged over empty space to pick the clips it touches: it starts (adding to the selection, or not), and
  /// goes on with the clips it covers.
  final void Function(bool add)? onMarqueeStart;
  final void Function(Set<int> clips)? onMarquee;

  /// Markers on the ruler (seconds), and a right click on one.
  final List<double> markers;
  final void Function(double marker)? onMarkerRemove;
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

  /// What to show in a clip (null: nothing), and how long a clip with no end of its own lasts of itself (a sound's or
  /// video's file; null: not known).
  final ClipArt? Function(Clip clip)? art;

  /// Something being dragged in from outside (a file or cue from the media panel): what clip it would make, and how
  /// long (null: it can't be dropped here), and what to do when it is dropped at [t] seconds on row [row] (the track
  /// it was over, or -1).
  final ({ClipKind kind, double length})? Function(Object data)? dropInfo;
  final void Function(Object data, double t, int row)? onDrop;

  /// The end of the recording is dragged: it begins, goes on (how far it has gone, seconds) and ends.
  final VoidCallback? onEndStart;
  final void Function(double seconds)? onEndDrag;
  final VoidCallback? onEndEnd;
  final double? Function(Clip clip)? naturalLength;

  /// Zoom by [factor] with the time at [dx] pixels in staying where it is (Ctrl and the wheel).
  final void Function(double factor, double dx) onZoom;

  /// A story's cues (marker, set_var, jump, choice) in the scene being edited: flags on the ruler, the chosen one
  /// lit, and a click on one. They are cues of the recording, not clips.
  final List<Map<String, dynamic>> storyCues;
  final Map<String, dynamic>? selectedStoryCue;
  final void Function(Map<String, dynamic> cue)? onStoryCue;

  /// A story cue's flag is being dragged along the ruler: by how many seconds since the last call, and when it lets go.
  final void Function(Map<String, dynamic> cue, double seconds)? onStoryCueDrag;

  /// A right click on a clip (its index) or on a story cue's flag: where the pointer is, and the time on the timeline there.
  final void Function(int? clip, Map<String, dynamic>? cue, Offset at, double time)? onItemMenu;

  /// A right click on empty space on the tracks: where the pointer is, and the time there.
  final void Function(Offset at, double time)? onEmptyMenu;
  final VoidCallback? onStoryCueDragEnd;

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
    this.picked = const {},
    this.onMarqueeStart,
    this.onMarquee,
    this.markers = const [],
    this.onMarkerRemove,
    required this.onSelectTransition,
    required this.onTransitionMenu,
    this.art,
    this.naturalLength,
    this.dropInfo,
    this.onDrop,
    this.onEndStart,
    this.onEndDrag,
    this.onEndEnd,
    this.storyCues = const [],
    this.selectedStoryCue,
    this.onStoryCue,
    this.onStoryCueDrag,
    this.onItemMenu,
    this.onEmptyMenu,
    this.onStoryCueDragEnd,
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
                      child: _DropZone(
                        doc: doc,
                        zoom: zoom,
                        info: dropInfo,
                        onDrop: onDrop,
                        child: Stack(
                          clipBehavior: ui.Clip.none,
                          children: [
                            _ruler(width),
                            for (final m in markers) _marker(m),
                            for (final c in storyCues) _storyCue(c),
                            for (var i = 0; i < rows; i++) _rowBackground(i, width),
                            Positioned(
                              left: 0,
                              top: timelineRulerHeight,
                              width: width,
                              height: rows * timelineRowHeight,
                              child: _MarqueeLayer(
                                doc: doc,
                                zoom: zoom,
                                length: length,
                                onClear: () => onSelect(null, false),
                                onSecondary: onEmptyMenu,
                                onStart: onMarqueeStart,
                                onPick: onMarquee,
                              ),
                            ),
                            for (var i = 0; i < doc.clips.length; i++) _clip(i, length),
                            for (var i = 0; i < doc.clips.length; i++) ..._transition(i),
                            _endMarker(length),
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
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Where the recording ends: a flag on the ruler and a line down through the tracks. Drag it to set the end (it
  /// can't go before the last clip finishes).
  Widget _endMarker(double length) {
    final x = length * zoom;
    return Positioned(
      left: x - 1,
      top: 0,
      height: timelineRulerHeight + doc.tracks.length * timelineRowHeight,
      width: 14,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: timelineRulerHeight,
            bottom: 0,
            child: IgnorePointer(child: Container(width: 1.5, color: Kc.warn.withValues(alpha: 0.5))),
          ),
          Positioned(
            left: 0,
            top: 0,
            child: Tooltip(
              message: 'The end of the recording (${clock(length)}). Drag to set it.',
              child: _DragZone(
                cursor: SystemMouseCursors.resizeLeftRight,
                onStart: () => onEndStart?.call(),
                onUpdate: (d) => onEndDrag?.call(d.dx / zoom),
                onEnd: () => onEndEnd?.call(),
                child: Container(
                  width: 14,
                  height: timelineRulerHeight - 4,
                  alignment: Alignment.centerLeft,
                  decoration: const BoxDecoration(
                    color: Kc.warn,
                    borderRadius: BorderRadius.only(topRight: Radius.circular(3), bottomRight: Radius.circular(3)),
                  ),
                  child: const Padding(
                    padding: EdgeInsets.only(left: 2),
                    child: Icon(Icons.stop, size: 10, color: Colors.black87),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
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
    child: IgnorePointer(
      child: Container(
        decoration: BoxDecoration(
          color: i.isEven ? Kc.bg : Kc.dock,
          border: const Border(bottom: BorderSide(color: Kc.line)),
        ),
      ),
    ),
  );

  /// A marker: a flag on the ruler. A click goes there, a right click takes it away.
  Widget _marker(double m) => Positioned(
    left: m * zoom - 5,
    top: 0,
    width: 10,
    height: timelineRulerHeight,
    child: Tooltip(
      message: 'Marker at ${clock(m)} (right click to remove)',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onSeek(m),
        onSecondaryTap: () => onMarkerRemove?.call(m),
        child: CustomPaint(painter: _MarkerPainter()),
      ),
    ),
  );

  Widget _storyCue(Map<String, dynamic> c) {
    final at = TimelineDoc.timeOf(c);
    final sel = identical(c, selectedStoryCue);
    return Positioned(
      left: at * zoom - 2,
      top: 3,
      height: timelineRulerHeight - 8,
      child: Tooltip(
        message: '${clock(at)}  ${storyCueSummary(c)}  (drag to move)',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onStoryCue?.call(c),
          onSecondaryTapDown: (d) => onItemMenu?.call(null, c, d.globalPosition, at + (d.localPosition.dx - 2) / zoom),
          onHorizontalDragUpdate: (d) => onStoryCueDrag?.call(c, d.delta.dx / zoom),
          onHorizontalDragEnd: (_) => onStoryCueDragEnd?.call(),
          onHorizontalDragCancel: () => onStoryCueDragEnd?.call(),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              color: sel ? Kc.pink : Kc.raised,
              border: Border.all(color: Kc.pink, width: 1),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(storyCueIcon('${c['type']}'), size: 12, color: sel ? Colors.black : Kc.pink),
                if (c['type'] == 'marker')
                  Padding(
                    padding: const EdgeInsets.only(left: 2),
                    child: Text(
                      '${c['name'] ?? ''}',
                      style: TextStyle(fontSize: 10, color: sel ? Colors.black : Kc.text),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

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

  /// "Loudest part: -12 dB", or a warning that it is silent, for a sound clip whose waveform is known.
  static String _loud(ClipArt? a) {
    final w = a?.wave;
    if (w == null) return '';
    final db = w.maxDb;
    return db == null || db < -50 ? '\nNo sound in it (silent)' : '\nLoudest part ${db.toStringAsFixed(0)} dB';
  }

  /// Frames, a still or a waveform across a clip's bar.
  Widget _artLayer(ClipArt a, double w, double h, Color color) {
    if (a.wave != null) {
      return CustomPaint(painter: _WavePainter(a.wave!, a.from, zoom, color));
    }
    final still = a.still;
    if (still != null && a.layout == 'mono') {
      return DecoratedBox(
        decoration: BoxDecoration(
          image: DecorationImage(
            image: ResizeImage(MemoryImage(still), height: 64),
            repeat: ImageRepeat.repeatX,
            fit: BoxFit.fitHeight,
            alignment: Alignment.centerLeft,
          ),
        ),
      );
    }
    final f = a.frames;
    if (still == null && f == null) return const SizedBox.shrink();
    // tiles as wide as one eye's picture is, no more than 60 of them across however long the bar is
    Widget tiles(double aspect, Widget Function(double offset, double tile) frame) {
      final count = math.min(60, math.max(1, (w / (h * eyeAspect(a.layout, aspect))).ceil()));
      final tile = w / count;
      return Row(
        children: [
          for (var i = 0; i < count; i++)
            SizedBox(
              width: tile,
              height: h,
              child: ClipRect(child: frame(((i + 0.5) * tile) / zoom, tile)),
            ),
        ],
      );
    }

    if (still != null) {
      // a still made for the two eyes: one eye of it
      return FutureBuilder<ui.Image>(
        future: decodeStill(still),
        builder: (_, snap) {
          final image = snap.data;
          if (image == null) return const SizedBox.shrink();
          return tiles(
            image.width / image.height,
            (_, _) => EyeBox(
              layout: a.layout,
              aspect: image.width / image.height,
              child: RawImage(image: image, fit: BoxFit.fill),
            ),
          );
        },
      );
    }
    return tiles(a.aspect, (offset, tile) => _frame(f!, a, offset));
  }

  Widget _frame(Thumbnails f, ClipArt a, double offset) {
    var t = a.from + offset;
    final d = a.duration;
    if (d != null && d > 0) t = a.loop ? t % d : math.min(t, d);
    return EyeBox(
      layout: a.layout,
      aspect: a.aspect,
      child: Image.file(
        File(f.at(t)),
        cacheHeight: 96,
        gaplessPlayback: true,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.low,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
    );
  }

  Widget _clip(int i, double length) {
    final c = doc.clips[i];
    final point = c.length == 0;
    final open = c.length == null;
    final open0 = naturalLength?.call(c) ?? math.max(length - c.start, 1);
    final w = point ? 14.0 : math.max(((c.length ?? open0) * zoom), 8.0);
    final sel = i == selected || picked.contains(i);
    // a colour picture is drawn in its own colour
    final src = c.cue['source'];
    final color = c.kind == ClipKind.visual && src is Map && src['kind'] == 'color'
        ? Color(0xFF000000 | (((src['rgb'] as num?) ?? 0).toInt() & 0xFFFFFF))
        : clipColor(c.kind);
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
              message:
                  '${clock(c.start)}${c.length == null ? '' : ' for ${clock(c.length!)}'}\n${clipSummary(c)}${_loud(art?.call(c))}',
              waitDuration: const Duration(milliseconds: 800),
              child: _DragZone(
                cursor: SystemMouseCursors.grab,
                onTap: () => onSelect(i, _additive),
                onSecondary: (at, local) => onItemMenu?.call(i, null, at, c.start + local.dx / zoom),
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
                            if (art?.call(c) case final a?) _artLayer(a, w, h - 2, color),
                            CustomPaint(
                              painter: _FadePainter(
                                fiW,
                                foW,
                                c.transition == 'dissolve',
                                c.kind == ClipKind.effect && c.cue['effect'] == 'dim',
                              ),
                            ),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Padding(
                                      padding: EdgeInsets.only(left: 6 + math.min(fiW, 40)),
                                      child: Text(
                                        clipSummary(c),
                                        maxLines: 1,
                                        overflow: TextOverflow.clip,
                                        softWrap: false,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          shadows: [Shadow(blurRadius: 3), Shadow(blurRadius: 1)],
                                        ),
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
          // a tick where each later cue of the clip happens (a line typed on to words, a video held or jumped, music held)
          for (final s in c.subs)
            Positioned(
              left: (((s['t'] as num).toDouble() * zoom).clamp(0.0, w) - 4).toDouble(),
              bottom: 0,
              width: 8,
              height: 12,
              child: Tooltip(
                message: '${clock(c.start + (s['t'] as num).toDouble())}\n${cueSummary(s)}',
                waitDuration: const Duration(milliseconds: 300),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelect(i, false),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      width: 4,
                      height: 9,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border.all(color: Colors.black54, width: 0.5),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(2)),
                      ),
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

/// The empty space of the tracks: a click clears the selection, and a drag draws a box that picks the clips it touches.
class _MarqueeLayer extends StatefulWidget {
  final ClipDoc doc;
  final double zoom, length;
  final VoidCallback onClear;
  final void Function(bool add)? onStart;
  final void Function(Set<int>)? onPick;
  final void Function(Offset at, double time)? onSecondary;
  const _MarqueeLayer({
    required this.doc,
    required this.zoom,
    required this.length,
    required this.onClear,
    required this.onStart,
    required this.onPick,
    this.onSecondary,
  });

  @override
  State<_MarqueeLayer> createState() => _MarqueeLayerState();
}

class _MarqueeLayerState extends State<_MarqueeLayer> {
  Offset? _from, _to;

  Set<int> _hits(Rect box) {
    final hits = <int>{};
    for (var i = 0; i < widget.doc.clips.length; i++) {
      final c = widget.doc.clips[i];
      final end = c.start + (c.length ?? math.max(widget.length - c.start, 1));
      final r = Rect.fromLTRB(
        c.start * widget.zoom,
        c.track * timelineRowHeight + 4,
        math.max(end * widget.zoom, c.start * widget.zoom + 14),
        (c.track + 1) * timelineRowHeight - 4,
      );
      if (r.overlaps(box)) hits.add(i);
    }
    return hits;
  }

  @override
  Widget build(BuildContext context) {
    final box = _from == null || _to == null ? null : Rect.fromPoints(_from!, _to!);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onClear,
      onSecondaryTapDown: widget.onSecondary == null ? null : (d) => widget.onSecondary!(d.globalPosition, d.localPosition.dx / widget.zoom),
      onPanDown: (d) => _from = d.localPosition,
      onPanStart: (d) {
        widget.onStart?.call(_additive);
        setState(() => _to = d.localPosition);
      },
      onPanUpdate: (d) {
        setState(() => _to = d.localPosition);
        final b = Rect.fromPoints(_from ?? d.localPosition, d.localPosition);
        widget.onPick?.call(_hits(b));
      },
      onPanEnd: (_) => setState(() => _from = _to = null),
      onPanCancel: () => setState(() => _from = _to = null),
      child: box == null
          ? const SizedBox.expand()
          : CustomPaint(painter: _BoxPainter(box), child: const SizedBox.expand()),
    );
  }
}

class _BoxPainter extends CustomPainter {
  final Rect box;
  _BoxPainter(this.box);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(box, Paint()..color = Kc.pink.withValues(alpha: 0.15));
    canvas.drawRect(
      box,
      Paint()
        ..color = Kc.pink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_BoxPainter o) => o.box != box;
}

/// Takes what is dragged in from the media panel: shows where it would land (a ghost of the clip it would make, on
/// the row it is over, or on a track of its kind) and passes the drop on.
class _DropZone extends StatefulWidget {
  final ClipDoc doc;
  final double zoom;
  final ({ClipKind kind, double length})? Function(Object data)? info;
  final void Function(Object data, double t, int row)? onDrop;
  final Widget child;
  const _DropZone({
    required this.doc,
    required this.zoom,
    required this.info,
    required this.onDrop,
    required this.child,
  });

  @override
  State<_DropZone> createState() => _DropZoneState();
}

class _DropZoneState extends State<_DropZone> {
  ({double t, int row})? _hover;

  ({double t, int row}) _at(Offset global) {
    final p = (context.findRenderObject() as RenderBox).globalToLocal(global);
    return (t: math.max(0, p.dx / widget.zoom), row: ((p.dy - timelineRulerHeight) / timelineRowHeight).floor());
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    if (info == null) return widget.child;
    return DragTarget<Object>(
      onWillAcceptWithDetails: (d) => info(d.data) != null,
      onMove: (d) => setState(() => _hover = _at(d.offset)),
      onLeave: (_) => setState(() => _hover = null),
      onAcceptWithDetails: (d) {
        final at = _at(d.offset);
        setState(() => _hover = null);
        widget.onDrop?.call(d.data, at.t, at.row);
      },
      builder: (context, over, _) {
        final h = _hover;
        final what = over.isEmpty ? null : info(over.first!);
        return Stack(
          clipBehavior: ui.Clip.none,
          children: [widget.child, if (h != null && what != null) _ghost(h, what)],
        );
      },
    );
  }

  Widget _ghost(({double t, int row}) h, ({ClipKind kind, double length}) what) {
    final mine = widget.doc.tracksOf(what.kind);
    final onIt = h.row >= 0 && h.row < widget.doc.tracks.length && widget.doc.tracks[h.row].kind == what.kind;
    final row = onIt ? h.row : (mine.isEmpty ? 0 : mine.first);
    return Positioned(
      left: h.t * widget.zoom,
      top: timelineRulerHeight + row * timelineRowHeight + 4,
      width: math.max(what.length * widget.zoom, 24),
      height: timelineRowHeight - 8,
      child: IgnorePointer(
        child: Container(
          decoration: BoxDecoration(
            color: clipColor(what.kind).withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: Colors.white70),
          ),
        ),
      ),
    );
  }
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

  /// A right click, where the pointer is.
  final void Function(Offset at, Offset local)? onSecondary;
  const _DragZone({
    required this.child,
    required this.cursor,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    this.onTap,
    this.onSecondary,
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
      onSecondaryTapDown: widget.onSecondary == null ? null : (d) => widget.onSecondary!(d.globalPosition, d.localPosition),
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

/// The loudness of a sound along a clip, a bar for each couple of pixels, as loud as it really is (see [Waveform.level]).
class _WavePainter extends CustomPainter {
  final Waveform wave;
  final double from, zoom;
  final Color color;
  _WavePainter(this.wave, this.from, this.zoom, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.4)
      ..strokeWidth = 1.5;
    final mid = size.height / 2;
    for (var x = 0.0; x < size.width; x += 2) {
      final t0 = from + x / zoom;
      if (t0 >= wave.seconds) break;
      final v = Waveform.level(wave.peak(t0, from + (x + 2) / zoom));
      final half = math.max(0.5, v * (mid - 2));
      canvas.drawLine(Offset(x, mid - half), Offset(x, mid + half), paint);
    }
  }

  @override
  bool shouldRepaint(_WavePainter o) => o.wave != wave || o.from != from || o.zoom != zoom;
}

/// The shapes of a clip's fades: a wedge across the top for a fade, a cross for a dissolve.
class _FadePainter extends CustomPainter {
  final double inW, outW;
  final bool dissolve;

  /// The effect is the opposite of what is seen (Dim: its strength is how dark it is), so the edge where it comes on is
  /// drawn as the picture going out, and the edge where it goes off as the picture coming in.
  final bool inverted;
  _FadePainter(this.inW, this.outW, this.dissolve, [this.inverted = false]);

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    final shade = Paint()..color = Colors.black.withValues(alpha: 0.35);
    final line = Paint()
      ..color = Colors.white.withValues(alpha: 0.75)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    if (inverted) {
      if (inW > 1) {
        canvas.drawPath(
          Path()
            ..moveTo(0, 0)
            ..lineTo(inW, 0)
            ..lineTo(inW, h)
            ..close(),
          shade,
        );
        canvas.drawLine(Offset.zero, Offset(inW, h), line);
      }
      if (outW > 1) {
        final x = size.width;
        canvas.drawPath(
          Path()
            ..moveTo(x - outW, 0)
            ..lineTo(x, 0)
            ..lineTo(x - outW, h)
            ..close(),
          shade,
        );
        canvas.drawLine(Offset(x - outW, h), Offset(x, 0), line);
      }
      return;
    }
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
  bool shouldRepaint(_FadePainter o) => o.inW != inW || o.outW != outW || o.dissolve != dissolve || o.inverted != inverted;
}

class _MarkerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, size.height - 12)
      ..lineTo(size.width, size.height - 12)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xFF4DD0E1));
  }

  @override
  bool shouldRepaint(_MarkerPainter o) => false;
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
