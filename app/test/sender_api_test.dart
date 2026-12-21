import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/comm/sender/guide_api.dart';
import 'package:dronelab/comm/sender/sender_settings.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host implements ApiHost {
  @override
  final Map<String, dynamic> state = {
    'photic': {'on': false, 'sync': false, 'hz': 1.0},
    'beats': {'beat_hz': 2.0},
    'fx': {'fade': 1.0, 'fade_s': 0.5},
    'mix': {'master': 0.8},
  };
  final ran = <Map<String, dynamic>>[];
  @override
  bool get sessionOn => true;
  @override
  List<Map<String, dynamic>> get vessels => const [];
  @override
  Map<String, dynamic>? get onAir => null;
  @override
  FutureOr<void> run(Map<String, dynamic> fields, CueOrigin origin) {
    ran.add(fields);
  }
  @override
  void changed() {}
  @override
  void cancelRamps(String label) {}
  @override
  void setState(String path, Object? value) {
    final k = path.split('.');
    (state[k[0]] as Map)[k[1]] = value;
  }

  final toys = <(String, String)>[];
  @override
  void sendToys(String vesselId, String b64) => toys.add((vesselId, b64));

  Map<String, dynamic> facts = {'session': true, 'camera': false, 'private': false, 'on_air': {'kind': 'black'}, 'to': null};
  Uint8List? jpeg = Uint8List.fromList([0xFF, 0xD8, 1, 2, 0xFF, 0xD9]);
  @override
  Map<String, dynamic> previewFacts() => facts;
  @override
  Future<Uint8List?> previewJpeg(int maxBytes) async => jpeg;
}

void main() {
  test('the Guide API: tokens, scopes, limits, scheduling over local HTTP', () async {
    final defaults = SenderDefaults.parse(File('assets/hivesight/sender_defaults.json').readAsStringSync());
    expect(defaults.commands, isNotEmpty);
    final dir = await Directory.systemTemp.createTemp('api-test');
    final host = _Host();
    final api = GuideApi(host: host, commands: defaults.commands, tokens: TokenStore('${dir.path}/t.json'), port: 0);
    await api.setMode('local');
    expect(api.mode, 'local');
    final base = 'http://127.0.0.1:${api.summary()['port']}';
    final (token, rec) = api.createToken('test', ['settings', 'words'], null);
    expect(() => api.createToken('Test', null, null), throwsArgumentError);

    final http = HttpClient();
    Future<(int, Map<String, dynamic>)> call(String method, String path, {String? tok, Object? body}) async {
      final r = await http.openUrl(method, Uri.parse('$base$path'));
      if (tok != null) r.headers.set('Authorization', 'Bearer $tok');
      if (body != null) r.write(jsonEncode(body));
      final res = await r.close();
      final text = await res.transform(utf8.decoder).join();
      return (res.statusCode, jsonDecode(text) as Map<String, dynamic>);
    }

    expect((await call('GET', '/api/describe')).$1, 401);
    final d = await call('GET', '/api/describe', tok: token);
    expect(d.$1, 200);
    final names = [for (final c in d.$2['commands'] as List) (c as Map)['name']];
    expect(names, containsAll(['set', 'toys', 'take']));
    expect(names, isNot(contains('kick')));

    var r = await call('POST', '/api/cue', tok: token, body: {'type': 'set', 'path': 'fx.fade', 'value': 0.5});
    expect(r.$1, 200);
    expect(host.ran.single['path'], 'fx.fade');
    r = await call('POST', '/api/cue', tok: token, body: {'type': 'toys', 'to': 'a', 'v': 'QA=='});
    expect(r.$2['error'], contains('may not use toys'));
    r = await call('POST', '/api/cue', tok: token, body: {'type': 'kick', 'id': 'x'});
    expect(r.$2['error'], contains('only the Guide page'));
    r = await call('POST', '/api/cue', tok: token, body: {'type': 'set', 'path': 'video.bitrate_kbps', 'value': 1});
    expect(r.$2['error'], contains("isn't a setting scripts can change"));
    r = await call('POST', '/api/cue', tok: token, body: {'type': 'set', 'path': 'photic.on', 'value': true});
    expect(r.$2['error'], contains('may not use light_pulse'));
    r = await call('POST', '/api/cue', tok: token, body: {'type': 'set', 'value': 1});
    expect(r.$2['error'], contains('path is missing'));
    r = await call('POST', '/api/cue', tok: token, body: {'type': 'nope'});
    expect(r.$2['unknown'], true);

    // a cue for later runs then, not now
    r = await call('POST', '/api/cue', tok: token, body: {'type': 'set', 'path': 'fx.fade', 'value': 0.1, 'in': 0.2});
    expect(r.$1, 200);
    expect(r.$2['id'], isNotNull);
    final before = host.ran.length;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(host.ran.length, before + 1);

    // a script's light pulse is held to 3 Hz
    final (t2, _) = api.createToken('pulse', ['settings', 'light_pulse'], null);
    r = await call('POST', '/api/cue', tok: t2, body: {'type': 'set_many', 'values': {'photic.on': true, 'photic.hz': 9}});
    expect(r.$2['error'], contains('limited to 3 Hz'));
    r = await call('POST', '/api/cue', tok: t2, body: {'type': 'set_many', 'values': {'photic.on': true, 'photic.hz': 2}});
    expect(r.$1, 200);

    // the burst: 50 pass, then it's refused
    var refused = 0;
    for (var i = 0; i < 60; i++) {
      final x = await call('POST', '/api/cue', tok: token, body: {'type': 'set', 'path': 'fx.fade', 'value': 0.3});
      if (x.$1 != 200) refused++;
    }
    expect(refused, greaterThan(0));

    // the WebSocket: hello, a cue, a drop that fades the session out, and a resume
    final (t3, rec3) = api.createToken('live', ['settings', 'toys'], null);
    Future<(WebSocket, StreamIterator<Map<String, dynamic>>)> open() async {
      final ws = await WebSocket.connect('ws://127.0.0.1:${api.summary()['port']}/api/ws',
          headers: {'Authorization': 'Bearer $t3'});
      final it = StreamIterator(ws.where((m) => m is String).map((m) => jsonDecode(m as String) as Map<String, dynamic>));
      return (ws, it);
    }

    Future<Map<String, dynamic>> until(StreamIterator<Map<String, dynamic>> it, String type) async {
      while (await it.moveNext().timeout(const Duration(seconds: 3))) {
        if (it.current['type'] == type) return it.current;
      }
      throw StateError('no $type');
    }

    var (ws, it) = await open();
    final hello = await until(it, 'hello');
    expect(hello['scopes'], ['settings', 'toys']);
    ws.add(jsonEncode({'type': 'ping', 'ref': 7}));
    expect((await until(it, 'pong'))['ref'], 7);
    ws.add(jsonEncode({'type': 'toys', 'to': 'v1', 'v': 'QQEFAAAA', 'ref': 8}));
    expect((await until(it, 'result'))['ok'], true);
    ws.add(jsonEncode({'type': 'kick', 'id': 'v1', 'ref': 9}));
    expect((await until(it, 'result'))['ok'], false);
    expect(api.summary()['clients'], hasLength(1));
    await ws.close(1001); // gone without saying bye, after driving
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect((host.state['fx'] as Map)['fade'], 0.0);
    expect((host.state['mix'] as Map)['master'], 0.0);
    expect(host.toys.where((t) => t.$2 == 'QA==').length, greaterThanOrEqualTo(1));
    expect(api.summary()['held'], hasLength(1));
    (ws, it) = await open();
    await until(it, 'hello');
    expect((await until(it, 'held'))['can_resume'], true);
    ws.add(jsonEncode({'type': 'resume', 'ref': 1}));
    expect((await until(it, 'result'))['ok'], true);
    expect((host.state['fx'] as Map)['fade'], 1.0); // back to what it was
    ws.add(jsonEncode({'type': 'bye'}));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(api.summary()['held'], isEmpty);
    expect(rec3['id'], isNotNull);

    // the tokens are kept as hashes, and found again from the file
    final file = File('${dir.path}/t.json').readAsStringSync();
    expect(file.contains(token), false);
    expect(TokenStore('${dir.path}/t.json').find(token)?['id'], rec['id']);
    await api.revoke('${rec['id']}');
    expect((await call('GET', '/api/state', tok: token)).$1, 401);

    await api.setMode('off');
    http.close(force: true);
  });

  test('Network mode: TLS with the sender certificate (pinned by fingerprint), and the preview', () async {
    final defaults = SenderDefaults.parse(File('assets/hivesight/sender_defaults.json').readAsStringSync());
    final me = await Identity.fromSeed(List.filled(32, 9));
    final cert = me.hiveSightCertificate;
    final dir = await Directory.systemTemp.createTemp('api-test-net');
    final host = _Host();
    final api = GuideApi(
      host: host,
      commands: defaults.commands,
      tokens: TokenStore('${dir.path}/t.json'),
      port: 0,
      tlsPort: 0,
      certPem: cert.certificatePem,
      keyPem: cert.privateKeyPem,
    );
    await api.setMode('network');
    expect(api.mode, 'network');
    final sum = api.summary();
    expect(sum['tls_port'], greaterThan(0));
    expect(sum['fingerprint'], cert.fingerprint);

    final (look, _) = api.createToken('looker', ['preview'], null);
    final (look2, _) = api.createToken('looker2', ['preview'], null);
    final (blind, _) = api.createToken('blind', ['settings'], null);
    final http = HttpClient(context: SecurityContext())
      ..badCertificateCallback = (c, h, p) => hash.sha256.convert(c.der).toString() == cert.fingerprint;
    Future<(int, HttpClientResponse, List<int>)> get(String path, String? tok) async {
      final r = await http.getUrl(Uri.parse('https://127.0.0.1:${sum['tls_port']}$path'));
      if (tok != null) r.headers.set('Authorization', 'Bearer $tok');
      final res = await r.close();
      final b = await res.fold<List<int>>([], (a, c) => a..addAll(c));
      return (res.statusCode, res, b);
    }

    expect((await get('/api/describe', null)).$1, 401);
    expect((await get('/api/describe', look)).$1, 200);
    expect((await get('/api/preview', blind)).$1, 403);
    var p = await get('/api/preview', look);
    expect(p.$1, 200);
    expect(p.$2.headers.contentType?.mimeType, 'image/jpeg');
    expect(p.$3, host.jpeg);
    expect(jsonDecode(p.$2.headers.value('X-HiveSight-Shows')!)['on_air'], {'kind': 'black'});
    host.facts = {...host.facts, 'camera': true};
    expect((await get('/api/preview', look)).$1, 403);
    host.facts = {...host.facts, 'camera': false, 'private': true};
    expect((await get('/api/preview', look)).$1, 403);
    host.facts = {...host.facts, 'private': false, 'session': false};
    expect((await get('/api/preview', look)).$1, 409);
    host.facts = {...host.facts, 'session': true};
    host.jpeg = null;
    expect((await get('/api/preview', look2)).$1, 409);
    // the look budget: a burst of 4, then the rate
    host.jpeg = Uint8List.fromList([1]);
    var codes = <int>[];
    for (var i = 0; i < 8; i++) {
      codes.add((await get('/api/preview', look2)).$1);
    }
    expect(codes, contains(429));

    // a client that doesn't know the certificate is refused
    final strict = HttpClient(context: SecurityContext());
    await expectLater(strict.getUrl(Uri.parse('https://127.0.0.1:${sum['tls_port']}/api/describe')).then((r) => r.close()), throwsA(isA<HandshakeException>()));

    await api.setMode('off');
    expect(api.summary()['tls_port'], 0);
    http.close(force: true);
    strict.close(force: true);
    await api.stop();
  });
}
