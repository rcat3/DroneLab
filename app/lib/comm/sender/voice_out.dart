/// The Guide's voice, out to the Vessels: a microphone (or the display unit's, or a test tone) through the
/// studio chain, as L16 stereo RTP in 5 ms packets, the Linux sender's audio pipeline (hivesight_sender.py
/// audio_desc) without GStreamer.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:record/record.dart';

import 'rtp.dart';
import 'studio.dart';

/// Packets are 5 ms of audio, as the Linux sender's are.
const voiceBlock = studioRate ~/ 200;

/// A source of the Guide's voice: mono floats at 48 kHz, handed to [onSamples] as they come.
abstract class VoiceSource {
  void Function(Float32List)? onSamples;
  Future<void> start();
  Future<void> stop();
}

/// The computer's microphone, through the `record` package (WASAPI on Windows).
class MicSource extends VoiceSource {
  /// The input device's id, '' for the system's default.
  final String device;
  MicSource(this.device);

  AudioRecorder? _rec;
  StreamSubscription<Uint8List>? _sub;
  int? _odd;

  /// Why it couldn't open, or null.
  String? problem;

  @override
  Future<void> start() async {
    final rec = _rec = AudioRecorder();
    try {
      InputDevice? dev;
      if (device.isNotEmpty) {
        for (final d in await rec.listInputDevices()) {
          if (d.id == device || d.label == device) dev = d;
        }
      }
      if (!await rec.hasPermission()) {
        problem = 'The microphone is blocked for this app';
        return;
      }
      final stream = await rec.startStream(
        RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: studioRate,
          numChannels: 1,
          device: dev,
          // the Guide's own settings (gain, gate, denoise) are the chain's, not the system's
          autoGain: false,
          echoCancel: false,
          noiseSuppress: false,
        ),
      );
      _sub = stream.listen(_chunk, onError: (Object e) => problem = '$e');
    } catch (e) {
      problem = "Couldn't open the microphone: $e";
    }
  }

  void _chunk(Uint8List bytes) {
    var b = bytes;
    if (_odd != null) {
      b = Uint8List(bytes.length + 1)
        ..[0] = _odd!
        ..setRange(1, bytes.length + 1, bytes);
      _odd = null;
    }
    if (b.length.isOdd) {
      _odd = b.last;
      b = Uint8List.sublistView(b, 0, b.length - 1);
    }
    final pcm = Int16List.sublistView(b.length % 2 == 0 && b.offsetInBytes.isEven ? b : Uint8List.fromList(b));
    final x = Float32List(pcm.length);
    for (var i = 0; i < pcm.length; i++) {
      x[i] = pcm[i] / 32768.0;
    }
    onSamples?.call(x);
  }

  @override
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    final r = _rec;
    _rec = null;
    try {
      await r?.stop();
      await r?.dispose();
    } catch (_) {}
  }
}

/// A source that runs at its own pace: a timer asks [produce] for however many samples the clock says are due.
abstract class PacedSource extends VoiceSource {
  Timer? _timer;
  final Stopwatch _clock = Stopwatch();
  int _made = 0;

  Float32List produce(int n);

  @override
  Future<void> start() async {
    _clock
      ..reset()
      ..start();
    _made = 0;
    _timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
      final due = _clock.elapsedMicroseconds * studioRate ~/ 1000000 - _made;
      if (due <= 0) return;
      _made += due;
      onSamples?.call(produce(due));
    });
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _clock.stop();
  }
}

/// A steady 300 Hz tone, for checking the chain and the network.
class ToneSource extends PacedSource {
  double _phase = 0;
  @override
  Float32List produce(int n) {
    final x = Float32List(n);
    for (var i = 0; i < n; i++) {
      x[i] = 0.2 * math.sin(_phase);
      _phase += 2 * math.pi * 300 / studioRate;
    }
    _phase %= 2 * math.pi;
    return x;
  }
}

/// The display unit's microphone, which the Guide page sends over the link in bursts: held in a small buffer and
/// taken at the pace of the clock (voice_input.py UnitVoice).
class UnitSource extends PacedSource {
  static const targetMs = 60, maxMs = 250;
  Float32List _buf = Float32List(0);
  bool _playing = false;
  int underruns = 0;
  DateTime lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// [pcm]: 16-bit little-endian, 48 kHz, mono.
  void add(Uint8List pcm) {
    final n = pcm.length ~/ 2;
    final bd = ByteData.sublistView(pcm);
    final more = Float32List(_buf.length + n)..setRange(0, _buf.length, _buf);
    for (var i = 0; i < n; i++) {
      more[_buf.length + i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
    }
    _buf = more;
    if (_buf.length > studioRate * maxMs ~/ 1000) {
      _buf = Float32List.sublistView(_buf, _buf.length - studioRate * targetMs ~/ 1000);
    }
    lastAt = DateTime.now();
  }

  bool get receiving => DateTime.now().difference(lastAt) < const Duration(seconds: 1);
  int get bufferMs => _buf.length * 1000 ~/ studioRate;

  @override
  Float32List produce(int n) {
    if (!_playing && _buf.length >= studioRate * targetMs ~/ 1000) _playing = true;
    if (!_playing) return Float32List(n);
    if (_buf.length < n) {
      final out = Float32List(n)..setRange(0, _buf.length, _buf);
      _buf = Float32List(0);
      _playing = false;
      underruns++;
      return out;
    }
    final out = Float32List.fromList(Float32List.sublistView(_buf, 0, n));
    _buf = Float32List.sublistView(_buf, n);
    return out;
  }
}

/// Voice samples through the chain and out as RTP.
class VoiceOut {
  final Studio studio;
  final UdpFan fan;
  VoiceOut(this.studio, this.fan);

  final RtpL16Stream _rtp = RtpL16Stream(97);
  Float32List _pending = Float32List(0);
  VoiceSource? _source;

  /// Packets sent, for the tests and the status.
  int packets = 0;

  /// Hears each block as it goes out (stereo float, interleaved), for a recording.
  void Function(Float32List block)? onBlock;

  /// Why the source couldn't open, or null.
  String? get problem => _source is MicSource ? (_source as MicSource).problem : null;

  /// Take the voice from [source] (stopping any other), or from nothing at all.
  Future<void> use(VoiceSource? source) async {
    final old = _source;
    _source = null;
    await old?.stop();
    _pending = Float32List(0);
    if (source == null) return;
    _source = source;
    source.onSamples = push;
    await source.start();
  }

  Future<void> stop() => use(null);

  void push(Float32List x) {
    var all = x;
    if (_pending.isNotEmpty) {
      all = Float32List(_pending.length + x.length)
        ..setRange(0, _pending.length, _pending)
        ..setRange(_pending.length, _pending.length + x.length, x);
    }
    var at = 0;
    while (all.length - at >= voiceBlock) {
      _emit(Float32List.sublistView(all, at, at + voiceBlock));
      at += voiceBlock;
    }
    _pending = at == all.length ? Float32List(0) : Float32List.fromList(Float32List.sublistView(all, at));
  }

  void _emit(Float32List block) {
    final y = studio.process(block);
    final s = Int16List(y.length);
    for (var i = 0; i < y.length; i++) {
      final v = (y[i] * 32767).round();
      s[i] = v > 32767 ? 32767 : (v < -32768 ? -32768 : v);
    }
    fan.send(_rtp.packet(s));
    packets++;
    onBlock?.call(y);
  }
}
