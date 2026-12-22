/// How a still picture is placed in the eyes: the Dart side of tools/hivesight-sender/stills.py (render_eye,
/// eye_regions). The geometry is worked out here, exactly as Python does; ffmpeg does the pixels.
library;

import 'dart:math';

/// The part of a w x h source each eye sees, as (x, y, w, h), and whether it's stretched to fill the eye (the half
/// layouts are squeezed). [layout] is what stills.eye_regions knows: sbs/hsbs/tb/htb (and the 360 names), else the
/// whole picture in both eyes.
({List<int> left, List<int> right, bool stretch}) eyeRegions(String layout, int w, int h) {
  if (const {'sbs', 'hsbs', 'eqsbs', 'eq180sbs'}.contains(layout)) {
    final half = w ~/ 2;
    return (left: [0, 0, half, h], right: [half, 0, half, h], stretch: layout == 'hsbs');
  }
  if (const {'tb', 'htb', 'eqtb', 'eq180tb'}.contains(layout)) {
    final half = h ~/ 2;
    return (left: [0, 0, w, half], right: [0, half, w, half], stretch: layout == 'htb');
  }
  return (left: [0, 0, w, h], right: [0, 0, w, h], stretch: false);
}

/// The layout a still is drawn in when there is no 360 picture in the program: "auto" and "eq" are the same picture
/// in both eyes, the 360 stereo pairs are read as their flat kin; the rest are as they are.
String stillLayout(String want) => switch (want) {
      'sbs' || 'eqsbs' || 'eq180sbs' => 'sbs',
      'tb' || 'eqtb' || 'eq180tb' => 'tb',
      'hsbs' => 'hsbs',
      'htb' => 'htb',
      _ => 'mono',
    };

/// The layout a still of [w] x [h] is drawn in, from the setting [want] (stills' `_resolve` and the sender's reading of
/// 360 layouts): in a 360 session "auto" is an equirectangular picture if it is 2:1, a stereo pair of them if it is
/// square, else flat; other settings stand.  Without a 360 session it is [stillLayout].
String stillLayoutFor(String want, int w, int h, {required bool is360}) {
  if (!is360) return stillLayout(want);
  if (want != 'auto') return want;
  final ratio = h == 0 ? 0.0 : w / h;
  return ratio >= 1.95 && ratio <= 2.05 ? 'eq' : (ratio > 0.95 && ratio < 1.05 ? 'eqtb' : 'mono');
}

/// Where a region lands in an eye (stills.eye_box): the part of the eye the picture covers and the part of the
/// source, in source pixels, that is under it.
class EyeBox {
  const EyeBox(this.cx0, this.cy0, this.cx1, this.cy1, this.ux0, this.uy0, this.ux1, this.uy1);
  final int cx0, cy0, cx1, cy1;
  final double ux0, uy0, ux1, uy1;
}

/// [region] is (x, y, w, h); null when none of it shows. [zoom] 1 shows all of it for "fit", "fill" covers the eye,
/// "stretch" fills it whatever the shape; [px] and [py] in -1..1 move it so that at either end its edge meets the eye's.
EyeBox? eyeBox(List<int> region, bool stretch, int eyeW, int eyeH, double zoom, double px, double py, [String fit = 'fit']) {
  final x0 = region[0], y0 = region[1], rw = region[2], rh = region[3];
  zoom = max(0.05, min(zoom, 40.0));
  final double sx, sy;
  if (stretch || fit == 'stretch') {
    sx = eyeW / rw * zoom;
    sy = eyeH / rh * zoom;
  } else if (fit == 'fill') {
    sx = sy = max(eyeW / rw, eyeH / rh) * zoom;
  } else {
    sx = sy = min(eyeW / rw, eyeH / rh) * zoom;
  }
  final dw = rw * sx, dh = rh * sy;
  final tx = (eyeW - dw) / 2 + max(-1.0, min(px, 1.0)) * (dw - eyeW).abs() / 2;
  final ty = (eyeH - dh) / 2 + max(-1.0, min(py, 1.0)) * (dh - eyeH).abs() / 2;
  final cx0 = max(0, tx.floor()), cy0 = max(0, ty.floor());
  final cx1 = min(eyeW, (tx + dw).ceil()), cy1 = min(eyeH, (ty + dh).ceil());
  if (cx1 <= cx0 || cy1 <= cy0) return null;
  var ux0 = x0 + (cx0 - tx) / sx, uy0 = y0 + (cy0 - ty) / sy;
  var ux1 = x0 + (cx1 - tx) / sx, uy1 = y0 + (cy1 - ty) / sy;
  ux0 = max(x0.toDouble(), ux0);
  uy0 = max(y0.toDouble(), uy0);
  ux1 = min((x0 + rw).toDouble(), ux1);
  uy1 = min((y0 + rh).toDouble(), uy1);
  if (ux1 - ux0 < 1e-3 || uy1 - uy0 < 1e-3) return null;
  return EyeBox(cx0, cy0, cx1, cy1, ux0, uy0, ux1, uy1);
}

/// The longest side a still is kept at (stills.MAX_SIDE); bigger ones are shrunk on loading.
const maxStillSide = 6000;

/// RGB to what the encoder takes, as stills.to_i420 does (BT.601, limited range, chroma averaged); an explicit scale,
/// because the one ffmpeg puts in itself moves the picture a pixel sideways.
const _toYuv = 'scale=flags=area:out_color_matrix=bt601:out_range=tv,format=yuv420p';

/// The ffmpeg filter graph that makes the program frame (both eyes side by side, I420) from a [srcW] x [srcH]
/// picture: [stills.render_program] with ffmpeg doing the resizing. Each eye is the source box cut out whole pixels
/// wide, scaled by the exact factor, trimmed to the sub-pixel start, and placed on black.
///
/// [frameW] x [frameH] (a 360 session's frame) is the program when it is taller than the eyes: black below them.
String stillFilter(String layout, int srcW, int srcH,
    {int eyeW = 1280,
    int eyeH = 720,
    int? frameW,
    int? frameH,
    double zoom = 1,
    double x = 0,
    double y = 0,
    String fit = 'fit'}) {
  // A picture over [maxStillSide] is shrunk first, as stills.load does (the size cut to whole pixels)
  final shrunk = _shrunk(srcW, srcH);
  final big = shrunk.big;
  srcW = shrunk.w;
  srcH = shrunk.h;
  final pad = frameW != null && frameH != null && (frameW != eyeW * 2 || frameH != eyeH) ? ',pad=$frameW:$frameH:0:0:black' : '';
  final input = big ? '[big]' : '[0:v]';
  final r = eyeRegions(layout, srcW, srcH);
  final same = r.left[0] == r.right[0] && r.left[1] == r.right[1] && r.left[2] == r.right[2] && r.left[3] == r.right[3];
  final lb = eyeBox(r.left, r.stretch, eyeW, eyeH, zoom, x, y, fit);
  final rb = same ? lb : eyeBox(r.right, r.stretch, eyeW, eyeH, zoom, x, y, fit);
  final bilinear = max(0.05, min(zoom, 40.0)) > 1;
  final uses = (lb == null ? 0 : 1) + (same ? 0 : (rb == null ? 0 : 1));
  final inputs = same ? [input] : uses == 2 ? ['[s1]', '[s2]'] : [input];
  final g = <String>[];
  if (big && (same ? lb != null : uses > 0)) g.add('[0:v]scale=$srcW:$srcH:flags=lanczos[big]');
  if (!same && uses == 2) g.add('${input}split[s1][s2]');
  String chain(String input, List<int> region, EyeBox? b, String out) {
    if (b == null) return 'color=c=black:s=${eyeW}x$eyeH,format=rgb24$out';
    final ox0 = b.ux0.floor(), oy0 = b.uy0.floor();
    final ox1 = min(b.ux1.ceil(), region[0] + region[2]), oy1 = min(b.uy1.ceil(), region[1] + region[3]);
    final ow = ox1 - ox0, oh = oy1 - oy0;
    final cw = b.cx1 - b.cx0, ch = b.cy1 - b.cy0;
    // What Python's resize does: the source box fills the covered part of the eye
    final sxe = cw / (b.ux1 - b.ux0), sye = ch / (b.uy1 - b.uy0);
    final offX = ((b.ux0 - ox0) * sxe).round(), offY = ((b.uy0 - oy0) * sye).round();
    final sw = max((ow * sxe).round(), offX + cw), sh = max((oh * sye).round(), offY + ch);
    final f = <String>[
      '${input}format=rgb24',
      'crop=$ow:$oh:$ox0:$oy0',
      if (sw != ow || sh != oh) 'scale=$sw:$sh:flags=${bilinear ? 'bilinear' : 'lanczos'}',
      if (offX != 0 || offY != 0 || sw != cw || sh != ch) 'crop=$cw:$ch:$offX:$offY',
      if (cw != eyeW || ch != eyeH) 'pad=$eyeW:$eyeH:${b.cx0}:${b.cy0}:black',
    ];
    return '${f.join(',')}$out';
  }

  if (same) {
    g.add(chain(inputs[0], r.left, lb, '[e]'));
    g.add('[e]split[a][b];[a][b]hstack$pad,$_toYuv');
  } else {
    var k = 0;
    g.add(chain(lb == null ? '' : inputs[k++], r.left, lb, '[l]'));
    g.add(chain(rb == null ? '' : inputs[k], r.right, rb, '[r]'));
    g.add('[l][r]hstack$pad,$_toYuv');
  }
  return g.join(';');
}

({bool big, int w, int h}) _shrunk(int w, int h) {
  if (max(w, h) <= maxStillSide) return (big: false, w: w, h: h);
  final k = maxStillSide / max(w, h);
  return (big: true, w: max(1, (w * k).toInt()), h: max(1, (h * k).toInt()));
}

/// A 360 session's frame ([w] x [h]) from an equirectangular still (stills.render_eq): the picture whole, filling the
/// frame (a stereo pair gives its left eye); a 180 one fills the middle half of the frame, black either side.
String stillEqFilter(String layout, int srcW, int srcH, int w, int h) {
  final sh = _shrunk(srcW, srcH);
  final reg = eyeRegions(layout, sh.w, sh.h).left;
  final fw = layout.startsWith('eq180') ? w ~/ 2 : w;
  return [
    if (sh.big) '[0:v]scale=${sh.w}:${sh.h}:flags=lanczos[big]',
    '${sh.big ? '[big]' : '[0:v]'}format=rgb24,crop=${reg[2]}:${reg[3]}:${reg[0]}:${reg[1]},scale=$fw:$h:flags=lanczos'
        '${fw == w ? '' : ',pad=$w:$h:${(w - fw) ~/ 2}:0:black'},$_toYuv',
  ].join(';');
}
