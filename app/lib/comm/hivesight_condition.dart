/// Conditions in an interactive HiveSight recording: `toy_count >= 2 and battery > 20`,
/// `visits.intro == 0`, `name contains "a"`. A small fixed grammar with no scripting, so the Guide's preview
/// and the Vessel's player (hivesight/Condition.kt, later) can say the same thing and be tested against the
/// same cases.
///
/// ```
/// expr  := and ("or" and)*          ("||" works too)
/// and   := not ("and" not)*         ("&&" works too)
/// not   := "not" not | cmp          ("!" works too)
/// cmp   := atom (("==" | "!=" | "<" | "<=" | ">" | ">=" | "contains") atom)?
/// atom  := number | "text" | true | false | name | "(" expr ")"
/// ```
///
/// A name is looked up in the values the player holds (`toy_count`, `battery`, the story's own variables,
/// `visits.<scene>`...); one it doesn't hold is null. Ordering something with null is false, so a missing
/// value never takes a branch by accident. Text compares without regard to case.
library;

sealed class Cond {
  const Cond();

  /// Reads [text]. Throws [FormatException] (with where it went wrong) if it isn't a condition.
  factory Cond.parse(String text) {
    final p = _Parser(text);
    final c = p.parseAll();
    return c;
  }

  Object? eval(Map<String, Object?> values);

  /// Every name the condition looks up.
  Set<String> get names;

  /// Whether the condition holds: true, a number that isn't 0, or text that isn't empty.
  bool holds(Map<String, Object?> values) => truthy(eval(values));

  static bool truthy(Object? v) => switch (v) {
    null => false,
    bool b => b,
    num n => n != 0,
    String s => s.isNotEmpty,
    _ => true,
  };
}

class _Lit extends Cond {
  final Object? value;
  const _Lit(this.value);
  @override
  Object? eval(Map<String, Object?> values) => value;
  @override
  Set<String> get names => const {};
}

class _Name extends Cond {
  final String name;
  const _Name(this.name);
  @override
  Object? eval(Map<String, Object?> values) => values[name];
  @override
  Set<String> get names => {name};
}

class _Not extends Cond {
  final Cond a;
  const _Not(this.a);
  @override
  Object? eval(Map<String, Object?> values) => !Cond.truthy(a.eval(values));
  @override
  Set<String> get names => a.names;
}

class _Logic extends Cond {
  final bool isAnd;
  final Cond a, b;
  const _Logic(this.isAnd, this.a, this.b);
  @override
  Object? eval(Map<String, Object?> values) {
    final l = Cond.truthy(a.eval(values));
    if (isAnd) return l && Cond.truthy(b.eval(values));
    return l || Cond.truthy(b.eval(values));
  }

  @override
  Set<String> get names => {...a.names, ...b.names};
}

class _Cmp extends Cond {
  final String op;
  final Cond a, b;
  const _Cmp(this.op, this.a, this.b);
  @override
  Set<String> get names => {...a.names, ...b.names};

  @override
  Object? eval(Map<String, Object?> values) {
    final l = a.eval(values), r = b.eval(values);
    switch (op) {
      case '==':
        return _same(l, r);
      case '!=':
        return !_same(l, r);
      case 'contains':
        if (l == null || r == null) return false;
        return '$l'.toLowerCase().contains('$r'.toLowerCase());
    }
    if (l == null || r == null) return false;
    final n = _num(l), m = _num(r);
    final int c;
    if (n != null && m != null) {
      c = n.compareTo(m);
    } else {
      c = '$l'.toLowerCase().compareTo('$r'.toLowerCase());
    }
    return switch (op) {
      '<' => c < 0,
      '<=' => c <= 0,
      '>' => c > 0,
      _ => c >= 0,
    };
  }

  static num? _num(Object? v) => v is num ? v : (v is bool ? null : (v is String ? num.tryParse(v) : null));

  static bool _same(Object? l, Object? r) {
    if (l == null || r == null) return l == r;
    final n = _num(l), m = _num(r);
    if (n != null && m != null) return n == m;
    return '$l'.toLowerCase() == '$r'.toLowerCase();
  }
}

class _Parser {
  final String s;
  int i = 0;
  _Parser(this.s);

  Never _fail(String why) => throw FormatException("$why (at character ${i + 1} of '$s')");

  void _ws() {
    while (i < s.length && s[i].trim().isEmpty) {
      i++;
    }
  }

  bool _eat(String tok) {
    _ws();
    if (!s.startsWith(tok, i)) return false;
    final isWord = RegExp(r'^[a-z]+$').hasMatch(tok);
    if (isWord && i + tok.length < s.length && RegExp(r'[A-Za-z0-9_.]').hasMatch(s[i + tok.length])) return false;
    i += tok.length;
    return true;
  }

  Cond parseAll() {
    final c = _or();
    _ws();
    if (i < s.length) _fail('Unexpected "${s[i]}"');
    return c;
  }

  Cond _or() {
    var c = _and();
    while (_eat('or') || _eat('||')) {
      c = _Logic(false, c, _and());
    }
    return c;
  }

  Cond _and() {
    var c = _not();
    while (_eat('and') || _eat('&&')) {
      c = _Logic(true, c, _not());
    }
    return c;
  }

  Cond _not() {
    _ws();
    if (_eat('not') || (i < s.length && s[i] == '!' && !s.startsWith('!=', i) && _eat('!'))) return _Not(_not());
    return _cmp();
  }

  Cond _cmp() {
    final a = _atom();
    for (final op in const ['==', '!=', '<=', '>=', '<', '>', 'contains']) {
      if (_eat(op)) return _Cmp(op, a, _atom());
    }
    return a;
  }

  Cond _atom() {
    _ws();
    if (i >= s.length) _fail('A condition ends too soon');
    if (_eat('(')) {
      final c = _or();
      if (!_eat(')')) _fail('Missing )');
      return c;
    }
    final ch = s[i];
    if (ch == '"' || ch == "'") {
      final end = s.indexOf(ch, i + 1);
      if (end < 0) _fail('Text with no closing quote');
      final t = s.substring(i + 1, end);
      i = end + 1;
      return _Lit(t);
    }
    final num_ = RegExp(r'-?\d+(\.\d+)?').matchAsPrefix(s, i);
    if (num_ != null) {
      i = num_.end;
      return _Lit(num.parse(num_.group(0)!));
    }
    final name = RegExp(r'[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9_\-]+)*').matchAsPrefix(s, i);
    if (name == null) _fail('Unexpected "$ch"');
    i = name.end;
    return switch (name.group(0)!) {
      'true' => const _Lit(true),
      'false' => const _Lit(false),
      'null' => const _Lit(null),
      final n => _Name(n),
    };
  }
}
