import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/toys/share_battery.dart';
import 'package:dronelab/toys/share_messages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const lush = DeviceBattery(Capabilities.vibe, 'Lush', 62, 1);
  const box = DeviceBattery(Capabilities.estim, 'E-stim box', 80);
  const fresh = ShareWatch({Capabilities.vibe: 0, Capabilities.estim: 0});
  const still = ShareWatch({Capabilities.vibe: 2, Capabilities.estim: 2});

  test('the message there and back, cut to fit', () {
    expect(ShareBattery.parse(const ShareBattery([lush, box]).encode())!.devices, [lush, box]);
    expect(ShareBattery.parse(const ShareBattery([lush, box]).encode(maxLen: 20))!.devices, [lush]);
  });

  test('a watcher hears of what they may control, when it changes and now and then', () {
    var now = 1000;
    var devices = [lush, box];
    final may = <int>{Capabilities.vibe};
    final told = <List<DeviceBattery>>[];
    final host = BatteryHost(
        send: (_, what) => told.add(ShareBattery.parse(what)!.devices),
        clock: () => now,
        devices: () => devices,
        allowed: (_, cls) => may.contains(cls));

    host.onWatch('a', 'a', fresh);
    expect(told, [
      [lush]
    ]);
    now += 30000;
    host.onWatch('a', 'a', still);
    host.tick();
    expect(told.length, 1, reason: 'nothing new');

    may.add(Capabilities.estim);
    host.tick();
    expect(told.last, [lush, box]);
    devices = [const DeviceBattery(Capabilities.vibe, 'Lush', 61, 1), box];
    host.tick();
    expect(told.last.first.battery, 61);

    now += 30000;
    host.onWatch('a', 'a', still);
    now += 30000;
    host.onWatch('a', 'a', still);
    expect(told.length, 4, reason: 'said again after a minute');

    may.clear();
    host.tick();
    expect(told.last, isEmpty, reason: 'permission gone: taken back');

    host.onWatch('a', 'a', const ShareWatch({}));
    may.add(Capabilities.vibe);
    host.tick();
    expect(told.length, 5, reason: 'left');
  });

  test('someone with no permission is told nothing', () {
    var sent = 0;
    BatteryHost(send: (_, _) => sent++, clock: () => 0, devices: () => [lush], allowed: (_, _) => false)
        .onWatch('a', 'a', fresh);
    expect(sent, 0);
  });
}
