/// What a HiveSight Vessel hears, played here too: the stereo 24 kHz sound it sends back to the Guide, through
/// native/audio_out.c's second output. On a computer only (Linux and Windows).
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'native_lib.dart';

class MonitorOut {
  static bool get supported => Platform.isLinux || Platform.isWindows;

  static const rate = 24000;
  static const _most = 9600; // bytes: 100 ms

  late final DynamicLibrary _lib = DynamicLibrary.open(nativeLibraryPath('dronelab_audio'));
  late final _start = _lib.lookupFunction<Int32 Function(Int32), int Function(int)>('dl_monitor_start');
  late final _write = _lib
      .lookupFunction<Void Function(Pointer<Int16>, Int32), void Function(Pointer<Int16>, int)>('dl_monitor_write');
  late final _stop = _lib.lookupFunction<Void Function(), void Function()>('dl_monitor_stop');
  late final Pointer<Uint8> _buffer = malloc<Uint8>(_most);
  bool _on = false;

  /// Play a chunk of interleaved 16-bit little-endian stereo, opening the output first if it's shut.
  void feed(Uint8List pcm) {
    if (!supported || pcm.length < 4 || pcm.length > _most) return;
    if (!_on) _on = _start(rate) == 0;
    if (!_on) return;
    _buffer.asTypedList(pcm.length).setAll(0, pcm);
    _write(_buffer.cast<Int16>(), pcm.length ~/ 4);
  }

  void stop() {
    if (!_on) return;
    _on = false;
    _stop();
  }
}
