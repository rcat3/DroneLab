import 'dart:io';
import 'dart:typed_data';

import 'package:dronelab/comm/board_protocol.dart';

import 'package:dronelab/toys/estim_calibration.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:dronelab/toys/phone_estim.dart';
import 'package:dronelab/ui/estim_stop_overlay.dart';
import 'package:dronelab/ui/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'estim_fakes.dart';

class _App extends ChangeNotifier {
  void ping() => notifyListeners();
}

void main() {
  final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());
  var now = 1000;
  late PhoneEstim estim;
  final appChanges = _App();   // stands for the app's controller
  final float = find.byKey(const ValueKey('estim-float'));

  setUp(() async {
    now = 1000;
    final radio = FakeRadio();
    estim = PhoneEstim(lib, radio: radio, clock: () => now)..gather = const Duration(milliseconds: 20);
    estim.calibrate(const EstimCalibration(min: 10, max: 60), const EstimCalibration(min: 10, max: 60));
    await estim.find(window: const Duration(seconds: 2));
    for (var t = 0; t < 500; t += 25) {
      now += 25;
      estim.engine?.tick(now);
    }
  });
  tearDown(() => estim.dispose());

  Widget overlay(PhoneEstim? Function() box, Widget child) => EstimStopOverlay(
        changes: appChanges,
        listen: () => Listenable.merge([if (box() != null) box()!]),
        active: () => box()?.active ?? false,
        locked: () => box()?.locked ?? false,
        stop: () => box()?.stopByWearer(),
        allow: () => box()?.allow(),
        child: child,
      );

  Widget app(Widget body) => MaterialApp(
        builder: (context, child) => overlay(() => estim, child!),
        home: Scaffold(body: body),
      );

  void play() => estim.engine!
    ..setPreset('intense')
    ..setLevels(0.5, 0.5);

  testWidgets('a floating STOP shows while E-stim plays, stops it and then asks to allow commands', (tester) async {
    await tester.pumpWidget(app(const SizedBox()));
    expect(float, findsNothing);
    play();
    estim.engine!.tick(now += 25);
    // The periodic tick tells the screen
    estim.notifyListeners();
    await tester.pump();
    expect(float, findsOneWidget);
    expect(find.text('STOP'), findsOneWidget);
    await tester.tap(float);
    await tester.pump();
    expect(estim.locked, true);
    expect(estim.active, false);
    expect(find.text('TAP TO ALLOW'), findsOneWidget, reason: 'it stays, to allow commands again');
    await tester.tap(float);
    await tester.pump();
    expect(estim.locked, false);
    expect(float, findsNothing);
  });

  testWidgets("it shows even though the box was made after the app's first screen", (tester) async {
    PhoneEstim? made;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => overlay(() => made, child!),
      home: const Scaffold(body: SizedBox()),
    ));
    made = estim;
    appChanges.ping();
    play();
    estim.notifyListeners();
    await tester.pump();
    expect(float, findsOneWidget);
  });

  testWidgets('it can be dragged out of the way', (tester) async {
    await tester.pumpWidget(app(const SizedBox()));
    play();
    estim.notifyListeners();
    await tester.pump();
    final before = tester.getCenter(float);
    await tester.drag(float, const Offset(-120, -200));
    await tester.pump();
    final after = tester.getCenter(float);
    expect(after.dx, lessThan(before.dx - 100));
    expect(after.dy, lessThan(before.dy - 150));
    expect(estim.locked, false, reason: 'dragging is not a press');
  });

  testWidgets("a STOP on a screen that's kept but not showing (tickers off) doesn't hide it", (tester) async {
    var tab = 1;
    late StateSetter set;
    await tester.pumpWidget(app(StatefulBuilder(builder: (context, setState) {
      set = setState;
      return TickerMode(enabled: tab == 0, child: HasStopButton(child: StopBar(onPressed: () {})));
    })));
    await tester.pump();
    play();
    estim.notifyListeners();
    await tester.pump();
    expect(float, findsOneWidget, reason: 'its STOP is out of sight');
    set(() => tab = 0);
    await tester.pump();
    await tester.pump();
    expect(float, findsNothing);
  });

  testWidgets('a screen with its own STOP in front hides it', (tester) async {
    await tester.pumpWidget(app(HasStopButton(child: StopBar(onPressed: () {}))));
    await tester.pump();
    play();
    estim.notifyListeners();
    await tester.pump();
    expect(float, findsNothing);
    // Another screen over it: its STOP is out of sight, so the floating one is back
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: SizedBox())));
    await tester.pumpAndSettle();
    expect(float, findsOneWidget);
    nav.pop();
    await tester.pumpAndSettle();
    expect(float, findsNothing);
  });

  test("the unit's remote as STOP: the mic message asks for it, and the unit's report is read", () {
    expect(micMessage(phone: false), [0x18, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
    expect(micMessage(phone: true, buttonStop: true)[1], 1 | 8);
    expect(micMessage(phone: false, buttonStop: true, stopKey: 0x01020304, talkKey: 5), [0x18, 8, 4, 3, 2, 1, 5, 0, 0, 0]);
    expect(micMessage(phone: false, learn: true)[1], 16);
    final key = parseBoardMessage(Uint8List.fromList([0x18, 0, 4, 3, 2, 1])) as TalkHeld;
    expect(key.key, 0x01020304);
    expect(buttonMessage(RemoteButtonAction.pair), [0x20, 1]);
    expect(buttonMessage(RemoteButtonAction.forget), [0x20, 3]);
    final st = parseBoardMessage(Uint8List.fromList([0x20, 4, ...'AB Shutter3'.codeUnits])) as RemoteButton;
    expect((st.state, st.name, st.paired, st.pairing), (RemoteButtonState.connected, 'AB Shutter3', true, false));
    final looking = parseBoardMessage(Uint8List.fromList([0x20, 5])) as RemoteButton;
    expect((looking.pairing, looking.paired, looking.name), (true, false, ''));
    final held = parseBoardMessage(Uint8List.fromList([0x18, 3])) as TalkHeld;
    expect((held.held, held.button), (true, true));
    final down = parseBoardMessage(Uint8List.fromList([0x18, 2])) as TalkHeld;
    expect((down.held, down.button), (false, true));
    final old = parseBoardMessage(Uint8List.fromList([0x18, 1])) as TalkHeld;
    expect((old.held, old.button), (true, false));
  });
}
