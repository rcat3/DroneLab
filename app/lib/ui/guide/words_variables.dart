/// Putting {{variables}} into words: a small window with the common ones to insert, and help for the options the
/// others take. The grammar and the list are in comm/hivesight_vars.dart; the Vessel's phone fills them in.
library;

import 'package:flutter/material.dart';

import '../../comm/hivesight_vars.dart';
import '../theme.dart';

/// The variables, grouped for the picker: names from [wordsVariables].
const _groups = <(String, List<String>)>[
  ('The person', ['name', 'greeting']),
  ('The date and time', ['weekday', 'date', 'time', 'now']),
  ('This recording', ['elapsed', 'remaining', 'recording_title', 'author', 'guide', 'session_time']),
  ('Toys and phone', ['toys', 'toy_count', 'vibe_count', 'estim_count', 'toy_level', 'battery', 'charging']),
];

/// Asks which variable to put in. Returns the text to insert (`{{name}}`, or the variable's example if that was
/// picked), or null.
Future<String?> pickWordsVariable(BuildContext context) => showDialog<String>(
  context: context,
  builder: (d) => AlertDialog(
    title: const Text('Insert a variable'),
    contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
    content: SizedBox(
      width: 460,
      child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              "Tap one to put it in. The Vessel's phone fills it in when the words show, and keeps it up to date. "
              'The button at the right of each puts in an example that uses its options. More about the options is below.',
              style: TextStyle(fontSize: 12, color: Kc.muted),
            ),
          ),
          for (final (title, names) in _groups) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 10, 24, 2),
              child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            for (final n in names) _tile(d, wordsVariables.firstWhere((v) => v.name == n)),
          ],
          const Divider(height: 24),
          const _Help(),
        ],
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Close'))],
  ),
);

Widget _tile(BuildContext d, WordsVariable v) => InkWell(
  onTap: () => Navigator.pop(d, '{{${v.name}}}'),
  child: Padding(
    padding: const EdgeInsets.fromLTRB(24, 4, 12, 4),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('{{${v.name}}}', style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.bold)),
              Text(v.about, style: const TextStyle(fontSize: 12, color: Kc.muted)),
            ],
          ),
        ),
        TextButton(
          onPressed: () => Navigator.pop(d, v.example),
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          child: Text(v.example, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
        ),
      ],
    ),
  ),
);

/// The options the variables take, one short section each.
class _Help extends StatelessWidget {
  const _Help();

  static const _mono = TextStyle(fontFamily: 'monospace', fontSize: 12);

  Widget _section(String title, List<Widget> body) => ExpansionTile(
    title: Text(title, style: const TextStyle(fontSize: 14)),
    tilePadding: const EdgeInsets.symmetric(horizontal: 24),
    childrenPadding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    dense: true,
    children: body,
  );

  Widget _row(String code, String what) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(text: code, style: _mono),
          TextSpan(text: '   $what', style: const TextStyle(fontSize: 12)),
        ],
      ),
    ),
  );

  Widget _p(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: const TextStyle(fontSize: 12)),
  );

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 4),
          child: Text('Options', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
        _section('If there is nothing to say (a fallback)', [
          _p(
            'Add | and the words to use instead. They show when the variable has nothing: no name, no toys connected, '
            'no battery reading. It works on every variable. Without one, nothing shows.',
          ),
          _row('{{name|friend}}', 'Hello friend, when the Vessel has no name'),
          _row('{{toys[0]|your toy}}', 'the first toy, or "your toy"'),
        ]),
        _section('Capital letters', [
          _p(
            'Write the name in capitals and the result comes out in capitals, whatever it was: its fallback too. '
            'Only all lower case or all capitals is a variable ({{Name}} is not).',
          ),
          _row('{{NAME}}', 'ALEX'),
          _row('{{NAME|friend}}', 'FRIEND, when there is no name'),
          _row('{{DATE:%A %-d %B}}', 'MONDAY 5 MARCH (the format keeps its own letters: %A is a name, %a a short one)'),
        ]),
        _section('Dates and times (formats)', [
          _p(
            'date, time and now take a format after a colon, made of these tokens. Anything else is shown as typed. '
            'Names are in English for now.',
          ),
          _row('%A  %a', 'weekday: Monday, Mon'),
          _row('%B  %b', 'month: March, Mar'),
          _row('%d  %-d', 'day of the month: 05, 5'),
          _row('%m  %Y  %y', 'month number 03, year 2026, year 26'),
          _row('%H  %I  %-I', 'hour: 24-hour 17, 12-hour 05, 12-hour 5'),
          _row('%M  %S', 'minutes and seconds: 07'),
          _row('%p  %P', 'AM or PM, am or pm'),
          _row('%F  %T  %R', 'date 2026-03-05, time 17:07:09, time 17:07'),
          _row('%%', 'a percent sign'),
          _p('A flag after the % changes the padding: - none, _ spaces, 0 zeros, ^ capitals (%-d, %^a).'),
          _row('{{date:%A %-d %B}}', 'Thursday 5 March'),
          _row('{{time:%-I:%M %p}}', '5:07 PM'),
          _row('{{now:%a %H:%M|soon}}', 'Thu 17:07, with a fallback'),
        ]),
        _section('Toys', [
          _p('toys is all their connected toys by name, separated by commas. Pick some with [ ]:'),
          _row('{{toys}}', 'Lush, Hush'),
          _row('{{toys[0]}}', 'the first; [1] the second'),
          _row('{{toys[-1]}}', 'the last'),
          _row('{{toys[1:3]}}', 'the second and third; [:2] the first two; [1:] all but the first'),
        ]),
        _section('Times in a recording', [
          _p('session_time, elapsed and remaining show minutes and seconds, like 12:05 (or 1:02:03 after an hour).'),
          _row('{{elapsed:m}}', 'whole minutes only: 12'),
          _row('{{remaining:s}}', 'whole seconds only: 725'),
          _p(
            'session_time is how long they have been in the view; elapsed and remaining are how far into the recording. '
            'remaining only works in a recording that has an end.',
          ),
        ]),
        _section('How they behave', [
          _p(
            'The Vessel\'s phone fills them in, so a recording reads a little differently to each person and nothing about '
            'their toys or battery comes back to you. They are kept up to date about four times a second while the words show.',
          ),
          _p(
            'In the Guide, the preview and the box under the words use made-up values (a person called Alex, two toys, 72% '
            'battery). A name that isn\'t a variable is flagged. Recordings that use them need a recent app to play.',
          ),
        ]),
      ],
    );
  }
}

/// [text] with [insert] put where the cursor is (or in place of what is selected, or at the end).
TextEditingValue insertAtCursor(TextEditingValue value, String insert) {
  final sel = value.selection;
  final at = sel.isValid ? sel.start : value.text.length;
  final end = sel.isValid ? sel.end : at;
  return TextEditingValue(
    text: value.text.replaceRange(at, end, insert),
    selection: TextSelection.collapsed(offset: at + insert.length),
  );
}

/// The box for what words say, with an Insert variable button under it, a note of any {{name}} that isn't a variable, and
/// how the words come out with made-up values. [changed] is told each time the text changes.
class WordsTextBox extends StatefulWidget {
  final String text;
  final int lines;
  final ValueChanged<String> changed;
  const WordsTextBox({super.key, required this.text, required this.changed, this.lines = 6});

  @override
  State<WordsTextBox> createState() => _WordsTextBoxState();
}

class _WordsTextBoxState extends State<WordsTextBox> {
  late final _c = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _insert() async {
    final v = await pickWordsVariable(context);
    if (v == null || !mounted) return;
    _c.value = insertAtCursor(_c.value, v);
    widget.changed(_c.text);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final bad = unknownWordsVariables(_c.text);
    final used = hasWordsVariables(_c.text);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _c,
            decoration: const InputDecoration(labelText: 'What to show'),
            maxLines: widget.lines,
            onChanged: (t) {
              widget.changed(t);
              setState(() {});
            },
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _insert,
              icon: const Icon(Icons.data_object, size: 16),
              label: const Text('Insert a variable…'),
            ),
          ),
          if (bad.isNotEmpty)
            Text(
              'Not a variable: ${bad.map((v) => '{{$v}}').join(', ')}',
              style: const TextStyle(fontSize: 12, color: Colors.orange),
            ),
          if (used && bad.isEmpty)
            Text(
              'Shows as: ${fillWordsVariables(_c.text, VarsFacts.sample()).replaceAll('\n', ' / ')}',
              style: const TextStyle(fontSize: 12, color: Kc.muted),
            ),
        ],
      ),
    );
  }
}
