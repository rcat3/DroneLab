import 'dart:io';

import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/toys/estim_generator.dart';
import 'package:dronelab/toys/phone_estim.dart';
import 'package:dronelab/ui/estim_control.dart';
import 'package:dronelab/ui/estim_setup_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'estim_fakes.dart';

void main() {
  final lib = EstimLibrary.parse(File('lib/toys/estim_presets.json').readAsStringSync());
  final presets = [for (final p in lib.presets) if (p.mk312Mode != null) p];

  group('the Control page E-STIM tab', () {
    late List<(List<int>, bool)> sent;
    late EstimSender sender;

    setUp(() {
      sent = [];
      sender = EstimSender(
        make: (c) => c,
        send: (cmd, {bool log = true}) => sent.add((cmd.what.toList(), log)),
      );
    });
    // The sender's timers must be gone before the test ends
    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      sender.dispose();
    }

    Future<void> show(WidgetTester tester, {bool canSend = true}) => tester.pumpWidget(MaterialApp(
        home: Scaffold(body: EstimControlTab(sender: sender, presets: presets, canSend: canSend))));

    testWidgets('a button press sends the level one step up or down, and once more after', (tester) async {
      await show(tester);
      await tester.tap(find.byKey(const ValueKey('estim-level-0+1')));
      await tester.pump();
      expect(sent, isNotEmpty);
      final first = sent.first.$1;
      expect(first[0], OthersCommand.estimSet);
      expect(first[1], 1, reason: 'one step up from 0');
      expect(first[2], 0);
      expect(first[3], 0x76, reason: 'Waves to start with');
      expect(first[4], 128);
      await tester.pump(const Duration(milliseconds: 400));
      final after = sent.length;
      await tester.pump(estimAgainAfter + const Duration(milliseconds: 100));
      expect(sent.length, greaterThan(after - 1));
      expect(sent.last.$2, false, reason: 'the repeat is not logged again');
      expect(sent.last.$1[1], 1);
      await tester.tap(find.byKey(const ValueKey('estim-level-0+5')));
      await tester.pump();
      expect(sent.last.$1[1], 6);
      await tester.tap(find.byKey(const ValueKey('estim-level-0-1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('estim-level-0-5')));
      await tester.pump();
      expect(sender.levels[0], 0, reason: 'never below 0');
      expect(find.byKey(const ValueKey('estim-level-0-5')).evaluate().isNotEmpty, true);
      // 100 is the top
      sender.levels[0] = 98;
      sender.changed(done: true);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('estim-level-0+5')));
      await tester.pump();
      expect(sender.levels[0], 100);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('estim-level-0+1'))).onPressed, isNull);
      await finish(tester);
    });

    testWidgets('the effect has step buttons: 1 and 10 at a time, within 0 and 255', (tester) async {
      await show(tester);
      expect(find.byType(Slider), findsNothing);
      expect(tester.widget<Text>(find.byKey(const ValueKey('estim-effectvalue'))).data, '128');
      await tester.tap(find.byKey(const ValueKey('estim-effect+1')));
      await tester.pump();
      expect(sender.effect, 129);
      expect(sent.last.$1[4], 129);
      await tester.tap(find.byKey(const ValueKey('estim-effect-10')));
      await tester.pump();
      expect(sender.effect, 119);
      sender.effect = 250;
      sender.changed(done: true);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('estim-effect+10')));
      await tester.pump();
      expect(sender.effect, 255);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('estim-effect+1'))).onPressed, isNull);
      await finish(tester);
    });

    testWidgets('a preset chip sends the preset by its MK-312 mode number', (tester) async {
      await show(tester);
      await tester.tap(find.text('INTENSE'));
      await tester.pump();
      expect(sent.last.$1[0], OthersCommand.estimSet);
      expect(sent.last.$1[3], 0x7A);
      await tester.tap(find.text('TORMENT'));
      await tester.pump();
      expect(sent.last.$1[3], 0x84);
      await finish(tester);
    });

    testWidgets('every preset a command can name is offered, and not the calibration wave', (tester) async {
      await show(tester);
      expect(find.text('CALIBRATION'), findsNothing);
      for (final n in ['WAVES', 'STROKE', 'CLIMB', 'COMBO', 'INTENSE', 'RHYTHM', 'TOGGLE', 'ORGASM', 'RANDOM 1', 'RANDOM 2', 'TORMENT']) {
        expect(find.text(n), findsOneWidget, reason: n);
      }
      await finish(tester);
    });

    testWidgets('STOP sends the e-stim stop, puts the levels to 0 and says so, and is sent again', (tester) async {
      await show(tester);
      await tester.tap(find.byKey(const ValueKey('estim-level-1+5')));
      await tester.pump();
      expect(sender.levels[1], 5);
      sender.stop();
      await tester.pump();
      expect(sent.last.$1, [OthersCommand.estimStop]);
      expect(sender.levels, [0.0, 0.0]);
      expect(sender.stopped, true);
      final n = sent.length;
      await tester.pump(estimAgainAfter + const Duration(milliseconds: 100));
      expect(sent.length, n + 1);
      expect(sent.last.$1, [OthersCommand.estimStop]);
      expect(sent.last.$2, false);
      // A new level takes it out of STOPPED
      sender.levels[0] = 20;
      sender.changed(done: true);
      expect(sender.stopped, false);
      await finish(tester);
    });

    testWidgets('with nobody to send to, nothing moves or sends', (tester) async {
      await show(tester, canSend: false);
      await tester.tap(find.byKey(const ValueKey('estim-level-0+5')));
      await tester.tap(find.text('INTENSE'));
      await tester.pump(const Duration(seconds: 3));
      expect(sent, isEmpty);
    });
  });

  group('Setup: E-stim', () {
    late FakeRadio radio;
    late PhoneEstim estim;
    var now = 1000;

    setUp(() {
      now = 1000;
      radio = FakeRadio();
      estim = PhoneEstim(lib, radio: radio, clock: () => now)
        ..gather = const Duration(milliseconds: 20)
        ..safetyVersion = estimSafetyVersion;
    });
    // The box's own ticker must be stopped before the test ends: after the page has gone
    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      estim.dispose();
    }

    void tick(int ms) {
      for (var t = 0; t < ms; t += 25) {
        now += 25;
        estim.engine?.tick(now);
      }
    }

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: EstimSetupPage(estim: estim)));
    }

    Future<void> connect(WidgetTester tester) async {
      await tester.tap(find.text('Look for it'));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(estim.link, EstimLink.connected);
    }

    Future<void> startTest(WidgetTester tester) async {
      await tester.tap(find.text('Set them'));
      await tester.pumpAndSettle();
      expect(find.text('Before you start'), findsOneWidget);
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(estim.testing, true);
    }

    testWidgets('nothing is set to start with, and it says so', (tester) async {
      await open(tester);
      expect(find.text('Look for it'), findsOneWidget);
      await connect(tester);
      expect(find.text('Not set'), findsOneWidget);
      expect(find.text('Nothing plays until you have set them'), findsOneWidget);
      expect(estim.ready, false);
      await finish(tester);
    });

    testWidgets('cancelling the warning starts nothing', (tester) async {
      await open(tester);
      await connect(tester);
      await tester.tap(find.text('Set them'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(estim.testing, false);
      expect(radio.box.a, 0);
      await finish(tester);
    });

    testWidgets('the test starts at 0 and the limit and feel buttons need a strength', (tester) async {
      await open(tester);
      await connect(tester);
      await startTest(tester);
      expect(estim.testA, 0);
      expect(radio.box.a, 0);
      expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'THIS IS MY LIMIT').first).onPressed, isNull);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Done')).onPressed, isNull);
      await finish(tester);
    });

    testWidgets('raise a channel, mark where it is felt and the limit, done: the limits are set', (tester) async {
      await open(tester);
      await connect(tester);
      await startTest(tester);
      Future<void> up(int n) async {
        for (var i = 0; i < n; i++) {
          await tester.tap(find.byKey(const ValueKey('estim-test-0+1')));
          await tester.pump();
        }
        await tester.pump();
      }

      await up(7);
      final felt = estim.testA;
      expect(felt, 7);
      tick(5000);
      expect(radio.box.a, felt, reason: 'the box follows, at the ramp limit');
      await tester.tap(find.text('I FEEL IT').first);
      await tester.pump();
      expect(find.byKey(const ValueKey('estim-test-0+5')), findsNothing, reason: 'finding limits goes by 1');
      expect(find.byKey(const ValueKey('estim-test-0-5')), findsNothing);
      await up(10);
      final limit = estim.testA;
      expect(limit, 17);
      await tester.tap(find.text('THIS IS MY LIMIT').first);
      await tester.pump();
      expect(estim.testA, 0, reason: 'the channel goes back to 0 at its limit');
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(estim.calibrated, true);
      expect(estim.testing, false);
      expect(estim.calA.max, limit);
      expect(estim.calA.min, felt);
      expect(estim.calB.isSet, false, reason: 'a channel with no limit stays off');
      expect(find.text('Set for this time'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('STOP in the test sets the strength to 0 at once', (tester) async {
      await open(tester);
      await connect(tester);
      await startTest(tester);
      await tester.tap(find.byKey(const ValueKey('estim-test-0+1')));
      await tester.pump();
      tick(5000);
      expect(radio.box.a > 0, true);
      await tester.tap(find.text('STOP'));
      await tester.pump();
      expect(radio.box.a, 0);
      expect(estim.testA, 0);
      await finish(tester);
    });

    testWidgets('leaving the page mid-test ends it, silent and not set', (tester) async {
      await open(tester);
      await connect(tester);
      await startTest(tester);
      await tester.tap(find.byKey(const ValueKey('estim-test-0+1')));
      await tester.pump();
      tick(5000);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      expect(estim.testing, false);
      expect(estim.calibrated, false);
      expect(radio.box.a, 0);
      await finish(tester);
    });

    testWidgets('a box that is not there says so', (tester) async {
      radio.failConnect = true;
      await open(tester);
      await tester.tap(find.text('Look for it'));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(find.text("Couldn't connect to it"), findsOneWidget);
    });

    testWidgets('several boxes in range: it lists them and connects to the one picked', (tester) async {
      radio.inRange = ['C2:7E:77:E0:DA:12', 'D1:00:11:22:33:44'];
      await open(tester);
      await tester.tap(find.text('Look for it'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(estim.link, EstimLink.off);
      expect(find.textContaining('WHICH ONE'), findsOneWidget);
      expect(find.text('Use this'), findsNWidgets(2));
      await tester.tap(find.text('Use this').last);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      expect(estim.link, EstimLink.connected);
      expect(radio.connected, ['D1:00:11:22:33:44']);
      expect(find.textContaining('WHICH ONE'), findsNothing);
      await finish(tester);
    });

    testWidgets('nothing is offered until the safety notes are agreed, then they stay readable', (tester) async {
      estim.safetyVersion = 0;
      int? saved;
      estim.onSafetyChanged = (v) => saved = v;
      await open(tester);
      expect(find.text('Look for it'), findsNothing);
      await tester.tap(find.text('Read'));
      await tester.pumpAndSettle();
      expect(find.text('E-stim safety'), findsOneWidget);
      expect(find.textContaining('Never let the two pads'), findsOneWidget);
      await tester.tap(find.text('I have read these, understand the risks and accept them'));
      await tester.pumpAndSettle();
      expect(estim.safetyAgreed, true);
      expect(saved, estimSafetyVersion);
      expect(find.text('Look for it'), findsOneWidget);
      // Readable again, with nothing to agree to
      await tester.tap(find.text('Read'));
      await tester.pumpAndSettle();
      expect(find.text('I have read these, understand the risks and accept them'), findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      estim.dispose();
    });
  });
}
