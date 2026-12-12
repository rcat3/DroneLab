import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/comm/comm_controller.dart';
import 'package:dronelab/comm/rules.dart';
import 'package:dronelab/comm/sharing_rules.dart';
import 'package:dronelab/ui/permissions_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The background service's plugin isn't there in tests
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'), (_) async => false);

  late CommController comm;
  setUp(() => comm = CommController());
  Finder switchIn(String key) => find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Switch));

  Future<void> show(WidgetTester tester, int cls) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: PermissionsPage(comm: comm, feature: cls)));
    await tester.pump();
  }

  testWidgets('E-stim shows its turn rule; Timed has seconds, and changing them is kept in the rules', (tester) async {
    await show(tester, RuleClass.estim);
    expect(find.text('> TAKING TURNS, E-STIM'), findsOneWidget);
    expect(find.byKey(const ValueKey('turns-seconds+10')), findsOneWidget, reason: 'E-stim starts Timed, 60 s');
    expect(find.text('60 s'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('turns-seconds+10')));
    await tester.pump();
    expect(comm.permissions.rules.sharing.own(Capabilities.estim).seconds, 70);
    await tester.tap(find.byKey(const ValueKey('turns-senders+1')));
    await tester.pump();
    expect(comm.permissions.rules.sharing.own(Capabilities.estim).senders, 2);
  });

  testWidgets('Vibe starts open: no seconds or count until a rule is picked', (tester) async {
    await show(tester, RuleClass.vibe);
    expect(find.text('> TAKING TURNS, VIBE'), findsOneWidget);
    expect(find.byKey(const ValueKey('turns-seconds+10')), findsNothing);
    expect(find.byKey(const ValueKey('turns-senders+1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('turns-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('One at a time, until they leave').last);
    await tester.pumpAndSettle();
    expect(comm.permissions.rules.sharing.own(Capabilities.vibe).mode, TurnMode.leave);
    expect(find.byKey(const ValueKey('turns-senders+1')), findsOneWidget);
    expect(find.byKey(const ValueKey('turns-seconds+10')), findsNothing);
  });

  testWidgets('Same rule for everything takes the rule shown, and is one rule on every class', (tester) async {
    await show(tester, RuleClass.estim);
    await tester.tap(switchIn('turns-one-rule'));
    await tester.pump();
    final s = comm.permissions.rules.sharing;
    expect(s.oneRule, isTrue);
    expect(s.all.mode, TurnMode.timed);
    expect(find.text('> TAKING TURNS, ALL TOYS'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('turns-seconds-10')));
    await tester.pump();
    expect(s.ruleFor(Capabilities.vibe).seconds, 50, reason: 'every class has the one rule');
    expect(s.own(Capabilities.estim).seconds, 60, reason: 'the classes keep their own for when it is turned off');
  });

  testWidgets('on a narrow phone the choice has a line of its own, wide enough to read', (tester) async {
    tester.view.physicalSize = const Size(360, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: PermissionsPage(comm: comm, feature: RuleClass.estim)));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(const ValueKey('turns-mode'))).width, greaterThan(280));
    expect(tester.getTopLeft(find.byKey(const ValueKey('turns-mode'))).dy,
        greaterThan(tester.getBottomLeft(find.text('When several people send')).dy - 1));
  });

  testWidgets('a STOP from others can be turned off', (tester) async {
    await show(tester, RuleClass.estim);
    expect(comm.permissions.rules.sharing.stopFromOthers, isTrue);
    await tester.tap(switchIn('turns-stop-others'));
    await tester.pump();
    expect(comm.permissions.rules.sharing.stopFromOthers, isFalse);
  });

  test('ending a turn makes the sender free of it and stops what they set', () {
    comm.arbiter.admit(Capabilities.estim, 'aa', 'Alice', DateTime.now().millisecondsSinceEpoch);
    expect(comm.arbiter.holds('aa'), isTrue);
    expect(comm.endTurn('aa'), isTrue);
    expect(comm.arbiter.holds('aa'), isFalse);
    expect(comm.endTurn('aa'), isFalse);
  });
}
