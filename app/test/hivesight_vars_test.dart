import 'package:dronelab/comm/hivesight_recording_writer.dart';
import 'package:dronelab/comm/hivesight_vars.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Monday 2026-11-30 15:04:09
  final now = DateTime(2026, 11, 30, 15, 4, 9);
  VarsFacts facts({List<String> toys = const ['Lush', 'Hush', 'Nora']}) => VarsFacts(
    name: 'Alex',
    guide: 'Sam',
    toys: toys,
    toyLevel: 40,
    battery: 18,
    elapsed: 125,
    remaining: 3475,
    sessionSeconds: 61,
    now: now,
  );
  String fill(String t, [VarsFacts? f]) => fillWordsVariables(t, f ?? facts());

  test('names, fallbacks and plain text', () {
    expect(fill('Hello {{name}}.'), 'Hello Alex.');
    expect(fill('Hello {{ name }}'), 'Hello Alex');
    expect(fill('No variables'), 'No variables');
    expect(fill('Hi {{name|friend}}', VarsFacts(now: now)), 'Hi friend');
    expect(fill('{{nonsense}}|{{nonsense|x}}'), '|x');
  });

  test('a name in capitals gives its result in capitals, fallback included', () {
    expect(fill('Hello {{NAME}}.'), 'Hello ALEX.');
    expect(fill('Hello {{ NAME }}'), 'Hello ALEX');
    expect(fill('Hi {{NAME|friend}}', VarsFacts(now: now)), 'Hi FRIEND');
    expect(fill('{{DATE:%A %-d %B}}'), 'MONDAY 30 NOVEMBER'); // the format's own tokens keep their case
    expect(fill('{{TOYS[0]}} and {{toys[1]}}'), 'LUSH and Hush');
    expect(fill('{{ELAPSED:m}} {{GREETING}}'), '2 AFTERNOON');
    // only all lower-case or all capitals is a variable
    expect(fill('[{{Name}}][{{nAME|x}}]'), '[][x]');
  });

  test('date and time use the usual tokens', () {
    expect(fill('{{date}}'), '30 November 2026');
    expect(fill('{{time}}'), '15:04');
    expect(fill('{{date:%A %-d %B}}'), 'Monday 30 November');
    expect(fill('{{time:%-I:%M %p}}'), '3:04 PM');
    expect(fill('{{now:%F %T}}'), '2026-11-30 15:04:09');
    expect(fill('{{date:%^a %e %y %j %u}}'), 'MON 30 26 334 1');
    expect(fill('Good {{greeting}}'), 'Good afternoon');
    expect(fill('{{weekday}}'), 'Monday');
    expect(fill('{{date:100%%}}'), '100%');
  });

  test('toys: all, one, slices, negative, out of range', () {
    expect(fill('{{toys}}'), 'Lush, Hush, Nora');
    expect(fill('{{toys[0:]}}'), 'Lush, Hush, Nora');
    expect(fill('{{toys[0]}}'), 'Lush');
    expect(fill('{{toys[1]}} and {{toys[2]}}'), 'Hush and Nora');
    expect(fill('{{toys[-1]}}'), 'Nora');
    expect(fill('{{toys[1:3]}}'), 'Hush, Nora');
    expect(fill('{{toys[:2]}}'), 'Lush, Hush');
    expect(fill('{{toys[5]|no toy}}'), 'no toy');
    expect(fill('{{toys[2:1]|none}}'), 'none');
    expect(fill('{{toy_count}}'), '3');
    expect(fill('{{toy_level}}%'), '40%');
    expect(fill('{{vibe_count}} {{estim_count}}', VarsFacts(now: now, vibeCount: 2, estimCount: 1)), '2 1');
    expect(fill('{{vibe_count}} {{estim_count}}', VarsFacts(now: now)), '0 0');
    final none = facts(toys: const []);
    expect(fill('{{toys|nothing connected}}', none), 'nothing connected');
    expect(fill('{{toy_count}} {{toy_level|-}}', none), '0 -');
  });

  test('times, battery', () {
    expect(fill('{{session_time}} {{elapsed}} {{remaining}}'), '1:01 2:05 57:55');
    expect(fill('{{remaining:m}} min {{elapsed:s}} s'), '57 min 125 s');
    expect(fill('{{battery}}% {{charging|on battery}}'), '18% on battery');
    expect(fill('{{elapsed|-}}', VarsFacts(now: now)), '-');
  });

  test("a story's variables fill in like the built-in ones, and are not unknown", () {
    final now = DateTime(2026, 3, 5, 9, 4);
    final f = VarsFacts(now: now, vars: {'score': 3.0, 'path': 'left', 'flag': true, 'half': 2.5, 'empty': null});
    expect(fillWordsVariables('{{score}} {{path}} {{flag}} {{half}}', f), '3 left true 2.5');
    expect(fillWordsVariables('{{PATH}} [{{empty|none}}] [{{gone|nothing}}]', f), 'LEFT [none] [nothing]');
    expect(fillWordsVariables('{{date:%Y}}', VarsFacts(now: now, vars: {'date': 'mine'})), 'mine');
    expect(fillWordsVariables('{{MyChoice}} {{MyChoice|x}}', VarsFacts(now: now, vars: {'MyChoice': 1})), '1 1');
    storyWordsVariables = {'score': 0, 'MyChoice': 1};
    expect(unknownWordsVariables('{{score}} {{MyChoice}} {{Mychoice}} {{nope}}'), ['Mychoice', 'nope']);
    storyWordsVariables = {};
  });

  test('unknown variables are found', () {
    expect(unknownWordsVariables('{{name}} {{naem}} {{toys[0]}} {{ nope|x }}'), ['naem', 'nope']);
    expect(unknownWordsVariables('plain'), isEmpty);
    expect(unknownWordsVariables('{{NAME}} {{TOYS[0]}} {{Name}} {{NAMES}}'), ['Name', 'NAMES']);
  });

  test('a recording that has variables requires an app that fills them in', () {
    expect(
      recordingRequires({
        'events': [
          {'type': 'words', 'text': 'Hello {{name}}'},
        ],
      }),
      ['variables'],
    );
    expect(
      recordingRequires({
        'events': [
          {'type': 'words_append', 'text': '{{time}}'},
        ],
      }),
      ['variables'],
    );
    expect(
      recordingRequires({
        'events': [
          {'type': 'words', 'text': 'Hello'},
        ],
      }),
      isEmpty,
    );
  });
}
