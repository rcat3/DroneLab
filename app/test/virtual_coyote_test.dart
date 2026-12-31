import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:dronelab/toys/phone_estim.dart';
import 'package:dronelab/toys/virtual_coyote.dart';
import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/toys/virtual_coyote_window.dart';
import 'package:dronelab/ui/virtual_estim_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'estim_fakes.dart';

void main() {
  final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());
  var now = 1000;
  late FakeRadio radio;
  late PhoneEstim estim;

  void run(int ms) {
    for (var t = 0; t < ms; t += 25) {
      now += 25;
      estim.engine?.tick(now);
    }
  }

  setUp(() {
    now = 1000;
    radio = FakeRadio();
    estim = PhoneEstim(lib, radio: radio, clock: () => now);
  });
  tearDown(() => estim.dispose());

  const limits = EstimCalibration(min: 10, max: 60);

  test('plays on the virtual box, within its limits, with no radio and nothing remembered', () async {
    estim.calibrate(limits, const EstimCalibration());
    await estim.connect(virtualCoyoteId);
    run(500);
    final box = estim.virtual;
    expect((estim.link, estim.isVirtual, box.a.limit, box.b.limit), (EstimLink.connected, true, 60, 0));
    expect(estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: 0, effect: 128).what), true);
    final preset = lib.presets.firstWhere((p) => p.mk312Mode != null).mk312Mode!;
    estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: preset, effect: 128).what);
    run(5000);
    expect((box.a.strength, box.b.strength, box.streaming), (60, 0, true));
    expect(box.a.trace.any((p) => p.width > 0), true);
    estim.stopAll();
    run(100);
    expect(box.a.strength, 0);
    expect(radio.connected, isEmpty);
    expect(estim.remembered, isNull);
  });

  test('switched off: the link drops and it forgets its strength', () async {
    estim.calibrate(limits, limits);
    await estim.connect(virtualCoyoteId);
    estim.virtual.switchOff();
    expect((estim.link, estim.virtual.connected, estim.virtual.a.strength), (EstimLink.off, false, 0));
  });

  test('limits do not carry between the virtual box and a real one', () async {
    estim.calibrate(limits, limits);
    await estim.connect(virtualCoyoteId);
    expect(estim.calibrated, true);
    await estim.disconnect();
    await estim.connect(radio.inRange.first);
    expect((estim.calibrated, estim.calA.max, estim.remembered), (false, 0, radio.inRange.first));
    estim.calibrate(limits, limits);
    await estim.disconnect();
    await estim.connect(virtualCoyoteId);
    expect((estim.calibrated, estim.remembered), (false, radio.inRange.first));
  });

  test('the traces go on scrolling after a STOP', () async {
    estim.calibrate(limits, limits);
    await estim.connect(virtualCoyoteId);
    run(500);
    estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: 0, effect: 128).what);
    final preset = lib.presets.firstWhere((p) => p.mk312Mode != null).mk312Mode!;
    estim.apply(OthersCommand.setEstim(levelA: 100, levelB: 100, preset: preset, effect: 128).what);
    run(5000);
    estim.stopAll();
    final box = estim.virtual;
    for (var i = 0; i < 60; i++) {
      run(100);
      box.advance();
    }
    expect(box.a.trace.length, VirtualCoyote.history);
    expect(box.a.trace.every((p) => p.width == 0), true);
  });

  test('the battery is read on connecting and again in a while', () async {
    await estim.connect(radio.inRange.first);
    await Future<void>.delayed(Duration.zero);
    expect(estim.battery, 80);
    radio.level = 79;
    // Polled by the box's own timer, on its clock
    now += PhoneEstim.batteryEveryMs;
    await Future<void>.delayed(PhoneEstim.tickEvery * 3);
    expect(estim.battery, 79);
    await estim.disconnect();
    expect(estim.battery, -1);

    await estim.connect(virtualCoyoteId);
    await Future<void>.delayed(Duration.zero);
    final full = estim.virtual.battery;
    expect(estim.battery, full);
    now += 5 * VirtualCoyote.drainMs;
    expect(estim.virtual.battery, full - 5);
    await Future<void>.delayed(PhoneEstim.tickEvery * 3);
    expect(estim.battery, full - 5);
  });

  test('wire values back to rates', () {
    for (final hz in [100, 50, 10, 5, 2]) {
      expect(virtualCoyoteHz(estimFreqToWire(hz)), closeTo(hz, hz * 0.03));
    }
  });

  test('its window is told what it does, and closing either end closes the other', () async {
    Socket? window;
    final lines = <String>[];
    var ended = Completer<void>();
    VirtualCoyoteWindow(estim.virtual, open: (port) async {
      window = await Socket.connect(InternetAddress.loopbackIPv4, port);
      window!.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter())
          .listen(lines.add, onDone: () => ended.complete());
    });
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 150));

    estim.calibrate(limits, limits);
    await estim.connect(virtualCoyoteId);
    await settle();
    final seen = VirtualCoyoteSnapshot.decode(lines.last);
    expect(seen.a.limit, 60);

    await estim.disconnect();
    await ended.future.timeout(const Duration(seconds: 2));

    ended = Completer<void>();
    await estim.connect(virtualCoyoteId);
    await settle();
    window!.destroy();
    await settle();
    expect(estim.link, EstimLink.off);
    expect(estim.virtual.connected, false);
  });

  testWidgets('the window shows the channels and can switch it off', (tester) async {
    var off = false;
    final state = ValueNotifier<VirtualCoyoteSnapshot?>(null);
    await tester.pumpWidget(MaterialApp(home: VirtualCoyoteView(state: state, onSwitchOff: () => off = true)));
    state.value = VirtualCoyoteSnapshot.decode(VirtualCoyoteSnapshot.encode(estim.virtual));
    await tester.pump();
    expect(find.textContaining('strength 0 of'), findsNWidgets(2));
    await tester.tap(find.text('Switch it off'));
    expect(off, true);
    expect(tester.takeException(), isNull);
  });
}
