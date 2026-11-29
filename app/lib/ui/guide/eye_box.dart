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
};

/// Width over height of one eye's picture, for a file whose frames are [frame] wide over high.
double eyeAspect(String layout, double frame) => switch (layout) {
  'sbs' => frame / 2,
  'tb' => frame * 2,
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
      'sbs' || 'hsbs' => (2.0, 1.0, Alignment.centerLeft),
      'tb' || 'htb' => (1.0, 2.0, Alignment.topCenter),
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
