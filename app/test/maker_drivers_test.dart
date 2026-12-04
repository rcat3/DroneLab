import 'package:dronelab/toys/kiiroo_driver.dart';
import 'package:dronelab/toys/magic_motion_driver.dart';
import 'package:dronelab/toys/phone_toys.dart';
import 'package:dronelab/toys/toy_driver.dart';
import 'package:dronelab/toys/wevibe_driver.dart';
import 'package:flutter_test/flutter_test.dart';

class BytesLink implements ToyLink {
  final sent = <List<int>>[];
  @override
  bool send(List<int> data) {
    sent.add(List.of(data));
    return true;
  }
}

/// Connects a toy as the host does, and runs it to ready.
(Toy, ToySession, BytesLink) connect(ToyDriver d, String name) {
  final toy = Toy('AA:BB:CC:DD:EE:FF', name, d)..state = ToyState.connected;
  final link = BytesLink();
  final s = d.start(toy, link);
  var t = 1000;
  while (!s.identify(t)) {
    t += 120;
  }
  return (toy, s, link);
}

void main() {
  test('every maker claims its own names, and no other', () {
    expect(const WeVibeDriver().claims('Sync'), isTrue);
    expect(const WeVibeDriver().claims('Flamingo'), isFalse);
    expect(const MagicMotionDriver().claims('Smart Mini Vibe9'), isTrue);
    expect(const MagicMotionDriver().claims('nyx'), isTrue);
    expect(const KiirooDriver().claims('OhMiBod LUMEN'), isTrue);
    expect(const KiirooDriver().claims('LVS-Edge'), isFalse);
    expect(toyDrivers.length, 4);
  });

  test('services and characteristics', () {
    const w = WeVibeDriver();
    expect(w.service('f000bb03-0451-4000-b000-000000000000'), isTrue);
    expect(w.service('f000bb04-0451-4000-b000-000000000000'), isFalse);
    expect(w.characteristics('f000bb03-0451-4000-b000-000000000000')?.send, 'f000c000-0451-4000-b000-000000000000');
    const m = MagicMotionDriver();
    expect(m.service('78667579-7b48-43db-b8c5-7928a6b0a335'), isTrue);
    const k = KiirooDriver();
    expect(k.service('88f82580-0000-01e6-aace-0002a5d5c51b'), isTrue);
    expect(k.service('1900'), isTrue);
    expect(k.service('A0D70001-4C16-4BA7-977A-D394920E13A3'), isTrue);
    expect(k.characteristics('00001900-0000-1000-8000-00805f9b34fb')?.send, '00001902-0000-1000-8000-00805f9b34fb');
  });

  test('We-Vibe: a 4-bit toy starts up, then takes levels', () {
    final (toy, s, link) = connect(const WeVibeDriver(), 'Sync');
    expect(link.sent, [
      [0x0f, 0x03, 0x00, 0x99, 0x00, 0x03, 0x00, 0x00],
      [0x0f, 0, 0, 0, 0, 0, 0, 0],
    ]);
    expect(toy.outputs.length, 2);
    toy.outputs[0].level = 5;
    toy.outputs[1].level = 2;
    s.poll(2000);
    expect(link.sent.last, [0x0f, 0x03, 0x00, 2 | (5 << 4), 0, 0x03, 0, 0]);
    s.stop();
    expect(link.sent.last, [0x0f, 0, 0, 0, 0, 0, 0, 0]);
  });

  test('We-Vibe: 8-bit and Chorus layouts', () {
    var (toy, s, link) = connect(const WeVibeDriver(), 'Vector');
    toy.outputs[0].level = 4;
    s.poll(5000);
    expect(link.sent.last, [0x0f, 0x03, 0x00, 3, 7, 0x01, 0, 0]);
    (toy, s, link) = connect(const WeVibeDriver(), 'Chorus');
    toy.outputs[1].level = 9;
    s.poll(5000);
    expect(link.sent.last, [0x0f, 0x03, 0x00, 0, 9, 0x02, 0, 0]);
  });

  test('Magic Motion: layouts', () {
    var (toy, s, link) = connect(const MagicMotionDriver(), 'Flamingo');
    toy.outputs[0].level = 50;
    s.poll(5000);
    expect(link.sent.last, [0x0b, 0xff, 0x04, 0x0a, 0x32, 0x32, 0, 0x04, 0x08, 50, 0x64, 0]);
    (toy, s, link) = connect(const MagicMotionDriver(), 'Krush');
    toy.outputs[0].level = 10;
    s.poll(5000);
    expect(link.sent.last[4], 0x46);
    (toy, s, link) = connect(const MagicMotionDriver(), 'Eidolon');
    toy.outputs[1].level = 7;
    s.poll(5000);
    expect(link.sent.last, [0x10, 0xff, 0x04, 0x0a, 0x32, 0x0a, 0, 0x04, 0x08, 0, 0x64, 0, 0x04, 0x08, 7, 0x64, 0x01]);
    (toy, s, link) = connect(const MagicMotionDriver(), 'nyx');
    toy.outputs[0].level = 30;
    s.poll(5000);
    expect(link.sent.last[9], 30);
    expect(link.sent.last[14], 30);
  });

  test('Kiiroo: both layouts, sent only when changed', () {
    var (toy, s, link) = connect(const KiirooDriver(), 'Fuse');
    toy.outputs[1].level = 40;
    s.poll(5000);
    expect(link.sent.last, [0, 40, 0]);
    final n = link.sent.length;
    s.poll(6000);
    expect(link.sent.length, n);
    (toy, s, link) = connect(const KiirooDriver(), 'OhMiBod LUMEN');
    toy.outputs[0].level = 60;
    s.poll(5000);
    expect(link.sent.last, [1, 60]);
    s.stop();
    expect(link.sent.last, [1, 0]);
  });
}
