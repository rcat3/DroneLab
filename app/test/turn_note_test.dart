import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/toys/arbiter.dart';
import 'package:dronelab/toys/share_messages.dart';
import 'package:dronelab/toys/share_view.dart';
import 'package:dronelab/ui/turn_note.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a class we are not allowed has an Ask button, which asks once and goes when allowed', (tester) async {
    final asked = <int>[];
    final view = ShareView(wearerKey: 'aa', send: (_) {}, sendRequest: (r) => asked.add(r.cls));
    addTearDown(view.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: TurnNote(view: view, cls: Capabilities.sounds, audience: 'Sam'))));
    expect(find.byKey(const ValueKey('ask-permission')), findsNothing, reason: 'nothing said while turns are open');
    view.onAccess(const ShareAccess(Capabilities.sounds, 0, Standing.denied, []));
    await tester.pump();
    expect(find.text("You don't have permission to control this yet"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ask-permission')));
    await tester.pump();
    expect(asked, [Capabilities.sounds]);
    expect(find.text('Asked Sam. Waiting for an answer'), findsOneWidget);
    view.onAccess(const ShareAccess(Capabilities.sounds, 1, Standing.open, []));
    await tester.pump();
    expect(find.byKey(const ValueKey('ask-permission')), findsNothing);
  });

  testWidgets('LockedOut greys out and absorbs taps while locked', (tester) async {
    var taps = 0;
    Widget page(bool locked) => MaterialApp(
        home: Scaffold(body: LockedOut(locked: locked, child: TextButton(onPressed: () => taps++, child: const Text('go')))));
    await tester.pumpWidget(page(true));
    await tester.tap(find.text('go'), warnIfMissed: false);
    expect(taps, 0);
    await tester.pumpWidget(page(false));
    await tester.tap(find.text('go'));
    expect(taps, 1);
  });
}
