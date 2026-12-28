import 'dart:convert';

import 'package:dronelab/comm/hivesight_clips.dart';
import 'package:dronelab/comm/hivesight_effects.dart';
import 'package:dronelab/comm/hivesight_synth.dart';
import 'package:dronelab/comm/hivesight_preview_state.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/comm/hivesight_toy_cue.dart';
import 'package:flutter_test/flutter_test.dart';

String _toy(int mask, List<int> levels, {String? pattern}) => ToyCue.set(mask, levels, builtIn: pattern).encode();
final _stop = const ToyCue.stop().encode();

TimelineDoc _d(List<Map<String, dynamic>> events, [Map<String, dynamic> start = const {}]) =>
    TimelineDoc.parse(jsonEncode({'format': 1, 'start': start, 'events': events}));

Map<String, dynamic> _pic(double t, Map<String, dynamic> source, [String effect = 'cut', double s = 0]) => {
  't': t,
  'type': 'picture',
  'source': source,
  'transition': {'effect': effect, 's': s},
};

/// What the preview shows at [t], as something two of them can be compared by.
String _look(TimelineDoc d, double t) {
  final s = previewAt(d, t);
  String f(double v) => v.toStringAsFixed(3);
  final p = s.picture, u = s.under;
  return jsonEncode({
    'values': (s.values.entries.map((e) => '${e.key}=${e.value is double ? f(e.value as double) : e.value}').toList()
      ..sort()),
    'words': [for (final w in s.words) '${w.layer}:${w.text}:${f(w.alpha)}'],
    'picture': p == null ? null : '${jsonEncode(p.source)}@${f(p.videoAt)}*${f(p.alpha)}${p.held ? 'H' : ''}',
    'under': u == null ? null : '${jsonEncode(u.source)}@${f(u.videoAt)}',
    'sounds': [for (final x in s.sounds) '${x.track}:${x.file}@${f(x.at)}*${f(x.volume)}${x.held ? 'H' : ''}'],
    'toys': [s.toys, s.toyLevels, s.toyPattern],
    'ended': s.ended,
  });
}

/// [v] as JSON text with every number a double (a 1 and a 1.0 are the same here).
String _norm(Object? v) => jsonEncode(jsonDecode(jsonEncode(v), reviver: (k, x) => x is num ? x.toDouble() : x));

/// The clip form of [d] flattened again looks the same all the way through.
void _sameThrough(TimelineDoc d, {double step = 0.25}) {
  final back = ClipDoc.fromTimeline(d).toTimeline();
  expect(back.problems({'media/a.mp4', 'media/b.png', 'media/m.ogg', 'media/n.ogg', 'media/v.ogg'}), isEmpty);
  for (var t = 0.0; t <= d.length + 2; t += step) {
    expect(_look(back, t), _look(d, t), reason: 'at $t s\n${d.toText()}\n${back.toText()}');
  }
  // and the clips of the flattened one are the same clips
  final again = ClipDoc.fromTimeline(back);
  expect(_norm(again.toJson()['clips']), _norm(ClipDoc.fromTimeline(d).toJson()['clips']));
}

void main() {
  test('a recording with everything in it comes back looking the same', () {
    _sameThrough(
      _d(
        [
          {'t': 0, 'type': 'set', 'path': 'fx.fade', 'value': 1},
          _pic(0, {'kind': 'color', 'rgb': 0x802020}),
          {'t': 1, 'type': 'ramp', 'path': 'spiral.amount', 'to': 0.8, 's': 4},
          {'t': 1, 'type': 'words', 'layer': 0, 'text': 'Hi', 'fade': 1},
          {'t': 2, 'type': 'words', 'layer': 1, 'text': 'Other', 'fade': 0.5},
          {'t': 3, 'type': 'words_append', 'layer': 0, 'text': 'there'},
          {
            't': 4,
            'type': 'words_clear',
            'fade': 1,
            'layers': [0],
          },
          _pic(5, {'kind': 'file', 'file': 'media/a.mp4', 'layout': 'mono', 'from_s': 3.0}, 'fade', 2),
          {'t': 8, 'type': 'video', 'paused': true},
          {'t': 9, 'type': 'video', 'paused': false},
          {'t': 11, 'type': 'video', 'seek': 20.0},
          {'t': 6, 'type': 'audio', 'track': 'music', 'file': 'media/m.ogg', 'from_s': 0, 'gain': 0.5, 'fade_s': 2},
          {'t': 12, 'type': 'audio', 'track': 'music', 'file': 'media/n.ogg', 'from_s': 1, 'gain': 0.7, 'fade_s': 3},
          {'t': 13, 'type': 'audio_ctl', 'track': 'music', 'paused': true},
          {'t': 14, 'type': 'audio_ctl', 'track': 'music', 'paused': false},
          {'t': 10, 'type': 'audio', 'track': 'voice', 'file': 'media/v.ogg', 'from_s': 0, 'gain': 1, 'fade_s': 0},
          _pic(15, {'kind': 'image', 'file': 'media/b.png', 'layout': 'mono'}, 'dissolve', 2),
          {'t': 18, 'type': 'audio_stop', 'track': 'music', 'fade_s': 2},
          _pic(19, {'kind': 'black'}, 'fade', 1),
          {'t': 20, 'type': 'end'},
        ]..sort((a, b) => (a['t'] as num).compareTo(b['t'] as num)),
      ),
    );
  });

  test('words on a layer are replaced, cleared together, and cleared with no layers named', () {
    _sameThrough(
      _d([
        {'t': 0, 'type': 'words', 'layer': 0, 'text': 'A', 'fade': 1},
        {'t': 1, 'type': 'words', 'layer': 1, 'text': 'B', 'fade': 1},
        {'t': 2, 'type': 'words', 'layer': 0, 'text': 'C', 'fade': 1},
        {'t': 4, 'type': 'words_clear', 'fade': 2},
        {'t': 8, 'type': 'words', 'text': 'no layer', 'fade': 0},
        {'t': 9, 'type': 'end'},
      ]),
    );
    final c = ClipDoc.fromTimeline(
      _d([
        {'t': 0, 'type': 'words', 'layer': 0, 'text': 'A'},
        {'t': 1, 'type': 'words', 'layer': 1, 'text': 'B'},
        {'t': 4, 'type': 'words_clear', 'fade': 2},
      ]),
    );
    final back = c.toTimeline();
    // one clear for both layers, not one each
    expect(back.events.where((e) => e['type'] == 'words_clear').length, 1);
    expect(c.tracksOf(ClipKind.words).length, 2);
  });

  test('music: stop with a fade, a crossfade, back to back, and one with no end', () {
    _sameThrough(
      _d([
        {'t': 0, 'type': 'audio', 'track': 'music', 'file': 'media/m.ogg', 'fade_s': 1, 'gain': 1, 'from_s': 0},
        {'t': 5, 'type': 'audio', 'track': 'music', 'file': 'media/n.ogg', 'fade_s': 0, 'gain': 1, 'from_s': 0},
        {'t': 8, 'type': 'audio_stop', 'track': 'music', 'fade_s': 0},
        {'t': 9, 'type': 'audio', 'track': 'music', 'file': 'media/m.ogg', 'fade_s': 2, 'gain': 1, 'from_s': 0},
        {'t': 12, 'type': 'audio', 'track': 'music', 'file': 'media/n.ogg', 'fade_s': 2, 'gain': 1, 'from_s': 0},
        {'t': 16, 'type': 'end'},
      ]),
    );
    final c = ClipDoc.fromTimeline(
      _d([
        {'t': 9, 'type': 'audio', 'track': 'music', 'file': 'media/m.ogg', 'fade_s': 2},
        {'t': 12, 'type': 'audio', 'track': 'music', 'file': 'media/n.ogg', 'fade_s': 2},
        {'t': 20, 'type': 'audio_stop', 'fade_s': 4},
      ]),
    );
    final m = c.clips.where((x) => x.kind == ClipKind.music).toList();
    expect(m[0].length, 5); // 9 to 12, and the 2 s it takes to fade out
    expect(m[1].length, 12); // 12 to 20, and its 4 s fade-out inside
    expect(m[1].fadeOut, 4);
    expect(m[0].track != m[1].track, isTrue); // they overlap
  });

  test('video held and jumped, then covered and uncovered by another track', () {
    final d = _d([
      _pic(0, {'kind': 'file', 'file': 'media/a.mp4', 'from_s': 10.0}),
      {'t': 3, 'type': 'video', 'paused': true},
      {'t': 5, 'type': 'video', 'paused': false},
      {'t': 9, 'type': 'video', 'seek': 40.0},
      {'t': 20, 'type': 'end'},
    ]);
    final c = ClipDoc.fromTimeline(d);
    final v = c.clips.single;
    expect(v.length, isNull);
    // a picture on a second, upper track from 6 to 12
    final up = Clip(
      ClipKind.visual,
      0,
      6,
      6,
      _pic(0, {'kind': 'image', 'file': 'media/b.png'}, 'fade', 1)..remove('t'),
    );
    c.tracks.insert(c.tracksOf(ClipKind.visual).first, Track(ClipKind.visual));
    for (final x in c.clips) {
      if (x.kind == ClipKind.visual || x.track >= c.tracksOf(ClipKind.visual).first) x.track++;
    }
    up.track = c.tracksOf(ClipKind.visual).first;
    v.track = c.tracksOf(ClipKind.visual).last;
    c.clips.add(up);
    final back = c.toTimeline();
    final pics = back.events.where((e) => e['type'] == 'picture').toList();
    expect(pics.length, 3);
    expect(pics[1]['source']['kind'], 'image');
    expect(pics[1]['t'], 6);
    // the video comes back at 12: played 0-3, held 3-5, played 5-9, jumped to 40 at 9, so at 12 it is at 43
    expect(pics[2]['t'], 12);
    expect(pics[2]['source']['from_s'], 43);
    expect(pics[2]['transition']['effect'], 'cut');
    expect(_look(back, 4), _look(d, 4)); // before it's covered, as it was
    expect(_look(back, 8), contains('media/b.png'));
    expect(previewAt(back, 13).picture!.videoAt, closeTo(44, 1e-9));
    expect(previewAt(d, 13).picture!.videoAt, closeTo(44, 1e-9));
  });

  test('a gap on the picture track is black, and a clip that ends before the recording does shows black after', () {
    final d = _d([
      _pic(0, {'kind': 'color', 'rgb': 0xff0000}),
      {'t': 10, 'type': 'end'},
    ]);
    final c = ClipDoc.fromTimeline(d);
    c.clips.single.length = 4;
    final back = c.toTimeline();
    final pics = back.events.where((e) => e['type'] == 'picture').toList();
    expect(pics.map((e) => [e['t'], e['source']['kind']]), [
      [0, 'color'],
      [4, 'black'],
    ]);
    expect(previewAt(back, 6).picture!.source['kind'], 'black');
  });

  group('toys', () {
    test('sets, a partial take-over, zero sets and stop come back the same', () {
      _sameThrough(
        _d([
          {
            't': 1,
            'type': 'toys',
            'v': _toy(0x03, [5, 6, 0, 0, 0, 0]),
          },
          {
            't': 3,
            'type': 'toys',
            'v': _toy(0x02, [0, 9, 0, 0, 0, 0]),
          },
          {
            't': 5,
            'type': 'toys',
            'v': _toy(0x01, [0, 0, 0, 0, 0, 0]),
          }, // let go of V1 only
          {
            't': 7,
            'type': 'toys',
            'v': _toy(0x04, [0, 0, 8, 0, 0, 0], pattern: 'Wave'),
          },
          {'t': 9, 'type': 'toys', 'v': _stop},
          {
            't': 12,
            'type': 'toys',
            'v': _toy(0x01, [3, 0, 0, 0, 0, 0]),
          },
          {
            't': 13,
            'type': 'toys',
            'v': _toy(0x01, [4, 0, 0, 0, 0, 0]),
          }, // takes over from itself
          {'t': 15, 'type': 'end'},
        ]),
      );
    });

    test('a stop and a zero set both end clips; two clips on different channels end one at a time', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {
            't': 1,
            'type': 'toys',
            'v': _toy(0x01, [5, 0, 0, 0, 0, 0]),
          },
          {
            't': 2,
            'type': 'toys',
            'v': _toy(0x02, [0, 5, 0, 0, 0, 0]),
          },
          {
            't': 6,
            'type': 'toys',
            'v': _toy(0x01, [0, 0, 0, 0, 0, 0]),
          },
          {'t': 9, 'type': 'toys', 'v': _stop},
        ]),
      );
      final t = c.clips.where((x) => x.kind == ClipKind.toys).toList();
      expect(t.map((x) => [x.start, x.length]), [
        [1, 5],
        [2, 7],
      ]);
      expect(t[0].track != t[1].track, isTrue);
      final back = c.toTimeline().events;
      // V1 is let go on its own; the stop at 9 is for what's left
      expect(ToyCue.parse(back[2]['v']).kind, ToyKind.set);
      expect(ToyCue.parse(back[3]['v']).kind, ToyKind.stop);
    });

    test('a fade-out is stepped sets, a cut is one', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {
            't': 0,
            'type': 'toys',
            'v': _toy(0x01, [8, 0, 0, 0, 0, 0]),
          },
          {'t': 10, 'type': 'toys', 'v': _stop},
        ]),
      );
      expect(c.toTimeline().events.where((e) => e['type'] != 'end').length, 2); // set, stop
      c.clips.single.fadeOut = 2;
      final ev = c.toTimeline().events.where((e) => e['type'] != 'end').toList();
      final levels = [
        for (final e in ev) ToyCue.parse(e['v']).kind == ToyKind.set ? ToyCue.parse(e['v']).levels[0] : 0,
      ];
      expect(levels, [8, 7, 6, 5, 4, 3, 2, 1, 0]);
      expect([for (final e in ev) e['t']], [0, 8.25, 8.5, 8.75, 9, 9.25, 9.5, 9.75, 10]);
      expect(ToyCue.parse(ev.last['v']).kind, ToyKind.stop);
    });

    test('custom pattern parts go before the set that uses them', () {
      final hashed = ToyCue.set(1, [4, 0, 0, 0, 0, 0], hash: List.filled(8, 7));
      final part = base64Encode([0x45, ...List.filled(8, 7), 0, 0]);
      final d = _d([
        {'t': 2, 'type': 'toys', 'v': part},
        {'t': 2, 'type': 'toys', 'v': hashed.encode()},
        {'t': 6, 'type': 'toys', 'v': _stop},
      ]);
      final back = ClipDoc.fromTimeline(d).toTimeline();
      expect(back.events.where((e) => e['type'] != 'end').map((e) => ToyParts.partOf(e) != null ? 'part' : 'cue'), [
        'part',
        'cue',
        'cue',
      ]);
    });
  });

  test('look cues are points and ramps; unknown cues are kept; undo can snapshot a doc', () {
    final d = _d([
      {'t': 1, 'type': 'set', 'path': 'fx.fade', 'value': 0.5},
      {'t': 1, 'type': 'ramp', 'path': 'spiral.amount', 'to': 1, 's': 3},
      {'t': 2, 'type': 'ramp', 'path': 'beats.x', 'to': 1, 's': 3},
      {'t': 8, 'type': 'mystery', 'x': 1},
    ]);
    final c = ClipDoc.fromTimeline(d);
    expect(c.clips.map((x) => x.length), [0, 3, 3]);
    expect(c.tracksOf(ClipKind.look).length, 2); // the second ramp overlaps the first
    expect(c.others.single['type'], 'mystery');
    final again = ClipDoc.parse(c.toText());
    expect(again.toText(), c.toText());
    c.clips[1].length = 5;
    expect(c.toTimeline().events.firstWhere((e) => e['path'] == 'spiral.amount')['s'], 5);
  });

  test('every kind of clip gets at least one track, and words tracks are layers', () {
    final c = ClipDoc.fromTimeline(_d([]));
    for (final k in ClipKind.values) {
      // the box's lane appears once something is on it (or when it is added)
      expect(c.tracksOf(k), k == ClipKind.estim ? isEmpty : isNotEmpty, reason: '$k');
    }
    expect(c.toTimeline().events.map((e) => e['type']), ['end']); // there is always an end
  });

  group('trim, cut and make room', () {
    ClipDoc doc() => ClipDoc.fromTimeline(
      _d([
        _pic(0, {'kind': 'color', 'rgb': 1}),
        {'t': 2, 'type': 'words', 'layer': 0, 'text': 'A', 'fade': 0},
        {'t': 8, 'type': 'words_clear', 'fade': 0},
        _pic(10, {'kind': 'color', 'rgb': 2}),
        {'t': 12, 'type': 'set', 'path': 'fx.fade', 'value': 0.5},
        {'t': 20, 'type': 'end'},
      ]),
    );

    test('trim ends it, cutting short what runs past', () {
      final c = doc()..trim(6);
      expect(c.end, 6);
      expect(c.clips.map((x) => [x.kind.name, x.start, x.length]), [
        ['visual', 0, 6],
        ['words', 2, 4],
      ]);
    });

    test('cut closes the gap, shortening what spans it', () {
      final c = doc()..cut(4, 11);
      final m = {for (final x in c.clips) x.kind.name + x.start.toString(): x.length};
      expect(m['visual0.0'], 4); // 0 to 10 lost the 4 to 10 it had inside
      expect(m['words2.0'], 2); // 2 to 8 lost 4 to 8
      expect(m['visual4.0'], isNull); // the second picture began inside, and now begins where the cut was
      expect(c.clips.firstWhere((x) => x.kind == ClipKind.look).start, 5);
      expect(c.end, 13);
      // and what comes out plays right
      expect(previewAt(c.toTimeline(), 3).words.length, 1);
      expect(previewAt(c.toTimeline(), 4.5).picture!.source['rgb'], 2);
    });

    test('make room moves what is at or after a time', () {
      final c = doc()..shiftFrom(10, 5);
      expect(c.clips.map((x) => x.start), [0, 2, 15, 17]);
      expect(c.end, 25);
    });
  });

  group('split', () {
    test('cutting a video, held and jumped, in two plays just the same', () {
      final d = _d([
        _pic(0, {'kind': 'file', 'file': 'media/a.mp4', 'from_s': 10.0}, 'fade', 2),
        {'t': 3, 'type': 'video', 'paused': true},
        {'t': 5, 'type': 'video', 'paused': false},
        {'t': 9, 'type': 'video', 'seek': 40.0},
        {'t': 20, 'type': 'end'},
      ]);
      for (final at in [1.0, 4.0, 7.0, 12.0]) {
        final c = ClipDoc.fromTimeline(d);
        final b = c.split(c.clips.single, at)!;
        expect(c.clips.length, 2);
        expect(c.clips.first.length, at);
        expect(b.start, at);
        final back = c.toTimeline();
        for (var t = 0.0; t <= 20; t += 0.5) {
          // a cut is a cut: the second half comes in with no transition, so compare from just after the cut
          if (t >= at && t < at + 0.01) continue;
          final x = previewAt(back, t), y = previewAt(d, t);
          expect(x.picture?.videoAt ?? 0, closeTo(y.picture?.videoAt ?? 0, 1e-6), reason: 'split at $at, t $t');
          expect(x.picture?.held, y.picture?.held, reason: 'split at $at, t $t');
        }
      }
    });

    test('music carries on from where it had got to, words and toys split plainly', () {
      final d = _d(
        [
          {'t': 0, 'type': 'audio', 'track': 'music', 'file': 'media/m.ogg', 'from_s': 2, 'gain': 1, 'fade_s': 1},
          {'t': 4, 'type': 'audio_ctl', 'track': 'music', 'paused': true},
          {'t': 6, 'type': 'audio_ctl', 'track': 'music', 'paused': false},
          {'t': 0, 'type': 'words', 'layer': 0, 'text': 'A', 'fade': 2},
          {'t': 10, 'type': 'words_clear', 'fade': 2},
          {'t': 12, 'type': 'audio_stop', 'track': 'music', 'fade_s': 0},
        ]..sort((a, b) => (a['t'] as num).compareTo(b['t'] as num)),
      );
      final c = ClipDoc.fromTimeline(d);
      final m = c.clips.firstWhere((x) => x.kind == ClipKind.music);
      final w = c.clips.firstWhere((x) => x.kind == ClipKind.words);
      c.split(m, 5);
      c.split(w, 6);
      final back = c.toTimeline();
      for (var t = 1.5; t <= 11; t += 0.5) {
        final x = previewAt(back, t), y = previewAt(d, t);
        expect(
          x.sounds.map((s) => s.at.toStringAsFixed(3)),
          y.sounds.map((s) => s.at.toStringAsFixed(3)),
          reason: '$t',
        );
        expect(x.words.map((s) => s.text), y.words.map((s) => s.text), reason: '$t');
      }
      expect(w.fadeOut, 0);
      expect(c.split(c.clips.firstWhere((x) => x.kind == ClipKind.music), 0.01), isNull);
    });
  });

  test('fades are read and set per kind of clip, a picture with none is a cut', () {
    final c = ClipDoc.fromTimeline(
      _d([
        _pic(0, {'kind': 'color', 'rgb': 1}),
        {'t': 1, 'type': 'words', 'layer': 0, 'text': 'A'},
        {'t': 2, 'type': 'audio', 'track': 'music', 'file': 'media/m.ogg'},
      ]),
    );
    final pic = c.clips[0], words = c.clips[1], music = c.clips[2];
    expect(pic.fadeIn, 0);
    pic.setFadeIn(2);
    expect(pic.transition, 'fade');
    expect(pic.fadeIn, 2);
    pic.cue['transition'] = {'effect': 'dissolve', 's': 2};
    pic.setFadeIn(3);
    expect(pic.transition, 'dissolve');
    pic.setFadeIn(0);
    expect(pic.transition, 'cut');
    expect(words.fadeIn, 1); // what the player does when there is no fade
    words.setFadeIn(0.5);
    expect(words.cue['fade'], 0.5);
    music.setFadeIn(4);
    expect(music.cue['fade_s'], 4);
    expect(music.canFadeOut, isFalse); // it has no end
  });

  group('a transition is two pictures overlapping', () {
    ClipDoc two([String effect = 'dissolve', double s = 2]) => ClipDoc.fromTimeline(
      _d([
        _pic(0, {'kind': 'color', 'rgb': 1}),
        _pic(5, {'kind': 'color', 'rgb': 2}, effect, s),
        {'t': 12, 'type': 'end'},
      ]),
    );

    test('the earlier picture runs on under the later one for as long as the transition lasts', () {
      final c = two();
      final a = c.clips[0], b = c.clips[1];
      expect(a.length, 7); // 0 to 5, and the 2 s the dissolve takes
      expect(c.tracksOf(ClipKind.visual).length, 1);
      expect(a.track, b.track);
      expect(c.transitionAt(b)!.length, 2);
      expect(c.transitionAt(a), isNull);
      // and the cues come out as they went in
      final back = c.toTimeline().events.where((e) => e['type'] == 'picture').toList();
      expect(back.map((e) => [e['t'], e['transition']['effect'], e['transition']['s']]), [
        [0, 'cut', 0],
        [5, 'dissolve', 2],
      ]);
    });

    test('moving the later picture earlier makes the transition longer, and a cut has none', () {
      final c = two();
      c.clips[1].start = 4;
      expect(c.transitionAt(c.clips[1])!.length, 3);
      expect(c.toTimeline().events.where((e) => e['type'] == 'picture').last['transition']['s'], 3);
      final cut = two('cut', 0);
      expect(cut.clips[0].length, 5);
      expect(cut.transitionAt(cut.clips[1]), isNull);
    });

    test('setting the length moves the end of the earlier picture; removing it makes a cut', () {
      final c = two();
      c.setTransition(c.clips[1], length: 3.5, effect: 'fade');
      expect(c.clips[0].length, 8.5);
      var e = c.toTimeline().events.where((e) => e['type'] == 'picture').last;
      expect(e['transition'], {'effect': 'fade', 's': 3.5});
      c.removeTransition(c.clips[1]);
      expect(c.clips[0].length, 5);
      expect(c.transitionAt(c.clips[1]), isNull);
      e = c.toTimeline().events.where((e) => e['type'] == 'picture').last;
      expect(e['transition']['effect'], 'cut');
    });

    test('pictures pushed into each other become a dissolve; one inside another is not a transition', () {
      final c = two('cut', 0);
      c.clips[1].start = 4; // pushed into the first
      c.normalizeTransitions();
      expect(c.clips[1].transition, 'dissolve');
      expect(c.clips[1].cue['transition']['s'], 1);
      final nested = Clip(ClipKind.visual, c.clips[0].track, 1, 2, _pic(0, {'kind': 'black'})..remove('t'));
      expect(ClipDoc.isTransition(c.clips[0], nested), isFalse); // it ends before the first does
      expect(ClipDoc.isTransition(nested, c.clips[0]), isFalse); // the first starts before it
    });

    test('a dissolve between two videos: the first keeps playing under it, from where it had got to', () {
      final d = _d([
        _pic(0, {'kind': 'file', 'file': 'media/a.mp4', 'from_s': 0.0}),
        _pic(6, {'kind': 'file', 'file': 'media/b.mp4', 'from_s': 5.0}, 'dissolve', 2),
        {'t': 12, 'type': 'end'},
      ]);
      final c = ClipDoc.fromTimeline(d);
      final back = c.toTimeline();
      for (var t = 0.0; t <= 12; t += 0.5) {
        expect(_look(back, t), _look(d, t), reason: '$t');
      }
      final mid = previewAt(back, 7);
      expect(mid.under!.source['file'], 'media/a.mp4');
      expect(mid.under!.videoAt, 7); // still playing (6 s in at the start of the dissolve, 1 s later), not back at 0 and not frozen
      expect(mid.picture!.source['file'], 'media/b.mp4');
    });
  });

  group('the end of the recording', () {
    test('a clip put past the end carries the recording on, and taking it away puts the end back', () {
      final c = ClipDoc.fromTimeline(
        _d([
          _pic(0, {'kind': 'black'}),
          {'t': 10, 'type': 'end'},
        ]),
      );
      expect(c.end, 10); // chosen: nothing finishes there
      expect(c.length, 10);
      final later = c.place(ClipKind.words, 12, 4, {'type': 'words', 'text': 'late'});
      expect(c.length, 16);
      expect(c.toTimeline().events.last, {'type': 'end', 't': 16.0});
      expect(previewAt(c.toTimeline(), 15).words, isNotEmpty);
      c.clips.remove(later);
      expect(c.length, 10);
    });

    test('an end where the last clip finishes goes with the clips', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {'t': 0, 'type': 'ramp', 'path': 'spiral.amount', 'to': 1, 's': 4},
          {'t': 4, 'type': 'end'},
        ]),
      );
      expect(c.end, isNull); // it is where the ramp finishes
      c.clips.single.length = 6;
      expect(c.length, 6);
      expect(c.toTimeline().events.last['t'], 6);
    });

    test('an end that is set holds, and can be made to follow the clips again', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {'t': 0, 'type': 'ramp', 'path': 'spiral.amount', 'to': 1, 's': 4},
          {'t': 9, 'type': 'end'},
        ]),
      );
      expect(c.end, 9);
      c.clips.single.length = 6;
      expect(c.length, 9);
      c.end = null;
      expect(c.length, 6);
    });
  });

  group('effects', () {
    Clip spiral({double start = 2, double? length = 6, double fade = 2, double out = 1, Map<String, Object>? params}) =>
        Clip(
          ClipKind.effect,
          0,
          start,
          length,
          {'type': 'effect', 'effect': 'spiral', 'params': params ?? effectDef('spiral')!.starts},
          fadeOut: out,
          inFade: fade,
        );

    test('a spiral is set when it starts, glided in, glided out, and put back when it ends', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {'t': 12, 'type': 'end'},
        ]),
      );
      c.clips.add(spiral()..track = c.tracksOf(ClipKind.effect).first);
      final d = c.toTimeline();
      double amount(double t) => previewAt(d, t).number('spiral.amount');
      expect(amount(1), 0);
      expect(amount(3), closeTo(0.3, 1e-9)); // half way up the 2 s fade in
      expect(amount(5), closeTo(0.6, 1e-9));
      expect(amount(7.5), closeTo(0.3, 1e-9)); // the last second is the way down
      expect(amount(8.5), 0);
      expect(previewAt(d, 5).number('spiral.speed'), 0.25);
      expect(previewAt(d, 9).number('spiral.speed'), 0.25); // put back to what it usually is
      // every cue is tagged, and the first carries the clip
      final tagged = d.events.where((e) => e['fxg'] != null).toList();
      expect(tagged.length, greaterThan(8));
      expect(d.events.where((e) => e['fxclip'] != null).length, 1);
      expect(d.problems({}), isEmpty);
    });

    test('opening it again finds the effect, not a heap of settings, and it plays the same', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {'t': 12, 'type': 'end'},
        ]),
      );
      final s = spiral(params: {...effectDef('spiral')!.starts, 'spiral.speed': 1.5, 'spiral.arms': 5});
      c.clips.add(s..track = c.tracksOf(ClipKind.effect).first);
      final first = c.toTimeline();
      final back = ClipDoc.fromTimeline(first);
      expect(back.clips.where((x) => x.kind == ClipKind.look), isEmpty);
      final e = back.clips.single;
      expect([e.kind, e.start, e.length, e.inFade, e.fadeOut], [ClipKind.effect, 2, 6, 2, 1]);
      expect((e.cue['params'] as Map)['spiral.speed'], 1.5);
      final again = back.toTimeline();
      for (var t = 0.0; t <= 12; t += 0.25) {
        expect(_look(again, t), _look(first, t), reason: '$t');
      }
      expect(again.toText(), first.toText());
    });

    test('an earlier effect that ends while a later one is on leaves the later one its settings', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {'t': 14, 'type': 'end'},
        ]),
      );
      final lane = c.tracksOf(ClipKind.effect).first;
      c.clips.add(spiral(start: 0, length: 6, fade: 0, out: 0)..track = lane);
      c.clips.add(
        spiral(start: 4, length: 6, fade: 0, out: 0, params: {...effectDef('spiral')!.starts, 'spiral.amount': 0.9})
          ..track = c.addTrack(ClipKind.effect),
      );
      final d = c.toTimeline();
      expect(previewAt(d, 5).number('spiral.amount'), 0.9);
      expect(previewAt(d, 7).number('spiral.amount'), 0.9); // the first ended at 6: not its to put back
      expect(previewAt(d, 11).number('spiral.amount'), 0);
    });

    test('binaural beats turn the beat on while they last, and a flag is just set', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {'t': 12, 'type': 'end'},
        ]),
      );
      c.clips.add(
        Clip(ClipKind.effect, c.tracksOf(ClipKind.effect).first, 1, 5, {
          'type': 'effect',
          'effect': 'beats',
          'params': {...effectDef('beats')!.starts, 'beats.beat_hz': 8.0},
        }),
      );
      final d = c.toTimeline();
      expect(previewAt(d, 0).flag('beats.on'), isFalse);
      expect(previewAt(d, 3).flag('beats.on'), isTrue);
      expect(previewAt(d, 3).number('beats.beat_hz'), 8);
      expect(previewAt(d, 7).flag('beats.on'), isFalse);
      expect(previewAt(d, 7).number('beats.beat_hz'), 6);
    });

    test('a toys clip can fade in as well as out, and is found again as one clip', () {
      final v = ToyCue.set(1, [8, 0, 0, 0, 0, 0]).encode();
      final c = ClipDoc.fromTimeline(
        _d([
          {'t': 12, 'type': 'end'},
        ]),
      );
      c.clips.add(
        Clip(ClipKind.toys, c.tracksOf(ClipKind.toys).first, 1, 8, {'type': 'toys', 'v': v}, inFade: 2, fadeOut: 2),
      );
      final d = c.toTimeline();
      List<int> levels(double t) => previewAt(d, t).toyLevels;
      expect(levels(0.5), [0, 0, 0, 0, 0, 0]);
      expect(levels(1.1)[0], 1); // the first step: an eighth
      expect(levels(2.1)[0], 5); // five eighths of the way up
      expect(levels(3.5)[0], 8);
      expect(levels(8.5)[0], 2); // most of the way down
      expect(levels(10), [0, 0, 0, 0, 0, 0]);
      final back = ClipDoc.fromTimeline(d);
      final t = back.clips.single;
      expect([t.kind, t.start, t.length, t.inFade, t.fadeOut], [ClipKind.toys, 1, 8, 2, 2]);
      expect(back.toTimeline().toText(), d.toText());
    });

    test('an effect that is split goes on without fading in again, and fades are set per kind', () {
      final c = ClipDoc.fromTimeline(
        _d([
          {'t': 12, 'type': 'end'},
        ]),
      );
      final s = spiral(fade: 2, out: 1)..track = c.tracksOf(ClipKind.effect).first;
      c.clips.add(s);
      final second = c.split(s, 5)!;
      expect(s.fadeOut, 0);
      expect(second.inFade, 0);
      expect(second.fadeOut, 1);
      expect(s.fadeIn, 2);
      s.setFadeIn(3);
      expect(s.inFade, 3);
      expect(s.canFadeOut, isTrue);
    });
  });

  test('splitting a picture that moves cuts its move in two at the cut', () {
    final doc = _d([
      {
        ..._pic(0, {'kind': 'image', 'file': 'media/a.png', 'layout': 'mono'}),
        'motion': {
          'from': {'zoom': 1.0, 'x': -0.5},
          'to': {'zoom': 2.0, 'x': 0.5},
        },
      },
      {'t': 10.0, 'type': 'end'},
    ]);
    final clips = ClipDoc.fromTimeline(doc);
    final a = clips.clips.singleWhere((c) => c.kind == ClipKind.visual);
    final b = clips.split(a, 4)!;
    expect((a.cue['motion'] as Map)['to'], {'zoom': 1.4, 'x': -0.1, 'y': 0.0});
    expect((b.cue['motion'] as Map)['from'], {'zoom': 1.4, 'x': -0.1, 'y': 0.0});
    expect((b.cue['motion'] as Map)['to'], {'zoom': 2.0, 'x': 0.5});
    // the two halves join up: the first ends where the second starts
    final out = clips.toTimeline().events.where((e) => e['mg'] == true && e['path'] == 'image.zoom').toList();
    expect([for (final e in out) (e['type'], e['t'], e['value'] ?? e['to'])], [
      ('set', 0.0, 1.0),
      ('ramp', 0.0, 1.4),
      ('set', 4.0, 1.4),
      ('ramp', 4.0, 2.0),
    ]);
  });

  test('binaural beats left in the start state become a Binaural beats clip, which says the same', () {
    final doc = _d(
      [
        _pic(0, {'kind': 'color', 'rgb': 255}),
        {'t': 10.0, 'type': 'end'},
      ],
      {
        'beats': {'on': true, 'beat_hz': 5.0, 'carrier_hz': 110.0, 'glide_s': 8.0},
        'mix': {'beats_vol': 0.1, 'voice_vol': 1.2},
        'fx': {'vignette': 0.6},
      },
    );
    final clips = ClipDoc.fromTimeline(doc);
    final fx = clips.clips.singleWhere((c) => c.kind == ClipKind.effect);
    expect(fx.cue['effect'], 'beats');
    expect((fx.cue['params'] as Map)['beats.beat_hz'], 5.0);
    expect((fx.cue['params'] as Map)['mix.beats_vol'], 0.1);
    expect(fx.length, isNull); // to the end of the recording
    // what isn't beats stays where it was
    expect(clips.start.containsKey('beats'), isFalse);
    expect(clips.start['mix'], {'voice_vol': 1.2});
    expect(clips.start['fx'], {'vignette': 0.6});
    // and the recording sounds the same: the same beats settings at any moment
    final out = clips.toTimeline();
    for (final t in [0.0, 5.0]) {
      final a = previewAt(doc, t).values, b = previewAt(out, t).values;
      for (final k in ['beats.on', 'beats.beat_hz', 'beats.carrier_hz', 'beats.glide_s', 'mix.beats_vol', 'mix.voice_vol']) {
        expect(b[k], a[k], reason: '$k at $t');
      }
    }
    // kept once, it is found again as the same clip and not made a second time
    expect(ClipDoc.fromTimeline(out).clips.where((c) => c.kind == ClipKind.effect), hasLength(1));
  });

  test('background noise in the start state becomes a noise clip of its own', () {
    final doc = _d(
      [
        {'t': 10.0, 'type': 'end'},
      ],
      {
        'beats': {'bg_color': 'engine'},
        'mix': {'noise_vol': 0.4, 'voice_vol': 1.2},
      },
    );
    final clips = ClipDoc.fromTimeline(doc);
    final fx = clips.clips.singleWhere((c) => c.kind == ClipKind.effect);
    expect(fx.cue['effect'], 'noise');
    expect(clips.start.containsKey('beats'), isFalse);
    expect(clips.start['mix'], {'voice_vol': 1.2});
    final out = clips.toTimeline();
    for (final k in ['mix.noise_vol', 'beats.bg_color', 'mix.voice_vol']) {
      expect(previewAt(out, 5).values[k], previewAt(doc, 5).values[k], reason: k);
    }
    expect(previewAt(out, 5).values['beats.on'], isNot(true));
    expect(hasBeats(out), isTrue); // the preview makes its sound
  });

  group('what the authoring tool writes', () {
    test('a picture\'s motion is made into tagged settings, and is read back as the picture\'s own motion', () {
      final doc = _d([
        {
          ..._pic(0, {'kind': 'image', 'file': 'media/a.png', 'layout': 'mono'}),
          'motion': {
            'from': {'zoom': 1.0},
            'to': {'zoom': 1.2, 'x': 0.5},
          },
        },
        {'t': 10.0, 'type': 'end'},
      ]);
      final out = ClipDoc.fromTimeline(doc).toTimeline();
      final mg = [for (final e in out.events) if (e['mg'] == true) e];
      expect([for (final e in mg) '${e['type']} ${e['path']}'], [
        'set image.zoom',
        'ramp image.zoom',
        'set image.x',
        'ramp image.x',
        'set image.y',
      ]);
      expect(mg[1]['to'], 1.2);
      expect(mg[1]['s'], 10.0);
      final picAt = out.events.indexWhere((e) => e['type'] == 'picture');
      expect(out.events.indexOf(mg.first) > picAt, isTrue, reason: 'the move comes after its picture');
      // reading it back: the tagged cues are not clips of their own, the move is on the picture
      final back = ClipDoc.fromTimeline(out);
      expect(back.clips.where((c) => c.kind == ClipKind.look), isEmpty);
      final pic = back.clips.singleWhere((c) => c.kind == ClipKind.visual);
      expect((pic.cue['motion'] as Map)['to'], {'zoom': 1.2, 'x': 0.5});
      expect(back.toTimeline().toText(), out.toText());
    });

    test('effect cues written outside the editor (a fade in from black) are read as an effect clip', () {
      // exactly what tools/hivesight-sender/effects.py writes for {dim, t 0, length 3, fx.fade 0, fade_out 3}
      final doc = _d([
        {
          't': 0.0,
          'type': 'set',
          'path': 'fx.fade',
          'value': 0.0,
          'fxg': 1,
          'fxclip': {
            'kind': 'effect',
            'start': 0.0,
            'length': 3.0,
            'cue': {
              'type': 'effect',
              'effect': 'dim',
              'params': {'fx.fade': 0.0},
            },
            'fadeOut': 3.0,
          },
        },
        {'t': 0.0, 'type': 'ramp', 'path': 'fx.fade', 'to': 1.0, 's': 3.0, 'fxg': 1},
        {'t': 3.0, 'type': 'set', 'path': 'fx.fade', 'value': 1.0, 'fxg': 1},
        {'t': 10.0, 'type': 'end'},
      ]);
      final clips = ClipDoc.fromTimeline(doc);
      expect(clips.clips.where((c) => c.kind == ClipKind.look), isEmpty);
      final fx = clips.clips.singleWhere((c) => c.kind == ClipKind.effect);
      expect((fx.cue['effect'], fx.length, fx.fadeOut), ('dim', 3.0, 3.0));
      // and the editor writes it back as the same settings
      final out = clips.toTimeline().events.where((e) => e['path'] == 'fx.fade').toList();
      expect([for (final e in out) (e['type'], e['value'] ?? e['to'], e['t'])], [
        ('set', 0.0, 0.0),
        ('ramp', 1.0, 0.0),
        ('set', 1.0, 3.0),
      ]);
    });
  });
}
