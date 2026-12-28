import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dronelab/comm/hivesight_synth.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/comm/hivesight_clips.dart';
import 'package:dronelab/ui/guide/timeline_preview.dart' show needsSeek;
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
      expect(peak(3, 5, 0), closeTo(0.25, 0.03)); // half of full, at the half the synth keeps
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
      expect(peak(5, 5.3), closeTo(0.3, 0.03)); // the ramp done: 0.6 of full, at half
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

  group('noise with a beat in it is noise, not a chord', () {
    /// How loud the left ear is at [hz] (Goertzel), over the second after the first.
    double power(Int16List s, double hz) {
      var s1 = 0.0, s2 = 0.0;
      final w = 2 * math.cos(2 * math.pi * hz / synthRate);
      for (var i = synthRate; i < synthRate * 5; i++) {
        final s0 = s[i * 2] / 32768 + w * s1 - s2;
        s2 = s1;
        s1 = s0;
      }
      return s1 * s1 + s2 * s2 - w * s1 * s2;
    }

    for (final kind in ['pink', 'white']) {
      test('$kind: its sound is spread over the band, not gathered into a few tones', () {
        final doc = _d(
          '{"t":0,"type":"set","path":"beats.on","value":true},{"t":0,"type":"set","path":"beats.source","value":"$kind"},'
          '{"t":0,"type":"set","path":"beats.carrier_hz","value":600},{"t":0,"type":"set","path":"beats.noise_bw","value":1200},'
          '{"t":0,"type":"set","path":"beats.beat_hz","value":6}',
        );
        final s = _samples(renderBeats(beatPoints(doc, 5), 5));
        // 60 places 20 Hz apart across the band (and a little each side)
        final bins = [for (var k = 0; k < 90; k++) power(s, 330 + k * 15.0)];
        final total = bins.fold(0.0, (a, b) => a + b);
        final best = ([...bins]..sort()).reversed.take(8).fold(0.0, (a, b) => a + b);
        expect(total, greaterThan(0));
        // a chord of a few tones would have nearly all of it in a few places; noise has no such places
        // (pink noise keeps more of its sound near the middle of the band, so it is allowed more in a few places)
        expect(best / total, lessThan(kind == 'pink' ? 0.6 : 0.35), reason: kind);
        // and it is about the band asked for: little of it far outside
        expect(power(s, 150) + power(s, 1500), lessThan(total * 0.02));
      });
    }

    test('the beat is in the noise: the right ear is the left moved up, so they are not the same', () {
      final doc = _d(
        '{"t":0,"type":"set","path":"beats.on","value":true},{"t":0,"type":"set","path":"beats.source","value":"white"},'
        '{"t":0,"type":"set","path":"beats.beat_hz","value":10}',
      );
      final s = _samples(renderBeats(beatPoints(doc, 4), 4));
      // the two ears drift in and out of step ten times a second: sum their product over a tenth of a second
      var worst = 0.0;
      for (var w = 0; w < 20; w++) {
        var dot = 0.0, l2 = 0.0, r2 = 0.0;
        for (var i = synthRate * 2 + w * 600; i < synthRate * 2 + (w + 1) * 600; i++) {
          final l = s[i * 2].toDouble(), r = s[i * 2 + 1].toDouble();
          dot += l * r;
          l2 += l * l;
          r2 += r * r;
        }
        worst = math.max(worst, dot.abs() / math.sqrt(l2 * r2 + 1));
      }
      expect(worst, lessThan(0.95)); // never the same signal in both ears
    });

    test('it stays at one loudness, whatever the width of the band', () {
      double rms(String bw) {
        final doc = _d(
          '{"t":0,"type":"set","path":"beats.on","value":true},{"t":0,"type":"set","path":"beats.source","value":"white"},'
          '{"t":0,"type":"set","path":"beats.noise_bw","value":$bw}',
        );
        final s = _samples(renderBeats(beatPoints(doc, 4), 4));
        var sum = 0.0;
        for (var i = synthRate * 2; i < synthRate * 4; i++) {
          sum += math.pow(s[i * 2] / 32768, 2);
        }
        return math.sqrt(sum / (synthRate * 2));
      }

      final narrow = rms('200'), wide = rms('4000');
      expect(narrow, greaterThan(0.02));
      expect(narrow / wide, inInclusiveRange(0.6, 1.6));
    });
  });

  group('when a playing sound is put in place again', () {
    test('not for a player that says where it is only now and then, and so is a little behind', () {
      // put at 10 s, a second ago: it should be at 11 s. The player says 10.55 (it is slow to say): no seek
      expect(needsSeek(target: 11, anchorAt: 10, elapsed: 1, reported: 10.55), isFalse);
      expect(needsSeek(target: 11.2, anchorAt: 10, elapsed: 1.2, reported: 10.4), isFalse);
      // the beats (a steady tone) are not put in place for a slip that a voice would be: a seek into a tone clicks
      expect(needsSeek(target: 11.6, anchorAt: 10, elapsed: 1.0, reported: 11.4), isTrue);
      expect(needsSeek(target: 11.6, anchorAt: 10, elapsed: 1.0, reported: 11.4, steady: true), isFalse);
      expect(needsSeek(target: 20, anchorAt: 10, elapsed: 1.0, reported: 11, steady: true), isTrue); // a real jump still is
    });

    test('for the first time, when the playhead jumped, and when the player has really wandered off', () {
      expect(needsSeek(target: 5, anchorAt: null, elapsed: 0, reported: 0), isTrue);
      expect(needsSeek(target: 20, anchorAt: 10, elapsed: 1, reported: 11), isTrue); // the playhead was moved
      expect(needsSeek(target: 3, anchorAt: 10, elapsed: 1, reported: 11), isTrue);
      expect(needsSeek(target: 11, anchorAt: 10, elapsed: 1, reported: 8.2), isTrue); // 2.8 s behind
    });

    test('a loop going round is not drift', () {
      // a 10 s video, 9.9 s in on the timeline's count, the player already round again at 0.1
      expect(needsSeek(target: 19.9, anchorAt: 19, elapsed: 0.9, reported: 9.9, loop: 10), isFalse);
      expect(needsSeek(target: 19.9, anchorAt: 19, elapsed: 0.9, reported: 4, loop: 10), isTrue);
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

  test('the binaural beats follow a fade in from black, as the picture does', () {
    // beats left in the start state, and a Dim from 0 s that is black and comes back to full over 4 s
    final doc = TimelineDoc.parse(
      '{"start":{"beats":{"on":true,"beat_hz":5.0},"mix":{"beats_vol":0.3}},"events":['
      '{"t":0,"type":"picture","source":{"kind":"color","rgb":255}},{"t":10,"type":"end"}]}',
    );
    final clips = ClipDoc.fromTimeline(doc);
    clips.clips.add(
      Clip(
        ClipKind.effect,
        0,
        0,
        4,
        {
          'type': 'effect',
          'effect': 'dim',
          'params': {'fx.fade': 0.0},
        },
        fadeOut: 4,
      ),
    );
    final out = clips.toTimeline();
    final points = beatPoints(out, 10);
    double level(double t) => points[(t / controlStep).round()].volume;
    expect(level(0.25), lessThan(0.05)); // starts silent, like the picture starts black
    expect(level(2), closeTo(0.15, 0.03)); // half way
    expect(level(5), closeTo(0.3, 0.001)); // full once it is over
  });

  test('noise beats follow their volume, as loud as the Vessel has them, and do not clip', () {
    for (final source in ['pink', 'white']) {
      double rmsAt(double volume) {
        final doc = TimelineDoc.parse('{"events":[{"t":0,"type":"set","path":"beats.on","value":true},'
            '{"t":0,"type":"set","path":"beats.source","value":"$source"},'
            '{"t":0,"type":"set","path":"mix.beats_vol","value":$volume},{"t":6,"type":"end"}]}');
        final wav = renderBeats(beatPoints(doc, 6), 6);
        final samples = Int16List.sublistView(wav, 44);
        var sum = 0.0;
        // past the first few seconds, where the level is found
        for (var i = samples.length ~/ 2; i < samples.length; i++) {
          sum += math.pow(samples[i] / 32767, 2);
        }
        return math.sqrt(sum / (samples.length / 2));
      }

      for (final v in [0.1, 0.5, 1.0]) {
        expect(rmsAt(v), closeTo(0.354 * v, 0.07 * v), reason: '$source at $v');
      }
    }
  });

  test('lines typed on to words are heard after their pause, and typing stops when the words are taken away', () {
    final doc = TimelineDoc.parse('{"events":['
        '{"t":0,"type":"words","layer":0,"text":"ab","typing":true,"type_sound":"click","type_speed":10,"fade":1},'
        '{"t":0.5,"type":"words_append","layer":0,"text":"cdefghij","pause":2},'
        '{"t":3.5,"type":"words_clear","fade":0},{"t":8,"type":"end"}]}');
    final bursts = typeBursts(doc);
    expect(bursts.map((b) => b.t), [0, 3]); // the fade in done at 1 s, then the pause
    final samples = Int16List.sublistView(renderTyping(bursts, 8), 44);
    int peak(double a, double b) {
      var p = 0;
      for (var i = (a * synthRate).round() * 2; i < (b * synthRate).round() * 2; i++) {
        p = math.max(p, samples[i].abs());
      }
      return p;
    }

    expect(peak(3, 3.45), greaterThan(1000));
    expect(peak(1, 2.9), 0);
    expect(peak(3.6, 8), 0); // cleared part way through the line
  });
}
