import 'package:dronelab/ui/guide/timeline_source.dart';
import 'package:dronelab/ui/guide/timeline_util.dart';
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
}
