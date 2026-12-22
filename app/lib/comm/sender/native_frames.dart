/// Whole video frames between the sender and its ffmpeg children, moved by a thread of native/dl_frames.c (in
/// libdronelab_fx) instead of by Dart's pipes: those hand over about 32 KB at a time through the isolate's event
/// loop, which at a 360 session's 11 MB frames, 30 a second, is more than a thread can do (28 frames a second read,
/// 40 written, measured on the Windows laptop). Here ffmpeg is given the path of a pipe this makes (a named pipe on
/// Windows, a FIFO elsewhere, for the tests) in place of `pipe:0` / `pipe:1`.
///
/// Without the library (anywhere it isn't built) [NativeFrames.instance] is null and the sources use Dart's pipes.
library;

import 'dart:async';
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
typedef _PostC = Int32 Function(Pointer<Void>, Pointer<Uint8>);
typedef _Post = int Function(Pointer<Void>, Pointer<Uint8>);
typedef _UdpOpenC = Pointer<Void> Function(Int32);
typedef _UdpOpen = Pointer<Void> Function(int);
typedef _UdpSendC = Int32 Function(Pointer<Void>, Uint32, Int32, Pointer<Uint8>, Int32);
typedef _UdpSend = int Function(Pointer<Void>, int, int, Pointer<Uint8>, int);
typedef _UdpCountsC = Void Function(Pointer<Void>, Pointer<Int64>);
typedef _UdpCounts = void Function(Pointer<Void>, Pointer<Int64>);
typedef _AdoptC = Int32 Function(Int32);
typedef _Adopt = int Function(int);
typedef _Void = void Function(Pointer<Void>);

class NativeFrames {
  NativeFrames._(DynamicLibrary l)
      : _openSrc = l.lookupFunction<_OpenSrcC, _OpenSrc>('dl_src_open'),
        _srcGen = l.lookupFunction<_I64C, _I64>('dl_src_generation'),
        _srcState = l.lookupFunction<_I32C, _I32>('dl_src_state'),
        _srcTake = l.lookupFunction<_TakeC, _Take>('dl_src_take'),
        _srcStop = l.lookupFunction<_VoidC, _Void>('dl_src_stop'),
        _srcFree = l.lookupFunction<_VoidC, _Void>('dl_src_free'),
        _openSink = l.lookupFunction<_OpenSinkC, _OpenSink>('dl_sink_open'),
        _sinkBegin = l.lookupFunction<_PtrC, _Ptr>('dl_sink_begin'),
        _sinkCommit = l.lookupFunction<_VoidC, _Void>('dl_sink_commit'),
        _sinkIdle = l.lookupFunction<_I32C, _I32>('dl_sink_idle'),
        _sinkPost = l.lookupFunction<_PostC, _Post>('dl_sink_post'),
        _sinkRepeat = l.lookupFunction<_I32C, _I32>('dl_sink_repeat'),
        _sinkState = l.lookupFunction<_I32C, _I32>('dl_sink_state'),
        _sinkWritten = l.lookupFunction<_I64C, _I64>('dl_sink_written'),
        _sinkClose = l.lookupFunction<_VoidC, _Void>('dl_sink_close'),
        _udpOpen = l.lookupFunction<_UdpOpenC, _UdpOpen>('dl_udp_open'),
        _udpSend = l.lookupFunction<_UdpSendC, _UdpSend>('dl_udp_send', isLeaf: true),
        _udpCounts = l.lookupFunction<_UdpCountsC, _UdpCounts>('dl_udp_counts'),
        _udpBuf = l.lookupFunction<_I32C, _I32>('dl_udp_sndbuf'),
        _udpClose = l.lookupFunction<_VoidC, _Void>('dl_udp_close'),
        _adopt = l.lookupFunction<_AdoptC, _Adopt>('dl_adopt_child');

  final _OpenSrc _openSrc;
  final _I64 _srcGen, _sinkWritten;
  final _I32 _srcState, _sinkState, _sinkIdle, _sinkRepeat;
  final _Post _sinkPost;
  final _Take _srcTake;
  final _Void _srcStop, _srcFree, _sinkCommit, _sinkClose;
  final _OpenSink _openSink;
  final _Ptr _sinkBegin;
  final _UdpOpen _udpOpen;
  final _UdpSend _udpSend;
  final _UdpCounts _udpCounts;
  final _I32 _udpBuf;
  final _Void _udpClose;
  final _Adopt _adopt;

  /// Has the process [pid] (an ffmpeg this started) end with this app, even if the app is killed (Windows: a job
  /// object; elsewhere nothing). False where that isn't done.
  bool adopt(int pid) => _adopt(pid) == 1;

  /// Has an ffmpeg this app started end with the app, however the app ends. Windows: a job object (the library).
  /// Linux: a small detached shell that waits for the app (or the child) to be gone and then kills the child, since
  /// a killed app leaves its children running. Elsewhere nothing.
  static void adoptChild(int child) {
    if (Platform.isWindows) {
      instance?.adopt(child);
    } else if (Platform.isLinux) {
      try {
        Process.start(
          '/bin/sh',
          ['-c', r'while kill -0 "$1" 2>/dev/null && kill -0 "$2" 2>/dev/null; do sleep 1; done; kill "$2" 2>/dev/null', 'sh', '$pid', '$child'],
          mode: ProcessStartMode.detached,
        ).then((_) {}, onError: (_) {});
      } catch (_) {}
    }
  }

  /// A UDP sender (IPv4) whose sends are made by a thread of the library, or null.
  NativeUdp? openUdp(int sendBuffer) {
    final h = _udpOpen(sendBuffer);
    return h == nullptr ? null : NativeUdp._(this, h);
  }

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
  final List<Pointer<Uint8>> _ptrs = [nullptr, nullptr, nullptr];

  /// Frames completed so far.
  int get generation => _h == nullptr ? 0 : _n._srcGen(_h);

  /// 0 waiting for ffmpeg to connect, 1 running, 2 ended.
  int get state => _h == nullptr ? 2 : _n._srcState(_h);

  /// The newest complete frame (null before the first), kept from being overwritten until the next [take] of this
  /// [slot] (0: the program's clock, 1: the preview). The view is of native memory: don't keep it.
  Uint8List? take([int slot = 0]) {
    if (_h == nullptr) return null;
    final p = _n._srcTake(_h, slot);
    _ptrs[slot] = p;
    if (p == nullptr) return null;
    if (p.address != _addr) {
      _addr = p.address;
      _view = p.asTypedList(size);
    }
    return _view;
  }

  /// The newest complete frame's address, held for [slot] (2: a sink writing from it) until it takes another, or null
  /// before the first. Nothing is copied.
  Pointer<Uint8>? hold(int slot) {
    if (_h == nullptr) return null;
    final p = _n._srcTake(_h, slot);
    _ptrs[slot] = p;
    return p == nullptr ? null : p;
  }

  /// Where the frame last returned by [take] for [slot] is (for the mixer), or null.
  Pointer<Uint8>? pointer([int slot = 0]) {
    final p = _ptrs[slot];
    return p == nullptr ? null : p;
  }

  /// Completes when the reading has ended (the pipe closed and everything in it taken), or after a second.
  Future<void> untilEnded() async {
    for (var i = 0; i < 100 && state < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Stops reading. The buffers are freed a little later, not now: a sink may still be writing a frame from one (it
  /// was posted from where it is), and a view from [take] stays good for that while.
  void close() {
    final h = _h;
    if (h == nullptr) return;
    _h = nullptr;
    _view = null;
    for (var i = 0; i < _ptrs.length; i++) {
      _ptrs[i] = nullptr;
    }
    _n._srcStop(h);
    Timer(const Duration(seconds: 2), () => _n._srcFree(h));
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

  /// Nothing is being filled, waiting or written: a frame can be posted or repeated.
  bool get idle => _h != nullptr && _n._sinkIdle(_h) == 1;

  /// Writes the frame at [frame] from where it is, without a copy (it must stay as it is until the sink is idle
  /// again: a source's `hold` does). False if the sink is busy.
  bool post(Pointer<Uint8> frame) => _h != nullptr && _n._sinkPost(_h, frame) == 1;

  /// Writes the frame committed last once more, without a copy. False if busy or there is none.
  bool repeat() => _h != nullptr && _n._sinkRepeat(_h) == 1;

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

/// UDP packets sent by a native thread: [send] copies a packet into a queue and returns at once.
class NativeUdp {
  NativeUdp._(this._n, this._h) : _buf = malloc<Uint8>(2048), _counts = malloc<Int64>(4) {
    _view = _buf.asTypedList(2048);
  }

  final NativeFrames _n;
  Pointer<Void> _h;
  final Pointer<Uint8> _buf;
  final Pointer<Int64> _counts;
  late final Uint8List _view;

  /// Queues [packet] for [host] (an IPv4 address) and [port]; false if it was dropped (the queue is full).
  bool send(InternetAddress host, int port, Uint8List packet) {
    if (_h == nullptr || packet.length > 2048) return false;
    _view.setRange(0, packet.length, packet);
    final raw = host.rawAddress;
    if (raw.length != 4) return false;
    final ip = ByteData.sublistView(raw).getUint32(0, Endian.little);
    return _n._udpSend(_h, ip, port, _buf, packet.length) == 1;
  }

  /// Sent, dropped (queue full), refused by the system, and waiting.
  ({int sent, int dropped, int failed, int waiting}) get counts {
    if (_h == nullptr) return (sent: 0, dropped: 0, failed: 0, waiting: 0);
    _n._udpCounts(_h, _counts);
    return (sent: _counts[0], dropped: _counts[1], failed: _counts[2], waiting: _counts[3]);
  }

  /// The send buffer the system gave, in bytes.
  int get sendBuffer => _h == nullptr ? 0 : _n._udpBuf(_h);

  void close() {
    final h = _h;
    _h = nullptr;
    if (h != nullptr) _n._udpClose(h);
    malloc.free(_buf);
    malloc.free(_counts);
  }
}
