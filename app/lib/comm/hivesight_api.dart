/// What the Guide page knows of the sender's script access (the Guide API):
/// the switch, the tokens, the clients on it and any that dropped. The
/// sender is the authority; this only shows it and sends it the Guide's
/// commands (HiveSightGuide.setScripts and friends).
library;

enum ScriptsMode {
  off('Off', 'Scripts can’t connect.'),
  local('This computer', 'Programs on this computer, with a token.'),
  network('Network', 'Other computers on your network too: encrypted, with a token and the certificate’s fingerprint.');

  final String label, hint;
  const ScriptsMode(this.label, this.hint);

  static ScriptsMode of(String? id) => values.firstWhere((m) => m.name == id, orElse: () => off);
}

class ScriptToken {
  final String id, name;
  final List<String> scopes;
  final DateTime created;
  final DateTime? lastUsed, expires;
  const ScriptToken({
    required this.id,
    required this.name,
    required this.scopes,
    required this.created,
    this.lastUsed,
    this.expires,
  });

  static DateTime? _at(Object? s) => s is num && s > 0 ? DateTime.fromMillisecondsSinceEpoch((s * 1000).round()) : null;

  factory ScriptToken.fromJson(Map<String, dynamic> j) => ScriptToken(
    id: j['id'] as String,
    name: j['name'] as String,
    scopes: [for (final s in j['scopes'] as List<dynamic>) s as String],
    created: _at(j['created']) ?? DateTime.now(),
    lastUsed: _at(j['last_used']),
    expires: _at(j['expires']),
  );
}

/// A script connected now.
class ScriptClient {
  final String id, name, addr, last;
  final DateTime since;
  final int cues, rate;
  const ScriptClient({
    required this.id,
    required this.name,
    required this.addr,
    required this.last,
    required this.since,
    required this.cues,
    required this.rate,
  });

  factory ScriptClient.fromJson(Map<String, dynamic> j) => ScriptClient(
    id: j['id'] as String,
    name: j['name'] as String,
    addr: j['addr'] as String? ?? '',
    last: j['last'] as String? ?? '',
    since: ScriptToken._at(j['since']) ?? DateTime.now(),
    cues: (j['cues'] as num?)?.toInt() ?? 0,
    rate: (j['rate'] as num?)?.toInt() ?? 0,
  );
}

/// A script that dropped: the session was faded out and its toys stopped.
class ScriptHeld {
  final String id, name;
  final DateTime since;
  const ScriptHeld(this.id, this.name, this.since);
}

class ScriptLogEntry {
  final String origin, type, error;
  final bool ok;
  final double t;
  const ScriptLogEntry(this.origin, this.type, this.ok, this.error, this.t);
}

class ScriptsState {
  final ScriptsMode mode;
  final String error, fingerprint;
  final int port, tlsPort;
  final Map<String, String> scopes;
  final List<String> defaultScopes;
  final List<ScriptToken> tokens;
  final List<ScriptClient> clients;
  final List<ScriptHeld> held;
  final List<ScriptLogEntry> log;
  final Map<String, num> limits;

  const ScriptsState({
    this.mode = ScriptsMode.off,
    this.error = '',
    this.fingerprint = '',
    this.port = 0,
    this.tlsPort = 0,
    this.scopes = const {},
    this.defaultScopes = const [],
    this.tokens = const [],
    this.clients = const [],
    this.held = const [],
    this.log = const [],
    this.limits = const {},
  });

  factory ScriptsState.fromJson(Map<String, dynamic> j) => ScriptsState(
    mode: ScriptsMode.of(j['mode'] as String?),
    error: j['error'] as String? ?? '',
    fingerprint: j['fingerprint'] as String? ?? '',
    port: (j['port'] as num?)?.toInt() ?? 0,
    tlsPort: (j['tls_port'] as num?)?.toInt() ?? 0,
    scopes: {for (final e in (j['scopes'] as Map<String, dynamic>? ?? const {}).entries) e.key: e.value as String},
    defaultScopes: [for (final s in j['default_scopes'] as List<dynamic>? ?? const []) s as String],
    tokens: [
      for (final t in j['tokens'] as List<dynamic>? ?? const []) ScriptToken.fromJson(t as Map<String, dynamic>),
    ],
    clients: [
      for (final c in j['clients'] as List<dynamic>? ?? const []) ScriptClient.fromJson(c as Map<String, dynamic>),
    ],
    held: [
      for (final h in j['held'] as List<dynamic>? ?? const [])
        ScriptHeld(
          (h as Map<String, dynamic>)['id'] as String,
          h['name'] as String,
          ScriptToken._at(h['since']) ?? DateTime.now(),
        ),
    ],
    log: [
      for (final e in j['log'] as List<dynamic>? ?? const [])
        ScriptLogEntry(
          (e as Map<String, dynamic>)['origin'] as String? ?? '',
          e['type'] as String? ?? '',
          e['ok'] == true,
          e['error'] as String? ?? '',
          (e['t'] as num?)?.toDouble() ?? 0,
        ),
    ],
    limits: {for (final e in (j['limits'] as Map<String, dynamic>? ?? const {}).entries) e.key: e.value as num},
  );
}

/// A token just made, shown once.
class NewScriptToken {
  final String name, token;
  const NewScriptToken(this.name, this.token);
}
