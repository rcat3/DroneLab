import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dronelab/comm/hivesight_synth.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

TimelineDoc _d(String events, [String start = '{}']) => TimelineDoc.parse('{"start":$start,"events":[$events]}');

/// The 16-bit samples of a WAV this makes (after its 44-byte header).
Int16List _samples(Uint8List wav) => Int16List.sublistView(wav, 44);

/// How many times the channel (0 left, 1 right) crosses zero going up between seconds [a] and [b].
int _crossings(Int16List s, int channel, double a, double b) {
  var n = 0;
  for (var i = (a * synthRate).round() + 1; i < (b * synthRate).round(); i++) {
    if (s[(i - 1) * 2 + channel] < 0 && s[i * 2 + channel] >= 0) n++;
  }
  return n;
}

void main() {
  test('a WAV has a header a player reads, and the length it was asked for', () {
    final wav = wavOf(Int16List(synthRate * 2), synthRate); // a second
    expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
    expect(String.fromCharCodes(wav.sublist(8, 16)), 'WAVEfmt ');
    final b = ByteData.sublistView(wav);
    expect(b.getUint16(22, Endian.little), 2); // stereo
    expect(b.getUint32(24, Endian.little), synthRate);
    expect(b.getUint32(40, Endian.little), synthRate * 4);
    expect(wav.length, 44 + synthRate * 4);
  });

  group('binaural beats', () {
    const events =
        '{"t":2,"type":"set","path":"beats.carrier_hz","value":200},{"t":2,"type":"set","path":"beats.beat_hz","value":10},'
        '{"t":2,"type":"set","path":"mix.beats_vol","value":0.5},{"t":2,"type":"set","path":"beats.on","value":true},'
        '{"t":6,"type":"set","path":"beats.on","value":false}';

    test('are found, and are silent before and after, with the right ear a beat above the left', () {
      final doc = _d(events);
      expect(hasBeats(doc), isTrue);
      expect(hasBeats(_d('{"t":1,"type":"set","path":"spiral.amount","value":1}')), isFalse);
      final s = _samples(renderBeats(beatPoints(doc, 8), 8));
      double peak(double a, double b, int ch) {
        var m = 0;
        for (var i = (a * synthRate).round(); i < (b * synthRate).round(); i++) {
          m = math.max(m, s[i * 2 + ch].abs());
        }
        return m / 32767;
      }

      expect(peak(0, 1.5, 0), 0);
      expect(peak(6.5, 8, 1), 0);
      expect(peak(3, 5, 0), closeTo(0.4, 0.03)); // half of full, at the 0.8 the synth keeps
      // one second in the middle: 200 Hz in the left ear, 210 in the right
      expect(_crossings(s, 0, 3, 4), closeTo(200, 3));
      expect(_crossings(s, 1, 3, 4), closeTo(210, 3));
    });

    test('a beat that glides is heard gliding, and a volume that ramps is heard ramping', () {
      final doc = _d(
        '{"t":0,"type":"set","path":"beats.on","value":true},{"t":0,"type":"set","path":"beats.beat_hz","value":4},'
        '{"t":0,"type":"set","path":"mix.beats_vol","value":0},{"t":0,"type":"ramp","path":"mix.beats_vol","to":0.6,"s":4},'
        '{"t":0,"type":"ramp","path":"beats.beat_hz","to":20,"s":8}',
      );
      final s = _samples(renderBeats(beatPoints(doc, 8), 8));
      double peak(double a, double b) {
        var m = 0;
        for (var i = (a * synthRate).round(); i < (b * synthRate).round(); i++) {
          m = math.max(m, s[i * 2].abs());
        }
        return m / 32767;
      }

      expect(peak(0.0, 0.3), lessThan(0.1));
      expect(peak(2.0, 2.3), greaterThan(0.15));
      expect(peak(5, 5.3), closeTo(0.48, 0.03)); // the ramp done: 0.6 of full, at 0.8
      // the right ear is further from the left as the beat widens
      expect(
        _crossings(s, 1, 6, 7) - _crossings(s, 0, 6, 7),
        greaterThan(_crossings(s, 1, 0.5, 1.5) - _crossings(s, 0, 0.5, 1.5)),
      );
    });

    test('noise with a beat in it makes sound in both ears, and the ears differ', () {
      final doc = _d(
        '{"t":0,"type":"set","path":"beats.on","value":true},{"t":0,"type":"set","path":"beats.source","value":"pink"},'
        '{"t":0,"type":"set","path":"beats.beat_hz","value":6}',
      );
      final s = _samples(renderBeats(beatPoints(doc, 2), 2));
      var l = 0, r = 0, differ = 0;
      for (var i = synthRate; i < synthRate * 2; i++) {
        l = math.max(l, s[i * 2].abs());
        r = math.max(r, s[i * 2 + 1].abs());
        if (s[i * 2] != s[i * 2 + 1]) differ++;
      }
      expect(l, greaterThan(1000));
      expect(r, greaterThan(1000));
      expect(differ, greaterThan(synthRate ~/ 2));
    });
  });

  group('typing sounds', () {
    test('are made for words that type themselves out with a sound, one for each letter but not the spaces', () {
      final doc = _d(
        '{"t":1,"type":"words","layer":0,"text":"Hi you","typing":true,"type_speed":10,"type_sound":"blip"},'
        '{"t":9,"type":"words","layer":1,"text":"quiet","typing":true,"type_sound":"off"},'
        '{"t":9,"type":"words","layer":2,"text":"no typing","type_sound":"click"}',
      );
      final bursts = typeBursts(doc);
      expect(bursts.length, 1);
      expect(bursts.single.speed, 10);
      final s = _samples(renderTyping(bursts, 4));
      bool soundAround(double t) {
        for (var i = (t * synthRate).round(); i < ((t + 0.03) * synthRate).round(); i++) {
          if (s[i * 2] != 0) return true;
        }
        return false;
      }

      expect(soundAround(0.5), isFalse); // before it starts
      expect(soundAround(1.0), isTrue); // the H
      expect(soundAround(1.1), isTrue); // the i
      expect(soundAround(1.2), isFalse); // the space
      expect(soundAround(1.3), isTrue); // the y
      expect(soundAround(3.5), isFalse); // all typed
    });

    test('every kind of typing sound makes a sound, and fast typing is held to 25 a second', () {
      for (final kind in typeSounds) {
        final s = _samples(renderTyping([TypeBurst(0, 'a', 25, kind, 1)], 1));
        expect(s.any((v) => v.abs() > 500), isTrue, reason: kind);
      }
      final fast = _samples(renderTyping([TypeBurst(0, 'x' * 100, 100, 'tick', 1)], 1.5));
      // 10 ms at a time: how many times it goes from quiet to a click
      var starts = 0;
      var quiet = true;
      const window = synthRate ~/ 100;
      for (var w = 0; w < 100; w++) {
        var m = 0;
        for (var i = w * window; i < (w + 1) * window; i++) {
          m = math.max(m, fast[i * 2].abs());
        }
        if (m > 2000 && quiet) starts++;
        quiet = m <= 2000;
      }
      expect(starts, inInclusiveRange(20, 26)); // 100 letters a second would be 100 clicks; held to 25 a second
    });
  });
}
