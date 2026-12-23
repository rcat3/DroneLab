import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/sender/video_out.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final haveFfmpeg = Process.runSync('ffmpeg', ['-version']).exitCode == 0;

  test('a program frame becomes a 1280x360 JPEG under the limit', () async {
    final f = Uint8List(frameBytes);
    f.fillRange(0, progW * progH, 90); // grey
    for (var y = 0; y < progH; y++) {
      for (var x = 0; x < progW; x++) {
        f[y * progW + x] = (x * 7 + y * 13 + (x * y) % 251) & 0xFF; // noisy enough to be big
      }
    }
    f.fillRange(progW * progH, frameBytes, 128);
    final big = await frameToJpeg('ffmpeg', f, 1 << 30);
    expect(big, isNotNull);
    expect(big![0], 0xFF);
    expect(big[1], 0xD8);
    final small = await frameToJpeg('ffmpeg', f, 20000);
    expect(small!.length, lessThan(big.length));
  }, skip: !haveFfmpeg);

  test('no ffmpeg is a null, not a crash', () async {
    expect(await frameToJpeg('/no/such/ffmpeg', Uint8List(frameBytes), 1000), isNull);
  });
}
