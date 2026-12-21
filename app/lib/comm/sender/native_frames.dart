/// Whole video frames between the sender and its ffmpeg children, moved by a thread of native/dl_frames.c (in
/// libdronelab_fx) instead of by Dart's pipes: those hand over about 32 KB at a time through the isolate's event
/// loop, which at a 360 session's 11 MB frames, 30 a second, is more than a thread can do (28 frames a second read,
/// 40 written, measured on the Windows laptop). Here ffmpeg is given the path of a pipe this makes (a named pipe on
/// Windows, a FIFO elsewhere, for the tests) in place of `pipe:0` / `pipe:1`.
///
/// Without the library (anywhere it isn't built) [NativeFrames.instance] is null and the sources use Dart's pipes.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../native_lib.dart';

typedef _OpenSrcC = Pointer<Void> Function(Pointer<Utf8>, Int64, Pointer<NativeFunction<Void Function(Int64)>>);
typedef _OpenSrc = Pointer<Void> Function(Pointer<Utf8>, int, Pointer<NativeFunction<Void Function(Int64)>>);
typedef _OpenSinkC = Pointer<Void> Function(Pointer<Utf8>, Int64);
typedef _OpenSink = Pointer<Void> Function(Pointer<Utf8>, int);
typedef _PtrC = Pointer<Uint8> Function(Pointer<Void>);
typedef _Ptr = Pointer<Uint8> Function(Pointer<Void>);
typedef _TakeC = Pointer<Uint8> Function(Pointer<Void>, Int32);
typedef _Take = Pointer<Uint8> Function(Pointer<Void>, int);
typedef _I64C = Int64 Function(Pointer<Void>);
typedef _I64 = int Function(Pointer<Void>);
typedef _I32C = Int32 Function(Pointer<Void>);
typedef _I32 = int Function(Pointer<Void>);
typedef _VoidC = Void Function(Pointer<Void>);
typedef _Void = void Function(Pointer<Void>);

class NativeFrames {
  NativeFrames._(DynamicLibrary l)
      : _openSrc = l.lookupFunction<_OpenSrcC, _OpenSrc>('dl_src_open'),
        _srcGen = l.lookupFunction<_I64C, _I64>('dl_src_generation'),
        _srcState = l.lookupFunction<_I32C, _I32>('dl_src_state'),
        _srcTake = l.lookupFunction<_TakeC, _Take>('dl_src_take'),
        _srcClose = l.lookupFunction<_VoidC, _Void>('dl_src_close'),
        _openSink = l.lookupFunction<_OpenSinkC, _OpenSink>('dl_sink_open'),
        _sinkBegin = l.lookupFunction<_PtrC, _Ptr>('dl_sink_begin'),
        _sinkCommit = l.lookupFunction<_VoidC, _Void>('dl_sink_commit'),
        _sinkState = l.lookupFunction<_I32C, _I32>('dl_sink_state'),
        _sinkWritten = l.lookupFunction<_I64C, _I64>('dl_sink_written'),
        _sinkClose = l.lookupFunction<_VoidC, _Void>('dl_sink_close');

  final _OpenSrc _openSrc;
  final _I64 _srcGen, _sinkWritten;
  final _I32 _srcState, _sinkState;
  final _Take _srcTake;
  final _Void _srcClose, _sinkCommit, _sinkClose;
  final _OpenSink _openSink;
  final _Ptr _sinkBegin;

  static NativeFrames? _instance;
  static bool _tried = false;

  /// Where to look for the library instead of beside the app (the tests: DL_FRAMES_LIB); set before the first use.
  static String? libraryPath = Platform.environment['DL_FRAMES_LIB'];

  /// Turns the native frames off (they are not used again until [reset]).
  static bool disabled = false;

  /// The library, or null if it isn't there or [disabled].
  static NativeFrames? get instance {
    if (disabled) return null;
    if (!_tried) {
      _tried = true;
      try {
        _instance = NativeFrames._(DynamicLibrary.open(libraryPath ?? nativeLibraryPath('dronelab_fx')));
      } catch (_) {
        _instance = null;
      }
    }
    return _instance;
  }

  /// Forgets what was found, so the next use looks again.
  static void reset() {
    _instance = null;
    _tried = false;
  }

  int _n = 0;

  String _newPath() {
    final id = '${pid}_${_n++}';
    return Platform.isWindows ? r'\\.\pipe\dronelab_' + id : '${Directory.systemTemp.path}/dronelab_$id.fifo';
  }

  /// A source of frames of [size] bytes: give [NativeSource.path] to ffmpeg as its output file. Null if the pipe
  /// can't be made.
  NativeSource? openSource(int size) {
    final path = _newPath();
    final c = path.toNativeUtf8();
    try {
      final h = _openSrc(c, size, nullptr);
      return h == nullptr ? null : NativeSource._(this, h, path, size);
    } finally {
      malloc.free(c);
    }
  }

  /// A sink of frames of [size] bytes: give [NativeSink.path] to ffmpeg as an input file. Null if the pipe can't
  /// be made.
  NativeSink? openSink(int size) {
    final path = _newPath();
    final c = path.toNativeUtf8();
    try {
      final h = _openSink(c, size);
      return h == nullptr ? null : NativeSink._(this, h, path, size);
    } finally {
      malloc.free(c);
    }
  }
}

/// Frames ffmpeg writes to [path], read by a native thread into buffers this only looks at. One ffmpeg per source;
/// when it ends the last frame stays.
class NativeSource {
  NativeSource._(this._n, this._h, this.path, this.size);

  final NativeFrames _n;
  Pointer<Void> _h;
  final String path;
  final int size;
  int _addr = 0;
  Uint8List? _view;
  Pointer<Uint8> _ptr = nullptr;
  Pointer<Uint8> _ptr1 = nullptr;

  /// Frames completed so far.
  int get generation => _h == nullptr ? 0 : _n._srcGen(_h);

  /// 0 waiting for ffmpeg to connect, 1 running, 2 ended.
  int get state => _h == nullptr ? 2 : _n._srcState(_h);

  /// The newest complete frame (null before the first), kept from being overwritten until the next [take] of this
  /// [slot] (0: the program's clock, 1: the preview). The view is of native memory: don't keep it.
  Uint8List? take([int slot = 0]) {
    if (_h == nullptr) return null;
    final p = _n._srcTake(_h, slot);
    if (slot == 0) {
      _ptr = p;
    } else {
      _ptr1 = p;
    }
    if (p == nullptr) return null;
    if (p.address != _addr) {
      _addr = p.address;
      _view = p.asTypedList(size);
    }
    return _view;
  }

  /// Where the frame last returned by [take] is (for the mixer), or null.
  Pointer<Uint8>? pointer([int slot = 0]) {
    final p = slot == 0 ? _ptr : _ptr1;
    return p == nullptr ? null : p;
  }

  /// Completes when the reading has ended (the pipe closed and everything in it taken), or after a second.
  Future<void> untilEnded() async {
    for (var i = 0; i < 100 && state < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Stops reading and frees the buffers: nothing from [take] may be used after this.
  void close() {
    final h = _h;
    _h = nullptr;
    _view = null;
    _ptr = nullptr;
    _ptr1 = nullptr;
    if (h != nullptr) _n._srcClose(h);
  }
}

/// Frames for ffmpeg to read from [path], written by a native thread.
class NativeSink {
  NativeSink._(this._n, this._h, this.path, this.size);

  final NativeFrames _n;
  Pointer<Void> _h;
  final String path;
  final int size;
  int _addr = 0;
  Uint8List? _view;

  /// 0 waiting for ffmpeg to connect, 1 running, 2 ended.
  int get state => _h == nullptr ? 2 : _n._sinkState(_h);

  /// Frames written whole.
  int get written => _h == nullptr ? 0 : _n._sinkWritten(_h);

  Pointer<Uint8> _begun = nullptr;

  /// A buffer to fill with the next frame (then [commit]), or null if the encoder is behind: drop the frame.
  Uint8List? begin() {
    if (_h == nullptr) return null;
    final p = _n._sinkBegin(_h);
    _begun = p;
    if (p == nullptr) return null;
    if (p.address != _addr) {
      _addr = p.address;
      _view = p.asTypedList(size);
    }
    return _view;
  }

  /// Where the buffer from [begin] is (for the mixer to write into), or null.
  Pointer<Uint8>? get begunPointer => _begun == nullptr ? null : _begun;

  /// Hands the filled buffer to the writing thread.
  void commit() {
    if (_h != nullptr) _n._sinkCommit(_h);
  }

  /// Stops writing and frees the buffers.
  void close() {
    final h = _h;
    _h = nullptr;
    _view = null;
    _begun = nullptr;
    if (h != nullptr) _n._sinkClose(h);
  }
}
