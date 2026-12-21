/// The Guide API in the Dart sender: scripts, programs and AIs driving a session (the port of
/// tools/hivesight-sender/api.py and dispatcher.py; docs/development/hivesight-api.md describes it).
///
/// A client sends the same cues the Guide page does, as an origin that carries its token's scopes. The command table
/// (names, fields, scopes) is not written out here: it is the Python sender's, exported into
/// assets/hivesight/sender_defaults.json by export_defaults.py, so /api/describe gives what the Python sender's does and
/// the clients (`hivesight`, the MCP server) work against either.
///
/// Built: the tokens, modes Off, This computer (127.0.0.1, plain HTTP) and Network (also TLS on [tlsPort] with the
/// sender's certificate, which clients pin by its fingerprint), `GET /api/describe`, `GET /api/state`, `POST /api/cue`,
/// `GET /api/preview`, the WebSocket (drop and resume), scopes, the limits, scheduled cues (`at`/`in`) and the Guide
/// page's own controls.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

const apiModes = ['off', 'local', 'network'];

/// What a token may be given. `camera`, `light_pulse` and `preview` aren't given to a new token.
const apiScopes = {
  'settings': 'change settings (sound mix, effects, spiral, beats...)',
  'words': 'show and clear words',
  'picture': 'choose and play pictures and films, seek',
  'music': 'play and queue music',
  'toys': 'send toy commands to Vessels (their own Permissions still apply)',
  'camera': 'put the Guide’s camera on air (Vessels see what it sees)',
  'light_pulse': 'colour pulsing of the picture (never faster than the limit)',
  'preview': 'look at the picture being sent (a camera only if it also has camera)',
};
const apiDefaultScopes = ['settings', 'words', 'picture', 'music', 'toys'];

const apiLimits = <String, num>{
  'rate_per_s': 20.0, // cues a client may run a second, on average
  'burst': 50, // ... and in a burst
  'visual_per_s': 6, // changes to the look of the picture a second (a script can't strobe)
  'photic_max_hz': 3.0, // the fastest light pulse a script may make
  'pending_per_client': 2000, // cues one client may have waiting (`at`, `in`)
  'max_body': 262144, // bytes of a request
  'preview_per_s': 2.0,
  'preview_burst': 4,
  'preview_max_bytes': 150000,
};

/// What a script can't change: the Vessel's calibration, what it mirrors back, the encoder
const deniedPaths = ['view.', 'preview.', 'video.', 'stream.', 'media.file', 'media.source'];
const _visualPaths = ['fx.', 'spiral.', 'color.', 'image.', 'photic.'];
const _photicKeys = ['photic.on', 'photic.sync', 'photic.hz', 'beats.beat_hz'];
const _authFails = 10; // wrong tokens from one address in a minute before it is turned away a minute
const tokenNameMax = 40;
const _maxScheduled = 10000;
const _maxHorizonS = 24 * 3600;
const _logSize = 200;

bool _isNum(Object? v) => v is num;

final _types = <String, bool Function(Object?)>{
  'string': (v) => v is String,
  'int': (v) => v is int,
  'number': _isNum,
  'bool': (v) => v is bool,
  'object': (v) => v is Map,
  'array': (v) => v is List,
  'any': (v) => true,
};

/// Who a cue is from. [scopes] null: anything (the Guide page).
class CueOrigin {
  final String kind, name;
  final Set<String>? scopes;
  const CueOrigin(this.kind, [this.name = '', this.scopes]);
  String get label => name.isEmpty ? kind : '$kind:$name';
}

const guideOrigin = CueOrigin('gui');

/// The paths a `set`, `set_many` or `ramp` cue names.
List<String> pathsOf(Map<String, dynamic> f) {
  switch (f['type']) {
    case 'set' || 'ramp':
      return ['${f['path'] ?? ''}'];
    case 'set_many':
      final v = f['values'];
      return v is Map ? [for (final k in v.keys) '$k'] : const [];
  }
  return const [];
}

// ---------------------------------------------------------------------- tokens

/// The tokens, as names, scopes and a hash of each (the token itself is shown once). The file is the Python sender's
/// api-tokens.json.
class TokenStore {
  TokenStore(this.path, {double Function()? clock}) : _now = clock ?? (() => DateTime.now().millisecondsSinceEpoch / 1000) {
    final p = path;
    if (p != null && File(p).existsSync()) {
      try {
        for (final r in (jsonDecode(File(p).readAsStringSync())['tokens'] as List)) {
          final rec = Map<String, dynamic>.from(r as Map);
          tokens['${rec['id']}'] = rec;
          _byHash['${rec['hash']}'] = '${rec['id']}';
        }
      } catch (_) {
        tokens.clear();
        _byHash.clear();
      }
    }
  }

  final String? path;
  final double Function() _now;
  final Map<String, Map<String, dynamic>> tokens = {};
  final Map<String, String> _byHash = {};
  double _savedUse = 0;

  static String _hash(String token) => crypto.sha256.convert(utf8.encode(token)).toString();

  /// Makes a token: its text (shown once) and its record. Throws [ArgumentError] with the reason in words.
  (String, Map<String, dynamic>) create(String name, Iterable<Object?> scopes, [num? days]) {
    name = name.trim();
    if (name.length > tokenNameMax) name = name.substring(0, tokenNameMax);
    if (name.isEmpty) throw ArgumentError('a token needs a name');
    if (tokens.values.any((t) => '${t['name']}'.toLowerCase() == name.toLowerCase())) {
      throw ArgumentError('there is a token called $name already');
    }
    final kept = {for (final s in scopes) if (apiScopes.containsKey(s)) s as String}.toList()..sort();
    final rnd = math.Random.secure();
    final bytes = List<int>.generate(32, (_) => rnd.nextInt(256));
    final token = 'hs_${base64Url.encode(bytes).replaceAll('=', '')}';
    final id = List<int>.generate(4, (_) => rnd.nextInt(256)).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final now = _now();
    final rec = <String, dynamic>{
      'id': id,
      'name': name,
      'hash': _hash(token),
      'scopes': kept,
      'created': now,
      'last_used': 0.0,
      'expires': days != null && days > 0 ? now + days * 86400 : null,
    };
    tokens[id] = rec;
    _byHash['${rec['hash']}'] = id;
    _save();
    return (token, rec);
  }

  bool revoke(String id) {
    final rec = tokens.remove(id);
    if (rec == null) return false;
    _byHash.remove(rec['hash']);
    _save();
    return true;
  }

  /// The record for [token] if it's one and hasn't expired.
  Map<String, dynamic>? find(String token) {
    final rec = tokens[_byHash[_hash(token)]];
    if (rec == null) return null;
    final exp = rec['expires'];
    if (exp is num && exp < _now()) return null;
    return rec;
  }

  void used(Map<String, dynamic> rec) {
    rec['last_used'] = _now();
    if ((rec['last_used'] as double) - _savedUse > 60) {
      // not a write for every request
      _savedUse = rec['last_used'] as double;
      _save();
    }
  }

  List<Map<String, dynamic>> listing() => [
    for (final r in tokens.values.toList()..sort((a, b) => (a['created'] as num).compareTo(b['created'] as num)))
      {for (final e in r.entries) if (e.key != 'hash') e.key: e.value},
  ];

  void _save() {
    final p = path;
    if (p == null) return;
    try {
      File(p).parent.createSync(recursive: true);
      final part = File('$p.part')..writeAsStringSync(jsonEncode({'version': 1, 'tokens': tokens.values.toList()}));
      part.renameSync(p);
    } on FileSystemException {
      // can't keep the tokens: they work until the sender stops
    }
  }
}

// ------------------------------------------------------------------ the host

/// What the API needs of the sender.
abstract class ApiHost {
  Map<String, dynamic> get state;
  bool get sessionOn;
  List<Map<String, dynamic>> get vessels;
  Map<String, dynamic>? get onAir;

  /// Runs a checked cue for [origin]; throws [CueError] with the reason in words.
  FutureOr<void> run(Map<String, dynamic> fields, CueOrigin origin);

  /// Something the Guide page shows has changed (the tokens, the clients, the mode).
  void changed();

  /// Stops the ramps [label] (or a kind) began.
  void cancelRamps(String label);

  /// Sets a setting as the Guide page would (the Vessels hear it).
  void setState(String path, Object? value);

  /// Sends a toy command (base64) to one Vessel, as the Guide page would.
  void sendToys(String vesselId, String b64);

  /// What the preview needs to know before it shows the program: `session`, `camera` (it is in the picture),
  /// `private` (a file the Guide chose from outside the media folder is), `on_air` and `to`.
  Map<String, dynamic> previewFacts();

  /// A JPEG of the picture being sent, of at most [maxBytes] (less sharp if it has to be); null when there is none.
  Future<Uint8List?> previewJpeg(int maxBytes);
}

class CueError implements Exception {
  final String message;
  CueError(this.message);
  @override
  String toString() => message;
}

// ------------------------------------------------------------------ the service

class GuideApi {
  GuideApi({
    required this.host,
    required this.commands,
    required this.tokens,
    this.port = 8765,
    this.tlsPort = 8766,
    this.certPem = const [],
    this.keyPem = const [],
    double Function()? clock,
  }) : _now = clock ?? _stopwatch() {
    _t0 = _now();
    for (final c in commands) {
      _byName['${c['name']}'] = c;
    }
  }

  static double Function() _stopwatch() {
    final w = Stopwatch()..start();
    return () => w.elapsedMicroseconds / 1e6;
  }

  final ApiHost host;

  /// The Python sender's `describe()` of every command.
  final List<Map<String, dynamic>> commands;
  final TokenStore tokens;
  final int port, tlsPort;
  final List<int> certPem, keyPem;
  final double Function() _now;
  late double _t0;
  final Map<String, Map<String, dynamic>> _byName = {};

  String mode = 'off', error = '';
  HttpServer? _server, _tlsServer;
  int _localPort = 0, _tlsBound = 0;
  final Map<String, (double, double)> _looks = {}; // token id -> (looks left, when)
  final Map<String, (double, double)> _buckets = {}; // origin -> (cues left, when)
  final Queue<double> _visual = Queue();
  final Map<String, List<double>> _fails = {};
  final Queue<Map<String, dynamic>> log = Queue();
  final Map<int, _Pending> _pending = {};
  final Map<String, _Conn> _conns = {}; // token id -> its client on a WebSocket
  final Map<String, _Held> _held = {}; // token id -> a client that dropped
  final Map<String, Map<String, String>> _toysLast = {}; // token id -> vessel id -> last toy command
  final Map<(String, String), _Cancel> _toyRamps = {}; // (token id, vessel id) -> the resume ramp
  static const _stopToys = 'QA=='; // others.h vibeStop (0x40)
  int _nextId = 1;
  Timer? _tick;

  /// Seconds on the session's clock (what `at` means).
  double clock() => _now() - _t0;

  /// A session begins or ends: its clock is 0 now, and the cues waiting from the last are dropped.
  void resetClock() {
    _t0 = _now();
    cancelAll();
  }

  // ----- listening

  /// SHA-256 of the certificate clients pin, as hex (Network mode).
  String fingerprint() {
    try {
      final pem = utf8.decode(certPem);
      final b64 = RegExp(r'-----BEGIN CERTIFICATE-----([^-]+)-----END CERTIFICATE-----').firstMatch(pem)?.group(1);
      if (b64 == null) return '';
      return crypto.sha256.convert(base64.decode(b64.replaceAll(RegExp(r'\s'), ''))).toString();
    } catch (_) {
      return '';
    }
  }

  Future<void> setMode(String m) async {
    if (!apiModes.contains(m)) return;
    await _stop();
    error = '';
    var use = m;
    if (m == 'local' || m == 'network') {
      try {
        final s = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
        _server = s;
        _localPort = s.port;
        s.listen(_request, onError: (_) {});
        if (m == 'network') {
          final ctx = SecurityContext()
            ..useCertificateChainBytes(certPem)
            ..usePrivateKeyBytes(keyPem);
          final t = await HttpServer.bindSecure(InternetAddress.anyIPv4, tlsPort, ctx);
          _tlsServer = t;
          _tlsBound = t.port;
          // A client that fails the handshake (a wrong pin, a probe) is no error of the server's
          t.listen(_request, onError: (_) {});
        }
        _tick = Timer.periodic(const Duration(seconds: 1), (_) => _ticker());
      } on SocketException catch (e) {
        error = "Can't listen: ${e.osError?.message ?? e.message}";
        use = 'off';
        await _stop();
      } on TlsException catch (e) {
        error = "Can't listen: ${e.message}";
        use = 'off';
        await _stop();
      }
    }
    mode = use;
    host.changed();
  }

  /// Nothing listens, and what clients had waiting is dropped.
  Future<void> _stop() async {
    _tick?.cancel();
    _tick = null;
    for (final c in _conns.values.toList()) {
      c.bye = true;
      unawaited(c.ws.close(4004, 'scripts are off'));
    }
    _conns.clear();
    _held.clear();
    _stopToyRamps();
    cancelAll(kind: 'api');
    host.cancelRamps('api');
    final s = _server, t = _tlsServer;
    _server = _tlsServer = null;
    _localPort = _tlsBound = 0;
    await s?.close(force: true);
    await t?.close(force: true);
  }

  Future<void> stop() => _stop();

  /// Once a second: tell each client the status, send away those whose token ran out, and drop their cues.
  void _ticker() {
    final live = {for (final r in tokens.tokens.values) 'api:${r['name']}'};
    for (final n in _pending.keys.toList()) {
      final o = _pending[n]!.origin;
      if (o.kind == 'api' && !live.contains(o.label)) cancel(n);
    }
    for (final e in _conns.entries.toList()) {
      final rec = tokens.tokens[e.key];
      final exp = rec?['expires'];
      if (rec == null || (exp is num && exp < _wallNow())) {
        disconnect(e.key);
        continue;
      }
      final msg = jsonEncode({'type': 'status', ...status(e.key)});
      if (e.value.lastStatus != msg) {
        e.value.lastStatus = msg;
        _send(e.value, msg);
      }
    }
  }

  double _wallNow() => DateTime.now().millisecondsSinceEpoch / 1000;

  void _send(_Conn c, String msg) {
    try {
      c.ws.add(msg);
    } catch (_) {}
  }

  // ----- the dispatcher

  /// The scope a cue needs, or null if it's the Guide page's alone.
  String? scopeOf(Map<String, dynamic> cmd, Map<String, dynamic> f) {
    final scopes = [for (final s in cmd['scopes'] as List) '$s'];
    if (scopes.isEmpty) return null;
    if (scopes.contains('light_pulse')) {
      final photic = pathsOf(f).any((p) => p.startsWith('photic.'));
      return photic ? 'light_pulse' : 'settings';
    }
    return scopes.first;
  }

  /// Checks [cue] against its command's schema. Returns the command and the fields without `at`/`in`, and when it is
  /// due (session clock) or null. Throws [CueError].
  (Map<String, dynamic>, Map<String, dynamic>, double?) validate(Map<String, dynamic> cue) {
    final name = cue['type'];
    final cmd = name is String ? _byName[name] : null;
    if (cmd == null) throw CueError('unknown command ${name is String ? "'$name'" : name}');
    final f = {for (final e in cue.entries) if (e.key != 'at' && e.key != 'in') e.key: e.value};
    double? due;
    if (cue.containsKey('at') || cue.containsKey('in')) {
      if (cmd['cue'] != true) throw CueError("$name can't be scheduled");
      if (cue.containsKey('at') && cue.containsKey('in')) throw CueError('give at or in, not both');
      final when = cue.containsKey('at') ? cue['at'] : cue['in'];
      if (when is! num || when < 0 || when > _maxHorizonS) {
        throw CueError('at/in must be a number of seconds, up to 24 hours');
      }
      due = cue.containsKey('at') ? when.toDouble() : clock() + when;
    }
    final params = (cmd['params'] as Map).cast<String, dynamic>();
    for (final e in params.entries) {
      final p = (e.value as Map).cast<String, dynamic>();
      if (!f.containsKey(e.key)) {
        if (p['required'] == true) throw CueError('$name: ${e.key} is missing');
        continue;
      }
      final v = f[e.key];
      if (v == null && p['nullable'] == true) continue;
      if (!(_types['${p['type']}'] ?? (_) => false)(v)) throw CueError('$name: ${e.key} must be a ${p['type']}');
      if (v is num) {
        if ((p['min'] is num && v < (p['min'] as num)) || (p['max'] is num && v > (p['max'] as num))) {
          throw CueError('$name: ${e.key} must be between ${p['min'] ?? '-'} and ${p['max'] ?? '-'}');
        }
      }
      if (p['enum'] is List && !(p['enum'] as List).contains(v)) {
        throw CueError('$name: ${e.key} must be one of ${p['enum']}');
      }
      if (p['max_len'] is num && v is String && v.length > (p['max_len'] as num)) {
        throw CueError('$name: ${e.key} is too long (over ${p['max_len']})');
      }
    }
    if (cmd['extra'] != true) {
      final unknown = f.keys.where((k) => !params.containsKey(k) && k != 'type').toList()..sort();
      if (unknown.isNotEmpty) throw CueError('$name: unknown field ${unknown.first}');
    }
    return (cmd, f, due);
  }

  /// Why [origin] may not run this, or null. The scope, then what a script may not name.
  String? denied(Map<String, dynamic> cmd, Map<String, dynamic> f, CueOrigin origin) {
    final scope = scopeOf(cmd, f);
    if (origin.kind != 'api') return null;
    if (scope == null) return "${cmd['name']}: only the Guide page can do that";
    if (origin.scopes != null && !origin.scopes!.contains(scope)) {
      return '${cmd['name']}: this client may not use $scope';
    }
    final spec = f['spec'];
    final names = <Object?>[f['file']];
    if (spec is Map) {
      if (spec['kind'] == 'camera' && !(origin.scopes?.contains('camera') ?? false)) {
        return 'this client may not use camera';
      }
      if (spec['trusted'] != null && spec['trusted'] != false) return "trusted isn't a field for scripts";
      names.add(spec['file']);
    }
    for (final n in names) {
      if (n is String &&
          (n.startsWith('/') || n.startsWith('~') || n.contains('\\') || RegExp(r'^[A-Za-z]:').hasMatch(n) || n.split('/').contains('..'))) {
        return 'files are named by their place in the media or music folder';
      }
    }
    for (final p in pathsOf(f)) {
      if (deniedPaths.any(p.startsWith)) return "$p isn't a setting scripts can change";
    }
    return null;
  }

  /// Rates and budgets, held to when a cue runs (so a cue scheduled ahead is held to them at its time).
  String? _runGuard(Map<String, dynamic> f, CueOrigin origin) {
    if (origin.kind != 'api') return null;
    final now = _now();
    final burst = apiLimits['burst']!.toDouble(), rate = apiLimits['rate_per_s']!.toDouble();
    final (l0, t0) = _buckets[origin.name] ?? (burst, now);
    final level = math.min(burst, l0 + (now - t0) * rate);
    if (level < 1) {
      _buckets[origin.name] = (level, now);
      return 'too many cues (over ${apiLimits['rate_per_s']!.toStringAsFixed(0)} a second)';
    }
    final paths = pathsOf(f);
    final visual = paths.any((p) => _visualPaths.any(p.startsWith));
    if (visual) {
      while (_visual.isNotEmpty && now - _visual.first > 1.0) {
        _visual.removeFirst();
      }
      if (_visual.length >= apiLimits['visual_per_s']!) {
        _buckets[origin.name] = (level, now);
        return 'the picture can change ${apiLimits['visual_per_s']} times a second at most';
      }
    }
    final why = _photicRefusal(f, paths);
    if (why != null) {
      _buckets[origin.name] = (level, now);
      return why;
    }
    if (visual) _visual.add(now);
    _buckets[origin.name] = (level - 1, now);
    return null;
  }

  /// No pulse faster than the limit: whatever the cue changes of the pulse (or the beat it follows) must leave it at or under.
  String? _photicRefusal(Map<String, dynamic> f, List<String> paths) {
    if (!paths.any(_photicKeys.contains)) return null;
    final fresh = <String, Object?>{};
    if (f['type'] == 'set') {
      fresh['${f['path']}'] = f['value'];
    } else if (f['type'] == 'ramp') {
      fresh['${f['path']}'] = f['to'];
    } else if (f['values'] is Map) {
      for (final e in (f['values'] as Map).entries) {
        fresh['${e.key}'] = e.value;
      }
    }
    Object? get(String path) {
      if (fresh.containsKey(path)) return fresh[path];
      final k = path.split('.');
      return (host.state[k[0]] as Map)[k[1]];
    }

    try {
      bool truth(Object? v) => v is bool ? v : (v is num ? v != 0 : (v is String ? v.isNotEmpty : false));
      final on = truth(get('photic.on')), sync = truth(get('photic.sync'));
      final hzV = get(sync ? 'beats.beat_hz' : 'photic.hz');
      if (hzV is! num) return "that isn't a value for the light pulse";
      final hz = hzV.toDouble();
      final max = apiLimits['photic_max_hz']!.toDouble();
      if (on && hz > max) {
        final what = sync ? 'the beat it follows (beats.beat_hz, as photic.sync is on)' : 'photic.hz';
        return 'light pulses are limited to ${max.toStringAsFixed(0)} Hz for scripts, and $what is ${_g(hz)}';
      }
    } catch (_) {
      return "that isn't a value for the light pulse";
    }
    return null;
  }

  static String _g(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';

  /// Runs [cue] now, or at its `at`/`in`. {ok: true} (with the id and time of a scheduled one) or {ok: false, error}.
  Future<Map<String, dynamic>> apply(Map<String, dynamic> cue, CueOrigin origin) async {
    final (Map<String, dynamic> cmd, Map<String, dynamic> f, double? due) vals;
    try {
      vals = validate(cue);
      final why = denied(vals.$1, vals.$2, origin);
      if (why != null) throw CueError(why);
    } on CueError catch (e) {
      _note(origin, cue, false, e.message);
      return {'ok': false, 'error': e.message, 'unknown': e.message.startsWith('unknown command')};
    }
    final due = vals.$3;
    if (due != null && due > clock()) {
      if (_pending.length >= _maxScheduled) return {'ok': false, 'error': 'too many cues are waiting', 'unknown': false};
      final n = _nextId++;
      _pending[n] = _Pending(due, vals.$2, origin, Timer(Duration(microseconds: ((due - clock()) * 1e6).round()), () => unawaited(_due(n))));
      return {'ok': true, 'id': n, 'at': due};
    }
    return _run(vals.$2, origin);
  }

  Future<void> _due(int n) async {
    final p = _pending.remove(n);
    if (p != null) await _run(p.fields, p.origin);
  }

  Future<Map<String, dynamic>> _run(Map<String, dynamic> f, CueOrigin origin) async {
    final t = clock();
    final why = _runGuard(f, origin);
    if (why != null) {
      _note(origin, f, false, why, t);
      return {'ok': false, 'error': why, 'unknown': false};
    }
    try {
      await host.run(f, origin);
    } on CueError catch (e) {
      _note(origin, f, false, e.message, t);
      return {'ok': false, 'error': e.message, 'unknown': false};
    } catch (e) {
      _note(origin, f, false, '$e', t);
      return {'ok': false, 'error': "${f['type']} failed", 'unknown': false};
    }
    _note(origin, f, true, '', t);
    _tapToys(f, origin);
    return {'ok': true};
  }

  void _note(CueOrigin origin, Map<String, dynamic> cue, bool ok, String err, [double? t]) {
    log.add({'t': double.parse((t ?? clock()).toStringAsFixed(3)), 'origin': origin.label, 'type': cue['type'], 'ok': ok, 'error': err});
    while (log.length > _logSize) {
      log.removeFirst();
    }
  }

  int pendingCount(String label) => _pending.values.where((p) => p.origin.label == label).length;

  void cancel(int n) => _pending.remove(n)?.timer.cancel();

  void cancelOrigin(String label) {
    for (final n in [for (final e in _pending.entries) if (e.value.origin.label == label) e.key]) {
      cancel(n);
    }
  }

  void cancelAll({String? kind}) {
    for (final n in [for (final e in _pending.entries) if (kind == null || e.value.origin.kind == kind) e.key]) {
      cancel(n);
    }
  }

  // ----- what the Guide page does

  /// Makes a token. Returns (its text, record), or throws [ArgumentError].
  (String, Map<String, dynamic>) createToken(String name, Iterable<Object?>? scopes, num? days) {
    final r = tokens.create(name, scopes ?? apiDefaultScopes, days);
    host.changed();
    return r;
  }

  Future<void> revoke(String id) async {
    final rec = tokens.tokens[id];
    await disconnect(id);
    _held.remove(id);
    _toysLast.remove(id);
    _stopToyRamps(id);
    if (rec != null) {
      final label = 'api:${rec['name']}';
      cancelOrigin(label);
      host.cancelRamps(label);
    }
    tokens.revoke(id);
    host.changed();
  }

  /// The Guide sends a client away: no fade, nothing to resume.
  Future<void> disconnect(String id) async {
    final c = _conns[id];
    if (c == null) return;
    c.bye = true;
    final label = 'api:${c.name}';
    unawaited(c.ws.close(4004, 'disconnected by the Guide'));
    cancelOrigin(label);
    host.cancelRamps(label);
    _conns.remove(id);
    host.changed();
  }

  /// A client of the token ran a cue: what it told the toys last, to give them back on resume.
  void _tapToys(Map<String, dynamic> cue, CueOrigin origin) {
    if (origin.kind != 'api' || cue['type'] != 'toys') return;
    final rec = tokens.tokens.values.where((r) => r['name'] == origin.name).firstOrNull;
    if (rec == null) return;
    final id = '${rec['id']}';
    final mine = _toysLast.putIfAbsent(id, () => {});
    final to = '${cue['to'] ?? ''}';
    final v = '${cue['v'] ?? ''}';
    _stopToyRamp(id, to); // the script's own command takes over
    List<int> bytes;
    try {
      bytes = base64.decode(v);
    } catch (_) {
      return;
    }
    // A Vibe stop (0x40) clears what the toys had; the box's own stop (0x50) leaves them. E-stim is never given back
    // on resume: it only plays while its Guide keeps saying it, and nothing should start a person's box by itself
    if (bytes.isNotEmpty && bytes[0] == 0x40) {
      mine.remove(to);
    } else if (bytes.isEmpty || !(bytes[0] >= 0x50 && bytes[0] <= 0x5F)) {
      mine[to] = v;
    }
  }

  // ----- drop and resume

  /// A client that was driving has gone: fade out, stop its toys, keep what it had.
  void _hold(_Conn c) {
    final rec = tokens.tokens[c.tokenId];
    if (rec == null || mode == 'off' || _held.containsKey(c.tokenId)) return;
    final st = host.state;
    final saved = {'fx.fade': (st['fx'] as Map)['fade'], 'mix.master': (st['mix'] as Map)['master']};
    final toys = Map<String, String>.from(_toysLast[c.tokenId] ?? const {});
    _stopToyRamps(c.tokenId);
    final label = 'api:${c.name}';
    cancelOrigin(label);
    host.cancelRamps(label);
    host.setState('fx.fade', 0.0);
    host.setState('mix.master', 0.0);
    for (final to in toys.keys) {
      host.sendToys(to, _stopToys);
      Timer(const Duration(milliseconds: 1500), () => host.sendToys(to, _stopToys));
    }
    _held[c.tokenId] = _Held(c.name, _wallNow(), saved, toys);
    host.changed();
  }

  /// Fade back up and give the toys what they had.
  Future<bool> resume(String id) async {
    final h = _held.remove(id);
    if (h == null) return false;
    final rec = tokens.tokens[id];
    for (final e in h.saved.entries) {
      host.setState(e.key, e.value);
    }
    if (rec != null && (rec['scopes'] as List).contains('toys')) {
      final fx = host.state['fx'];
      final secs = math.max(((fx is Map ? fx['fade_s'] : null) as num?)?.toDouble() ?? 1.5, 0.5);
      for (final e in h.toys.entries) {
        _stopToyRamp(id, e.key);
        final token = _Cancel();
        _toyRamps[(id, e.key)] = token;
        unawaited(_toyRamp(id, e.key, e.value, secs, token));
      }
    }
    host.changed();
    return true;
  }

  /// Leave it as it is: faded out, with nothing to resume.
  void discard(String id) {
    final ok = _held.remove(id) != null;
    _stopToyRamps(id);
    if (ok) {
      _toysLast.remove(id);
      host.changed();
    }
  }

  // A resumed Vibe command comes back over the picture's fade rather than all at once: the sender sends it with every
  // level scaled up from 0, a step only when a rounded level changes, never faster than _toyRampStepS. The command's
  // other bytes (speed, pattern, a custom pattern's hash) stay as they were, so patterns are scaled the same way. What
  // it can't read goes out whole at the end. The script's own toy command to that Vessel, a new drop, discard, revoke and
  // Scripts off end it.
  void _stopToyRamp(String id, String to) => _toyRamps.remove((id, to))?.stop = true;

  void _stopToyRamps([String? id]) {
    for (final k in _toyRamps.keys.toList()) {
      if (id == null || k.$1 == id) _toyRamps.remove(k)!.stop = true;
    }
  }

  /// A Vibe set command (base64) with its levels times [k], or null if it isn't one we can read.
  static String? scaledVibe(String v, double k) {
    List<int> raw;
    try {
      raw = base64.decode(v);
    } catch (_) {
      return null;
    }
    final b = List<int>.of(raw);
    if (b.length < 2 || b[0] != 0x41) return null;
    var n = 0;
    for (var m = b[1] & 0x3F; m != 0; m >>= 1) {
      n += m & 1;
    }
    if (b.length < 2 + n + 3) return null;
    for (var i = 2; i < 2 + n; i++) {
      b[i] = math.min(b[i], (b[i] * k + 0.5).floor());
    }
    return base64.encode(b);
  }

  Future<void> _toyRamp(String id, String to, String v, double secs, _Cancel token) async {
    try {
      if (scaledVibe(v, 1.0) != null) {
        final w = Stopwatch()..start();
        String? last;
        while (!token.stop) {
          final k = math.min(1.0, w.elapsedMicroseconds / 1e6 / secs);
          final step = scaledVibe(v, k);
          if (step != last && k < 1.0) {
            host.sendToys(to, step!);
            last = step;
          }
          if (k >= 1.0) break;
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
      }
      if (!token.stop) host.sendToys(to, v);
    } finally {
      if (_toyRamps[(id, to)] == token) _toyRamps.remove((id, to));
    }
  }

  // ----- status

  Map<String, dynamic> status([String? tokenId]) => {
    'clock': double.parse(clock().toStringAsFixed(2)),
    'session': host.sessionOn,
    'vessels': host.vessels,
    'on_air': host.onAir,
    'held': tokenId != null && _held[tokenId] != null ? {'since': _held[tokenId]!.since} : null,
  };

  Map<String, dynamic> describe() => {
    'commands': [for (final c in commands) if ((c['scopes'] as List).isNotEmpty) c],
    'scopes': apiScopes,
    'limits': apiLimits,
    'denied_settings': deniedPaths,
  };

  /// For the Guide page (the `api` part of the sender's summary).
  Map<String, dynamic> summary() => {
    'mode': mode,
    'error': error,
    'port': _localPort,
    'tls_port': _tlsBound,
    'fingerprint': fingerprint(),
    'scopes': apiScopes,
    'default_scopes': apiDefaultScopes,
    'limits': apiLimits,
    'tokens': tokens.listing(),
    'clients': [
      for (final c in _conns.values)
        {
          'id': c.tokenId,
          'name': c.name,
          'addr': c.addr,
          'since': c.since,
          'cues': c.cues,
          'last': c.lastType,
          'last_t': c.lastT,
          'rate': c.times.where((t) => _now() - t < 1.0).length,
        },
    ],
    'held': [
      for (final e in _held.entries) {'id': e.key, 'name': e.value.name, 'since': e.value.since},
    ],
    'log': [
      for (final e in log.toList().reversed.take(60).toList().reversed)
        if ('${e['origin']}'.startsWith('api')) e,
    ],
  };

  /// Who a token's cues are from.
  CueOrigin originOf(Map<String, dynamic> rec) =>
      CueOrigin('api', '${rec['name']}', {for (final s in rec['scopes'] as List) '$s'});

  // ----- WebSocket

  Future<void> _ws(HttpRequest r, Map<String, dynamic> rec, String addr) async {
    if (!WebSocketTransformer.isUpgradeRequest(r)) {
      return _json(r, 400, {'ok': false, 'error': 'this address is a WebSocket'});
    }
    final ws = await WebSocketTransformer.upgrade(r, compression: CompressionOptions.compressionOff);
    ws.pingInterval = const Duration(seconds: 5);
    final id = '${rec['id']}';
    final old = _conns[id];
    if (old != null) {
      // the same client coming back before its old connection has timed out
      old.bye = true;
      unawaited(old.ws.close(4003, 'replaced by a new connection'));
    }
    final conn = _Conn(id, '${rec['name']}', addr, ws, _wallNow());
    _conns[id] = conn;
    _send(
      conn,
      jsonEncode({
        'type': 'hello',
        'name': rec['name'],
        'scopes': rec['scopes'],
        'limits': apiLimits,
        ...status(id),
      }),
    );
    final held = _held[id];
    if (held != null) _send(conn, jsonEncode({'type': 'held', 'since': held.since, 'can_resume': true}));
    host.changed();
    ws.listen(
      (m) {
        if (m is String) unawaited(_wsMessage(conn, rec, m));
      },
      onDone: () {
        if (_conns[id] == conn) {
          _conns.remove(id);
          if (!conn.bye && conn.acted) {
            _hold(conn);
          } else {
            host.changed();
          }
        }
      },
      onError: (_) {},
    );
  }

  Future<void> _wsMessage(_Conn conn, Map<String, dynamic> rec, String data) async {
    if (data.length > apiLimits['max_body']!) {
      unawaited(conn.ws.close(1009, 'too big'));
      return;
    }
    Map<String, dynamic> msg;
    try {
      final j = jsonDecode(data);
      if (j is! Map) throw const FormatException();
      msg = Map<String, dynamic>.from(j);
    } catch (_) {
      _send(conn, jsonEncode({'type': 'result', 'ok': false, 'error': 'not a JSON object'}));
      return;
    }
    final ref = msg.remove('ref');
    final kind = msg['type'];
    void reply(Map<String, dynamic> kw) => _send(conn, jsonEncode({'type': 'result', 'ref': ref, ...kw}));
    final id = '${rec['id']}';
    switch (kind) {
      case 'bye':
        conn.bye = true;
        unawaited(conn.ws.close());
      case 'resume':
        final ok = await resume(id);
        reply({'ok': ok, if (!ok) 'error': 'nothing to resume'});
      case 'describe':
        _send(conn, jsonEncode({'type': 'describe', 'ref': ref, ...describe()}));
      case 'state':
        _send(conn, jsonEncode({'type': 'state', 'ref': ref, 'state': host.state, ...status(id)}));
      case 'ping':
        _send(conn, jsonEncode({'type': 'pong', 'ref': ref}));
      default:
        reply(await cueFor(msg, rec, conn));
    }
  }

  // ----- HTTP

  Future<void> _request(HttpRequest r) async {
    try {
      await _handle(r);
    } catch (e) {
      try {
        await _json(r, 500, {'ok': false, 'error': 'the sender failed on that request'});
      } catch (_) {}
    }
  }

  Future<void> _json(HttpRequest r, int status, Object body) async {
    r.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await r.response.close();
  }

  Future<void> _handle(HttpRequest r) async {
    final addr = r.connectionInfo?.remoteAddress.address ?? '?';
    final now = _now();
    final fails = (_fails[addr] ?? const <double>[]).where((t) => now - t < 60).toList();
    _fails[addr] = fails;
    if (fails.length >= _authFails) {
      return _json(r, 429, {'ok': false, 'error': 'too many wrong tokens; wait a minute'});
    }
    if (r.headers.value('Origin') != null) {
      // a web page, not a script
      return _json(r, 403, {'ok': false, 'error': 'not for web pages'});
    }
    final head = r.headers.value('Authorization') ?? '';
    final rec = head.length > 7 && head.substring(0, 7).toLowerCase() == 'bearer ' ? tokens.find(head.substring(7).trim()) : null;
    if (rec == null) {
      fails.add(now);
      return _json(r, 401, {'ok': false, 'error': 'a valid token is needed'});
    }
    tokens.used(rec);
    final path = r.uri.path;
    if (r.method == 'GET' && path == '/api/describe') return _json(r, 200, describe());
    if (r.method == 'GET' && path == '/api/state') {
      return _json(r, 200, {'state': host.state, 'status': status('${rec['id']}')});
    }
    if (r.method == 'POST' && path == '/api/cue') return _postCue(r, rec);
    if (r.method == 'GET' && path == '/api/preview') return _getPreview(r, rec);
    if (path == '/api/ws') return _ws(r, rec, addr);
    return _json(r, 404, {'ok': false, 'error': 'no such address'});
  }

  /// A budget of looks per token, apart from the cues'.
  bool _lookAllowed(String tokenId) {
    final now = _now();
    final burst = apiLimits['preview_burst']!.toDouble();
    final (had, t) = _looks[tokenId] ?? (burst, now);
    final level = math.min(burst, had + (now - t) * apiLimits['preview_per_s']!.toDouble());
    _looks[tokenId] = (level < 1 ? level : level - 1, now);
    return level >= 1;
  }

  /// A JPEG of the picture being sent to the Vessels: the picture only, before their spiral, words and light pulse
  /// are drawn on it. Read only, and it shows nothing the token couldn't have put on air itself.
  Future<void> _getPreview(HttpRequest r, Map<String, dynamic> rec) async {
    Future<void> no(int status, String error) => _json(r, status, {'ok': false, 'error': error});
    final scopes = rec['scopes'] as List;
    if (!scopes.contains('preview')) return no(403, 'this client may not use preview');
    if (!_lookAllowed('${rec['id']}')) {
      return no(429, "too many looks (over ${apiLimits['preview_per_s']!.toStringAsFixed(0)} a second)");
    }
    final facts = host.previewFacts();
    if (facts['session'] != true) return no(409, 'no session is on, so no picture is being sent');
    if (facts['camera'] == true && !scopes.contains('camera')) {
      return no(403, 'the camera is on air, and this client may not use camera');
    }
    if (facts['private'] == true) {
      return no(403, "a file the Guide chose from outside the media folder is on air; scripts can't see it");
    }
    final jpeg = await host.previewJpeg(apiLimits['preview_max_bytes']!.toInt());
    if (jpeg == null) return no(409, 'no picture yet (the stream is starting)');
    r.response
      ..statusCode = 200
      ..headers.contentType = ContentType('image', 'jpeg')
      ..headers.set('X-HiveSight-Shows', jsonEncode({'on_air': facts['on_air'], 'to': facts['to']}))
      ..headers.set('Cache-Control', 'no-store')
      ..contentLength = jpeg.length
      ..add(jpeg);
    await r.response.close();
  }

  Future<void> _postCue(HttpRequest r, Map<String, dynamic> rec) async {
    final max = apiLimits['max_body']!.toInt();
    final bytes = BytesBuilder(copy: false);
    await for (final b in r) {
      bytes.add(b);
      if (bytes.length > max) return _json(r, 413, {'ok': false, 'error': 'the request is too big'});
    }
    Object? body;
    try {
      body = jsonDecode(utf8.decode(bytes.takeBytes()));
    } catch (_) {
      return _json(r, 400, {'ok': false, 'error': 'the body must be JSON'});
    }
    final many = body is Map && body['cues'] is List;
    final cues = many ? (body['cues'] as List) : [body];
    if (!cues.every((c) => c is Map) || cues.length > 500) {
      return _json(r, 400, {'ok': false, 'error': 'send a cue, or {"cues": [up to 500]}'});
    }
    final results = <Map<String, dynamic>>[];
    for (final c in cues) {
      results.add(await cueFor(Map<String, dynamic>.from(c as Map), rec));
    }
    final allOk = results.every((x) => x['ok'] == true);
    return _json(r, allOk ? 200 : 422, many ? {'results': results} : results.first);
  }
}

/// Runs one cue as the token's client. A cue from a client with a held session discards it.
extension _CueFor on GuideApi {
  Future<Map<String, dynamic>> cueFor(Map<String, dynamic> cue, Map<String, dynamic> rec, [_Conn? conn]) async {
    final origin = originOf(rec);
    if ((cue.containsKey('at') || cue.containsKey('in')) && pendingCount(origin.label) >= apiLimits['pending_per_client']!) {
      return {'ok': false, 'error': 'too many cues are waiting', 'unknown': false};
    }
    final res = await apply(cue, origin);
    if (res['ok'] == true) {
      if (conn != null) {
        conn.acted = true;
        conn.cues++;
        conn.lastType = '${cue['type']}';
        conn.lastT = _wallNow();
        conn.times.add(_now());
        if (conn.times.length > 200) conn.times.removeAt(0);
      }
      if (_held.remove('${rec['id']}') != null) host.changed();
    }
    return res;
  }
}

class _Conn {
  _Conn(this.tokenId, this.name, this.addr, this.ws, this.since);
  final String tokenId, name, addr;
  final WebSocket ws;
  final double since;
  int cues = 0;
  String lastType = '', lastStatus = '';
  double lastT = 0;
  bool acted = false; // it has run a cue: dropping then leaves the session faded out
  bool bye = false; // it left on purpose, or the Guide sent it away
  final List<double> times = [];
}

class _Held {
  _Held(this.name, this.since, this.saved, this.toys);
  final String name;
  final double since;
  final Map<String, Object?> saved;
  final Map<String, String> toys;
}

class _Cancel {
  bool stop = false;
}

class _Pending {
  _Pending(this.due, this.fields, this.origin, this.timer);
  final double due;
  final Map<String, dynamic> fields;
  final CueOrigin origin;
  final Timer timer;
}
