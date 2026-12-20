/// The picture's changeovers: the blend of two frames, in C (native/video_mix.c, libdronelab_fx) through dart:ffi.
/// Without the library (anywhere it isn't built) every changeover is a cut.
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../native_lib.dart';

typedef _BlendC = Void Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Int32, Int32);
typedef _Blend = void Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int, int);

class VideoMixer {
  VideoMixer._(this._blend, this.size)
    : _a = malloc<Uint8>(size),
      _b = malloc<Uint8>(size),
      _o = malloc<Uint8>(size) {
    _av = _a.asTypedList(size);
    _bv = _b.asTypedList(size);
    _ov = _o.asTypedList(size);
  }

  final _Blend _blend;
  final int size;
  final Pointer<Uint8> _a, _b, _o;
  late final Uint8List _av, _bv, _ov;

  /// The mixer for frames of [size] bytes, or null if the library isn't there ([path]: where to look).
  static VideoMixer? open(int size, [String? path]) {
    try {
      final lib = DynamicLibrary.open(path ?? nativeLibraryPath('dronelab_fx'));
      return VideoMixer._(lib.lookupFunction<_BlendC, _Blend>('dl_mix_blend'), size);
    } catch (_) {
      return null;
    }
  }

  /// [out] = [a] where [w] is 0 to [b] where it's 1 (a frame each of [size] bytes).
  void blend(Uint8List a, Uint8List b, double w, Uint8List out) {
    _av.setRange(0, size, a);
    _bv.setRange(0, size, b);
    _blend(_o, _a, _b, (w * 256).round().clamp(0, 256), size);
    out.setRange(0, size, _ov);
  }

  void close() {
    malloc.free(_a);
    malloc.free(_b);
    malloc.free(_o);
  }
}
