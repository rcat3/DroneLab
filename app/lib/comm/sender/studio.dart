/// The Guide's voice effects: the studio chain (core/audio/studio/, with RNNoise) in libdronelab_fx, the
/// same C the Linux sender uses (tools/hivesight-sender/studio.py), through dart:ffi. 48 kHz, mono in, stereo out;
/// settings go by the sender's voice.* names.
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../native_lib.dart';

const studioRate = 48000;
const _fxModes = {'off': 0, 'shift': 1, 'robot': 2};

class _Lib {
  final int Function() rate;
  final Pointer<Void> Function() create;
  final void Function(Pointer<Void>) free;
  final int Function(Pointer<Utf8>) key;
  final void Function(Pointer<Void>, int, double) set;
  final int Function(Pointer<Void>, Pointer<Float>, int, Pointer<Float>) process;
  final void Function(Pointer<Void>, Pointer<Float>, Pointer<Float>, Pointer<Int32>) meter;
  final int Function(Pointer<Void>) latency;

  _Lib(DynamicLibrary l)
    : rate = l.lookupFunction<Int32 Function(), int Function()>('dl_voice_rate'),
      create = l.lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>('dl_voice_new'),
      free = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('dl_voice_free'),
      key = l.lookupFunction<Int32 Function(Pointer<Utf8>), int Function(Pointer<Utf8>)>('dl_voice_key'),
      set = l.lookupFunction<Void Function(Pointer<Void>, Int32, Float), void Function(Pointer<Void>, int, double)>(
        'dl_voice_set',
      ),
      process = l
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Float>, Int32, Pointer<Float>),
            int Function(Pointer<Void>, Pointer<Float>, int, Pointer<Float>)
          >('dl_voice_process'),
      meter = l
          .lookupFunction<
            Void Function(Pointer<Void>, Pointer<Float>, Pointer<Float>, Pointer<Int32>),
            void Function(Pointer<Void>, Pointer<Float>, Pointer<Float>, Pointer<Int32>)
          >('dl_voice_meter'),
      latency = l.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>('dl_voice_latency');
}

class StudioMissing implements Exception {
  final String why;
  StudioMissing(this.why);
  @override
  String toString() => why;
}

class Studio {
  final _Lib _lib;
  Pointer<Void> _v;
  final Map<String, int> _keys = {};
  Pointer<Float> _in = nullptr, _out = nullptr;
  int _size = 0;
  final Pointer<Float> _a = calloc<Float>(), _b = calloc<Float>();
  final Pointer<Int32> _g = calloc<Int32>();

  Studio._(this._lib, this._v);

  /// The library beside the app (or at [path]); throws [StudioMissing] saying why not.
  factory Studio.open([String? path]) {
    final p = path ?? nativeLibraryPath('dronelab_fx');
    try {
      final lib = _Lib(DynamicLibrary.open(p));
      if (lib.rate() != studioRate) throw StudioMissing('The voice effects library runs at another sample rate');
      final v = lib.create();
      if (v == nullptr) throw StudioMissing('The voice effects ran out of memory');
      return Studio._(lib, v);
    } on StudioMissing {
      rethrow;
    } catch (e) {
      throw StudioMissing('The voice effects library ($p) is missing or unusable: $e');
    }
  }

  /// One voice.* setting; false if the chain doesn't have it (preset and the like).
  bool set(String name, Object? value) {
    var key = _keys[name];
    if (key == null) {
      final n = name.toNativeUtf8();
      key = _lib.key(n);
      malloc.free(n);
      _keys[name] = key;
    }
    if (key < 0) return false;
    final double d = value is String
        ? (_fxModes[value] ?? 0).toDouble()
        : value is bool
        ? (value ? 1.0 : 0.0)
        : value is num
        ? value.toDouble()
        : 0.0;
    _lib.set(_v, key, d);
    return true;
  }

  void setAll(Map<String, dynamic> voice) => voice.forEach(set);

  /// [x], mono, through the chain: interleaved stereo, twice as long.
  Float32List process(Float32List x) {
    if (x.length > _size) {
      if (_in != nullptr) malloc.free(_in);
      if (_out != nullptr) malloc.free(_out);
      _size = x.length;
      _in = malloc<Float>(_size);
      _out = malloc<Float>(_size * 2);
    }
    _in.asTypedList(x.length).setAll(0, x);
    _lib.process(_v, _in, x.length, _out);
    return Float32List.fromList(_out.asTypedList(x.length * 2));
  }

  /// The mic's level before the gain, the output's over 100 ms (dBFS), and whether the gate is open.
  ({double mic, double out, bool gate}) meter() {
    _lib.meter(_v, _a, _b, _g);
    return (mic: _a.value, out: _b.value, gate: _g.value != 0);
  }

  int get latency => _lib.latency(_v);

  void dispose() {
    if (_v == nullptr) return;
    _lib.free(_v);
    _v = nullptr;
    if (_in != nullptr) malloc.free(_in);
    if (_out != nullptr) malloc.free(_out);
    _in = _out = nullptr;
    calloc.free(_a);
    calloc.free(_b);
    calloc.free(_g);
  }
}
