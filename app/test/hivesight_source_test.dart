import 'package:dronelab/comm/hivesight_media_probe.dart';
import 'package:dronelab/ui/guide/eye_box.dart';
import 'package:dronelab/ui/guide/timeline_source.dart';
import 'package:dronelab/ui/guide/timeline_util.dart';

import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the source monitor seeks within the file, marks a part, and a picture has no clock', () {
    final m = SourceMonitor();
    var told = 0;
    m.addListener(() => told++);
    m.show('media/a.mp4', 'video', 10);
    expect(m.active, isTrue);
    expect(m.hasClock, isTrue);
    m.seek(25);
    expect(m.t, 10); // not past the end
    m.seek(-3);
    expect(m.t, 0);
    m.seek(2);
    m.markHere(start: true);
    m.seek(7.5);
    m.markHere(start: false);
    expect(m.part.from, 2);
    expect(m.part.length, 5.5);
    expect(sourceTimes(m), contains('in 0:02.0'));
    // an out mark can't be at or before the in mark, and the other way round
    m.seek(1);
    m.markHere(start: false);
    expect(m.markOut, 1);
    expect(m.markIn, isNull);
    m.clearMarks();
    expect(m.part.from, 0);
    expect(m.part.length, 10);
    expect(told, greaterThan(3));
    m.show('media/b.png', 'image', null);
    expect(m.hasClock, isFalse);
    m.play(); // nothing to play
    expect(m.playing, isFalse);
    m.close();
    expect(m.active, isFalse);
    m.dispose();
  });

  test('a length that turns up later is taken, and playing stops at the end', () async {
    final m = SourceMonitor();
    m.show('media/a.ogg', 'sound', null);
    expect(m.hasClock, isFalse);
    m.setDuration(0.2);
    expect(m.hasClock, isTrue);
    m.play();
    expect(m.playing, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(m.playing, isFalse);
    expect(m.t, 0.2);
    m.dispose();
  });

  test('times typed in are read as minutes, seconds and tenths', () {
    expect(parseClock('65.5'), 65.5);
    expect(parseClock('1:05.5'), 65.5);
    expect(parseClock(' 0:03 '), 3);
    expect(parseClock('1:02:03'), 3723);
    expect(parseClock(''), isNull);
    expect(parseClock('1:'), isNull);
    expect(parseClock('abc'), isNull);
    expect(parseClock('-4'), isNull);
    expect(parseClock('1:2:3:4'), isNull);
  });

  test('how wide one eye is, for each way a picture can be made', () {
    expect(eyeAspect('mono', 16 / 9), 16 / 9);
    expect(eyeAspect('sbs', 32 / 9), 16 / 9); // two full pictures side by side
    expect(eyeAspect('hsbs', 16 / 9), 16 / 9); // squeezed halves, stretched back
    expect(eyeAspect('tb', 16 / 18), 16 / 9);
    expect(eyeAspect('htb', 16 / 9), 16 / 9);
    expect(guessLayout(3840 / 1080), 'sbs');
    expect(guessLayout(16 / 9), 'mono');
  });

  testWidgets('one eye of a frame is cropped from the left (or top) and stretched to fill', (t) async {
    Future<(Size, Size)> sizes(String layout, double aspect) async {
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 400,
              height: 300,
              child: Center(
                child: EyeBox(
                  layout: layout,
                  aspect: aspect,
                  child: const SizedBox.expand(key: Key('frame')),
                ),
              ),
            ),
          ),
        ),
      );
      return (t.getSize(find.byType(EyeBox)), t.getSize(find.byKey(const Key('frame'))));
    }

    // mono: the frame as it is
    expect(await sizes('mono', 2), (const Size(400, 200), const Size(400, 200)));
    // side by side, two 2:1 pictures in a 4:1 frame: an eye is 400x200, and the frame behind it is twice as wide
    expect(await sizes('sbs', 4), (const Size(400, 200), const Size(800, 200)));
    // half side by side: a 2:1 frame of two squeezed halves: the eye is 2:1, the frame twice its width
    expect(await sizes('hsbs', 2), (const Size(400, 200), const Size(800, 200)));
    // top and bottom: a square frame holds two 2:1 pictures, one above the other; the frame behind an eye is twice as high
    expect(await sizes('tb', 1), (const Size(400, 200), const Size(400, 400)));
    expect(await sizes('htb', 2), (const Size(400, 200), const Size(400, 400)));
  });

  test('a waveform is drawn as loud as it really is, so hiss and silence stay flat', () {
    expect(Waveform.level(0), 0);
    expect(Waveform.level(0.001), 0); // -60 dB: hiss
    expect(Waveform.level(1), 1);
    expect(Waveform.level(0.125), closeTo(0.64, 0.01)); // -18 dB
    final hiss = Waveform(Float32List.fromList([0.001, 0.002, 0.001]), 20);
    expect(hiss.maxDb, lessThan(-50));
    expect(Waveform(Float32List.fromList([0, 0]), 20).maxDb, isNull);
  });
}
