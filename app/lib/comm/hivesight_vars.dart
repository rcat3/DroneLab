/// Variables in the Guide's words: `Hello {{name}}` shows the Vessel's own name.
///
/// The Vessel's phone fills them in (hivesight/Vars.kt), from what it knows, so nothing about the
/// Vessel's toys or battery goes to the Guide, and a recording reads a little differently to each
/// person who plays it. This is the same grammar for the Guide's own preview, with sample values, and
/// for checking a phrase as it's typed.
///
/// `{{variable}}`, `{{variable|fallback}}`, `{{variable:format}}`, `{{toys[0]}}`, `{{toys[1:3]}}`.
/// A variable with nothing to say (no toys connected) shows its fallback, or nothing. A name in capitals, `{{NAME}}`,
/// gives its result in capitals (and so does its fallback); only a lower-case or an all-capitals name is a variable.
library;

/// What a recording that has variables must be played by an app that fills in, in the manifest's `requires`.
const wordsVariablesRequirement = 'variables';

/// A variable, what it shows and how it can be asked for: for the help under the Words box.
class WordsVariable {
  final String name, about, example;
  const WordsVariable(this.name, this.about, this.example);
}

const wordsVariables = <WordsVariable>[
  WordsVariable('name', "The Vessel's own name", 'Hello {{name|friend}}'),
  WordsVariable('guide', "The Guide's name", '{{guide}} is watching'),
  WordsVariable('date', 'Today. A format is the usual date tokens: %A %-d %B %Y', '{{date:%A %-d %B}}'),
  WordsVariable('time', 'The time now. Default %H:%M', '{{time:%-I:%M %p}}'),
  WordsVariable('now', 'Date and time together', '{{now:%a %H:%M}}'),
  WordsVariable('weekday', 'The day of the week', 'Happy {{weekday}}'),
  WordsVariable('greeting', 'morning, afternoon, evening or night', 'Good {{greeting}}'),
  WordsVariable(
    'session_time',
    'How long they have been here: 12:05. Format m or s for whole minutes or seconds',
    "{{session_time:m}} minutes so far",
  ),
  WordsVariable('elapsed', 'How far into a recording: 12:05', '{{elapsed}} in'),
  WordsVariable('remaining', 'How long a recording has left', '{{remaining:m}} minutes to go'),
  WordsVariable(
    'toys',
    'Their connected toys, by name. [0] is the first, [1:3] a few, [-1] the last',
    '{{toys[0]}} and {{toys[1]}}',
  ),
  WordsVariable('toy_count', 'How many toys are connected', '{{toy_count}} toys'),
  WordsVariable('vibe_count', 'How many vibrating toys the Guide could use now', '{{vibe_count}} to play with'),
  WordsVariable('estim_count', 'Whether the E-stim box is ready for the Guide: 1 or 0', '{{estim_count}}'),
  WordsVariable('toy_level', 'How hard their toys are running, 0 to 100', 'Now at {{toy_level}}%'),
  WordsVariable('battery', "Their phone's battery, in percent", '{{battery}}% left'),
  WordsVariable('charging', '"charging" when it is on the charger', '{{charging}}'),
  WordsVariable('recording_title', "The recording's title", '{{recording_title}}'),
  WordsVariable('author', "The recording's author", 'by {{author}}'),
];

/// The variables of the story being edited, with the value each starts with (null: none), so words can use them
/// (`{{score}}`) without being flagged, and show that value in the preview. The story editor sets it.
Map<String, Object?> storyWordsVariables = {};

/// A story variable as words: a whole number without its ".0", true/false, or the text; null for no value.
String? storyVariableText(Object? x) {
  if (x == null) return null;
  if (x is num && x == x.roundToDouble() && x.abs() < 1e15) return '${x.toInt()}';
  return '$x';
}

/// What a phone knows, for filling in. [now] is a parameter so a test can fix it.
class VarsFacts {
  final String name, guide, title, author;
  final List<String> toys;
  final int toyLevel, battery;

  /// How many Vibe toys and E-stim boxes (0 or 1) the Guide could drive now: connected and allowed, not just paired.
  final int vibeCount, estimCount;
  final bool charging;
  final double? elapsed, remaining;
  final double sessionSeconds;
  final DateTime now;

  /// A story's variables; one of these wins over a built-in of the same name.
  final Map<String, Object?> vars;

  const VarsFacts({
    this.name = '',
    this.guide = '',
    this.toys = const [],
    this.toyLevel = -1,
    this.battery = -1,
    this.vibeCount = 0,
    this.estimCount = 0,
    this.charging = false,
    this.title = '',
    this.author = '',
    this.elapsed,
    this.remaining,
    this.sessionSeconds = 0,
    required this.now,
    this.vars = const {},
  });

  /// Made-up values, for the Guide's preview and a phrase's check.
  factory VarsFacts.sample({DateTime? now, double elapsed = 0, double? length}) => VarsFacts(
    name: 'Alex',
    guide: 'Your Guide',
    toys: const ['Lush', 'Hush'],
    toyLevel: 60,
    battery: 72,
    vibeCount: 2,
    title: 'Your recording',
    author: 'The author',
    elapsed: elapsed,
    remaining: length == null ? null : (length - elapsed).clamp(0, length).toDouble(),
    sessionSeconds: elapsed,
    now: now ?? DateTime.now(),
    vars: storyWordsVariables,
  );
}

final _tag = RegExp(r'\{\{(.*?)\}\}', dotAll: true);
final _expr = RegExp(r'^([A-Za-z_]+)\s*(?:\[([^\]]*)\])?\s*(?::(.*))?$', dotAll: true);

/// A variable's name as written: its lower-case name, and whether it was written in capitals (null: neither, so not a variable).
(String, bool)? _written(String name) {
  if (name == name.toLowerCase()) return (name, false);
  if (name == name.toUpperCase()) return (name.toLowerCase(), true);
  return null;
}

/// Whether [text] has anything to fill in.
bool hasWordsVariables(String text) => text.contains('{{');

/// [text] with its variables filled in.
String fillWordsVariables(String text, VarsFacts f) {
  if (!hasWordsVariables(text)) return text;
  return text.replaceAllMapped(_tag, (m) {
    final body = m[1]!;
    final bar = body.indexOf('|');
    final head = (bar < 0 ? body : body.substring(0, bar)).trim();
    final fallback = bar < 0 ? '' : body.substring(bar + 1).trim();
    final e = _expr.firstMatch(head);
    // a story variable is found by its own name exactly, whatever its case (MyChoice)
    if (e != null && f.vars.containsKey(e[1])) {
      final x = storyVariableText(f.vars[e[1]]);
      return x == null || x.isEmpty ? fallback : x;
    }
    final w = e == null ? null : _written(e[1]!);
    final v = w == null ? null : _value(w.$1, e![2], e[3], f);
    final out = v == null || v.isEmpty ? fallback : v;
    return w != null && w.$2 ? out.toUpperCase() : out;
  });
}

/// The variables [text] uses that aren't known ones, to warn about a typo.
List<String> unknownWordsVariables(String text) {
  final known = {for (final v in wordsVariables) v.name, ...storyWordsVariables.keys};
  final bad = <String>[];
  for (final m in _tag.allMatches(text)) {
    final bar = m[1]!.indexOf('|');
    final head = (bar < 0 ? m[1]! : m[1]!.substring(0, bar)).trim();
    final e = _expr.firstMatch(head);
    final name = e == null ? null : _written(e[1]!)?.$1;
    if (e != null && storyWordsVariables.containsKey(e[1])) continue;
    if ((name == null || !known.contains(name)) && !bad.contains(head)) {
      bad.add(head);
    }
  }
  return bad;
}

String? _value(String v, String? index, String? format, VarsFacts f) {
  if (f.vars.containsKey(v)) return storyVariableText(f.vars[v]);
  switch (v) {
    case 'name':
      return f.name.trim().isEmpty ? null : f.name;
    case 'guide':
      return f.guide.trim().isEmpty ? null : f.guide;
    case 'date':
      return strftime(format ?? '%-d %B %Y', f.now);
    case 'time':
      return strftime(format ?? '%H:%M', f.now);
    case 'now':
      return strftime(format ?? '%-d %B %Y, %H:%M', f.now);
    case 'weekday':
      return strftime('%A', f.now);
    case 'greeting':
      final h = f.now.hour;
      return h >= 5 && h <= 11
          ? 'morning'
          : h >= 12 && h <= 16
          ? 'afternoon'
          : h >= 17 && h <= 21
          ? 'evening'
          : 'night';
    case 'session_time':
      return _span(f.sessionSeconds, format);
    case 'elapsed':
      return f.elapsed == null ? null : _span(f.elapsed!, format);
    case 'remaining':
      return f.remaining == null ? null : _span(f.remaining!, format);
    case 'toys':
      return pickWords(f.toys, index);
    case 'toy_count':
      return '${f.toys.length}';
    case 'vibe_count':
      return '${f.vibeCount}';
    case 'estim_count':
      return '${f.estimCount}';
    case 'toy_level':
      return f.toys.isEmpty || f.toyLevel < 0 ? null : '${f.toyLevel}';
    case 'battery':
      return f.battery < 0 ? null : '${f.battery}';
    case 'charging':
      return f.charging ? 'charging' : null;
    case 'recording_title':
      return f.title.trim().isEmpty ? null : f.title;
    case 'author':
      return f.author.trim().isEmpty ? null : f.author;
  }
  return null;
}

/// `toys` is all of them; `toys[1]` one (negative counts from the end); `toys[1:3]` a slice, either end optional.
String? pickWords(List<String> list, String? index) {
  if (list.isEmpty) return null;
  if (index == null) return list.join(', ');
  final s = index.trim();
  final colon = s.indexOf(':');
  if (colon < 0) {
    final i = int.tryParse(s);
    if (i == null) return null;
    final k = i < 0 ? list.length + i : i;
    return k >= 0 && k < list.length ? list[k] : null;
  }
  int? bound(String t, int d) {
    final x = t.trim();
    if (x.isEmpty) return d;
    final n = int.tryParse(x);
    if (n == null) return null;
    return (n < 0 ? list.length + n : n).clamp(0, list.length);
  }

  final a = bound(s.substring(0, colon), 0);
  final b = bound(s.substring(colon + 1), list.length);
  if (a == null || b == null || a >= b) return null;
  return list.sublist(a, b).join(', ');
}

String _span(double seconds, String? format) {
  final t = seconds < 0 ? 0 : seconds.floor();
  switch (format?.trim()) {
    case 'm':
      return '${t ~/ 60}';
    case 's':
      return '$t';
  }
  String two(int n) => n.toString().padLeft(2, '0');
  return t >= 3600 ? '${t ~/ 3600}:${two(t ~/ 60 % 60)}:${two(t % 60)}' : '${t ~/ 60}:${two(t % 60)}';
}

const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// The usual date and time tokens: %a %A %b %B %h %d %e %H %I %k %l %M %S %p %P %y %Y %C %m %j %u %w
/// %Z %z %s %F %T %R %D %n %t %%. A flag after the % changes the padding: `-` none, `_` spaces, `0`
/// zeros, `^` capitals (`%-d`, `%^a`). Anything else is left as typed. English names (the Vessel's phone
/// uses its own language).
String strftime(String fmt, DateTime t) {
  final out = StringBuffer();
  var i = 0;
  while (i < fmt.length) {
    final c = fmt[i];
    if (c != '%' || i + 1 >= fmt.length) {
      out.write(c);
      i++;
      continue;
    }
    var j = i + 1;
    var flag = ' ';
    if ('-_0^'.contains(fmt[j])) {
      flag = fmt[j];
      j++;
    }
    if (j >= fmt.length) {
      out.write(fmt.substring(i));
      break;
    }
    String num(int v, int width, String pad) => switch (flag) {
      '-' => '$v',
      '_' => '$v'.padLeft(width, ' '),
      '0' => '$v'.padLeft(width, '0'),
      _ => '$v'.padLeft(width, pad),
    };
    final h12 = (t.hour + 11) % 12 + 1;
    final day = _days[t.weekday - 1], month = _months[t.month - 1];
    final offset = t.timeZoneOffset;
    final k = fmt[j];
    String? s = switch (k) {
      'a' => day.substring(0, 3),
      'A' => day,
      'b' || 'h' => month.substring(0, 3),
      'B' => month,
      'd' => num(t.day, 2, '0'),
      'e' => num(t.day, 2, ' '),
      'H' => num(t.hour, 2, '0'),
      'k' => num(t.hour, 2, ' '),
      'I' => num(h12, 2, '0'),
      'l' => num(h12, 2, ' '),
      'M' => num(t.minute, 2, '0'),
      'S' => num(t.second, 2, '0'),
      'p' => t.hour < 12 ? 'AM' : 'PM',
      'P' => t.hour < 12 ? 'am' : 'pm',
      'y' => num(t.year % 100, 2, '0'),
      'Y' => '${t.year}',
      'C' => num(t.year ~/ 100, 2, '0'),
      'm' => num(t.month, 2, '0'),
      'j' => num(t.difference(DateTime(t.year)).inDays + 1, 3, '0'),
      'u' => '${t.weekday}',
      'w' => '${t.weekday % 7}',
      'Z' => t.timeZoneName,
      'z' =>
        '${offset.isNegative ? '-' : '+'}${offset.abs().inHours.toString().padLeft(2, '0')}${(offset.abs().inMinutes % 60).toString().padLeft(2, '0')}',
      's' => '${t.millisecondsSinceEpoch ~/ 1000}',
      'F' => strftime('%Y-%m-%d', t),
      'T' => strftime('%H:%M:%S', t),
      'R' => strftime('%H:%M', t),
      'D' => strftime('%m/%d/%y', t),
      'n' => '\n',
      't' => '\t',
      '%' => '%',
      _ => null,
    };
    if (s == null) {
      out.write(fmt.substring(i, j + 1));
    } else {
      out.write(flag == '^' ? s.toUpperCase() : s);
    }
    i = j + 1;
  }
  return out.toString();
}
