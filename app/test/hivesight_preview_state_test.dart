import 'package:dronelab/comm/hivesight_preview_state.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

TimelineDoc _d(String events, [String start = '{}']) => TimelineDoc.parse('{"start":$start,"events":[$events]}');

void main() {
  test('start state, set and ramp', () {
    final d = _d(
      '{"t":1,"type":"ramp","path":"spiral.amount","to":0.8,"s":4},{"t":6,"type":"set","path":"spiral.amount","value":0.1}',
      '{"spiral":{"amount":0.2}}',
    );
    expect(previewAt(d, 0).number('spiral.amount'), 0.2);
    expect(previewAt(d, 3).number('spiral.amount'), closeTo(0.5, 1e-9));
    expect(previewAt(d, 5).number('spiral.amount'), closeTo(0.8, 1e-9));
    expect(previewAt(d, 7).number('spiral.amount'), 0.1);
  });

  test('a ramp interrupted by another starts from where it was', () {
    final d = _d(
      '{"t":0,"type":"ramp","path":"spiral.amount","to":1,"s":10},{"t":5,"type":"ramp","path":"spiral.amount","to":0,"s":5}',
    );
    expect(previewAt(d, 5).number('spiral.amount'), closeTo(0.5, 1e-9));
    expect(previewAt(d, 7.5).number('spiral.amount'), closeTo(0.25, 1e-9));
  });

  test('words fade in, are appended to, and fade out when cleared', () {
    final d = _d(
      '{"t":1,"type":"words","layer":0,"text":"Hi","fade":2},{"t":4,"type":"words_append","layer":0,"text":"there"},'
      '{"t":6,"type":"words_clear","fade":2}',
    );
    expect(previewAt(d, 0).words, isEmpty);
    expect(previewAt(d, 2).words.single.alpha, closeTo(0.5, 1e-9));
    expect(previewAt(d, 5).words.single.text, 'Hi\nthere');
    expect(previewAt(d, 7).words.single.alpha, closeTo(0.5, 1e-9));
    expect(previewAt(d, 8.5).words, isEmpty);
  });

  test('a picture change goes out through black and in', () {
    final d = _d(
      '{"t":0,"type":"picture","source":{"kind":"color","rgb":1},"transition":{"effect":"cut","s":0}},'
      '{"t":10,"type":"picture","source":{"kind":"black"},"transition":{"effect":"fade","s":4}}',
    );
    expect(previewAt(d, 5).picture!.source['kind'], 'color');
    expect(previewAt(d, 11).picture!.alpha, closeTo(0.5, 1e-9));
    expect(previewAt(d, 11).picture!.source['kind'], 'color');
    expect(previewAt(d, 13).picture!.source['kind'], 'black');
    expect(previewAt(d, 13).picture!.alpha, closeTo(0.5, 1e-9));
  });

  test('video position follows pause and seek', () {
    final d = _d(
      '{"t":0,"type":"picture","source":{"kind":"file","file":"media/a.mp4"},"transition":{"effect":"cut","s":0}},'
      '{"t":3,"type":"video","paused":true},{"t":6,"type":"video","paused":false},{"t":8,"type":"video","seek":1}',
    );
    expect(previewAt(d, 2).picture!.videoAt, closeTo(2, 1e-9));
    expect(previewAt(d, 5).picture!.videoAt, closeTo(3, 1e-9));
    expect(previewAt(d, 7).picture!.videoAt, closeTo(4, 1e-9));
    expect(previewAt(d, 10).picture!.videoAt, closeTo(3, 1e-9));
  });

  test('sound, toys and the end', () {
    final d = _d(
      '{"t":1,"type":"audio","track":"music","file":"media/m.ogg"},{"t":2,"type":"toys","v":"QA=="},'
      '{"t":3,"type":"audio_stop","track":"music"},{"t":4,"type":"end"}',
    );
    final s = previewAt(d, 2.5);
    expect([s.music, s.toys, s.ended], ['media/m.ogg', true, false]);
    final e = previewAt(d, 5);
    expect([e.music, e.ended], [null, true]);
  });
}
