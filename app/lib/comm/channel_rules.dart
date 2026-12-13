/// Who may send commands to a whole server channel, as its description says (HiveMind Control, phase 4b).
///
/// Marker lines in the channel's description, which only those with Write on the channel (the server's ACL) can
/// change:
///
///     DroneLab: commander 1a2b3c4d5e6f7a8b Alice
///     DroneLab: no channel commands
///
/// A commander is a person's id (the first 8 bytes of their key, hex; the name after it is only a label for people
/// reading the description). Three states, each channel with its own and nothing inherited:
///  - nobody listed and not blocked: open, anyone in the channel may send to it (as before);
///  - commanders listed: only they may;
///  - blocked: nobody may, commanders included. The block wins over a list.
/// Commands to one person are not affected. No description at all is open. One that is
/// still being fetched, or has a `DroneLab:` line that can't be read, is [unknown]: no commands, the safer way.
library;

class Commander {
  /// The person's id: 16 hex digits, lower case.
  final String id;

  /// A label for people reading the description. Never trusted: the id is who they are.
  final String name;
  const Commander(this.id, [this.name = '']);

  @override
  bool operator ==(Object other) => other is Commander && other.id == id && other.name == name;
  @override
  int get hashCode => Object.hash(id, name);
}

class ChannelRules {
  final bool blocked;
  final List<Commander> commanders;

  /// Not known: the description is still on its way, or says something that can't be read. Nobody may command it.
  final bool unknown;
  const ChannelRules({this.blocked = false, this.commanders = const [], this.unknown = false});

  /// Nothing set: anyone in the channel may send to it.
  static const open = ChannelRules();

  /// What a channel counts as while its description isn't here yet.
  static const loading = ChannelRules(unknown: true);

  bool get isOpen => !blocked && !unknown && commanders.isEmpty;

  /// Whether the person with this id may send commands to the whole channel.
  bool allows(String id) => !blocked && !unknown && (commanders.isEmpty || commanders.any((c) => c.id == id));

  /// Whether this is a commander (listed), whether or not the channel is blocked.
  bool isCommander(String id) => commanders.any((c) => c.id == id);

  static const _mark = 'DroneLab:';
  static final _markAt = RegExp('DroneLab:', caseSensitive: false);
  static final _commander = RegExp(r'^DroneLab:\s*commander\s+([0-9a-fA-F]{16})(?:\s+(.*))?$', caseSensitive: false);
  static final _block = RegExp(r'^DroneLab:\s*no channel commands\s*$', caseSensitive: false);

  /// The rules a description says; open for none (or null: no description), unknown for a line that can't be read.
  static ChannelRules parse(String? description) {
    if (description == null) return open;
    var blocked = false, unknown = false;
    final out = <Commander>[];
    for (final line in plain(description).split('\n')) {
      // A server that doesn't take HTML may have run lines together: each marker starts at its own mark
      final at = [for (final m in _markAt.allMatches(line)) m.start];
      for (var i = 0; i < at.length; i++) {
        final piece = line.substring(at[i], i + 1 < at.length ? at[i + 1] : line.length).trim();
        if (_block.hasMatch(piece)) {
          blocked = true;
          continue;
        }
        final m = _commander.firstMatch(piece);
        if (m == null) {
          unknown = true;
          continue;
        }
        final id = m.group(1)!.toLowerCase();
        if (!out.any((c) => c.id == id)) out.add(Commander(id, label(m.group(2) ?? '')));
      }
    }
    return ChannelRules(blocked: blocked, commanders: out, unknown: unknown);
  }

  /// A name fit for the description: no markup or line breaks, and not long.
  static String label(String name) {
    final s = name.replaceAll(RegExp(r'[<>&\r\n]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.length > 24 ? s.substring(0, 24).trim() : s;
  }

  /// The marker lines for these rules.
  List<String> lines() => [
        for (final c in commanders) '$_mark commander ${c.id}${c.name.isEmpty ? '' : ' ${label(c.name)}'}',
        if (blocked) '$_mark no channel commands',
      ];

  /// [description] with its marker lines replaced by these rules' and the rest kept as it is. One with markup
  /// (HTML, as Mumble clients write them) gets paragraphs, otherwise lines.
  String applyTo(String? description) {
    var rest = description ?? '';
    final html = rest.contains('<') || rest.isEmpty;
    rest = rest.replaceAll(
        RegExp(r'(<p[^>]*>\s*)?DroneLab:[^<\r\n]*(\s*</p>)?(<br\s*/?>)?\r?\n?', caseSensitive: false), '');
    final add = lines();
    if (add.isEmpty) return rest.trim();
    final block = html ? add.map((l) => '<p>$l</p>').join() : add.join('\n');
    return rest.trim().isEmpty ? block : html ? '$rest$block' : '${rest.trimRight()}\n$block';
  }

  /// A description as plain lines: paragraph and line breaks kept, the markup dropped.
  static String plain(String html) {
    var s = html.replaceAll(RegExp(r'<br\s*/?>|</p>|</div>|</li>|</h[1-6]>|</tr>', caseSensitive: false), '\n');
    s = s.replaceAll(RegExp(r'<[^>]*>'), '');
    return s
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&')
        .replaceAll('\r', '');
  }

  @override
  bool operator ==(Object other) =>
      other is ChannelRules && other.blocked == blocked && other.unknown == unknown && _same(other.commanders, commanders);
  @override
  int get hashCode => Object.hash(blocked, unknown, Object.hashAll(commanders));

  static bool _same(List<Commander> a, List<Commander> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
