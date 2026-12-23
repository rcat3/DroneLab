/// The picture: what's on air, 2560x720 (two 1280x720 eyes side by side) at 30 frames a second, encoded to H.264
/// and sent as RTP to the Vessels.
///
/// Every source is a program that makes raw I420 frames (ffmpeg, or a colour made here); the program takes the
/// newest frame of the one that's on at each tick of a steady clock, and one encoder (ffmpeg) that never restarts
/// turns them into H.264. So changing the source never interrupts the stream, as in the Python sender's
/// switcher.py. The per-platform part is the sources' own ffmpeg arguments (camera inputs differ).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Pointer, Uint8;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../media_tools.dart';
import 'clip_writer.dart';
import 'h264_rtp.dart';
import 'native_frames.dart';
import 'still_layout.dart';
import 'video_mix.dart';

const progFps = 30;

/// The program's size: two 1280x720 eyes side by side, or in a 360 session one 2:1 picture (3840x1920) with the
/// eyes, as big as they go, along its top (switcher.configure_program). Set once, before anything is made.
int progW = 2560, progH = 720, eyeW = 1280, eyeH = 720;
bool program360 = false;
int get frameBytes => progW * progH * 3 ~/ 2;

/// Makes the program a 360 session's picture of [w] x [h] (2:1, multiples of 4), or the usual two eyes.
void configureProgram({bool is360 = false, int w = 3840, int h = 1920}) {
  program360 = is360;
  if (is360) {
    progW = w;
    progH = h;
    eyeW = w ~/ 2;
    eyeH = eyeW * 9 ~/ 16 ~/ 2 * 2;
  } else {
    progW = 2560;
    progH = 720;
    eyeW = 1280;
    eyeH = 720;
  }
}

/// A source whose frame is in native memory (the mixer can read it where it is).
abstract interface class NativeFrameSource {
  /// Where the frame last given by `frame` is, or null.
  Pointer<Uint8>? get framePointer;

  /// The newest frame's address, held (not overwritten) for [slot] (2 is for a sink writing from it, 1 the preview)
  /// until it takes another; null before the first. Nothing is copied.
  Pointer<Uint8>? holdFrame(int slot);
}

/// Something that makes frames.
abstract class FrameSource {
  /// The newest whole frame, or null before the first.
  Uint8List? get frame;

  /// Counts up with each new frame.
  int get generation;

  Future<void> start();
  void stop();

  /// True for a source that holds a device only one reader can have (a camera): the one before it must let go first.
  bool get exclusive => false;
}

/// One colour, made here.
class ColorFrames implements FrameSource {
  ColorFrames(int rgb) : frame = _fill(rgb);
  @override
  bool get exclusive => false;

  @override
  final Uint8List frame;
  @override
  int get generation => 1;

  @override
  Future<void> start() async {}
  @override
  void stop() {}

  static Uint8List _fill(int rgb) {
    final r = (rgb >> 16) & 255, g = (rgb >> 8) & 255, b = rgb & 255;
    int c(double v) => v.round().clamp(16, 240);
    final y = c(16 + (65.738 * r + 129.057 * g + 25.064 * b) / 256);
    final u = c(128 + (-37.945 * r - 74.494 * g + 112.439 * b) / 256);
    final v = c(128 + (112.439 * r - 94.154 * g - 18.285 * b) / 256);
    final f = Uint8List(frameBytes);
    f.fillRange(0, progW * progH, y);
    f.fillRange(progW * progH, progW * progH * 5 ~/ 4, u);
    f.fillRange(progW * progH * 5 ~/ 4, frameBytes, v);
    return f;
  }
}

/// A program (ffmpeg) whose output is raw 2560x720 I420 frames at 30 per second.
class FfmpegFrames implements FrameSource, NativeFrameSource {
  FfmpegFrames(this.ffmpeg, this.inputArgs, this.filter, {this.onEnd, this.onError, this.exclusive = false});

  @override
  final bool exclusive;
  final String ffmpeg;

  /// Everything before the output: `-re`, `-i`, ... (the input options come with their input).
  final List<String> inputArgs;

  /// A filter graph ending in a 2560x720 picture, or '' if the input already is one.
  final String filter;
  final void Function()? onEnd;
  final void Function(String why)? onError;

  Process? _p;
  // The size the program had when this was made (a restart into or out of a 360 session changes it)
  final int _size = frameBytes;
  late Uint8List _fill = Uint8List(_size), _ready = Uint8List(_size);
  int _filled = 0, _gen = 0;
  bool _have = false, _stopped = false;
  final StringBuffer _err = StringBuffer();
  // The frames come through a native pipe where the library is there (the 360 session's are too big for Dart's)
  NativeSource? _ns;

  @override
  Uint8List? get frame => _ns != null ? _ns!.take() : (_have ? _ready : null);
  @override
  int get generation => _ns != null ? _ns!.generation : _gen;
  @override
  Pointer<Uint8>? get framePointer => _ns?.pointer();
  @override
  Pointer<Uint8>? holdFrame(int slot) => _ns?.hold(slot);

  @override
  Future<void> start() async {
    final ns = _ns = NativeFrames.instance?.openSource(_size);
    final args = [
      '-hide_banner', '-loglevel', 'error', '-nostdin',
      ...inputArgs,
      if (filter.isNotEmpty) ...['-filter_complex', filter],
      '-an', '-r', '$progFps', '-pix_fmt', 'yuv420p', '-flush_packets', '1',
      if (ns != null) ...['-y', '-f', 'rawvideo', ns.path] else ...['-f', 'rawvideo', 'pipe:1'],
    ];
    final p = _p = await Process.start(ffmpeg, args);
    NativeFrames.adoptChild(p.pid);
    if (_stopped) {
      // Stopped while it was starting
      p.kill();
      _closeNative();
      return;
    }
    if (ns != null) {
      p.stdout.drain<void>();
      unawaited(p.exitCode.then((_) async {
        if (_stopped) return;
        await ns.untilEnded();
        if (_stopped) return;
        if (_err.isNotEmpty && ns.generation == 0) onError?.call(_err.toString().trim());
        onEnd?.call();
      }));
    } else {
      p.stdout.listen(_onData, onDone: () {
        if (!_stopped) {
          if (_err.isNotEmpty && !_have) onError?.call(_err.toString().trim());
          onEnd?.call();
        }
      });
    }
    p.stderr.transform(utf8.decoder).listen((s) {
      if (_err.length < 2000) _err.write(s);
    });
  }

  void _onData(List<int> c) {
    if (_stopped) return;
    var o = 0;
    while (o < c.length) {
      final n = min(c.length - o, _size - _filled);
      _fill.setRange(_filled, _filled + n, c, o);
      _filled += n;
      o += n;
      if (_filled == _size) {
        final t = _ready;
        _ready = _fill;
        _fill = t;
        _filled = 0;
        _have = true;
        _gen++;
      }
    }
  }

  void _closeNative() {
    _ns?.close();
    _ns = null;
  }

  @override
  void stop() {
    _stopped = true;
    _p?.kill();
    _p = null;
    _closeNative();
  }
}

/// A still picture: ffmpeg decodes and lays it out once, and that one frame is held. Held, so the mixer can fade
/// and dissolve it like any other source, and nothing keeps running while it's on air.
///
/// A [placed] one (the image settings' picture) is drawn as the Python sender draws it, with the zoom, position
/// and fit, and [place] makes the frame again when they change: one ffmpeg at a time, the newest settings last, the
/// old frame on air until the new one is there.
class ImageFrames implements FrameSource {
  ImageFrames(this.ffmpeg, this.path, this._want,
      {this.onError, this.at = 0, this.placed = false, this.zoom = 1, this.x = 0, this.y = 0, this.fit = 'fit'});

  /// For a video: the second whose picture it is.
  final double at;

  final String ffmpeg;
  final String path;

  /// The layout as asked for (a setting, or for a video's still its own); [layout] is what it comes to.
  String _want;
  final bool placed;
  double zoom, x, y;
  String fit;
  final void Function(String why)? onError;

  /// How it is drawn: for a placed picture the setting resolved by the picture's shape (auto, and the 360 layouts
  /// where there is no 360 session); for a video's still the layout it was given.
  String get layout => placed ? stillLayoutFor(_want, _w, _h, is360: program360) : _want;

  Uint8List? _frame;
  Process? _p;
  bool _stopped = false, _busy = false, _dirty = false;
  int _gen = 0, _w = 0, _h = 0;

  /// The picture is 2:1, the shape of an equirectangular one (known once probed).
  bool get isTwoToOne => _h > 0 && _w / _h >= 1.95 && _w / _h <= 2.05;

  @override
  bool get exclusive => false;
  @override
  Uint8List? get frame => _frame;
  @override
  int get generation => _gen;

  /// Waits for the decode, so a take of it goes on air with its picture; a picture that can't be read is reported
  /// and left without a frame (it never goes on air).
  @override
  Future<void> start() async {
    if (placed) {
      await probe();
      if (_stopped) return;
      if (_w == 0) {
        onError?.call("can't read the picture");
        return;
      }
    }
    _busy = true;
    await _renderLoop();
  }

  /// The picture is drawn again with these settings (as the Python switcher's place does when they changed).
  void place(String layout, double zoom, double x, double y, String fit) {
    if (!placed || _stopped) return;
    if (layout == _want && zoom == this.zoom && x == this.x && y == this.y && fit == this.fit) return;
    _want = layout;
    this.zoom = zoom;
    this.x = x;
    this.y = y;
    this.fit = fit;
    _dirty = true;
    // Not before the first frame is made (start's own loop picks the new settings up)
    if (!_busy && _w > 0) {
      _busy = true;
      unawaited(_renderLoop());
    }
  }

  /// Finds out the picture's size (once), so what its layout comes to is known before it is started.
  Future<void> probe() async {
    if (_w > 0) return;
    try {
      final r = await Process.run(mediaTool('ffprobe'),
          ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=width,height', '-of', 'csv=p=0', path]);
      final parts = '${r.stdout}'.trim().split('\n').first.split(',');
      if (parts.length >= 2) {
        _w = int.tryParse(parts[0]) ?? 0;
        _h = int.tryParse(parts[1]) ?? 0;
      }
    } catch (_) {}
  }

  Future<void> _renderLoop() async {
    try {
      do {
        _dirty = false;
        final f = await _decode();
        if (_stopped) return;
        if (f != null) {
          _frame = f;
          _gen++;
        }
      } while (_dirty && !_stopped);
    } finally {
      _busy = false;
    }
  }

  Future<Uint8List?> _decode() async {
    final String filter;
    if (!placed) {
      filter = layoutFilter(_want);
    } else if (program360 && layout.startsWith('eq')) {
      filter = stillEqFilter(layout, _w, _h, progW, progH);
    } else {
      filter = stillFilter(layout, _w, _h,
          eyeW: eyeW, eyeH: eyeH, frameW: progW, frameH: progH, zoom: zoom, x: x, y: y, fit: fit);
    }
    final p = await Process.start(ffmpeg, [
      '-hide_banner', '-loglevel', 'error', '-nostdin',
      if (at > 0) ...['-ss', at.toStringAsFixed(3)],
      '-i', path,
      '-filter_complex', filter,
      '-frames:v', '1', '-pix_fmt', 'yuv420p', '-f', 'rawvideo', 'pipe:1',
    ]);
    _p = p;
    if (_stopped) {
      p.kill();
      return null;
    }
    final err = StringBuffer();
    p.stderr.transform(utf8.decoder).listen((s) {
      if (err.length < 2000) err.write(s);
    });
    final out = BytesBuilder(copy: false);
    await p.stdout.forEach(out.add);
    await p.exitCode;
    _p = null;
    if (_stopped) return null;
    if (out.length >= frameBytes) return Uint8List.sublistView(out.takeBytes(), 0, frameBytes);
    if (_frame == null) onError?.call(err.isEmpty ? "can't read the picture" : err.toString().trim());
    return null;
  }

  @override
  void stop() {
    _stopped = true;
    _p?.kill();
    _p = null;
  }
}

/// A small moving picture of a source (JPEGs, 640x180, both eyes) for the Guide's "next" window: the source's newest
/// frame goes to an ffmpeg that makes JPEGs, five a second (one a second for a picture that isn't changing).
class SourcePreview {
  SourcePreview(this.ffmpeg, this.source, this.onJpeg);

  final String ffmpeg;
  final FrameSource source;
  final void Function(Uint8List jpeg) onJpeg;

  Process? _p;
  Timer? _timer;
  int _lastGen = -1, _quiet = 0;
  bool _writing = false, _stopped = false;
  final BytesBuilder _buf = BytesBuilder(copy: false);
  final Uint8List _out = Uint8List(frameBytes);
  // The frames go to ffmpeg through a native pipe where the library is there (no copy, nothing through Dart's pipe)
  NativeSink? _sink;

  Future<void> start() async {
    final sink = _sink = NativeFrames.instance?.openSink(frameBytes);
    final p = _p = await Process.start(ffmpeg, [
      '-hide_banner', '-loglevel', 'error',
      '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', '${progW}x$progH', '-framerate', '5', '-i', sink?.path ?? 'pipe:0',
      '-vf', 'scale=640:${640 * progH ~/ progW ~/ 2 * 2},format=yuvj420p', '-q:v', '6', '-flush_packets', '1', '-f', 'image2pipe', '-c:v', 'mjpeg', 'pipe:1',
    ]);
    // Stopped while it was starting (the next look came before this one was running): it must not go on
    NativeFrames.adoptChild(p.pid);
    if (_stopped) {
      p.kill();
      _p = null;
      _sink?.close();
      _sink = null;
      return;
    }
    p.stdout.listen(_onData);
    p.stderr.drain<void>();
    p.stdin.done.catchError((Object _) {});
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) => _tick());
  }

  void _tick() {
    final f = source.frame, p = _p;
    if (f == null || p == null || _writing || _stopped) return;
    final sink = _sink;
    if (sink != null && !sink.idle) return;
    // A picture that isn't changing is sent again only once a second
    if (source.generation == _lastGen && ++_quiet < 5) return;
    _quiet = 0;
    _lastGen = source.generation;
    if (sink != null) {
      final src = source;
      final ptr = src is NativeFrameSource ? (src as NativeFrameSource).holdFrame(1) : null;
      if (ptr != null) {
        sink.post(ptr);
      } else {
        final buf = sink.begin();
        if (buf != null) {
          buf.setRange(0, frameBytes, f);
          sink.commit();
        }
      }
      return;
    }
    _out.setRange(0, frameBytes, f);
    _writing = true;
    try {
      p.stdin.add(_out);
      p.stdin.flush().then((_) => _writing = false, onError: (Object _) => _writing = false);
    } catch (_) {
      _writing = false;
    }
  }

  /// Splits the JPEGs apart: each starts FF D8 and ends FF D9.
  void _onData(List<int> c) {
    if (_stopped) return;
    _buf.add(c);
    final all = _buf.takeBytes();
    var start = 0;
    for (var i = 0; i + 1 < all.length; i++) {
      if (all[i] == 0xFF && all[i + 1] == 0xD9) {
        onJpeg(Uint8List.sublistView(all, start, i + 2));
        start = i + 2;
        i++;
      }
    }
    if (start < all.length) _buf.add(Uint8List.sublistView(all, start));
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _p?.kill();
    _p = null;
    _sink?.close();
    _sink = null;
    source.stop();
  }
}

/// The filter graphs that make the program picture from a source of each layout (the inputs' own, in file order):
/// mono (the same in both eyes), sbs and tb (full-size pairs), hsbs and htb (half-size pairs, stretched back). In a
/// 360 session the eyes go along the top of the taller frame and the equirectangular layouts (eq, eqtb, eqsbs, eq180,
/// eq180tb, eq180sbs) fill it: one eye of a stereo pair, a 180 one in the middle half.
String layoutFilter(String layout) {
  final w2 = eyeW * 2;
  if (program360 && layout.startsWith('eq')) {
    final crop = layout.endsWith('tb') ? 'crop=iw:ih/2:0:0,' : (layout.endsWith('sbs') ? 'crop=iw/2:ih:0:0,' : '');
    final fw = layout.startsWith('eq180') ? progW ~/ 2 : progW;
    final pad = fw == progW ? '' : ',pad=$progW:$progH:${(progW - fw) ~/ 2}:0:black';
    return '[0:v]${crop}scale=$fw:$progH:force_original_aspect_ratio=decrease,'
        'pad=$fw:$progH:(ow-iw)/2:(oh-ih)/2:black$pad,format=yuv420p';
  }
  final eye = 'scale=$eyeW:$eyeH:force_original_aspect_ratio=decrease,pad=$eyeW:$eyeH:(ow-iw)/2:(oh-ih)/2:black';
  final tail = '${programPad()},format=yuv420p';
  switch (layout) {
    case 'sbs':
      return '[0:v]scale=$w2:$eyeH:force_original_aspect_ratio=decrease,pad=$w2:$eyeH:(ow-iw)/2:(oh-ih)/2:black$tail';
    case 'hsbs':
      return '[0:v]scale=$w2:$eyeH$tail';
    case 'tb':
      return '[0:v]split[t][b];[t]crop=iw:ih/2:0:0,$eye[l];[b]crop=iw:ih/2:0:ih/2,$eye[r];[l][r]hstack$tail';
    case 'htb':
      return '[0:v]split[t][b];[t]crop=iw:ih/2:0:0,scale=$eyeW:$eyeH[l];[b]crop=iw:ih/2:0:ih/2,scale=$eyeW:$eyeH[r];[l][r]hstack$tail';
    default: // mono: the same picture to both eyes
      return '[0:v]$eye,split[a][b];[a][b]hstack$tail';
  }
}

/// What goes after the two eyes to make the program frame: nothing, or in a 360 session black below them.
String programPad() => program360 ? ',pad=$progW:$progH:0:0:black' : '';

/// The layouts a file or picture can be laid out in (media.LAYOUTS).
const mediaLayouts = ['mono', 'sbs', 'hsbs', 'tb', 'htb', 'eq', 'eqtb', 'eqsbs', 'eq180', 'eq180tb', 'eq180sbs'];

/// A guess at how a video of this shape and name is laid out, as media.guess_layout does.
String guessLayout(String name, int w, int h) {
  final n = name.toLowerCase().replaceAll('_', '-').replaceAll('.', '-').replaceAll(' ', '-');
  final tags = n.split('-').toSet();
  final aspect = h > 0 ? w / h : 1.0;
  bool any(List<String> t) => t.any(tags.contains);
  if (any(['hsbs', 'halfsbs', 'h-sbs']) || n.contains('half-sbs')) return 'hsbs';
  if (any(['htb', 'hou', 'halfou', 'halftb']) || n.contains('half-ou') || n.contains('half-tb')) return 'htb';
  if (any(['sbs', 'lr', '3d', 'sidebyside']) || n.contains('side-by-side')) return aspect >= 2.5 ? 'sbs' : 'hsbs';
  if (any(['tb', 'ou', 'overunder', 'topbottom']) || n.contains('over-under') || n.contains('top-bottom')) {
    return aspect < 1.2 ? 'tb' : 'htb';
  }
  if (aspect >= 3.0) return 'sbs'; // two 16:9 eyes next to each other
  if (aspect <= 0.95) return 'tb'; // two 16:9 eyes stacked
  if (aspect >= 1.95 && aspect <= 2.05) return 'eq'; // exactly 2:1: a 360 picture, which no flat video is
  if (aspect > 0.95 && aspect < 1.05) return 'eqtb'; // square: two 2:1 equirectangular eyes, one above the other
  return 'mono';
}

/// Why a 360 (or 180) layout looks wrong for a picture of this shape, or null (media.shape_note).
String? shapeNote(String layout, int w, int h) {
  if (h == 0 || !layout.startsWith('eq')) return null;
  final (ratio, shape, need) = switch (layout) {
    'eq' => (2.0, '2:1', 'a stereo pair is square (Stereo 360°, top / bottom) or 4:1 (side by side)'),
    'eqtb' => (1.0, 'square', 'a mono 360 picture is 2:1 (360°)'),
    'eqsbs' => (4.0, '4:1', 'a mono 360 picture is 2:1 (360°), a stacked pair is square (top / bottom)'),
    'eq180' => (1.0, 'square', 'a mono 180 picture is square, a side-by-side pair 2:1'),
    'eq180tb' => (0.5, '1:2', 'a stacked pair of 180 pictures is 1:2 (tall), a mono one is square'),
    _ => (2.0, '2:1', 'a side-by-side pair of 180 pictures is 2:1, a mono one is square'),
  };
  if ((w / h / ratio - 1).abs() < 0.1) return null;
  return "${w}x$h isn't $shape, which this 360 layout needs: $need";
}

/// What a 360 layout is read as where there is no 360 session (a flat picture, one eye of a pair).
String flatKin(String layout) => switch (layout) {
      'eqtb' || 'eq180tb' => 'tb',
      'eqsbs' || 'eq180sbs' => 'sbs',
      _ => 'mono',
    };

/// The test pattern, in both eyes.
FfmpegFrames testPattern(String ffmpeg, {void Function(String)? onError}) => program360
    // One picture fills a 360 session's frame
    ? FfmpegFrames(ffmpeg, ['-re', '-f', 'lavfi', '-i', 'testsrc2=size=${progW}x$progH:rate=$progFps'], '',
        onError: onError)
    : FfmpegFrames(ffmpeg, ['-re', '-f', 'lavfi', '-i', 'testsrc2=size=${eyeW}x$eyeH:rate=$progFps'],
        '[0:v]split[a][b];[a][b]hstack,format=yuv420p',
        onError: onError);

/// H.264 encoders to try, best first; the arguments follow `-c:v`.
class EncoderChoice {
  const EncoderChoice(this.name, this.args);
  final String name;
  final List<String> Function(int kbps) args;
}

final List<EncoderChoice> encoderChoices = [
  // The graphics chip's encoder: a laptop's cores are left for decoding and mixing, and it holds its quality
  EncoderChoice('h264_qsv', (k) => [
        'h264_qsv', '-preset', 'medium', '-look_ahead', '0', '-async_depth', '1', '-bf', '0', '-g', '$progFps',
        '-b:v', '${k}k', '-maxrate', '${k}k', '-bufsize', '${k ~/ 4}k', '-profile:v', 'high', '-pix_fmt', 'nv12',
      ]),
  EncoderChoice('libx264', (k) => [
        'libx264', '-preset', 'ultrafast', '-tune', 'zerolatency', '-bf', '0', '-g', '$progFps',
        '-b:v', '${k}k', '-maxrate', '${k}k', '-bufsize', '${k * 300 ~/ 1000}k', '-pix_fmt', 'yuv420p',
      ]),
];

/// The first of [encoderChoices] that makes a few frames of this size without an error.
Future<EncoderChoice> pickEncoder(String ffmpeg, int kbps) async {
  for (final c in encoderChoices.take(encoderChoices.length - 1)) {
    try {
      final r = await Process.run(ffmpeg, [
        '-hide_banner', '-loglevel', 'error', '-f', 'lavfi', '-i', 'color=c=gray:size=${progW}x$progH:rate=$progFps',
        '-frames:v', '5', '-c:v', ...c.args(kbps), '-f', 'null', '-',
      ]);
      if (r.exitCode == 0) return c;
    } catch (_) {}
  }
  return encoderChoices.last;
}

/// The program: the source on air, the clock, the encoder and the packets.
class VideoProgram {
  VideoProgram({required this.ffmpeg, required this.kbps, required this.send, this.log, this.stats});

  final String ffmpeg;
  int kbps;

  /// A picture's packets.
  final void Function(List<Uint8List> packets) send;
  final void Function(String)? log;
  final String Function()? stats;

  Process? _enc;
  NativeSink? _sink;
  AnnexBPictures? _pictures;
  final H264Packetizer _pay = H264Packetizer();
  final Stopwatch _clock = Stopwatch();
  Timer? _timer;
  int _ticks = 0;
  final Uint8List _out = Uint8List(frameBytes);
  bool _writing = false, _running = false;

  FrameSource _on = ColorFrames(0);
  Uint8List? _last;
  // The source the last picture was written from where it is (its newest frame is the answer to [snapshot]), and the
  // source and generation last copied into the sink (what a repeat is of)
  FrameSource? _lastFrom, _copiedFrom;
  int _copiedGen = -1;

  /// A copy of the picture last sent (what the encoder was given), or null before there is one.
  Uint8List? snapshot() {
    final f = _lastFrom?.frame ?? _last;
    return f == null ? null : Uint8List.fromList(f);
  }

  /// The source on air (once a take has gone on).
  FrameSource get onAirSource => _on;
  FrameSource? _next;
  final Stopwatch _waitClock = Stopwatch();

  /// Called when what the program is doing changes: a source is waiting for its first picture, it has gone on (a
  /// changeover begins), the changeover is over, or a source gave no picture and was dropped.
  void Function()? onChange;

  /// Called with a source that gave no picture within [waitLimit] (it's dropped, and what's on air stays on).
  void Function(FrameSource src)? onNoPicture;

  /// How long a source may take to make its first picture, as the Python switcher allows (8 s); a camera is let
  /// take longer, as opening one can.
  static const waitLimit = Duration(seconds: 8), exclusiveWaitLimit = Duration(seconds: 15);

  /// 'waiting' while a source taken hasn't made its first picture, 'ramp' during a fade or dissolve, else ''.
  String get phase => _next != null ? 'waiting' : (_from != null ? 'ramp' : '');

  /// How far through the changeover, 0..1 (0 while waiting).
  double get progress =>
      _from == null || _mixSecs <= 0 ? 0 : (_mixClock.elapsedMicroseconds / (_mixSecs * 1000000)).clamp(0.0, 1.0);

  /// Gives up on [src] if it is the one waiting to go on (its process ended).
  void abandon(FrameSource src) {
    if (!identical(_next, src)) return;
    _next = null;
    src.stop();
    onChange?.call();
  }

  /// The source cued to go on air (null once it has).
  FrameSource? get nextSource => _next;

  /// How [_next] goes on: 'cut', 'fade' (through black) or 'dissolve', over [_secs]; and the changeover under way.
  String _effect = 'cut';
  double _secs = 0;
  FrameSource? _from;
  final Stopwatch _mixClock = Stopwatch();
  String _mixEffect = 'cut';
  double _mixSecs = 0;
  final FrameSource _black = ColorFrames(0);
  final VideoMixer? _mixer = VideoMixer.open(frameBytes);
  final Uint8List _scratch = Uint8List(frameBytes);

  int framesSent = 0, framesDropped = 0, picturesOut = 0;
  String encoderName = '';

  /// Why it can't run, or ''.
  String problem = '';

  Future<void> start() async {
    if (_running) return;
    _running = true;
    final choice = _choice = await pickEncoder(ffmpeg, kbps);
    encoderName = choice.name;
    log?.call('picture encoder: ${choice.name}');
    if (!await _launchEncoder(choice)) {
      _running = false;
      return;
    }
    _clock.start();
    _schedule();
  }

  EncoderChoice? _choice;
  Timer? _rateTimer;
  bool _restarting = false;

  /// A new bitrate: the encoder is started again with it (a moment after the last change, as a slider sends many),
  /// and the picture goes on from a key frame.
  void setBitrate(int k) {
    if (k == kbps) return;
    kbps = k;
    _rateTimer?.cancel();
    _rateTimer = Timer(const Duration(milliseconds: 400), () async {
      final c = _choice;
      if (!_running || c == null || _restarting) return;
      _restarting = true;
      final old = _enc, oldSink = _sink;
      // (the last picture was in the old sink's memory)
      if (_last != null) _last = Uint8List.fromList(_last!);
      _copiedFrom = null;
      _enc = null;
      _sink = null;
      _pictures?.close();
      old?.kill();
      oldSink?.close();
      log?.call('picture bitrate: $kbps kb/s');
      final ok = await _launchEncoder(c);
      _restarting = false;
      if (!ok) _running = false;
    });
  }

  /// Starts the encoder process (and its input pipe) for the current [kbps]; false if ffmpeg can't be started.
  Future<bool> _launchEncoder(EncoderChoice choice) async {
    // The frames go to the encoder through a native pipe where the library is there
    final sink = NativeFrames.instance?.openSink(frameBytes);
    final Process enc;
    try {
      enc = await Process.start(ffmpeg, [
        '-hide_banner', '-loglevel', 'error',
        '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', '${progW}x$progH', '-framerate', '$progFps',
        '-i', sink?.path ?? 'pipe:0',
        '-c:v', ...choice.args(kbps),
        '-flush_packets', '1', '-f', 'h264', 'pipe:1',
      ]);
    } on ProcessException catch (e) {
      problem = "Can't start ffmpeg for the picture: ${e.message}";
      sink?.close();
      return false;
    }
    NativeFrames.adoptChild(enc.pid);
    if (!_running) {
      enc.kill();
      sink?.close();
      return false;
    }
    _enc = enc;
    _sink = sink;
    final pictures = _pictures = AnnexBPictures(_onPicture);
    enc.stdout.listen(pictures.add, onDone: () {
      if (_running && identical(_enc, enc)) problem = 'The encoder stopped';
    });
    enc.stderr.transform(utf8.decoder).listen((s) {
      if (s.trim().isNotEmpty) log?.call('encoder: ${s.trim()}');
    });
    enc.stdin.done.catchError((Object _) {});
    return true;
  }

  void _onPicture(List<Uint8List> nals) {
    picturesOut++;
    final ts = (_clock.elapsedMicroseconds * 90 ~/ 1000) & 0xFFFFFFFF;
    send(_pay.packetize(nals, ts));
  }

  void _schedule() {
    if (!_running) return;
    final due = (_ticks + 1) * 1000000 ~/ progFps;
    final wait = max(0, due - _clock.elapsedMicroseconds);
    _timer = Timer(Duration(microseconds: wait), _tick);
  }

  void _tick() {
    if (!_running) return;
    _ticks++;
    if (_ticks % (progFps * 5) == 0) {
      log?.call('picture: ${_clock.elapsed.inSeconds} s, $framesSent frames to the encoder ($framesDropped dropped), '
          '$picturesOut pictures out; ${stats?.call() ?? ''}');
    }
    // A source that's been cued gets on air with its first frame, so there's never a black gap
    final n = _next;
    if (n != null && n.frame != null) {
      if (_effect != 'cut' && _secs > 0 && _mixer != null && _on.frame != null) {
        _from = _on;
        _on = n;
        _mixEffect = _effect;
        _mixSecs = _secs;
        _mixClock.reset();
        _mixClock.start();
      } else {
        _on.stop();
        _on = n;
      }
      _next = null;
      onChange?.call();
    } else if (n != null && _waitClock.elapsed > (n.exclusive ? exclusiveWaitLimit : waitLimit)) {
      _next = null;
      n.stop();
      onNoPicture?.call(n);
      onChange?.call();
    }
    var f = _on.frame;
    // A recording's clip of the camera keeps what the source makes
    final clip = clipOf[_on];
    if (clip != null && f != null) clip.push(f);
    final from = _from;
    // A changeover still going: what it blends, and how much (null: no blend this time)
    Uint8List? mixA, mixB;
    Pointer<Uint8>? ptrA, ptrB;
    var mixW = 0.0;
    if (from != null && f != null) {
      final p = _mixClock.elapsedMicroseconds / (_mixSecs * 1000000);
      if (p >= 1) {
        _endMix();
      } else {
        final oldF = from.frame;
        final old = oldF ?? _black.frame!;
        final oldPtr = oldF == null ? null : _pointerOf(from);
        if (_mixEffect == 'fade' && p < 0.5) {
          // Down to black, then up
          mixA = old;
          ptrA = oldPtr;
          mixB = _black.frame!;
          mixW = 2 * p;
        } else if (_mixEffect == 'fade') {
          mixA = _black.frame!;
          mixB = f;
          ptrB = _pointerOf(_on);
          mixW = 2 * p - 1;
        } else {
          mixA = old;
          ptrA = oldPtr;
          mixB = f;
          ptrB = _pointerOf(_on);
          mixW = p;
        }
      }
    }
    final sink = _sink;
    if (sink != null) {
      if (f == null) {
        _schedule();
        return;
      }
      if (mixA != null) {
        // A changeover: blended straight into the buffer the writing thread sends from
        final buf = sink.begin();
        if (buf == null) {
          framesDropped++;
        } else {
          _mixer!.blendPointers(ptrA, mixA, ptrB, mixB!, mixW, sink.begunPointer!);
          sink.commit();
          framesSent++;
          _last = buf;
          _lastFrom = null;
          _copiedFrom = null;
        }
      } else if (!sink.idle) {
        // The last picture is still being written: this one is dropped
        framesDropped++;
      } else if (_on is NativeFrameSource) {
        // A source in native memory: written from where it is, with no copy at all
        final p = (_on as NativeFrameSource).holdFrame(2);
        if (p != null && sink.post(p)) {
          framesSent++;
          _lastFrom = _on;
          _copiedFrom = null;
        } else {
          framesDropped++;
        }
      } else if (identical(_copiedFrom, _on) && _copiedGen == _on.generation && sink.repeat()) {
        // A picture that hasn't changed (a still, a colour): the same one is written again
        framesSent++;
      } else {
        final buf = sink.begin();
        if (buf == null) {
          framesDropped++;
        } else {
          buf.setRange(0, frameBytes, f);
          sink.commit();
          framesSent++;
          _last = buf;
          _lastFrom = null;
          _copiedFrom = _on;
          _copiedGen = _on.generation;
        }
      }
      _schedule();
      return;
    }
    if (mixA != null) {
      _mixer!.blend(mixA, mixB!, mixW, _scratch);
      f = _scratch;
    }
    // (what a source in native memory made is kept as the copy that was sent, not where it lives)
    if (f != null) _last = _on is NativeFrameSource && !identical(f, _scratch) ? _out : f;
    if (f != null && !_writing) {
      _out.setRange(0, frameBytes, f);
      final enc = _enc;
      // (no encoder, as while one is started again for a new bitrate: nothing is being written, so nothing may
      // be left waiting to finish, or every picture after it would be dropped for good)
      if (enc != null) {
        _writing = true;
        try {
          enc.stdin.add(_out);
          enc.stdin.flush().then((_) => _writing = false, onError: (Object _) => _writing = false);
          framesSent++;
        } catch (_) {
          _writing = false;
        }
      }
    } else if (_writing) {
      framesDropped++;
    }
    _schedule();
  }

  /// Where [src]'s frame is in native memory (the frame just taken from it), or null.
  static Pointer<Uint8>? _pointerOf(FrameSource src) => src is NativeFrameSource ? (src as NativeFrameSource).framePointer : null;

  void _endMix() {
    final was = _from;
    was?.stop();
    _from = null;
    if (was != null) onChange?.call();
  }

  /// Put [src] on air when it has its first frame, by [effect] ('fade' or 'dissolve') over [secs], or a cut. A
  /// changeover still going is over at once.
  Future<void> take(FrameSource src, {String effect = 'cut', double secs = 0}) async {
    _endMix();
    _effect = effect;
    _secs = secs;
    if (src.exclusive) {
      // The device is let go (the picture goes black for a moment) before it's opened again
      _next?.stop();
      _next = null;
      if (_on.exclusive) {
        _on.stop();
        _on = ColorFrames(0);
      }
    }
    await src.start();
    _next?.stop();
    _next = src;
    _waitClock
      ..reset()
      ..start();
    onChange?.call();
  }

  Future<void> stop() async {
    _running = false;
    _timer?.cancel();
    _rateTimer?.cancel();
    _on.stop();
    _from?.stop();
    _next?.stop();
    _mixer?.close();
    _pictures?.close();
    final e = _enc;
    _enc = null;
    if (_sink == null) {
      try {
        await e?.stdin.close();
      } catch (_) {}
    }
    e?.kill();
    _sink?.close();
    _sink = null;
    _last = null;
  }
}


/// A JPEG of one program frame (raw I420, [progW]x[progH]) at half the size, both eyes side by side (1280x360), of
/// at most [maxBytes]: ffmpeg does the scaling and the coding, so none of it runs on the isolate that keeps the
/// picture clock. Each try is a shade less sharp; the last is returned even if it is still over. Null if ffmpeg fails.
Future<Uint8List?> frameToJpeg(String ffmpeg, Uint8List frame, int maxBytes) async {
  Uint8List? jpeg;
  for (final q in const [4, 8, 14]) {
    jpeg = await _jpegOnce(ffmpeg, frame, q);
    if (jpeg == null || jpeg.length <= maxBytes) break;
  }
  return jpeg;
}

Future<Uint8List?> _jpegOnce(String ffmpeg, Uint8List frame, int q) async {
  final Process p;
  try {
    p = await Process.start(ffmpeg, [
      '-hide_banner', '-loglevel', 'error',
      '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', '${progW}x$progH', '-i', 'pipe:0',
      '-vf', 'scale=${progW ~/ 2}:${progH ~/ 2},format=yuvj420p', '-frames:v', '1', '-q:v', '$q', '-f', 'image2pipe', '-c:v', 'mjpeg', 'pipe:1',
    ]);
  } catch (_) {
    return null;
  }
  p.stderr.drain<void>();
  final out = BytesBuilder(copy: false);
  final read = p.stdout.forEach(out.add);
  p.stdin.done.catchError((Object _) {});
  try {
    p.stdin.add(frame);
    await p.stdin.close();
    await read.timeout(const Duration(seconds: 3));
  } catch (_) {
    p.kill();
    return null;
  }
  return out.length > 2 ? out.takeBytes() : null;
}
