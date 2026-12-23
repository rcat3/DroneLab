import 'dart:convert';
import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/toys/lovense_driver.dart';
import 'package:dronelab/toys/phone_toys.dart';
import 'package:dronelab/toys/toy_driver.dart';
import 'package:dronelab/toys/toy_engine.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeLink implements ToyLink {
  final sent = <String>[];

  /// Whether it takes writes now (a real one's busy while one's going).
  bool busy = false;
  @override
  bool send(List<int> data) {
    if (busy) return false;
    sent.add(ascii.decode(data));
    return true;
  }
}

class FakeRadio implements ToyRadio {
  final links = <String, FakeLink>{};
  final onData = <String, void Function(Uint8List)>{};
  final dropped = <String, void Function()>{};
  void Function(String, String)? found;

  @override
  Future<void> scan(void Function(String id, String name) onFound, {bool ask = true}) async => found = onFound;
  @override
  Future<void> stopScan() async {}
  @override
  Future<ToyLink> connect(Toy toy, void Function(Uint8List) data, void Function() drop) async {
    onData[toy.id] = data;
    dropped[toy.id] = drop;
    return links[toy.id] = FakeLink();
  }

  @override
  Future<void> disconnect(Toy toy) async {}
}

Uint8List reply(String s) => Uint8List.fromList(ascii.encode(s));

void main() {
  test('Lovense names and services', () {
    const d = LovenseDriver();
    expect(d.claims('LVS-Edge'), isTrue);
    expect(d.claims('LOVE-Nora'), isTrue);
    expect(d.claims('Hush'), isFalse);
    expect(d.service('5a300001-0023-4bd4-bbd5-a6920e4c5653'), isTrue);
    expect(d.service('5a300001-0024-4bd4-bbd5-a6920e4c5653'), isTrue);
    expect(d.service('6e400001-b5a3-f393-e0a9-e50e24dcca9e'), isTrue);
    expect(d.service('0000fff0-0000-1000-8000-00805f9b34fb'), isTrue);
    expect(d.service('0000180f-0000-1000-8000-00805f9b34fb'), isFalse);
    expect(lovenseModelFromName('LVS-Z36')?.model, 'Hush');
    expect(lovenseModelFromName('LVS-Edge'), isNull);
  });

  test('Lovense identifies by DeviceType and sends changed levels, one per gap', () {
    final link = FakeLink();
    final toy = Toy('aa:bb:cc:dd:ee:ff', 'LVS-P36', const LovenseDriver());
    final s = const LovenseDriver().start(toy, link);
    expect(s.identify(1000), isFalse);
    expect(link.sent, ['DeviceType;']);
    s.onData(reply('P:37:aabbccddeeff;'));
    expect(s.identify(1100), isTrue);
    expect(toy.model, 'Edge');
    expect(toy.outputs.map((o) => o.kind), [OutputKind.vibrate, OutputKind.vibrate]);
    link.sent.clear();
    s.poll(1100); // the battery first
    expect(link.sent, ['Battery;']);
    s.onData(reply('85;'));
    expect(toy.battery, 85);
    toy.outputs[0].level = 7;
    toy.outputs[1].level = 3;
    s.poll(1150); // inside the gap
    expect(link.sent, ['Battery;']);
    s.poll(1250);
    expect(link.sent, ['Battery;', 'Vibrate1:7;', 'Vibrate2:3;']); // the outputs that changed, together
    toy.outputs[0].level = 9;
    s.poll(1300); // inside the 100 ms gap
    expect(link.sent.length, 3);
    s.poll(1400);
    expect(link.sent.last, 'Vibrate1:9;');
    s.poll(1700); // nothing's changed
    expect(link.sent.length, 4);
    s.stop();
    expect(link.sent.skip(4), ['Vibrate1:0;', 'Vibrate2:0;']);
  });

  test('a stop refused while a write is going is sent again, not forgotten', () {
    final link = FakeLink();
    final toy = Toy('x', 'LVS-S1', const LovenseDriver());
    final s = const LovenseDriver().start(toy, link);
    s.identify(0);
    s.onData(reply('S:1:aa;'));
    s.identify(600);
    s.poll(1000); // battery
    toy.outputs[0].level = 14;
    s.poll(1200);
    expect(link.sent.last, 'Vibrate:14;');
    link.busy = true;
    toy.outputs[0].level = 0;
    s.stop(); // refused
    s.poll(1400);
    expect(link.sent.last, 'Vibrate:14;');
    link.busy = false;
    s.poll(1600);
    expect(link.sent.last, 'Vibrate:0;');
  });

  test('Lovense multi motor models take one command, and the Solace has a range', () {
    final link = FakeLink();
    final toy = Toy('x', 'LVS-U', const LovenseDriver());
    final s = const LovenseDriver().start(toy, link);
    s.identify(0);
    s.onData(reply('U:1:aa;'));
    expect(s.identify(600), isTrue);
    toy.outputs[0].level = 1;
    toy.outputs[2].level = 5;
    s.poll(1000); // battery
    s.poll(1200);
    expect(link.sent.last, 'Mply:1:0:5;');
    final solace = Toy('y', 'LVS-H', const LovenseDriver());
    final l2 = FakeLink();
    final s2 = const LovenseDriver().start(solace, l2);
    s2.identify(0);
    s2.onData(reply('H:1:aa;'));
    s2.identify(600);
    solace.outputs[0].level = 4;
    s2.poll(1000);
    s2.poll(1200);
    solace.outputs[0].level = 0;
    s2.poll(1400);
    expect(l2.sent.skip(2), ['Mply:4:20;', 'Mply:0:0;']);
  });

  test('Lovense falls back to the name when it never answers', () {
    final link = FakeLink();
    final toy = Toy('x', 'LVS-Z36', const LovenseDriver());
    final s = const LovenseDriver().start(toy, link);
    var t = 0;
    var ok = false;
    for (var i = 0; i < 8 && !ok; i++) {
      t += 600;
      ok = s.identify(t);
    }
    expect(ok, isTrue);
    expect(toy.model, 'Hush');
    expect(link.sent.where((c) => c == 'DeviceType;').length, 5);
  });

  test('engine: levels follow the set, scaled to each output', () {
    final e = ToyEngine();
    e.set(0x03, [10, 20, 0, 0, 0, 0]);
    e.tick(0);
    expect(e.channels[0].out, 10);
    expect(e.channels[1].out, 20);
    expect(e.channels[2].out, 0);
    final toy = Toy('x', 'LVS-B', const LovenseDriver())
      ..outputs.addAll([ToyOutput(OutputKind.vibrate, 20)..channel = 0, ToyOutput(OutputKind.air, 3)..channel = 1]);
    e.setOutputs(toy);
    expect(toy.outputs.map((o) => o.level), [10, 3]);
    e.stopAll();
    e.tick(50);
    e.setOutputs(toy);
    expect(toy.outputs.map((o) => o.level), [0, 0]);
  });

  test('engine: a pattern plays, rows by channel, in step', () {
    final e = ToyEngine(finder: (b, h) => b == 'Pulse' ? (row, ms) => ms < 400 ? 1.0 : 0.0 : null);
    e.set(0x03, [20, 20, 0, 0, 0, 0], builtIn: 'Pulse');
    e.tick(1000);
    e.tick(1100);
    expect(e.channels[0].out, 20);
    e.tick(1500);
    expect(e.channels[0].out, 0);
    // A speed of 200 plays it twice as fast
    e.set(0x01, [20, 0, 0, 0, 0, 0], builtIn: 'Pulse', speed: 200);
    e.tick(1600); // restarted: channel 0 already had it, keeps its place
    expect(e.channels[0].patternMs, greaterThan(400));
  });

  test('engine: a custom pattern waits for its hash, then they start together', () {
    var here = false;
    final e = ToyEngine(finder: (b, h) => h == 'aabbccdd11223344' && here ? (row, ms) => 0.5 : null);
    e.set(0x03, [20, 20, 0, 0, 0, 0], hash: 'aabbccdd11223344');
    e.tick(0);
    e.tick(100);
    expect(e.channels[0].out, 0);
    expect(e.channels[0].waitingFor, isNotNull);
    here = true;
    e.tick(200);
    e.tick(300);
    expect(e.channels[0].waitingFor, isNull);
    expect(e.channels[0].out, 10);
    expect(e.channels[1].patternMs, e.channels[0].patternMs);
  });

  test('engine: commands as bytes', () {
    final e = ToyEngine();
    expect(e.apply(OthersCommand.setVibe(0x05, [8, 0, 12, 0, 0, 0]).what), isTrue);
    e.tick(0);
    expect(e.channels[0].out, 8);
    expect(e.channels[2].out, 12);
    expect(e.apply(OthersCommand.stopAll().what), isTrue);
    expect(e.channels[0].level, 0);
    expect(e.apply(Uint8List.fromList([0x10, 1])), isFalse);
  });

  test('host: finds, connects, maps and runs a toy, and stops it', () async {
    final radio = FakeRadio();
    var now = 1000;
    final toys = PhoneToys(radio: radio, clock: () => now);
    await toys.startScan();
    radio.found!('11:22:33:44:55:66', 'LVS-P36');
    radio.found!('11:22:33:44:55:77', 'Some Watch');
    expect(toys.toys.length, 1);
    final toy = toys.toys.single;
    expect(toy.key, '665544332211'); // as the unit says it: the low byte first
    expect(await toys.toggle(toy), isTrue);
    expect(toy.state, ToyState.connecting);
    await Future<void>.delayed(Duration.zero);
    final link = radio.links[toy.id]!;
    toys.tick(now);
    expect(link.sent, ['DeviceType;']);
    radio.onData[toy.id]!(reply('P:37:aa;'));
    now += 600;
    toys.tick(now);
    expect(toy.state, ToyState.connected);
    expect(toy.outputs.map((o) => o.channel), [0, 1]);
    expect(toys.channelsMapped, 0x03);
    expect(toys.apply(OthersCommand.setVibe(0x03, [6, 12, 0, 0, 0, 0]).what), isTrue);
    for (var i = 0; i < 10; i++) {
      now += 120;
      toys.tick(now);
    }
    expect(link.sent, containsAllInOrder(['Vibrate1:6;', 'Vibrate2:12;']));
    toys.stopAll();
    expect(link.sent.last, 'Vibrate2:0;');
    expect(toy.outputs.map((o) => o.level), [0, 0]);
    // The link drops
    radio.dropped[toy.id]!();
    expect(toy.state, ToyState.lost);
    toys.dispose();
  });

  test('host: a toy connected by hand comes back when it is seen again, and one let go does not', () async {
    final radio = FakeRadio();
    var now = 1000;
    final saved = <Set<String>>[];
    final toys = PhoneToys(radio: radio, clock: () => now)..onRememberedChanged = (ids) => saved.add({...ids});
    await toys.startScan();
    radio.found!('11:22:33:44:55:66', 'LVS-P36');
    final toy = toys.toys.single;
    await toys.toggle(toy);
    await Future<void>.delayed(Duration.zero);
    expect(saved.last, {'665544332211'});
    toys.tick(now);
    radio.onData[toy.id]!(reply('P:37:aa;'));
    now += 600;
    toys.tick(now);
    expect(toy.state, ToyState.connected);
    await toys.stopScan();
    // It's turned off: the link drops
    radio.dropped[toy.id]!();
    expect(toy.state, ToyState.lost);
    // A look for remembered toys; it's turned on again and seen
    now += 10000;
    final look = toys.autoWindow(const Duration(milliseconds: 20));
    await Future<void>.delayed(Duration.zero);
    radio.found!('11:22:33:44:55:77', 'LVS-P99'); // someone else's: ignored
    expect(toys.toys.length, 1);
    radio.found!('11:22:33:44:55:66', 'LVS-P36');
    await Future<void>.delayed(Duration.zero);
    expect(toy.state, ToyState.connecting);
    await look;
    // Disconnecting by hand forgets it: it isn't connected to again
    toys.tick(now);
    radio.onData[toy.id]!(reply('P:37:aa;'));
    now += 600;
    toys.tick(now);
    expect(toy.state, ToyState.connected);
    await toys.toggle(toy);
    expect(saved.last, isEmpty);
    now += 1000;
    toys.tick(now);
    expect(toy.state, ToyState.found);
    now += 10000;
    radio.found!('11:22:33:44:55:66', 'LVS-P36');
    await Future<void>.delayed(Duration.zero);
    expect(toy.state, ToyState.found);
    toys.dispose();
  });

  test('host: a unit connecting makes the phone let its toys go, still remembered', () async {
    final radio = FakeRadio();
    var now = 1000;
    final toys = PhoneToys(radio: radio, clock: () => now);
    await toys.startScan();
    radio.found!('11:22:33:44:55:66', 'LVS-P36');
    final toy = toys.toys.single;
    await toys.toggle(toy);
    await Future<void>.delayed(Duration.zero);
    toys.tick(now);
    radio.onData[toy.id]!(reply('P:37:aa;'));
    now += 600;
    toys.tick(now);
    expect(toy.state, ToyState.connected);
    await toys.releaseAll();
    expect(toy.state, ToyState.found);
    expect(toys.remembered, {'665544332211'});
    toys.dispose();
  });

  test('host: a toy connected on the unit is taken over when it is seen with the unit gone', () async {
    final radio = FakeRadio();
    final now = 1000;
    final toys = PhoneToys(radio: radio, clock: () => now);
    toys.rememberFromUnit('665544332211'); // as the unit says it
    final look = toys.autoWindow(const Duration(milliseconds: 20));
    await Future<void>.delayed(Duration.zero);
    radio.found!('11:22:33:44:55:66', 'LVS-P36');
    await Future<void>.delayed(Duration.zero);
    expect(toys.toys.single.state, ToyState.connecting);
    await look;
    toys.forgetFromUnit('665544332211');
    expect(toys.remembered, isEmpty);
    toys.dispose();
  });

  test('host: a remembered toy not seen lately is waiting, and one just seen is not', () async {
    final radio = FakeRadio();
    var now = 100000;
    final toys = PhoneToys(radio: radio, clock: () => now)..autoReconnect = false;
    toys.loadRemembered(['665544332211', 'aa:bb:cc:dd:ee:ff']);
    expect(toys.remembered, {'665544332211'});
    await toys.startScan();
    radio.found!('11:22:33:44:55:66', 'LVS-P36');
    final toy = toys.toys.single;
    expect(toys.waiting(toy), isFalse);
    now += 20000;
    expect(toys.waiting(toy), isTrue);
    radio.found!('11:22:33:44:55:66', 'LVS-P36');
    expect(toys.waiting(toy), isFalse);
    toys.dispose();
  });

  test('host: with automatic reconnecting off, remembered toys are not looked for', () async {
    final radio = FakeRadio();
    final toys = PhoneToys(radio: radio, clock: () => 1000)..autoReconnect = false;
    toys.rememberFromUnit('665544332211');
    await toys.autoWindow(const Duration(milliseconds: 20));
    expect(radio.found, isNull); // no scan was started
    toys.dispose();
  });

  test('host: a mapping from the rules, and no more than three at once', () async {
    final radio = FakeRadio();
    var now = 0;
    final toys = PhoneToys(radio: radio, clock: () => now);
    toys.mapping = () => {'665544332211': [2, -1]};
    await toys.startScan();
    for (var i = 0; i < 4; i++) {
      radio.found!('11:22:33:44:55:6$i', 'LVS-P3$i');
    }
    expect(toys.toys.length, 4);
    for (var i = 0; i < 3; i++) {
      expect(await toys.toggle(toys.toys[i]), isTrue);
    }
    expect(await toys.toggle(toys.toys[3]), isFalse);
    toys.dispose();
  });

  test("the wearer's STOP holds commands off until they allow them, as E-stim's does", () {
    final toys = PhoneToys(radio: FakeRadio(), clock: () => 1000);
    final set = OthersCommand.setVibe(1, [50, 0, 0, 0, 0, 0, 0, 0]).what;
    // Before anything has played, a STOP has nothing to lock out
    toys.stopByWearer();
    expect(toys.locked, isFalse);
    expect(toys.apply(set), isTrue);
    expect(toys.active, isTrue);
    toys.stopByWearer();
    expect(toys.active, isFalse);
    expect(toys.locked, isTrue);
    expect(toys.apply(set), isFalse, reason: 'refused while held');
    expect(toys.apply(OthersCommand.stopAll().what), isTrue, reason: "someone's stop is always taken");
    toys.allow();
    expect(toys.locked, isFalse);
    expect(toys.apply(set), isTrue);
    // The first command after an allow comes up from 0 over a couple of seconds
    toys.engine.tick(1000);
    toys.engine.tick(1500);
    expect(toys.engine.channels[0].out, lessThan(20));
    toys.engine.tick(4000);
    expect(toys.engine.channels[0].out, 20, reason: "all the way up after");
    toys.dispose();
  });
}
