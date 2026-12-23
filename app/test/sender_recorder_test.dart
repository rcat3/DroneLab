import 'package:dronelab/comm/sender/recorder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the recorder keeps what a recording may hold, as the Python recorder does', () {
    var now = 100.0;
    final state = {
      'fx': {'fade': 1.0},
      'voice': {'gain': 3},
      'switch': {'effect': 'dissolve', 'secs': 2.0},
    };
    final words = <int, Map<String, dynamic>>{
      1: {'type': 'words', 'layer': 1, 'text': 'hello'},
    };
    final r = Recorder(state, words, clock: () => now);
    r.start(onAir: {'kind': 'file', 'path': 'C:\\v\\a b.mp4', 'layout': 'sbs'}, videoPaused: true);
    now = 101.0;
    r.tap({'type': 'set', 'path': 'fx.fade', 'value': 0.5, 'ref': 3});
    r.tap({'type': 'set', 'path': 'voice.gain', 'value': 9}); // not a recordable section
    r.tap({'type': 'set', 'path': 'media.paused', 'value': false});
    r.tap({'type': 'ramp', 'path': 'fx.fade', 'to': 0, 's': 4});
    r.tap({'type': 'toys', 'to': 'a', 'v': 'QA=='});
    r.tap({'type': 'toys', 'to': 'b', 'v': 'QA=='}); // a second Vessel: not kept
    r.tap({'type': 'words_clear', 'layers': [1]});
    now = 105.5;
    final t = r.stop();
    final ev = (t['events'] as List).cast<Map>();
    expect(t['start'], {'fx': {'fade': 1.0}});
    expect(ev.map((e) => e['type']), ['words', 'picture', 'video', 'set', 'video', 'ramp', 'toys', 'words_clear', 'end']);
    expect(ev[1]['source'], {'kind': 'file', 'layout': 'sbs', 'file': 'media/01-a_b.mp4'});
    expect(ev[1]['transition'], {'effect': 'cut', 's': 0});
    expect(ev.last['t'], 5.5);
    expect(r.media, {'media/01-a_b.mp4': 'C:\\v\\a b.mp4'});
  });
}
