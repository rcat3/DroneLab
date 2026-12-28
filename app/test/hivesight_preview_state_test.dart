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

  test('a dissolve comes in over the old picture, which stays whole under it', () {
    final d = _d(
      '{"t":0,"type":"picture","source":{"kind":"file","file":"media/a.mp4"},"transition":{"effect":"cut","s":0}},'
      '{"t":10,"type":"picture","source":{"kind":"color","rgb":1},"transition":{"effect":"dissolve","s":4}}',
    );
    final mid = previewAt(d, 11);
    expect(mid.picture!.source['kind'], 'color');
    expect(mid.picture!.alpha, closeTo(0.25, 1e-9));
    expect(mid.under!.source['file'], 'media/a.mp4');
    expect(mid.under!.alpha, 1);
    expect(mid.under!.videoAt, closeTo(11, 1e-9)); // the film keeps playing under the dissolve
    expect(mid.under!.held, isFalse);
    expect(previewAt(d, 14).under, isNull);
    expect(previewAt(d, 14).picture!.alpha, 1);
    expect(previewAt(d, 5).under, isNull);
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

  test('music fades in, crossfades into the next, holds and jumps, and stops with a fade', () {
    final d = _d(
      '{"t":0,"type":"audio","track":"music","file":"media/a.ogg","gain":0.5,"fade_s":4},'
      '{"t":6,"type":"audio","track":"music","file":"media/b.ogg","gain":1,"fade_s":2},'
      '{"t":10,"type":"audio_ctl","track":"music","paused":true},{"t":12,"type":"audio_ctl","track":"music","paused":false},'
      '{"t":14,"type":"audio_ctl","track":"music","seek":1},{"t":16,"type":"audio_stop","track":"music","fade_s":2}',
    );
    expect(previewAt(d, 2).sounds.single.volume, closeTo(0.25, 1e-9));
    expect(previewAt(d, 2).sounds.single.at, closeTo(2, 1e-9));
    final x = previewAt(d, 7).sounds; // a on its way out, b coming in
    expect(x.map((s) => s.file), ['media/a.ogg', 'media/b.ogg']);
    expect(x[0].volume, closeTo(0.25, 1e-9));
    expect(x[1].volume, closeTo(0.5, 1e-9));
    expect(previewAt(d, 9).sounds.single.file, 'media/b.ogg');
    expect(previewAt(d, 11).sounds.single.held, isTrue);
    expect(previewAt(d, 11).sounds.single.at, closeTo(4, 1e-9));
    expect(previewAt(d, 13).sounds.single.at, closeTo(5, 1e-9));
    expect(previewAt(d, 15).sounds.single.at, closeTo(2, 1e-9));
    expect(previewAt(d, 17).sounds.single.volume, closeTo(0.5, 1e-9));
    expect(previewAt(d, 19).sounds, isEmpty);
  });

  test('the recording\'s mix sets the loudness', () {
    final d = _d(
      '{"t":0,"type":"audio","track":"voice","file":"media/v.ogg"},{"t":0,"type":"set","path":"mix.voice_vol","value":0.5}',
    );
    expect(previewAt(d, 1).sounds.single.volume, closeTo(0.5, 1e-9));
  });

  test('toy channels keep their levels until a stop', () {
    final d = _d(
      '{"t":1,"type":"toys","v":"QQEEZAAAAA=="},{"t":2,"type":"toys","v":"QQIJZAAAAA=="},{"t":3,"type":"toys","v":"QA=="}',
    );
    expect(previewAt(d, 0.5).toyLevels, [0, 0, 0, 0, 0, 0]);
    expect(previewAt(d, 2.5).toyLevels, [4, 9, 0, 0, 0, 0]);
    expect(previewAt(d, 3.5).toyLevels, [0, 0, 0, 0, 0, 0]);
  });

  test('the picture going out under a dissolve keeps the framing it had', () {
    final d = _d(
      '{"t":0,"type":"picture","source":{"kind":"image","file":"media/a.png"}},'
      '{"t":0,"type":"set","path":"image.zoom","value":1.0},'
      '{"t":0.05,"type":"ramp","path":"image.zoom","to":1.2,"s":10},'
      '{"t":0,"type":"set","path":"image.x","value":0.0},'
      '{"t":0.05,"type":"ramp","path":"image.x","to":0.4,"s":10},'
      '{"t":10,"type":"picture","source":{"kind":"image","file":"media/b.png"},"transition":{"effect":"dissolve","s":2}},'
      '{"t":10,"type":"set","path":"image.zoom","value":1.0},'
      '{"t":10,"type":"set","path":"image.x","value":0.0}',
    );
    final mid = previewAt(d, 10.5);
    // already the next picture's framing in the settings...
    expect(mid.number('image.zoom'), 1.0);
    // ...but the one going out is as it was when it started to go
    expect(mid.under, isNotNull);
    expect(mid.under!.look!['zoom'], closeTo(1.2, 0.01));
    expect(mid.under!.look!['x'], closeTo(0.4, 0.01));
    expect(mid.picture!.look, isNull);
    // a fade out through black keeps it too
    final f = _d(
      '{"t":0,"type":"picture","source":{"kind":"image","file":"media/a.png"}},'
      '{"t":0,"type":"set","path":"image.zoom","value":1.5},'
      '{"t":4,"type":"picture","source":{"kind":"image","file":"media/b.png"},"transition":{"effect":"fade","s":2}},'
      '{"t":4,"type":"set","path":"image.zoom","value":1.0}',
    );
    expect(previewAt(f, 4.4).picture!.look!['zoom'], 1.5);
  });

  test('the voice is heard where it is panned to, and only one plays at a time', () {
    final d = _d(
      '{"t":0,"type":"set","path":"mix.voice_pan","value":1},'
      '{"t":0,"type":"audio","track":"voice","file":"media/a.wav","gain":0.5},'
      '{"t":0,"type":"audio","track":"music","file":"media/m.wav","gain":0.5},'
      '{"t":5,"type":"audio","track":"voice","file":"media/b.wav","gain":0.5}',
    );
    final voice = previewAt(d, 1).sounds.firstWhere((s) => s.track == 'voice');
    expect(voice.ears.$1, closeTo(0, 1e-9));
    expect(voice.ears.$2, closeTo(0.5 * 0.9 * 1.41421356, 1e-6));
    final music = previewAt(d, 1).sounds.firstWhere((s) => s.track == 'music');
    expect(music.ears, (music.volume, music.volume));
    expect(previewAt(d, 6).sounds.where((s) => s.track == 'voice').map((s) => s.file), ['media/b.wav']);
  });
}
