import 'dart:convert';

import 'package:dronelab/comm/hivesight_recording_writer.dart' show recordingFeatures;
import 'package:dronelab/comm/hivesight_toy_cue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dronelab/comm/hivesight_clips.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';

TimelineDoc _doc() => TimelineDoc.parse(
  '{"format":1,"start":{"spiral":{"amount":0.1}},"events":['
  '{"t":0,"type":"set","path":"fx.fade","value":1},'
  '{"t":2,"type":"ramp","path":"spiral.amount","to":0.8,"s":4},'
  '{"t":5,"type":"words","layer":0,"text":"Hi"},'
  '{"t":9,"type":"picture","source":{"kind":"file","file":"media/a.mp4"},"transition":{"effect":"cut","s":0}},'
  '{"t":10,"type":"end"}]}',
);

void main() {
  test('round trip and length', () {
    final d = _doc();
    expect(d.length, 10);
    expect(TimelineDoc.parse(d.toText()).events.length, 5);
  });

  test('on_end: stop is the default and is not written; loop is kept through the text and the clips', () {
    final d = _doc();
    expect(d.onEnd, 'stop');
    expect(d.toText().contains('on_end'), isFalse);
    d.onEnd = 'loop';
    final back = TimelineDoc.parse(d.toText());
    expect(back.onEnd, 'loop');
    // the editor works on clips: loop must come out the other side, and survive an undo snapshot
    final clips = ClipDoc.fromTimeline(back);
    expect(clips.onEnd, 'loop');
    expect(ClipDoc.parse(clips.toText()).onEnd, 'loop');
    expect(clips.toTimeline().onEnd, 'loop');
    expect(TimelineDoc.parse(clips.toTimeline().toText()).onEnd, 'loop');
    // anything else is a stop
    expect(TimelineDoc.parse('{"events":[],"on_end":"bounce"}').onEnd, 'stop');
  });

  test('add keeps time order, after equal times', () {
    final d = _doc();
    expect(d.add({'t': 5, 'type': 'words_clear'}), 3);
    expect(d.add({'t': 0, 'type': 'set', 'path': 'fx.fade', 'value': 0}), 1);
    expect(d.problems({'media/a.mp4'}), isEmpty);
  });

  test('move re-sorts and clamps at 0', () {
    final d = _doc();
    expect(d.move(2, 1), 1);
    expect(d.events[1]['type'], 'words');
    d.move(1, -3);
    expect(d.events[0]['t'], 0);
  });

  test('trim drops later cues, shortens ramps, ends there', () {
    final d = _doc()..trim(4);
    expect(d.events.map((e) => e['type']), ['set', 'ramp', 'end']);
    expect(d.events[1]['s'], 2);
    expect(d.length, 4);
  });

  test('cut closes the gap', () {
    final d = _doc()..cut(3, 6);
    expect(d.events.map((e) => e['type']), ['set', 'ramp', 'picture', 'end']);
    expect(d.events[2]['t'], 6);
    expect(d.events[3]['t'], 7);
  });

  test('shiftFrom', () {
    final d = _doc()..shiftFrom(5, 2);
    expect(d.events[2]['t'], 7);
    expect(d.events[1]['t'], 2);
  });

  test('problems and media used', () {
    final d = _doc();
    expect(d.mediaUsed, {'media/a.mp4'});
    expect(d.problems({}), ['Cue 4: media/a.mp4 isn\'t in the recording']);
    d.events[0]['path'] = 'voice.mute';
    expect(d.problems({'media/a.mp4'}).single, contains("can't be set"));
  });

  group('E-stim cues', () {
    String b64(List<int> b) => base64Encode(b);
    Map<String, dynamic> cue(List<int> b) => {'t': 1, 'type': 'toys', 'v': b64(b)};

    test('a set and a stop are E-stim, with a feature of their own apart from Vibe toys', () {
      expect(isEstimCue(cue([0x51, 30, 20, 118, 128])), true);
      expect(isEstimCue(cue([0x50])), true);
      expect(isEstimCue(cue([0x41, 3, 8, 8, 100, 0, 0, 0])), false);
      expect(isEstimCue({'type': 'words', 'v': 'x'}), false);
      expect(recordingFeatures({'events': [cue([0x51, 30, 20, 118, 128])]}), {'estim'});
      expect(recordingFeatures({'events': [cue([0x41, 3, 8, 8, 100, 0, 0, 0]), cue([0x50])]}), {'toys', 'estim'});
    });

    test('a badly formed one is a problem', () {
      TimelineDoc doc(List<int> b) => TimelineDoc.parse(jsonEncode({'format': 1, 'start': {}, 'events': [cue(b)]}));
      expect(doc([0x51, 30, 20, 118, 128]).problems({}), isEmpty);
      expect(doc([0x50]).problems({}), isEmpty);
      expect(doc([0x51, 101, 0, 0, 128]).problems({}).single, contains('E-stim'));
      expect(doc([0x51, 30]).problems({}).single, contains('E-stim'));
      expect(doc([0x50, 1]).problems({}).single, contains('E-stim'));
    });

    test('the cue list says what one does, and the clip model keeps it as it is', () {
      expect(ToyCue.parse(b64([0x51, 30, 20, 118, 128])).summary, 'E-stim: A 30%, B 20%');
      expect(ToyCue.parse(b64([0x50])).summary, 'E-stim stops');
      final d = TimelineDoc.parse(jsonEncode({'format': 1, 'start': {}, 'events': [cue([0x51, 30, 20, 118, 128]), {'t': 4, 'type': 'end'}]}));
      final back = ClipDoc.fromTimeline(d).toTimeline();
      expect(back.events.where((e) => e['type'] == 'toys').single['v'], b64([0x51, 30, 20, 118, 128]));
    });
  });
}
