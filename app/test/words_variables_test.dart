import 'package:dronelab/ui/guide/words_variables.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<String>> _pump(WidgetTester t, String text) async {
  final seen = <String>[];
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(body: WordsTextBox(text: text, changed: seen.add)),
    ),
  );
  return seen;
}

void main() {
  testWidgets('the button opens the picker, and a variable goes in at the cursor', (t) async {
    final seen = await _pump(t, 'Hello , welcome');
    await t.tap(find.byType(TextField));
    await t.pump();
    // the cursor goes after "Hello "
    final field = t.widget<TextField>(find.byType(TextField));
    field.controller!.selection = const TextSelection.collapsed(offset: 6);
    await t.tap(find.text('Insert a variable…'));
    await t.pumpAndSettle();
    expect(find.text('Insert a variable'), findsOneWidget);
    await t.tap(find.text('{{name}}'));
    await t.pumpAndSettle();
    expect(field.controller!.text, 'Hello {{name}}, welcome');
    expect(seen.last, 'Hello {{name}}, welcome');
    // and shows what it comes to, with made-up values
    expect(find.text('Shows as: Hello Alex, welcome'), findsOneWidget);
  });

  testWidgets('a variable\'s example, with its options, can be put in instead', (t) async {
    final seen = await _pump(t, '');
    await t.tap(find.text('Insert a variable…'));
    await t.pumpAndSettle();
    await t.tap(find.text('Hello {{name|friend}}'));
    await t.pumpAndSettle();
    expect(seen.last, 'Hello {{name|friend}}');
  });

  testWidgets('the picker lists the groups and has help for the options', (t) async {
    await _pump(t, '');
    await t.tap(find.text('Insert a variable…'));
    await t.pumpAndSettle();
    for (final g in ['The person', 'The date and time', 'This recording', 'Toys and phone']) {
      await t.scrollUntilVisible(find.text(g), 200, scrollable: find.byType(Scrollable).last);
      expect(find.text(g), findsOneWidget);
    }
    await t.scrollUntilVisible(find.text('If there is nothing to say (a fallback)'), 200, scrollable: find.byType(Scrollable).last);
    await t.tap(find.text('If there is nothing to say (a fallback)'));
    await t.pumpAndSettle();
    expect(find.textContaining('Add | and the words to use instead'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Dates and times (formats)'), 200, scrollable: find.byType(Scrollable).last);
    await t.drag(find.byType(Scrollable).last, const Offset(0, -120));
    await t.pumpAndSettle();
    await t.tap(find.text('Dates and times (formats)'));
    await t.pumpAndSettle();
    expect(find.textContaining('date, time and now take a format'), findsOneWidget);
  });

  testWidgets('a name that is not a variable is flagged', (t) async {
    await _pump(t, 'Hi {{nmae}}');
    expect(find.textContaining('Not a variable: {{nmae}}'), findsOneWidget);
  });

  test('insertAtCursor replaces a selection, and goes at the end with no cursor', () {
    final v = insertAtCursor(
      const TextEditingValue(text: 'abcdef', selection: TextSelection(baseOffset: 2, extentOffset: 4)),
      '{{x}}',
    );
    expect(v.text, 'ab{{x}}ef');
    expect(v.selection.baseOffset, 7);
    expect(insertAtCursor(const TextEditingValue(text: 'ab'), 'Z').text, 'abZ');
  });
}
