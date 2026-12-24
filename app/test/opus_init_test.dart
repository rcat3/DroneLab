import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:dronelab/comm/audio_out.dart';
import 'package:opus_codec_dart/opus_dart.dart';
void main() {
  test('Opus starts (twice is fine) and round-trips a frame', () async {
    await loadOpus();
    await loadOpus();
    final e = SimpleOpusEncoder(sampleRate: 16000, channels: 1, application: Application.voip);
    final d = SimpleOpusDecoder(sampleRate: 16000, channels: 1);
    final pkt = e.encode(input: Int16List(320));
    expect(pkt, isNotEmpty);
    expect(d.decode(input: pkt).length, 320);
  });

  test('The voice decoder makes up lost audio, with and without error correction', () async {
    await loadOpus();
    final e = SimpleOpusEncoder(sampleRate: outputRate, channels: 1, application: Application.voip);
    final pkt = e.encode(input: Int16List(outputRate ~/ 50));
    final d = OpusVoiceDecoder();
    d.decode(pkt);
    expect(d.decode(null, lossMs: 20), isNotEmpty);
    expect(d.decode(null, lossMs: 960), isNotEmpty);
    expect(d.decode(pkt, fec: true, lossMs: 40), isNotEmpty);
    expect(d.decode(pkt, fec: true, lossMs: 960), isNotEmpty);
  });

  test('Decoded level matches what was encoded (no gain change)', () async {
    await loadOpus();
    final e = SimpleOpusEncoder(sampleRate: outputRate, channels: 1, application: Application.voip);
    final d = OpusVoiceDecoder();
    final n = outputRate ~/ 50;
    var peak = 0;
    for (var f = 0; f < 30; f++) {
      final pcm = Int16List(n);
      for (var i = 0; i < n; i++) {
        pcm[i] = (10000 * math.sin(2 * math.pi * 440 * (f * n + i) / outputRate)).round();
      }
      final out = d.decode(e.encode(input: pcm));
      if (f > 10) for (final v in out) { if (v.abs() > peak) peak = v.abs(); }
    }
    expect(peak, inInclusiveRange(8500, 11500));
  });
}
