/// How a picture is laid out for the two eyes, and showing one eye of it. A picture or video in a recording says
/// how it is made ([layout]), and the Vessel's player shows each eye its own part:
///   mono  the same whole picture in both eyes
///   sbs   side by side: the left half is the left eye's, the right half the right eye's, each at its full size
///   hsbs  the same, but each half is squeezed to half its width (and stretched back out when shown)
///   tb    top and bottom: the top is the left eye's
///   htb   the same, with each half squeezed to half its height
/// The editor shows one eye (the left), so the preview, the source monitor and the thumbnails all go through
/// [EyeBox].
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// The layouts a picture can be made for, with the words the editor uses for them.
const eyeLayouts = <String, String>{
  'mono': 'The same in both eyes',
  'sbs': 'Side by side',
  'hsbs': 'Half side by side',
  'tb': 'Top and bottom',
  'htb': 'Half top and bottom',
  'eq': '360° picture (head tracking)',
  'eqtb': 'Stereo 360°, top and bottom',
  'eqsbs': 'Stereo 360°, side by side',
  'eq180': '180° picture (head tracking)',
  'eq180tb': 'Stereo 180°, top and bottom',
  'eq180sbs': 'Stereo 180°, side by side',
};

/// Width over height of one eye's picture, for a file whose frames are [frame] wide over high.
double eyeAspect(String layout, double frame) => switch (layout) {
  'sbs' || 'eqsbs' || 'eq180sbs' => frame / 2,
  'tb' || 'eqtb' || 'eq180tb' => frame * 2,
  _ => frame, // mono, and the squeezed ones, which are stretched back to the frame's shape
};

/// Guesses a file's layout from its shape: very wide is two pictures side by side. (Half-width and top-and-bottom
/// files look like any other picture, so those have to be said.)
String guessLayout(double frameAspect) => frameAspect > 3.0 ? 'sbs' : 'mono';

/// One eye (the left) of a frame given to [child], which is made as big as the whole frame would be and cropped.
/// [aspect] is the frame's width over height.
class EyeBox extends StatelessWidget {
  final String layout;
  final double aspect;
  final Widget child;
  const EyeBox({super.key, required this.layout, required this.aspect, required this.child});

  @override
  Widget build(BuildContext context) {
    final (fx, fy, alignment) = switch (layout) {
      'sbs' || 'hsbs' || 'eqsbs' || 'eq180sbs' => (2.0, 1.0, Alignment.centerLeft),
      'tb' || 'htb' || 'eqtb' || 'eq180tb' => (1.0, 2.0, Alignment.topCenter),
      _ => (1.0, 1.0, Alignment.center),
    };
    return AspectRatio(
      aspectRatio: eyeAspect(layout, aspect),
      child: LayoutBuilder(
        builder: (context, box) => ClipRect(
          child: OverflowBox(
            alignment: alignment,
            minWidth: box.maxWidth * fx,
            maxWidth: box.maxWidth * fx,
            minHeight: box.maxHeight * fy,
            maxHeight: box.maxHeight * fy,
            child: child,
          ),
        ),
      ),
    );
  }
}

final _decoded = Expando<Future<ui.Image>>('decoded pictures');

/// A still picture's pixels (decoded once for the same bytes).
Future<ui.Image> decodeStill(Uint8List bytes) => _decoded[bytes] ??= decodeImageFromList(bytes);

/// One eye of a still picture, as big as fits.
class StillEye extends StatelessWidget {
  final Uint8List bytes;
  final String layout;
  const StillEye({super.key, required this.bytes, this.layout = 'mono'});

  @override
  Widget build(BuildContext context) => FutureBuilder<ui.Image>(
    future: decodeStill(bytes),
    builder: (_, snap) {
      final image = snap.data;
      if (image == null) return const SizedBox.expand();
      return Center(
        child: EyeBox(
          layout: layout,
          aspect: image.width / image.height,
          child: RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
        ),
      );
    },
  );
}

/// A still framed the way a recording says (image.zoom, image.x, image.y): zoomed about the middle, then moved by [x] and [y]
/// (-1 to 1) of how far it overhangs the frame (or has to spare in it), as the Vessel's renderer places it. What goes past
/// the frame is cropped. The frame is what this is given.
class FramedStill extends StatelessWidget {
  final Uint8List bytes;
  final String layout;
  final double zoom, x, y;
  const FramedStill({super.key, required this.bytes, this.layout = 'mono', this.zoom = 1, this.x = 0, this.y = 0});

  @override
  Widget build(BuildContext context) => FutureBuilder<ui.Image>(
    future: decodeStill(bytes),
    builder: (_, snap) {
      final image = snap.data;
      if (image == null) return const SizedBox.expand();
      return LayoutBuilder(
        builder: (_, box) {
          final w = box.maxWidth, h = box.maxHeight;
          final a = eyeAspect(layout, image.width / image.height);
          final fitW = math.min(w, h * a), fitH = fitW / a; // as big as fits, before the zoom
          final dx = x * (fitW * zoom - w).abs() / 2, dy = y * (fitH * zoom - h).abs() / 2;
          return ClipRect(
            child: Transform.translate(
              offset: Offset(dx, dy),
              child: Transform.scale(scale: zoom, child: StillEye(bytes: bytes, layout: layout)),
            ),
          );
        },
      );
    },
  );
}
