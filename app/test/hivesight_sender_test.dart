import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/comm/sender/camera.dart';
import 'package:dronelab/comm/sender/dart_sender.dart';
import 'package:dronelab/comm/sender/h264_rtp.dart';
import 'package:dronelab/comm/sender/rtp.dart';
import 'package:dronelab/comm/sender/sender_settings.dart';
import 'package:dronelab/comm/sender/stereo_calibration.dart';
import 'package:dronelab/comm/sender/studio.dart';
import 'package:dronelab/comm/sender/native_frames.dart';
import 'package:dronelab/comm/sender/video_mix.dart';
import 'package:dronelab/comm/sender/video_out.dart' show progW, progH, eyeW, eyeH;
import 'package:dronelab/comm/hivesight_guide.dart' show SenderOptions;
import 'package:flutter_test/flutter_test.dart';

/// The Dart sender (Windows's), checked from the outside with the two kinds of client it serves.
/// The effects library is the one tools/hivesight-sender/build_fx.sh makes (Linux), or DL_FX_LIB (the app's
/// dronelab_fx.dll, on Windows); without it the voice checks are skipped.
final fxPath = Platform.environment['DL_FX_LIB'] ?? '../tools/hivesight-sender/build/libdronelab_fx.so';

class _Client {
  final WebSocket ws;
  final List<Map<String, dynamic>> got = [];
  final List<List<int>> bytes = [];
  final _more = StreamController<void>.broadcast();
  int? closeCode;
  _Client(this.ws) {
    ws.listen(
      (d) {
        if (d is String) got.add(jsonDecode(d) as Map<String, dynamic>);
        if (d is List<int>) bytes.add(d);
        _more.add(null);
      },
      onDone: () {
        closeCode = ws.closeCode;
        _more.add(null);
      },
    );
  }

  void say(Map<String, Object?> m) => ws.add(jsonEncode(m));

  Future<Map<String, dynamic>> next(String type, {int from = 0}) async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (true) {
      for (var i = from; i < got.length; i++) {
        if (got[i]['type'] == type) return got[i];
      }
      if (DateTime.now().isAfter(end)) fail('no $type; got ${got.map((g) => g['type']).toList()}');
      await _more.stream.first.timeout(const Duration(milliseconds: 600), onTimeout: () {});
    }
  }

  Future<int?> closed() async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (closeCode == null && DateTime.now().isBefore(end)) {
      await _more.stream.first.timeout(const Duration(milliseconds: 300), onTimeout: () {});
    }
    return closeCode;
  }
}

int mark = 0;

void main() {
  late SenderDefaults defaults;
  late Identity me;
  late String token;
  final haveFx = File(fxPath).existsSync();

  setUpAll(() async {
    defaults = SenderDefaults.parse(File('assets/hivesight/sender_defaults.json').readAsStringSync());
    me = await Identity.fromSeed(List.filled(32, 9));
  });

  Future<DartSender> startSender({String mic = '@tone', bool audio = true, bool video = false, bool is360 = false, String size360 = '3840x1920'}) async {
    token = 'session-token-0123456789';
    final s = DartSender(
      certPem: me.hiveSightCertificate.certificatePem,
      keyPem: me.hiveSightCertificate.privateKeyPem,
      guideToken: 'guide-token',
      defaults: defaults,
      vesselPort: 0,
      config: SenderConfig(audio: audio, mic: mic, video: video, program360: is360, size360: size360),
      makeStudio: () => Studio.open(fxPath),
    );
    await s.start(session: (token: token, expires: DateTime.now().add(const Duration(hours: 1))));
    return s;
  }

  Future<_Client> guide(DartSender s, {String token = 'guide-token'}) async {
    final c = _Client(await WebSocket.connect('ws://127.0.0.1:${s.guidePort}/ws'));
    c.say({'type': 'hello', 'role': 'guide', 'token': token});
    return c;
  }

  Future<_Client> vessel(DartSender s, {String? tok, int audioPort = 5006, int videoPort = 5004, String name = 'Pup'}) async {
    final client = HttpClient(context: SecurityContext())
      ..badCertificateCallback = (cert, host, port) =>
          hash.sha256.convert(cert.der).toString() == me.hiveSightCertificate.fingerprint;
    final ws = await WebSocket.connect('wss://127.0.0.1:${s.boundVesselPort}/ws', customClient: client);
    final c = _Client(ws);
    c.say({
      'type': 'hello',
      'role': 'vessel',
      'token': tok ?? token,
      'name': name,
      'key': 'ab' * 32,
      'sig': 'cd' * 64,
      'allow': {'light_pulse': true},
      'audio_port': audioPort,
      'video_port': videoPort,
      'view': {'zoom': 1.25},
    });
    return c;
  }

  test("the preview is one Vessel's at a time: the first, or the one the Guide picks", () async {
    final s = await startSender(audio: false);
    addTearDown(s.stop);
    final g = await guide(s);
    await g.next('clients');
    final a = await vessel(s, name: 'A');
    await a.next('state');
    final b = await vessel(s, name: 'B', audioPort: 5016, videoPort: 5014);
    await b.next('state');

    Future<List<int>> pictures() async {
      g.bytes.clear();
      a.ws.add([0x01, 1]);
      if (b.ws.readyState == WebSocket.open) b.ws.add([0x01, 2]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      return [for (final d in g.bytes) if (d.first == 0x01) d[1]];
    }

    expect(await pictures(), [1]);
    final list = g.got.lastWhere((m) => m['type'] == 'clients');
    String id(String name) => (list['clients'] as List).firstWhere((c) => (c as Map)['name'] == name)['id'] as String;
    expect(list['watching'], id('A'));

    g.say({'type': 'watch', 'id': id('B')});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(await pictures(), [2]);

    // gone: back to the one still here
    await b.ws.close();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await pictures(), [1]);
  });

  test('settings: set coerces to the type that is there, and a bad path is skipped', () {
    final t = defaults.freshTree();
    expect(setPath(t, 'voice.gain_db', '6'), 6.0);
    expect(setPath(t, 'voice.denoise', 1), true);
    expect(setPath(t, 'spiral.arms', 4.6), 5);
    expect(() => setPath(t, 'spiral.nope', 1), throwsArgumentError);
    expect(() => setPath(t, 'nope.x', 1), throwsArgumentError);
    final r = setMany(t, {'fx.fade': 0.5, 'fx.nope': 1, 'view.zoom': 'x'});
    expect(r.done, {'fx.fade': 0.5});
    expect(r.skipped, ['fx.nope', 'view.zoom']);
    // a preset: the effects it doesn't mention are the defaults, the mic's own settings aren't touched
    final deep = presetValues(defaults.presets['deep']!, defaults.voice, defaults.voiceMicKeys);
    expect(deep['pitch'], 0.78);
    expect(deep.containsKey('gain_db'), isFalse);
    expect(deep['ring_mix'], defaults.voice['ring_mix']);
    // the tree is not shared
    expect(defaults.freshTree()['voice']['gain_db'], defaults.voice['gain_db']);
  });

  test('the Guide and the Vessels: hellos, state, settings, words, toys, kick, end', () async {
    final s = await startSender(audio: false); // no voice here: nothing opens the microphone in a test
    addTearDown(s.stop);

    final bad = await guide(s, token: 'wrong');
    expect(await bad.closed(), 4001);

    final g = await guide(s);
    final st = await g.next('state');
    expect((st['state'] as Map)['voice'], isA<Map>());
    final pv = await g.next('preset_values');
    expect((pv['presets'] as Map).containsKey('deep'), isTrue);
    expect(((pv['defaults'] as Map)['voice'] as Map)['gain_db'], 12.0);
    final first = await g.next('clients');
    expect(first['session'], {'on': true, 'expires': isA<num>()});

    final wrong = await vessel(s, tok: 'not-the-session-token!!');
    expect(await wrong.closed(), 4001);

    // a word before the Vessel comes is given to it when it joins
    g.say({'type': 'words', 'layer': 2, 'text': 'good', 'size': 0.1});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final v = await vessel(s);
    final vs = await v.next('state');
    expect(((vs['state'] as Map)['view'] as Map)['zoom'], 1.25, reason: "the phone's calibration is adopted");
    final late = await v.next('words');
    expect(late['text'], 'good');

    // the Guide sees them, with the signature the page checks
    var seen = <String, dynamic>{};
    for (var i = 0; i < 20 && seen.isEmpty; i++) {
      final c = g.got.lastWhere((m) => m['type'] == 'clients');
      final vessels = (c['clients'] as List).where((x) => (x as Map)['role'] == 'vessel');
      if (vessels.isNotEmpty) seen = Map<String, dynamic>.from(vessels.first as Map);
      if (seen.isEmpty) await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(seen['name'], 'Pup');
    expect(seen['key'], 'ab' * 32);
    expect(seen['sig'], 'cd' * 64);
    expect((seen['allow'] as Map)['light_pulse'], true);

    // settings reach everyone, and a Vessel can't change them
    final before = v.got.length;
    g.say({'type': 'set', 'path': 'spiral.amount', 'value': 0.5});
    final set = await v.next('set', from: before);
    expect(set['path'], 'spiral.amount');
    expect(set['value'], 0.5);
    v.say({'type': 'set', 'path': 'spiral.amount', 'value': 1.0});
    g.say({'type': 'set_many', 'values': {'fx.fade': 0.25, 'nope.x': 1}});
    final all = await v.next('state', from: before);
    expect(((all['state'] as Map)['fx'] as Map)['fade'], 0.25);
    expect(((all['state'] as Map)['spiral'] as Map)['amount'], 0.5, reason: 'the Vessel was ignored');

    // words, appended words, cleared words; toys to one Vessel only
    final b2 = v.got.length;
    g.say({'type': 'words_append', 'layer': 2, 'text': 'pup', 'pause': 1});
    expect((await v.next('words_append', from: b2))['text'], 'pup');
    g.say({'type': 'words_clear', 'layers': [2], 'fade': 0.5});
    expect((await v.next('words_clear', from: b2))['layers'], [2]);
    g.say({'type': 'toys', 'to': 'nobody', 'v': 'AAAA'});
    g.say({'type': 'toys', 'to': seen['id'], 'v': 'AQID'});
    expect((await v.next('toys', from: b2))['v'], 'AQID');
    v.say({
      'type': 'toys_state',
      'host': 'unit',
      'mapped': 3,
      'allowed': true,
      'why': '',
      'batteries': [
        {'name': 'Lush', 'channels': 1, 'battery': 55},
        {'name': 'bad', 'battery': 500},
      ],
      'estim': {'ready': true, 'allowed': true, 'why': '', 'battery': 64},
    });
    v.say({'type': 'ping', 't': 7});
    expect((await v.next('pong'))['t'], 7);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final told = (g.got.lastWhere((m) => m['type'] == 'clients')['clients'] as List).cast<Map>().firstWhere((c) => c['id'] == seen['id'])['toys'] as Map;
    expect(told['batteries'], [
      {'name': 'Lush', 'channels': 1, 'battery': 55}
    ]);
    expect(told['estim']['battery'], 64);

    // a ramp walks a setting to its end
    g.say({'type': 'ramp', 'path': 'mix.master', 'to': 0.2, 's': 0.2});
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final ends = v.got.where((m) => m['type'] == 'set' && m['path'] == 'mix.master').toList();
    expect(ends.length, greaterThan(1));
    expect(ends.last['value'], 0.2);

    // a command it can't do yet says so
    g.say({'type': 'resume_clear', 'file': 'x.mp4'});
    expect((await g.next('notice'))['text'], contains('resume_clear'));

    // a cue is kept and shown back (the Guide drops its own if the sender doesn't hold it)
    g.say({'type': 'cue', 'spec': {'kind': 'color', 'rgb': 255}});
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(g.got.lastWhere((m) => m['type'] == 'clients')['switch']['cue'], {'kind': 'color', 'rgb': 255});

    // removing a Vessel, and ending the session
    g.say({'type': 'kick', 'id': seen['id']});
    expect(await v.closed(), 4002);
    final v2 = await vessel(s);
    await v2.next('state');
    g.say({'type': 'session_end'});
    expect(await v2.closed(), 4001);
    final late2 = await vessel(s);
    expect(await late2.closed(), 4001, reason: 'no session, no joining');
    await g.ws.close();
  });

  test('the voice goes out as L16 RTP in 5 ms packets, through the effects', () async {
    final rx = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final packets = <Uint8List>[];
    rx.listen((e) {
      final d = rx.receive();
      if (d != null) packets.add(d.data);
    });
    final s = await startSender();
    addTearDown(() async {
      await s.stop();
      rx.close();
    });
    final v = await vessel(s, audioPort: rx.port);
    await v.next('state');
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(packets.length, greaterThan(100), reason: '200 a second, some lost to timers');
    final p = packets.first;
    expect(p.length, 12 + 240 * 2 * 2);
    expect(p[0], 0x80);
    expect(p[1] & 0x7F, 97);
    final b = ByteData.sublistView(p);
    final b2 = ByteData.sublistView(packets[1]);
    expect((b2.getUint16(2) - b.getUint16(2)) & 0xFFFF, 1);
    expect((b2.getUint32(4) - b.getUint32(4)) & 0xFFFFFFFF, 240);
    expect(b2.getUint32(8), b.getUint32(8));
    var peak = 0;
    for (final q in packets.skip(20)) {
      final d = ByteData.sublistView(q);
      for (var i = 12; i < q.length; i += 2) {
        peak = peak > d.getInt16(i).abs() ? peak : d.getInt16(i).abs();
      }
    }
    expect(peak, greaterThan(500), reason: 'the tone came through');

    // muting it silences it (the chain's gate), and the Guide's meter moves
    final g = await guide(s);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final c = g.got.lastWhere((m) => m['type'] == 'clients');
    expect(c['mic_db'], greaterThan(-100));
    // the Vessel going stops the packets
    await v.ws.close();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final n = packets.length;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(packets.length, n);
  }, skip: haveFx ? false : 'build tools/hivesight-sender/build_fx.sh first');

  test('a voice preset chosen by the Guide changes the voice', () async {
    final rx = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    var packets = <Uint8List>[];
    rx.listen((e) {
      Datagram? d;
      while ((d = rx.receive()) != null) {
        packets.add(d!.data);
      }
    });
    final s = await startSender();
    addTearDown(() async {
      await s.stop();
      rx.close();
    });
    final v = await vessel(s, audioPort: rx.port);
    await v.next('state');
    final g = await guide(s);
    // the tone is 300 Hz; the rate of its upward crossings of zero, on the left channel
    double hz(List<Uint8List> ps) {
      var z = 0, n = 0;
      int? last;
      for (final q in ps) {
        final d = ByteData.sublistView(q);
        for (var i = 12; i < q.length; i += 4) {
          final y = d.getInt16(i, Endian.big);
          if (last != null && last < 0 && y >= 0) z++;
          last = y;
          n++;
        }
      }
      return z / (n / 48000);
    }

    await Future<void>.delayed(const Duration(milliseconds: 800));
    packets = [];
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(hz(packets), closeTo(300, 15));
    g.say({'type': 'set', 'path': 'voice.preset', 'value': 'deep'});
    await Future<void>.delayed(const Duration(milliseconds: 800));
    packets = [];
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(hz(packets), closeTo(300 * 0.78, 20), reason: 'the preset moved the pitch');
  }, skip: haveFx ? false : 'build tools/hivesight-sender/build_fx.sh first');

  test('H.264: pictures split out of a byte stream, packetized, and put back together', () {
    Uint8List nal(int header, int n, {int first = 0x80}) =>
        Uint8List.fromList([header, first, ...List.generate(n, (i) => (i % 250) + 1)]);
    final sps = nal(0x67, 10), pps = nal(0x68, 4), idr = nal(0x65, 5000), p = nal(0x41, 300);
    final stream = BytesBuilder();
    void put(Uint8List n, {bool long = false}) {
      stream.add(long ? [0, 0, 0, 1] : [0, 0, 1]);
      stream.add(n);
    }

    put(sps, long: true);
    put(pps);
    put(idr);
    put(p, long: true);
    final pictures = <List<Uint8List>>[];
    final split = AnnexBPictures(pictures.add, idle: const Duration(milliseconds: 20));
    final bytes = stream.takeBytes();
    // in awkward pieces, as a pipe gives them
    for (var i = 0; i < bytes.length; i += 777) {
      split.add(bytes.sublist(i, i + 777 > bytes.length ? bytes.length : i + 777));
    }
    return Future<void>.delayed(const Duration(milliseconds: 80), () {
      expect(pictures.length, 2);
      expect(pictures[0].map((n) => n[0]).toList(), [0x67, 0x68, 0x65]);
      expect(pictures[0][2], idr);
      expect(pictures[1].single, p);

      final pay = H264Packetizer();
      final back = H264Depacketizer();
      final pk = pay.packetize(pictures[0], 9000);
      expect(pk.length, greaterThan(4), reason: 'the 5 KB slice came as FU-A pieces');
      for (final q in pk) {
        expect(q.length, lessThanOrEqualTo(1200));
      }
      expect(pk.sublist(0, pk.length - 1).every((q) => q[1] & 0x80 == 0), isTrue);
      expect(pk.last[1] & 0x80, 0x80, reason: 'the marker ends the picture');
      expect(pk.first[1] & 0x7F, 96);
      List<Uint8List>? got;
      for (final q in pk) {
        got = back.add(q) ?? got;
      }
      expect(got, pictures[0]);
    });
  });

  test('the picture: a Vessel is sent H.264 that starts with its parameters, and a change of source keeps it going',
      () async {
    final rx = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final pictures = <List<Uint8List>>[];
    final back = H264Depacketizer();
    rx.listen((e) {
      final d = rx.receive();
      if (d == null) return;
      final pic = back.add(d.data);
      if (pic != null) pictures.add(pic);
    });
    final s = await startSender(audio: false, video: true);
    addTearDown(() async {
      await s.stop();
      rx.close();
    });
    final v = await vessel(s, videoPort: rx.port);
    await v.next('state');
    final g = await guide(s);
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(pictures.length, greaterThan(30), reason: 'about 30 a second, the encoder takes a moment to start');
    final key = pictures.firstWhere((p) => p.any((n) => (n[0] & 0x1F) == 5));
    final types = key.map((n) => n[0] & 0x1F).toList();
    expect(types.first, 7, reason: 'the stream starts with its parameter sets: $types');
    expect(types, contains(8));

    // a colour, then the test pattern: the stream goes on, picture after picture
    g.say({'type': 'cue', 'spec': {'kind': 'color', 'rgb': 0xFF0000}});
    g.say({'type': 'take', 'spec': {'kind': 'color', 'rgb': 0xFF0000}});
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(g.got.lastWhere((m) => m['type'] == 'clients')['switch']['cue'], isNull, reason: 'taken: no longer cued');
    expect(g.got.where((m) => m['type'] == 'set' && m['path'] == 'media.source').last['value'], 'color');
    final n1 = pictures.length;
    g.say({'type': 'take', 'spec': {'kind': 'builtin', 'id': 'test'}});
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(pictures.length - n1, greaterThan(25));
    // a new bitrate starts the encoder again, and the stream goes on (with its parameter sets)
    final n2 = pictures.length;
    g.say({'type': 'set', 'path': 'video.bitrate_kbps', 'value': 3000});
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(pictures.length - n2, greaterThan(25), reason: 'the stream goes on after a bitrate change');
    expect(pictures.skip(n2).any((p) => p.any((n) => (n[0] & 0x1F) == 7)), isTrue, reason: 'from a new key frame');
    // a kind not made yet is said, not ignored
    g.say({'type': 'take', 'spec': {'kind': 'camera'}});
    final notice = await g.next('notice');
    expect(notice['text'], contains('camera'));
  }, skip: _haveFfmpeg ? false : 'ffmpeg is needed');

  test('RTP packets carry the header and the samples big-endian', () {
    final r = RtpL16Stream(97);
    final a = r.packet(Int16List.fromList([1, -2, 3, -4]));
    final b = r.packet(Int16List.fromList([0, 0]));
    final d = ByteData.sublistView(a);
    expect(a.length, 12 + 8);
    expect(d.getInt16(12), 1);
    expect(d.getInt16(14), -2);
    expect(ByteData.sublistView(b).getUint32(4) - d.getUint32(4), 2);
  });

  test('DirectShow: cameras and their modes are read from ffmpeg\'s lists', () {
    const devices = '''
[in#0 @ 0000028680820480] "3D USB Camera" (video)
[in#0 @ 0000028680820480]   Alternative name "@device_pnp_x"
[in#0 @ 0000028680820480] "Microphone Array (Realtek(R) Audio)" (audio)
''';
    expect(DirectShowAdapter.parseDevices(devices), ['3D USB Camera']);
    const modes = '''
[in#0 @ 1]   vcodec=mjpeg  min s=2560x720 fps=5 max s=2560x720 fps=60.0002
[in#0 @ 1]   vcodec=mjpeg  min s=2560x720 fps=5 max s=2560x720 fps=60.0002 (pc, bt470bg/bt709/unknown, center)
[in#0 @ 1]   pixel_format=yuyv422  min s=2560x720 fps=5 max s=2560x720 fps=5
[in#0 @ 1]   pixel_format=nv12  min s=640x480 fps=5 max s=640x480 fps=30
''';
    final m = DirectShowAdapter.parseModes(modes);
    expect(m.map((e) => '${e.format} ${e.width}x${e.height}').toList(), ['mjpeg 2560x720', 'yuyv 2560x720']);
    expect(m[0].fps, [5, 10, 15, 20, 24, 25, 30, 50, 60]);
    expect(m[1].fps, [5]);
    final args = DirectShowAdapter().input(const CameraSetup(device: '3D USB Camera'));
    expect(args, containsAllInOrder(['-f', 'dshow', '-video_size', '2560x720', '-vcodec', 'mjpeg', '-i', 'video=3D USB Camera']));
  });


  test('stereo calibration: the eyes\' windows are the ones the Python sender cuts', () {
    // Values from tools/hivesight-sender/stereo_calibration.py for the same shifts (it rounds halves to even)
    StereoCalibration cal(List<double> l, List<double> r) => StereoCalibration('32e4:0035', 'f', 2560, 720, l, r);
    expect(cal([7.87, 4.66], [-7.87, -4.66]).windows(2560, 720), [[3, 1, 1258, 708], [1299, 10, 1258, 708]]);
    expect(cal([2.5, -0.5], [-1.5, 3.5]).windows(2560, 720), [[6, 6, 1264, 710], [1290, 2, 1264, 710]]);
    expect(cal([7.87, 4.66], [-7.87, -4.66]).windows(1280, 480), isNull); // another mode
    expect(cal([0, 0], [0, 0]).windows(2560, 720), isNull); // nothing to correct
    expect(StereoCalibration.filter([[3, 1, 1258, 708], [1299, 10, 1258, 708]]),
        contains('[a]crop=1258:708:3:1,scale=1280:720[l]'));
    const devices = '''
[in#0 @ 1] "3D USB Camera" (video)
[in#0 @ 1]   Alternative name "@device_pnp_\\\\?\\usb#vid_32e4&pid_0035&mi_00#6&727e1a3&0&0000#{65e8773d}\\global"
[in#0 @ 1] "Microphone Array" (audio)
[in#0 @ 1]   Alternative name "@device_cm_{33D9A762}"
''';
    expect(DirectShowAdapter.parseUsbIds(devices), {'3D USB Camera': '32e4:0035'});
  });


  test('the mixer blends two frames', () {
    final lib = Platform.environment['DL_MIX_LIB'];
    if (lib == null) {
      markTestSkipped('DL_MIX_LIB (native/video_mix.c built as a library) is not set');
      return;
    }
    final m = VideoMixer.open(8, lib)!;
    final a = Uint8List.fromList([0, 100, 200, 255, 16, 128, 40, 40]);
    final b = Uint8List.fromList([255, 100, 0, 255, 128, 16, 80, 41]);
    final o = Uint8List(8);
    m.blend(a, b, 0, o);
    expect(o, a);
    m.blend(a, b, 1, o);
    expect(o, b);
    m.blend(a, b, 0.5, o);
    expect(o.sublist(0, 4), [128, 100, 100, 255]);
    // The same where the frames are in native memory already (nothing copied), and where one is not
    final frames = NativeFrames.instance;
    if (frames != null) {
      final sink = frames.openSink(8)!;
      final out = sink.begin()!;
      final ptr = sink.begunPointer!;
      m.blendPointers(null, a, null, b, 0.5, ptr);
      expect(out.sublist(0, 4), [128, 100, 100, 255]);
      sink.close();
    }
    m.close();
  });

  test('a 360 session can be a smaller size, and one that is not 2:1 or not whole is the full size', () async {
    for (final c in [('2880x1440', 2880, 1440, 1440, 810), ('1920x960', 1920, 960, 960, 540), ('2880x1000', 3840, 1920, 1920, 1080), ('abc', 3840, 1920, 1920, 1080)]) {
      final s = await startSender(audio: false, video: false, is360: true, size360: c.$1);
      expect([progW, progH, eyeW, eyeH], [c.$2, c.$3, c.$4, c.$5], reason: c.$1);
      final v = await vessel(s);
      final stream = ((await v.next('state'))['state'] as Map)['stream'] as Map;
      expect([stream['width'], stream['height']], [c.$2, c.$3], reason: '${c.$1}: what the Vessels are told');
      await s.stop();
    }
    // the options keep and pass it on
    final o = SenderOptions.fromJson(const SenderOptions(program360: true, size360: '2880x1440').toJson());
    expect(o.size360, '2880x1440');
    expect(o.args, containsAllInOrder(['--program', '360', '--program-size', '2880x1440']));
    expect(const SenderOptions(program360: true).args, isNot(contains('--program-size')));
    expect(SenderOptions.fromJson({'size360': 'nonsense'}).size360, '3840x1920');
  });

  test('a 360 session: the frame is 3840x1920, and the Vessels are told how it is packed as pictures change', () async {
    final s = await startSender(audio: false, video: true, is360: true);
    addTearDown(s.stop);
    expect(progW, 3840);
    expect(progH, 1920);
    expect(eyeW, 1920);
    expect(eyeH, 1080);
    final v = await vessel(s);
    final first = await v.next('state');
    final stream = (first['state'] as Map)['stream'] as Map;
    expect(stream['layout'], 'psbs', reason: 'the eyes along the top until a 360 picture is on');
    expect([stream['width'], stream['height']], [3840, 1920]);
    final g = await guide(s);
    String? layoutOf(Map<String, dynamic> m) => (((m['state'] as Map)['stream']) as Map?)?['layout'] as String?;
    Future<void> waitFor(String layout) async {
      final end = DateTime.now().add(const Duration(seconds: 8));
      while (!v.got.any((m) => m['type'] == 'state' && v.got.indexOf(m) > 0 && layoutOf(m) == layout && v.got.indexOf(m) >= mark)) {
        if (DateTime.now().isAfter(end)) fail('no state with layout $layout; got ${v.got.map((m) => m['type'] == 'state' ? layoutOf(m) : m['type']).toList()}');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    // The picture program starts with black (the encoder is picked first, which takes a moment at this size)
    await v.next('set');
    // A 2:1 picture is a 360 one: the frame becomes "eq" (black was on air, so the change goes through black)
    mark = v.got.length;
    final eq = File('../tools/hivesight-sender/tests/still_cases/eq.png').absolute.path;
    g.say({'type': 'take', 'spec': {'kind': 'image', 'file': eq, 'trusted': true}});
    await waitFor('eq');
    // Then a colour: the packing changes again, through black (a fade of at least 0.6 s), flipping halfway
    mark = v.got.length;
    final t = Stopwatch()..start();
    g.say({'type': 'take', 'spec': {'kind': 'color', 'rgb': 0x00FF00}});
    await waitFor('psbs');
    expect(t.elapsedMilliseconds, greaterThan(250), reason: 'not before the fade is half through');
  }, skip: _haveFfmpeg ? false : 'ffmpeg is needed');

  test('the preview says what it shows: the old picture and, during a changeover, the one coming', () {
    const old = {'kind': 'black'}, next = {'kind': 'builtin', 'id': 'test'};
    var r = previewShows(next, old, true);
    expect(r.onAir, old);
    expect(r.to, next);
    r = previewShows(next, old, false);
    expect(r.onAir, next);
    expect(r.to, isNull);
    r = previewShows(next, null, true); // the first picture: nothing to mix from
    expect(r.onAir, next);
    expect(r.to, isNull);
  });
}

final bool _haveFfmpeg = () {
  try {
    return Process.runSync('ffmpeg', ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}();
