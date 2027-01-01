/// The HiveSight sender in Dart: what the Guide page (hivesight_guide.dart) talks to on computers where
/// tools/hivesight-sender (Python and GStreamer) isn't an option, which is Windows. It speaks the same two
/// WebSocket protocols as that sender, so the Guide page and the Vessels' phones don't know the difference:
///
///  * the Guide page, on 127.0.0.1, with the guide token in its hello;
///  * Vessels, over TLS (wss://) with the certificate made from the Guide's identity, pinned by the Vessel
///    from its invitation, and the session's token in their hello (the Guide page checks who they say they are
///    from the signature the hello carries).
///
/// The Guide's voice goes out as RTP (voice_out.dart); the picture isn't made here yet (the Vessels see the
/// settings, words and toys, and hear the voice). A command this doesn't do yet gets a notice, not silence.
/// Everything is the main isolate's: the voice's timing comes from the microphone's own chunks.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../media_tools.dart';
import 'rtp.dart';
import 'sender_settings.dart';
import 'studio.dart';
import 'camera.dart';
import 'clip_writer.dart';
import 'guide_api.dart';
import 'media_mixer.dart';
import 'media_player.dart';
import 'music_player.dart';
import 'stereo_calibration.dart';
import 'video_out.dart';
import 'voice_out.dart';
import 'recording_session.dart';

const vesselVideoPort = 5004, vesselAudioPort = 5006, vesselMediaPort = 5008;
const wordLayers = 8;

/// What the Guide page tells the sender to use, as hivesight_guide.dart's SenderOptions has it.
class SenderConfig {
  final bool audio;
  final String mic; // '' the default, '@unit' the display unit's, '@tone' a test tone, else a device
  final bool video; // false: no picture (tests that only look at the control side)
  final String? ffmpeg; // null: the bundled one, else the PATH's
  final String? builtinDir; // the built-in videos (the logos), if they're on this machine
  final String? mediaDir; // where the Guide's file names are found (null: the user's Videos folder)
  final String? musicDir; // the same, for music (null: the user's Music folder)
  final CameraSetup camera;
  final String? calibrationDir; // where cameras' calibration files are
  final bool program360; // a 360 session: one equirectangular picture, not two eyes side by side
  final String size360; // its size, WxH
  const SenderConfig(
      {this.audio = true,
      this.mic = '',
      this.video = true,
      this.ffmpeg,
      this.builtinDir,
      this.mediaDir,
      this.musicDir,
      this.camera = const CameraSetup(),
      this.calibrationDir,
      this.program360 = false,
      this.size360 = '3840x1920'});

  SenderConfig copyWith({String? mic, CameraSetup? camera, String? musicDir, String? mediaDir}) => SenderConfig(
      audio: audio,
      mic: mic ?? this.mic,
      video: video,
      ffmpeg: ffmpeg,
      builtinDir: builtinDir,
      mediaDir: mediaDir ?? this.mediaDir,
      musicDir: musicDir ?? this.musicDir,
      camera: camera ?? this.camera,
      calibrationDir: calibrationDir,
      program360: program360,
      size360: size360);
}

class _Client {
  final WebSocket ws;
  final String id, addr, site;
  String? role;
  String name = '', key = '', sig = '';
  Map<String, bool> allow = {};
  Map<String, dynamic>? stats, toys;
  ({String host, int video, int audio, int media})? dest;
  _Client(this.ws, this.id, this.addr, this.site);
}

class DartSender {
  final List<int> certPem, keyPem;
  final String guideToken;
  final int vesselPort;
  final SenderDefaults defaults;

  /// A studio chain, made when the voice first runs (tests pass their own).
  final Studio Function() makeStudio;
  final void Function(String line)? log;

  DartSender({
    required this.certPem,
    required this.keyPem,
    required this.guideToken,
    required this.defaults,
    required this.makeStudio,
    this.vesselPort = 8443,
    this.config = const SenderConfig(),
    this.scenesPath,
    this.apiTokensPath,
    this.apiPort = 8765,
    this.log,
  });

  SenderConfig config;
  final String? scenesPath;

  /// Where the Guide API's tokens are kept (null: not kept), and the port it listens on in This computer mode.
  final String? apiTokensPath;
  final int apiPort;

  HttpServer? _guideServer, _vesselServer;
  final Map<WebSocket, _Client> _clients = {};
  late Map<String, dynamic> state = defaults.freshTree();
  final Map<int, Map<String, dynamic>> _wordCues = {};
  final Map<String, Map<String, dynamic>> _scenes = {};
  String? _sessionToken;
  double _sessionExpires = 0;
  Timer? _statusTimer;

  Studio? _studio;
  String? _voiceProblem;
  final UdpFan _audio = UdpFan(), _media = UdpFan(), _video = UdpFan();
  VoiceOut? _voice;
  VideoProgram? _program;
  String? _videoProblem;
  int _takeGen = 0;
  UnitSource? _unit;
  bool _live = false;
  bool _stopped = false;

  /// The ports it listens on, once started.
  int guidePort = 0;
  int get boundVesselPort => _vesselServer?.port ?? 0;

  int get vesselCount => _clients.values.where((c) => c.role == 'vessel').length;
  int get voicePackets => _voice?.packets ?? 0;

  void _log(String s) => log?.call(s);

  // ----- Starting and stopping -----

  /// Listen. [session] is one that's already on (a restart: its Vessels come straight back).
  Future<void> start({({String token, DateTime expires})? session}) async {
    if (session != null) {
      _sessionToken = session.token;
      _sessionExpires = session.expires.millisecondsSinceEpoch / 1000;
    }
    // The picture's size is set before anything is made (a 360 session's is 3840x1920 and its default bitrate 20000)
    final wh = config.size360.split('x').map((v) => int.tryParse(v) ?? 0).toList();
    final okSize = wh.length == 2 && wh[0] >= 640 && wh[0] % 4 == 0 && wh[1] % 4 == 0 && wh[0] == 2 * wh[1];
    configureProgram(is360: config.program360, w: okSize ? wh[0] : 3840, h: okSize ? wh[1] : 1920);
    if (config.program360 && (state['video'] as Map)['bitrate_kbps'] == 8000) (state['video'] as Map)['bitrate_kbps'] = 20000;
    _setStreamState(null);
    await _loadScenes();
    final ctx = SecurityContext()
      ..useCertificateChainBytes(certPem)
      ..usePrivateKeyBytes(keyPem);
    _guideServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    guidePort = _guideServer!.port;
    _vesselServer = await HttpServer.bindSecure(InternetAddress.anyIPv4, vesselPort, ctx);
    _serve(_guideServer!, 'guide');
    _serve(_vesselServer!, 'vessel');
    await _audio.open();
    await _media.open();
    await _video.open();
    _setLive(_sessionToken != null);
    _statusTimer = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
    _log('Guide page on 127.0.0.1:$guidePort; Vessels on wss://*:${_vesselServer!.port}/ws');
  }

  /// Stop: the Vessels are let go with "going away", so they try again (a restart that keeps the session).
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _statusTimer?.cancel();
    await _dropVessels(1001, 'the sender is restarting');
    for (final c in _clients.values.toList()) {
      await c.ws.close(1001, 'the sender is stopping');
    }
    await _guideServer?.close(force: true);
    await _vesselServer?.close(force: true);
    await api.stop();
    await _voice?.stop();
    await _recording.dispose();
    await _program?.stop();
    _program = null;
    _music.shutdown();
    _mixer.dispose();
    _preview?.stop();
    _preview = null;
    _studio?.dispose();
    _studio = null;
    _audio.close();
    _media.close();
    _video.close();
  }

  void _serve(HttpServer server, String site) {
    server.listen(
      (req) async {
        if (req.uri.path != '/ws' || !WebSocketTransformer.isUpgradeRequest(req)) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        try {
          // No permessage-deflate: the phone's HTTP client offers it, and these messages are small
          final ws = await WebSocketTransformer.upgrade(req, compression: CompressionOptions.compressionOff);
          ws.pingInterval = const Duration(seconds: 5);
          _onConnect(ws, site, req.connectionInfo?.remoteAddress.address ?? '?', req.connectionInfo?.remotePort ?? 0);
        } catch (e) {
          _log('upgrade failed from ${req.connectionInfo?.remoteAddress.address}: $e');
        }
      },
      onError: (Object e) => _log('connection failed: $e'), // e.g. a client that can't finish the TLS handshake
      cancelOnError: false,
    );
  }

  // ----- Clients -----

  void _onConnect(WebSocket ws, String site, String addr, int port) {
    final c = _Client(ws, '$addr:$port', addr, site);
    _clients[ws] = c;
    _log('client connected from ${c.id} ($site port)');
    // A client that hasn't said who it is within a few seconds goes
    Timer(const Duration(seconds: 5), () {
      if (c.role == null && ws.closeCode == null) ws.close(4001, 'not invited');
    });
    ws.listen(
      (data) {
        if (data is String) {
          try {
            _onMessage(c, jsonDecode(data));
          } catch (e) {
            _log('error handling a message from ${c.id}: $e');
          }
        } else if (data is List<int> && c.role == 'guide' && data.isNotEmpty && data[0] == 0x01) {
          _unit?.add(Uint8List.fromList(data.sublist(1)));
        } else if (data is List<int> && c.role == 'vessel' && data.isNotEmpty && data[0] == 0x02) {
          // Its sound goes on as 0x03 (0x02 to a Guide is the cued picture), from the watched Vessel only
          if ((state['preview'] as Map<String, dynamic>)['audio'] == true && identical(c, _watched)) {
            _relayPreview([0x03, ...data.skip(1)]);
          }
        } else if (data is List<int> && c.role == 'vessel' && identical(c, _watched)) {
          _relayPreview(data);
        }
      },
      onDone: () => _onGone(c),
      onError: (Object e) {
        _log('${c.id}: $e');
        _onGone(c);
      },
      cancelOnError: true,
    );
  }

  String? _watching;

  /// The Vessel whose preview goes to the Guide: the chosen one while it's here, else the first to have come.
  _Client? get _watched {
    final vessels = _clients.values.where((c) => c.role == 'vessel');
    return vessels.where((c) => c.id == _watching).firstOrNull ?? vessels.firstOrNull;
  }

  void _relayPreview(List<int> data) {
    for (final g in _clients.values) {
      if (g.role == 'guide') g.ws.add(data);
    }
  }

  void _onGone(_Client c) {
    if (_clients.remove(c.ws) == null) return;
    if (c.role == 'guide' && !_clients.values.any((x) => x.role == 'guide')) {
      for (final k in ['video', 'audio']) {
        final pv = state['preview'] as Map<String, dynamic>;
        if (pv[k] == true) _handleSet('preview.$k', false);
      }
    }
    final d = c.dest;
    if (d != null && !_clients.values.any((x) => x.dest == d)) _removeDestination(d);
    _log('client ${c.id} (${c.role}) disconnected');
    _broadcast(_summary(), roles: {'guide'});
  }

  void _send(_Client c, Object msg) {
    if (c.ws.closeCode == null) c.ws.add(msg is String ? msg : jsonEncode(msg));
  }

  void _broadcast(Object msg, {Set<String>? roles, _Client? except}) {
    final data = jsonEncode(msg);
    for (final c in _clients.values.toList()) {
      if (identical(c, except) || c.role == null || (roles != null && !roles.contains(c.role))) continue;
      if (c.ws.closeCode == null) c.ws.add(data);
    }
  }

  // ----- Messages -----

  static const _vesselMessages = {'hello', 'ping', 'stats', 'keyframe', 'left', 'toys_state'};

  bool _sessionValid(Object? token) =>
      _sessionToken != null &&
      token is String &&
      _constantEq(token, _sessionToken!) &&
      DateTime.now().millisecondsSinceEpoch / 1000 < _sessionExpires;

  static bool _constantEq(String a, String b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return d == 0;
  }

  void _onMessage(_Client c, Object? raw) {
    if (raw is! Map) return;
    final msg = Map<String, dynamic>.from(raw);
    final t = msg['type'];
    if (c.role == null && t != 'hello') return;
    if (c.role == 'vessel' && !_vesselMessages.contains(t)) {
      _log('vessel ${c.id} sent $t; ignored');
      return;
    }
    if (c.role == 'guide' && _commands.containsKey(t)) {
      _commands[t]!(msg);
      if (_recording.recorder.on) _recording.recorder.tap(msg);
      return;
    }
    switch (t) {
      case 'hello':
        _hello(c, msg);
      case 'keyframe':
        break; // no picture yet
      case 'left':
        // the Vessel used the exit gesture; its socket closes next
        _broadcast({'type': 'vessel_left', 'id': c.id}, roles: {'guide'});
      case 'ping':
        _send(c, {'type': 'pong', 't': msg['t']});
      case 'stats':
        final s = msg['stats'];
        c.stats = s is Map ? Map<String, dynamic>.from(s) : null;
      case 'toys_state':
        _toysState(c, msg);
      default:
        if (c.role == 'guide') _send(c, {'type': 'notice', 'text': "The sender here can't do '$t' yet."});
    }
  }

  String _clip(Object? v, int n) {
    final s = '${v ?? ''}';
    return s.length <= n ? s : s.substring(0, n);
  }

  void _hello(_Client c, Map<String, dynamic> msg) {
    if (c.role != null) return;
    final want = msg['role'];
    if (want == 'guide' &&
        c.site == 'guide' &&
        guideToken.isNotEmpty &&
        _constantEq('${msg['token'] ?? ''}', guideToken)) {
      c.role = 'guide';
    } else if (want == 'vessel' && c.site == 'vessel' && _sessionValid(msg['token'])) {
      c.role = 'vessel';
    } else {
      _log('refused ${c.id}: not invited');
      c.ws.close(4001, 'not invited');
      return;
    }
    c.name = _clip(msg['name'], 64);
    if (c.role == 'vessel') {
      // Who they say they are, signed: the Guide page checks it
      c.key = _clip(msg['key'], 64);
      c.sig = _clip(msg['sig'], 128);
      final allow = msg['allow'];
      c.allow = {if (allow is Map) for (final e in allow.entries) '${e.key}': e.value == true};
      int port(String k, int d) => msg[k] is num ? (msg[k] as num).toInt() : d;
      final dest = (
        host: c.addr,
        video: port('video_port', vesselVideoPort),
        audio: port('audio_port', vesselAudioPort),
        media: port('media_port', vesselMediaPort),
      );
      c.dest = dest;
      // The phone owns its calibration; adopt what it remembers
      final view = msg['view'];
      if (view is Map) {
        for (final e in view.entries) {
          if ((state['view'] as Map).containsKey(e.key)) {
            try {
              setPath(state, 'view.${e.key}', e.value);
            } catch (_) {}
          }
        }
      }
      _addDestination(dest);
    }
    _send(c, {'type': 'state', 'state': state});
    if (c.role == 'guide') {
      // What each built-in preset comes to, and every setting's default, for the Guide's reset buttons
      _send(c, {'type': 'preset_values', 'presets': defaults.resolvedPresets, 'defaults': defaults.tree});
      final pv = _lastPreview;
      if (pv != null) c.ws.add(Uint8List.fromList([0x02, ...pv]));
    } else {
      for (final w in _wordCues.values) {
        _send(c, w);
      }
    }
    _broadcast({'type': 'state', 'state': state}, except: c);
    _broadcast(_summary(), roles: {'guide'});
  }

  static bool _percent(Object? v) => v is num && v >= 0 && v <= 100;

  void _toysState(_Client c, Map<String, dynamic> msg) {
    final host = '${msg['host'] ?? 'none'}';
    final toys = <String, dynamic>{
      'host': host == 'unit' || host == 'phone' ? host : 'none',
      'mapped': ((msg['mapped'] as num?)?.toInt() ?? 0) & 0x3F,
      'allowed': msg['allowed'] == true,
      'why': _clip(msg['why'], 40),
    };
    final batteries = msg['batteries'];
    if (batteries is List) {
      toys['batteries'] = [
        for (final b in batteries.take(8))
          if (b is Map && _percent(b['battery']))
            {
              'name': _clip(b['name'], 40),
              'channels': (b['channels'] is num ? (b['channels'] as num).toInt() : 0) & 0x3F,
              'battery': (b['battery'] as num).toInt(),
            },
      ];
    }
    final est = msg['estim'];
    if (est is Map) {
      toys['estim'] = {
        'ready': est['ready'] == true,
        'allowed': est['allowed'] == true,
        'why': _clip(est['why'], 40),
        if (_percent(est['battery'])) 'battery': (est['battery'] as num).toInt(),
      };
    }
    c.toys = toys;
    _broadcast(_summary(), roles: {'guide'});
  }

  // ----- Destinations -----

  void _addDestination(({String host, int video, int audio, int media}) d) {
    _video.add(d.host, d.video);
    _audio.add(d.host, d.audio);
    _media.add(d.host, d.media);
    _log('streaming to ${d.host} (video ${d.video}, voice ${d.audio}, media audio ${d.media})');
  }

  void _removeDestination(({String host, int video, int audio, int media}) d) {
    _video.remove(d.host, d.video);
    _audio.remove(d.host, d.audio);
    _media.remove(d.host, d.media);
    _log('stopped streaming to ${d.host}');
  }

  // ----- Commands the Guide page sends -----

  late final Map<String, void Function(Map<String, dynamic>)> _commands = {
    'set': (m) => _cmdSet(m),
    'set_many': (m) => _handleSetMany(m['values']),
    'ramp': (m) => _cmdRamp(m),
    'words': (m) => _cmdWords(m),
    'words_append': (m) => _cmdWordsAppend(m),
    'words_clear': (m) => _cmdWordsClear(m),
    'toys': (m) => _cmdToys(m),
    'watch': (m) => _cmdWatch(m),
    'session': (m) => _cmdSession(m),
    'session_end': (m) => unawaited(endSession()),
    'cue': (m) => _cmdCue(m),
    'next': (_) => unawaited(_takeNext()),
    'queue_add': (m) => _cmdQueueAdd(m),
    'queue_remove': (m) => _cmdQueueRemove(m),
    'queue_move': (m) => _cmdQueueMove(m),
    'queue_clear': (_) {
      _queue.clear();
      unawaited(_updatePreview());
    },
    'media_play': (m) {
      if (m['file'] is String) unawaited(_takeSpec({'kind': 'file', 'file': m['file']}));
    },
    'media_seek': (m) => unawaited(_cmdMediaSeek(m)),
    'music_play': (m) => _cmdMusic(m, 'file', (f) => unawaited(_music.play(f))),
    'music_add': (m) => _cmdMusic(m, 'file', _music.enqueue),
    'music_remove': (m) => _music.remove((m['index'] as num?)?.toInt() ?? -1),
    'music_move': (m) => _music.move((m['from'] as num?)?.toInt() ?? -1, (m['to'] as num?)?.toInt() ?? 0),
    'music_clear': (_) => _music.clear(),
    'music_next': (_) => _music.next(),
    'music_stop': (_) => _music.stop(),
    'music_pause': (m) => _music.pause(m['paused'] == true),
    'music_seek': (m) => unawaited(_music.seek((m['pos'] as num?)?.toDouble() ?? 0)),
    'media_camera': (_) => unawaited(_takeSpec({'kind': 'camera'})),
    'take': (m) => unawaited(_cmdTake(m)),
    'kick': (m) => _cmdKick(m),
    'capture': (m) => _cmdCapture(m),
    'keyframe': (m) {},
    'scene_save': (m) => _cmdSceneSave(m),
    'scene_load': (m) => _cmdSceneLoad(m),
    'scene_delete': (m) => _cmdSceneDelete(m),
    'record_start': (_) => unawaited(_recordStart()),
    'record_stop': (_) => unawaited(_recording.finish()),
    'record_save': (m) => unawaited(_recording.save(m)),
    'api_mode': (m) => unawaited(api.setMode('${m['mode']}')),
    'api_token_create': (m) => _cmdApiTokenCreate(m),
    'api_token_revoke': (m) => unawaited(api.revoke('${m['id']}')),
    'api_disconnect': (m) => unawaited(api.disconnect('${m['id']}')),
    'api_resume': (m) => unawaited(api.resume('${m['id']}')),
    'api_discard': (m) => api.discard('${m['id']}'),
  };

  // ----- The Guide API -----

  /// The picture before this one, while a changeover from it may still be showing (the preview must not show what the
  /// one on air alone would hide).
  Map<String, dynamic>? _prevSpec;
  DateTime _prevUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// Whether [spec] is a file the Guide picked from anywhere, which a script couldn't have put on air.
  static bool _privateSpec(Map<String, dynamic> spec) {
    final k = spec['kind'];
    if (k != 'file' && k != 'image') return false;
    return spec['trusted'] == true || RegExp(r'^([a-zA-Z]:[\\/]|[\\/]|~)').hasMatch('${spec['file'] ?? ''}');
  }

  /// When the changeover to the picture now on air is over (nothing is being mixed before it).
  DateTime _mixEnd = DateTime.fromMillisecondsSinceEpoch(0);

  Map<String, dynamic> _previewFacts() {
    final now = DateTime.now();
    final specs = [
      ?_onAir,
      if (_prevSpec != null && now.isBefore(_prevUntil)) _prevSpec!,
    ];
    final private = specs.any(_privateSpec);
    final shows = previewShows(_onAir, _prevSpec, now.isBefore(_mixEnd));
    return {
      'session': _sessionToken != null && _program != null,
      'camera': specs.any((s) => s['kind'] == 'camera'),
      'private': private,
      'on_air': private ? null : shows.onAir,
      'to': private ? null : shows.to,
    };
  }

  Future<Uint8List?> _previewJpeg(int maxBytes) async {
    final f = _program?.snapshot();
    if (f == null) return null;
    return frameToJpeg(_ffmpeg, f, maxBytes);
  }

  late final GuideApi api = GuideApi(
    host: _ApiHost(this),
    commands: defaults.commands,
    tokens: TokenStore(apiTokensPath),
    port: apiPort,
    certPem: certPem,
    keyPem: keyPem,
  );

  /// Who the command being run is for ('gui' for the Guide page, 'api:name' for a script), for what it starts that lasts.
  String _origin = 'gui';

  void _cmdApiTokenCreate(Map<String, dynamic> m) {
    try {
      final scopes = m['scopes'];
      final days = m['days'];
      final (token, rec) = api.createToken('${m['name'] ?? ''}', scopes is List ? scopes : null, days is num ? days : null);
      _broadcast({'type': 'api_token', 'id': rec['id'], 'name': rec['name'], 'token': token}, roles: {'guide'});
    } on ArgumentError catch (e) {
      _notifyGuides('${e.message}');
    }
  }

  /// A cue from a script, checked: the same handler the Guide page's command has, recorded as a script's.
  void _runForApi(Map<String, dynamic> f, CueOrigin origin) {
    final h = _commands['${f['type']}'];
    if (h == null) throw CueError("the sender here can't do '${f['type']}' yet");
    _origin = origin.label;
    try {
      h(f);
    } finally {
      _origin = 'gui';
    }
    if (_recording.recorder.on) _recording.recorder.tap(f, fromGuide: false);
  }

  /// Stops the ramps [label] (a name like api:x, or a kind like api) began.
  void _cancelRampsOf(String label) {
    for (final path in _ramps.keys.toList()) {
      final o = _rampOrigins[path] ?? 'gui';
      if (o == label || o.split(':').first == label) _stopRamp(path);
    }
  }

  void _notifyGuides(String text) => _broadcast({'type': 'notice', 'text': text}, roles: {'guide'});

  void _cmdSet(Map<String, dynamic> m) {
    final path = m['path'];
    if (path is! String) return;
    _stopRamp(path);
    _handleSet(path, m['value']);
  }

  void _handleSet(String path, Object? value) {
    Object v;
    try {
      v = setPath(state, path, value);
    } catch (e) {
      _log('bad set $path=$value ($e)');
      return;
    }
    if (path == 'voice.preset') {
      _applyPresetValues('$v');
      _applyVoice();
      _broadcast({'type': 'state', 'state': state});
      return;
    }
    if (path == 'media.paused') unawaited(_playing?.setPaused(v == true) ?? Future<void>.value());
    _sideEffects([path]);
    _broadcast({'type': 'set', 'path': path, 'value': v});
  }

  void _handleSetMany(Object? values) {
    if (values is Map) {
      for (final p in values.keys) {
        _stopRamp('$p');
      }
    }
    final r = setMany(state, values);
    if (r.skipped.isNotEmpty) _log('set_many skipped ${r.skipped.take(8).join(', ')}');
    if (r.done.isEmpty) return;
    _sideEffects(r.done.keys.toList());
    _broadcast({'type': 'state', 'state': state});
  }

  void _sideEffects(List<String> paths) {
    if (paths.any((p) => p.startsWith('voice.'))) _applyVoice();
    if (paths.any((p) => p.startsWith('image.'))) _placeImages();
    if (paths.contains('video.bitrate_kbps')) {
      final k = ((state['video'] as Map)['bitrate_kbps'] as num?)?.toInt();
      if (k != null) _program?.setBitrate(k);
    }
  }

  /// The pictures that are on air, cued or being looked at are drawn again with the image settings.
  void _placeImages() {
    final im = state['image'] as Map;
    final layout = '${im['layout']}';
    for (final src in [_program?.onAirSource, _program?.nextSource, _preview?.source]) {
      if (src is ImageFrames && src.placed) {
        src.place(layout, (im['zoom'] as num).toDouble(), (im['x'] as num).toDouble(), (im['y'] as num).toDouble(), '${im['fit']}');
      }
    }
  }

  void _applyPresetValues(String name) {
    final p = defaults.presets[name];
    if (p == null) return;
    (state['voice'] as Map<String, dynamic>)
      ..addAll(presetValues(p, defaults.voice, defaults.voiceMicKeys))
      ..['preset'] = name;
  }

  void _applyVoice() => _studio?.setAll(state['voice'] as Map<String, dynamic>);

  // A ramp: a setting stepped from where it is to where it's going, 20 times a second, as sets.
  static const _rampStep = Duration(milliseconds: 50);
  static const _rampMax = 16;
  final Map<String, Timer> _ramps = {};
  final Map<String, String> _rampOrigins = {};

  void _stopRamp(String path) {
    _ramps.remove(path)?.cancel();
    _rampOrigins.remove(path);
  }

  void _cancelRamps() {
    for (final t in _ramps.values) {
      t.cancel();
    }
    _ramps.clear();
    _rampOrigins.clear();
  }

  void _cmdRamp(Map<String, dynamic> m) {
    final path = m['path'];
    final to = m['to'], secs = m['s'];
    if (path is! String || to is! num || secs is! num) return;
    Object? now;
    try {
      now = getPath(state, path);
    } catch (_) {
      _notifyGuides("ramp: there's no setting $path");
      return;
    }
    if (now is! num) {
      _notifyGuides("ramp: $path isn't a number");
      return;
    }
    if (!_ramps.containsKey(path) && _ramps.length >= _rampMax) {
      _notifyGuides('ramp: $_rampMax ramps are going already');
      return;
    }
    _stopRamp(path);
    final start = now.toDouble(), end = to.toDouble(), len = math.max(0.05, secs.toDouble());
    final clock = Stopwatch()..start();
    _rampOrigins[path] = _origin;
    _ramps[path] = Timer.periodic(_rampStep, (t) {
      final k = math.min(1.0, clock.elapsedMicroseconds / 1e6 / len);
      _handleSet(path, k >= 1.0 ? end : start + (end - start) * k);
      if (k >= 1.0) {
        t.cancel();
        _ramps.remove(path);
      }
    });
  }

  void _cmdWords(Map<String, dynamic> m) {
    // Words for a Vessel's view, one of the layers: relayed as they are (the Vessel checks them) and kept for
    // Vessels who join later
    final layer = m['layer'];
    if (layer is int && layer >= 0 && layer < wordLayers && jsonEncode(m).length <= 4096) {
      _wordCues[layer] = m;
      _broadcast(m, roles: {'vessel'});
    }
  }

  void _cmdWordsAppend(Map<String, dynamic> m) {
    final layer = m['layer'], text = m['text'];
    if (layer is! int || layer < 0 || layer >= wordLayers || text is! String || text.isEmpty || text.length > 600) return;
    final pause = m['pause'];
    final newline = m['newline'] != false;
    final more = {
      'type': 'words_append',
      'layer': layer,
      'text': text,
      'pause': pause is num ? pause.toDouble().clamp(0.0, 600.0) : 2.0,
      'newline': newline,
    };
    final kept = _wordCues[layer];
    if (kept != null) {
      final all = '${kept['text'] ?? ''}${newline ? '\n' : ''}$text';
      _wordCues[layer] = {...kept, 'text': all.length > 600 ? all.substring(0, 600) : all};
    }
    _broadcast(more, roles: {'vessel'});
  }

  void _cmdWordsClear(Map<String, dynamic> m) {
    final given = m['layers'];
    final layers = given is List
        ? [
            for (final n in given)
              if (n is int && n >= 0 && n < wordLayers) n,
          ]
        : [for (var i = 0; i < wordLayers; i++) i];
    for (final n in layers) {
      _wordCues.remove(n);
    }
    _broadcast({'type': 'words_clear', 'layers': layers, 'fade': m['fade'] ?? 1.0}, roles: {'vessel'});
  }

  void _cmdToys(Map<String, dynamic> m) {
    // Toy commands for one Vessel: relayed to it alone, which checks them against its own permissions before its
    // unit gets them. Nothing is kept for late joiners.
    final v = m['v'];
    if (v is! String || v.length > 400) return;
    for (final c in _clients.values) {
      if (c.role == 'vessel' && c.id == m['to']) _send(c, {'type': 'toys', 'v': v});
    }
  }

  void _cmdWatch(Map<String, dynamic> m) {
    if (m['id'] is! String) return;
    _watching = m['id'] as String;
    _broadcast(_summary(), roles: {'guide'});
  }

  void _cmdSession(Map<String, dynamic> m) {
    final token = m['token'], expires = m['expires'];
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    if (token is! String || token.length < 16 || expires is! num || expires <= now) {
      _notifyGuides('bad session');
      return;
    }
    if (token != _sessionToken) {
      endSession(); // a different session: the old one's Vessels go
    }
    _sessionToken = token;
    _sessionExpires = expires.toDouble();
    _log('session open');
    _setLive(true);
    _broadcast(_summary(), roles: {'guide'});
  }

  /// No session any more: every Vessel is dropped, and can't come back with that invitation.
  Future<void> endSession() async {
    if (_recording.recorder.on) await _recording.finish(); // the recording is kept for the Guide to save
    if (_sessionToken != null) _log('session ended');
    _sessionToken = null;
    _sessionExpires = 0;
    api.resetClock();
    await _dropVessels(4001, 'the session has ended');
    _broadcast(_summary(), roles: {'guide'});
  }

  /// Everything running for the Vessels stops and they're disconnected. With 4001 they give up for good; with any
  /// other code they keep trying to come back (the sender restarting, with the session still on).
  Future<void> _dropVessels(int code, String why) async {
    _cancelRamps();
    _wordCues.clear();
    _setLive(false);
    for (final c in _clients.values.toList()) {
      if (c.role == 'vessel') await c.ws.close(code, why);
    }
  }

  void _cmdKick(Map<String, dynamic> m) {
    for (final c in _clients.values.toList()) {
      if (c.role == 'vessel' && c.id == m['id']) c.ws.close(4002, 'removed by the Guide');
    }
  }

  void _cmdCapture(Map<String, dynamic> m) {
    final mic = m['mic'];
    if (mic is String && mic != config.mic) {
      config = config.copyWith(mic: mic);
      if (_live) unawaited(_startVoice());
    }
    final vd = m['media_dir'];
    if (vd is String && vd != (config.mediaDir ?? '')) {
      config = config.copyWith(mediaDir: vd);
      _imagesAt = DateTime.fromMillisecondsSinceEpoch(0);
    }
    final md = m['music_dir'];
    if (md is String && md != (config.musicDir ?? '')) config = config.copyWith(musicDir: md);
    final cam = CameraSetup.fromMessage(m, config.camera);
    if (cam != config.camera) {
      config = config.copyWith(camera: cam);
      // On air, the camera is taken again with its new mode
      if (_onAir?['kind'] == 'camera') unawaited(_takeSpec(_onAir!, cut: true));
    }
  }

  // ----- Scenes -----

  Future<void> _loadScenes() async {
    final p = scenesPath;
    if (p == null || !File(p).existsSync()) return;
    try {
      final j = jsonDecode(await File(p).readAsString()) as Map<String, dynamic>;
      for (final e in j.entries) {
        _scenes[e.key] = Map<String, dynamic>.from(e.value as Map);
      }
    } catch (_) {}
  }

  void _saveScenes() {
    final p = scenesPath;
    if (p != null) File(p).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(_scenes));
  }

  void _cmdSceneSave(Map<String, dynamic> m) {
    final name = m['name'];
    if (name is! String || name.isEmpty) return;
    _scenes[name] = {
      for (final s in defaults.sceneSections) s: deepCopy(state[s]),
    };
    _saveScenes();
    _broadcast(_summary(), roles: {'guide'});
  }

  void _cmdSceneLoad(Map<String, dynamic> m) {
    final scene = _scenes[m['name']];
    if (scene == null) return;
    for (final e in scene.entries) {
      if (state[e.key] is Map && e.value is Map) (state[e.key] as Map<String, dynamic>).addAll(Map<String, dynamic>.from(e.value as Map));
    }
    _applyVoice();
    _broadcast({'type': 'state', 'state': state});
  }

  void _cmdSceneDelete(Map<String, dynamic> m) {
    if (_scenes.remove(m['name']) != null) {
      _saveScenes();
      _broadcast(_summary(), roles: {'guide'});
    }
  }

  // ----- The voice -----

  /// Run the voice (and later the camera) while a session is on, and let it go when it isn't.
  void _setLive(bool on) {
    if (on == _live) return;
    _live = on;
    if (on) {
      unawaited(_startVoice());
      unawaited(_startVideo());
    } else {
      unawaited(_voice?.use(null));
      _unit = null;
      final p = _program;
      _program = null;
      unawaited(p?.stop());
    }
  }

  // ----- The picture -----

  String get _ffmpeg => config.ffmpeg ?? mediaTool('ffmpeg');

  Future<void> _startVideo() async {
    if (!config.video || _program != null) return;
    final kbps = ((state['video'] as Map)['bitrate_kbps'] as num?)?.toInt() ?? 8000;
    final p = _program = VideoProgram(
      ffmpeg: _ffmpeg,
      kbps: kbps,
      send: (packets) {
        for (final k in packets) {
          _video.send(k);
        }
      },
      log: _log,
      stats: () => 'sent ${_video.sent} packets, ${_video.deferred} times the socket was full, ${_video.dropped} dropped, send buffer ${_video.sendBuffer}${_video.bufferProblem}${_video.threadStats}',
    );
    p.onChange = () => _broadcast(_summary(), roles: {'guide'});
    p.onNoPicture = (src) => _notifyGuides("No picture from ${_transitionTo?['kind'] == 'camera' ? 'the camera' : 'the source'}: staying on what's on");
    await p.start();
    (state['stream'] as Map)['encoder'] = p.encoderName;
    if (p.problem.isNotEmpty) {
      _videoProblem = p.problem;
      _notifyGuides(p.problem);
      return;
    }
    _videoProblem = null;
    await _takeSpec(_onAir ?? const {'kind': 'black'}, cut: true);
    unawaited(_updatePreview());
  }

  Map<String, dynamic>? _onAir;
  CameraSetup? _onAirCamera;

  /// What the Guide has picked to go on next (it shows it, and its Take button works on it).
  Map<String, dynamic>? _cueSpec;

  void _cmdCue(Map<String, dynamic> m) {
    final spec = m['spec'];
    _cueSpec = spec is Map ? Map<String, dynamic>.from(spec) : null;
    _broadcast(_summary(), roles: {'guide'});
    unawaited(_updatePreview());
  }

  /// What's to go on after this, in order.
  final List<Map<String, dynamic>> _queue = [];

  void _cmdQueueAdd(Map<String, dynamic> m) {
    final spec = m['spec'];
    if (spec is Map && _queue.length < 200) {
      _queue.add(Map<String, dynamic>.from(spec));
      unawaited(_updatePreview());
    }
  }

  void _cmdQueueRemove(Map<String, dynamic> m) {
    final i = m['index'];
    if (i is int && i >= 0 && i < _queue.length) {
      _queue.removeAt(i);
      unawaited(_updatePreview());
    }
  }

  void _cmdQueueMove(Map<String, dynamic> m) {
    final i = m['from'], j = m['to'];
    if (i is int && j is int && i >= 0 && i < _queue.length) {
      final s = _queue.removeAt(i);
      _queue.insert(j.clamp(0, _queue.length), s);
      unawaited(_updatePreview());
    }
  }

  Future<void> _takeNext() async {
    if (_queue.isEmpty) {
      _notifyGuides('Nothing queued');
      return;
    }
    await _takeSpec(_queue.removeAt(0));
    await _updatePreview();
  }

  SourcePreview? _preview;
  String _previewSpec = '';
  int _previewGen = 0;
  double _cueDuration = 0;
  Uint8List? _lastPreview;

  /// Look at what's cued, or failing that what's first in the queue: its small moving picture goes to the Guides.
  /// The camera isn't looked at (it may be what's on air, and only one reader can have it).
  Future<void> _updatePreview() async {
    final spec = _cueSpec ?? (_queue.isEmpty ? null : _queue.first);
    // The same one is already being looked at (something further down the queue changed): nothing to redo
    if (_preview != null && jsonEncode(spec) == _previewSpec) {
      _broadcast(_summary(), roles: {'guide'});
      return;
    }
    final gen = ++_previewGen;
    _preview?.stop();
    _preview = null;
    _cueDuration = 0;
    // What was being looked at is cleared at once, so a stale picture never stays up for what's now next
    if (jsonEncode(spec) != _previewSpec) _sendPreview(null);
    _previewSpec = jsonEncode(spec);
    // Several changes in quick succession (a run of pictures queued) are one look, at where they end
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (gen != _previewGen) return;
    if (spec == null || spec['kind'] == 'camera' || _program == null) {
      _sendPreview(null);
      _broadcast(_summary(), roles: {'guide'});
      return;
    }
    final src = await _makeSource(spec, preview: true);
    if (src == null || gen != _previewGen) {
      src?.stop();
      if (src == null && gen == _previewGen) _sendPreview(null);
      return;
    }
    final f = spec['kind'] == 'file' ? _findMedia(spec, quiet: true) : null;
    if (f != null) _cueDuration = await _duration(f.path);
    if (gen != _previewGen) {
      src.stop();
      return;
    }
    await src.start();
    if (gen != _previewGen) {
      src.stop();
      return;
    }
    final pv = SourcePreview(_ffmpeg, src, _sendPreview);
    _preview = pv;
    await pv.start();
    _broadcast(_summary(), roles: {'guide'});
  }

  Future<double> _duration(String path) async {
    try {
      final r = await Process.run(
          mediaTool('ffprobe'), ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', path]);
      return double.tryParse('${r.stdout}'.trim()) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// The next window's picture to every Guide: 0x02 and a JPEG, or 0x02 alone for nothing cued.
  void _sendPreview(Uint8List? jpeg) {
    _lastPreview = jpeg;
    final data = Uint8List.fromList([0x02, ...?jpeg]);
    for (final g in _clients.values) {
      if (g.role == 'guide' && g.ws.closeCode == null) g.ws.add(data);
    }
  }

  static bool _same(Map<String, dynamic>? a, Map<String, dynamic>? b) =>
      a != null && b != null && a['kind'] == b['kind'] && a['file'] == b['file'] && a['rgb'] == b['rgb'] && a['id'] == b['id'];

  static const _builtins = {
    'test': ('Test pattern', null),
    'katcorp': ('KatCorp logo', 'katcorp.mp4'),
    'dronelab': ('DroneLab logo', 'dronelab.mp4'),
    'katmark': ('KatMark', 'katmark.mp4'),
  };

  /// How the program's frame is packed (stream.layout, which the Vessels read): 'sbs' the two eyes side by side; in a
  /// 360 session 'eq' for a 360 picture filling the frame, else 'psbs', the eyes along its top.
  String _packing(FrameSource? src) {
    if (!program360) return 'sbs';
    final layout = src is ImageFrames ? src.layout : (src is MediaFileFrames ? src.layout : '');
    return layout.startsWith('eq') ? 'eq' : 'psbs';
  }

  String _packNow = '';
  int _streamGen = 0;

  /// The state's `stream`, which the Vessels are told: the packing, the size, what is on.
  void _setStreamState(FrameSource? src, [Map<String, dynamic>? spec, String? pack]) {
    final kind = spec == null ? 'black' : '${spec['kind']}';
    final what = spec == null || kind == 'black' ? 'black' : (kind == 'camera' ? 'camera' : '$kind: ${spec['file'] ?? spec['id'] ?? ''}');
    _packNow = pack ?? _packing(src);
    state['stream'] = {
      'layout': _packNow,
      'width': progW,
      'height': progH,
      'fps': progFps,
      'encoder': _program?.encoderName ?? '',
      'source': what,
    };
  }

  /// Tells the Vessels what is on and how it is packed: at once, or [delayMs] on (halfway through a fade, when the
  /// frame is black) if the packing is changing.
  void _announceStream(FrameSource src, Map<String, dynamic> spec, String pack, int delayMs) {
    final gen = ++_streamGen;
    void now() {
      if (gen != _streamGen) return;
      _setStreamState(src, spec, pack);
      _broadcast({'type': 'state', 'state': state});
    }

    if (pack == _packNow || delayMs <= 0) {
      now();
    } else {
      Timer(Duration(milliseconds: delayMs), now);
    }
  }

  /// The source being made (a camera or file opening), and the one last taken, for the Guide's transition status.
  Map<String, dynamic>? _making, _transitionTo;

  /// What the Guide shows while a picture is changing: 'waiting' (the source isn't making pictures yet) or 'ramp'
  /// (the fade or dissolve), as the Python switcher's status has it; null when nothing is changing.
  Map<String, dynamic>? _transition() {
    final ph = _program?.phase ?? '';
    if (_making != null) return {'to': _making, 'phase': 'waiting', 'progress': 0.0};
    if (ph.isEmpty) return null;
    return {'to': _transitionTo, 'phase': ph, 'progress': double.parse((_program?.progress ?? 0).toStringAsFixed(2))};
  }

  Future<void> _cmdTake(Map<String, dynamic> m) async {
    final spec = m['spec'];
    if (spec is! Map) return;
    await _takeSpec(Map<String, dynamic>.from(spec));
  }

  /// Put a picture on air by the changeover set (switch.effect and switch.secs), or a cut if [cut] (restarts) or
  /// there's no mixer (the library isn't beside the app).
  Future<void> _takeSpec(Map<String, dynamic> spec, {bool cut = false}) async {
    final p = _program;
    if (p == null) {
      _notifyGuides(_videoProblem ?? 'The picture is off until a session is open');
      return;
    }
    // The camera is already on air as chosen: nothing to do (opening it again would find it busy)
    if (spec['kind'] == 'camera' && _onAir?['kind'] == 'camera' && _onAirCamera == config.camera) return;
    final gen = ++_takeGen;
    // A camera or a file takes a while to open: the Guide is told it is getting ready, as soon as it's asked for
    if (spec['kind'] == 'camera' || spec['kind'] == 'file') {
      _making = spec;
      _broadcast(_summary(), roles: {'guide'});
    }
    final src = await _makeSource(spec);
    if (src == null || gen != _takeGen || p != _program) {
      src?.stop();
      if (gen == _takeGen && _making != null) {
        _making = null;
        _broadcast(_summary(), roles: {'guide'});
      }
      return;
    }
    final sw = state['switch'];
    var effect = cut || sw is! Map ? 'cut' : '${sw['effect']}';
    var secs = cut || sw is! Map ? 0.0 : (sw['secs'] as num?)?.toDouble() ?? 0.0;
    // A 360 session's frame is packed another way for a 360 picture: the change goes through black, never mixed
    final pack = _packing(src);
    if (program360 && _onAir != null && pack != _packNow) {
      effect = 'fade';
      secs = math.max(secs, 0.6);
    }
    _transitionTo = spec;
    await p.take(src, effect: effect, secs: secs);
    _announceStream(src, spec, pack, effect == 'cut' || _onAir == null ? 0 : (secs * 500).round());
    if (gen == _takeGen) _making = null;
    _playOn(src);
    _log('on air: ${jsonEncode(spec)}');
    _prevSpec = _onAir;
    final taken = DateTime.now();
    _prevUntil = taken.add(Duration(milliseconds: (secs * 1000).round() + 500));
    _mixEnd = effect != 'cut' && secs > 0 && _onAir != null ? taken.add(Duration(milliseconds: (secs * 1000).round())) : taken;
    _onAir = spec;
    // The camera's clip in a recording ends where the next picture starts
    final ended = _liveClip;
    _liveClip = null;
    if (ended != null) unawaited(ended.finish());
    _recording.recorder.picture(_pictureOf(spec, src));
    _onAirCamera = spec['kind'] == 'camera' ? config.camera : null;
    if (_same(_cueSpec, spec)) {
      _cueSpec = null;
      unawaited(_updatePreview());
    }
    // The Guide reads what's on air from these
    final kind = '${spec['kind']}';
    _handleSet('media.source', kind == 'black' ? 'black' : kind);
    _handleSet('media.file', kind == 'builtin' ? '${spec['id']}' : kind == 'file' || kind == 'image' ? '${spec['file']}' : '');
    _broadcast(_summary(), roles: {'guide'});
  }

  Future<FrameSource?> _makeSource(Map<String, dynamic> spec, {bool preview = false}) async {
    final kind = spec['kind'];
    switch (kind) {
      case 'black':
        return ColorFrames(0);
      case 'color':
        final c = state['color'] as Map;
        if (spec['rgb'] is num) c['rgb'] = (spec['rgb'] as num).toInt() & 0xFFFFFF;
        return ColorFrames((c['rgb'] as num).toInt());
      case 'builtin':
        final b = _builtins['${spec['id']}'];
        if (b == null) return null;
        if (b.$2 == null) return testPattern(_ffmpeg, onError: _sourceError);
        final dir = config.builtinDir;
        final f = dir == null ? null : File('$dir${Platform.pathSeparator}${b.$2}');
        if (f == null || !f.existsSync()) {
          _notifyGuides("This sender hasn't got the ${b.$1}");
          return null;
        }
        return FfmpegFrames(_ffmpeg, ['-re', '-stream_loop', '-1', '-i', f.path], layoutFilter('sbs'),
            onError: _sourceError);
      case 'file':
        return _fileSource(spec, preview: preview);
      case 'image':
        return _imageSource(spec);
      case 'camera':
        return await _cameraSource();
      default:
        _notifyGuides("The sender here can't show a '$kind' yet.");
        return null;
    }
  }

  final CaptureAdapter? _capture = CaptureAdapter.forThisPlatform();

  /// The cameras this computer has, with their modes (none where there's no capture adapter).
  Future<List<CameraInfo>> listCameras() async => _capture == null ? const [] : _capture.list(_ffmpeg);

  Future<FrameSource?> _cameraSource() async {
    final cap = _capture, cam = config.camera;
    if (cap == null) {
      _notifyGuides("The sender here can't use a camera yet.");
      return null;
    }
    if (cam.device.isEmpty) {
      _notifyGuides('No camera is chosen: pick one in Picture settings');
      return null;
    }
    final usb = await cap.usbId(_ffmpeg, cam.device);
    final cal = StereoCalibration.load(config.calibrationDir, usb);
    if (cal == null) {
      _log('no camera calibration for ${usb ?? 'this camera'} in ${config.calibrationDir}');
    } else {
      final w = cam.layout == 'sbs' ? cal.windows(cam.width, cam.height) : null;
      _log(w == null
          ? 'camera calibration ${cal.file} is not used (for ${cal.frameW}x${cal.frameH}, not ${cam.width}x${cam.height}, or nothing to correct)'
          : 'camera calibration ${cal.file}: left eye moved ${cal.left[0].toStringAsFixed(1)}, ${cal.left[1].toStringAsFixed(1)}, '
              'right ${cal.right[0].toStringAsFixed(1)}, ${cal.right[1].toStringAsFixed(1)} pixels');
    }
    // If the camera's program ends before it made a picture (busy, unplugged), the wait is over at once
    late final FrameSource src;
    src = cameraFrames(_ffmpeg, cap, cam, calibration: cal, onError: _sourceError, onEnd: () => _program?.abandon(src));
    return src;
  }

  void _sourceError(String why) {
    _log('source problem: $why');
    _notifyGuides('Source problem: ${why.split('\n').last}');
  }

  /// A file the Guide named: anywhere if it's a trusted full path, otherwise in the media folder.
  File? _findMedia(Map<String, dynamic> spec, {bool quiet = false}) {
    final name = '${spec['file'] ?? ''}';
    // A file the Guide picked from anywhere has its full path (as media.resolve allows in the Python sender)
    if ((spec['trusted'] == true || RegExp(r'^([a-zA-Z]:[\\/]|[\\/])').hasMatch(name)) && File(name).existsSync()) {
      return File(name);
    }
    if (!name.contains('..')) {
      final c = File('${_mediaFolder()}${Platform.pathSeparator}$name');
      if (c.existsSync()) return c;
    }
    if (!quiet) _notifyGuides('Not found in the media folder: $name');
    return null;
  }

  Future<FrameSource?> _imageSource(Map<String, dynamic> spec) async {
    final f = _findMedia(spec);
    if (f == null) return null;
    // As the Python sender does without a 360 picture: auto is the same picture in both eyes, the 360 layouts are
    // read as their flat kin; the zoom, position and fit are the image settings'
    final im = state['image'] as Map;
    final want = '${im['layout']}';
    if (want.startsWith('eq') && !program360) _broadcast({'type': 'offer_360', 'file': '${spec['file']}'}, roles: {'guide'});
    final src = ImageFrames(_ffmpeg, f.path, want,
        placed: true,
        zoom: (im['zoom'] as num).toDouble(),
        x: (im['x'] as num).toDouble(),
        y: (im['y'] as num).toDouble(),
        fit: '${im['fit']}', onError: (why) {
      _sourceError("Can't show ${spec['file']}: $why");
    });
    await src.probe();
    // A 2:1 picture on Auto in an ordinary session is most likely a 360 one: offer the session, once per file
    if (!program360 && want == 'auto' && src.isTwoToOne && _offered360.add('${spec['file']}')) {
      _broadcast({'type': 'offer_360', 'file': '${spec['file']}'}, roles: {'guide'});
    }
    return src;
  }

  final _offered360 = <String>{};

  Future<FrameSource?> _fileSource(Map<String, dynamic> spec, {bool preview = false}) async {
    final name = '${spec['file'] ?? ''}';
    final f = _findMedia(spec);
    if (f == null) return null;
    // How big it is, to lay it out
    var w = 0, h = 0;
    try {
      final r = await Process.run(mediaTool('ffprobe'),
          ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=width,height', '-of', 'csv=p=0', f.path]);
      final parts = '${r.stdout}'.trim().split(',');
      if (parts.length >= 2) {
        w = int.tryParse(parts[0]) ?? 0;
        h = int.tryParse(parts[1]) ?? 0;
      }
    } catch (_) {}
    if (w == 0) {
      _notifyGuides("Can't play $name: no picture in it");
      return null;
    }
    final media = state['media'] as Map;
    var layout = '${media['layout']}';
    if (!mediaLayouts.contains(layout)) layout = guessLayout(name, w, h);
    if (!preview) {
      final note = shapeNote(layout, w, h);
      if (note != null) _notifyGuides('$name: $note');
    }
    if (layout.startsWith('eq') && !program360) {
      // No 360 session: the Guide may offer one, and meanwhile it plays flat
      if (!preview) _broadcast({'type': 'offer_360', 'file': name}, roles: {'guide'});
      layout = flatKin(layout);
    } else if (!preview && const {'eqtb', 'eqsbs', 'eq180tb', 'eq180sbs'}.contains(layout)) {
      _notifyGuides('$name is a stereo 360/180 video: a live session shows one eye of it, for now');
    }
    final start = spec['start'] is num ? (spec['start'] as num).toDouble() : 0.0;
    // At the end: loop, hold the last picture (the default), go on to the next queued, or back to the camera
    final atEnd = '${media['at_end']}';
    // A cue's preview is one still picture, where the video would start: playing it for real would be a second
    // decode on a computer that has its hands full
    if (preview) return ImageFrames(_ffmpeg, f.path, layout, at: start, onError: (why) => _log('preview: $why'));
    final duration = await _duration(f.path);
    var audio = false;
    if (!preview) {
      try {
        final r = await Process.run(mediaTool('ffprobe'),
            ['-v', 'error', '-select_streams', 'a:0', '-show_entries', 'stream=codec_type', '-of', 'csv=p=0', f.path]);
        audio = '${r.stdout}'.trim().isNotEmpty;
      } catch (_) {}
    }
    MediaFileFrames? me;
    me = MediaFileFrames(
      _ffmpeg,
      f.path,
      layout,
      duration: duration,
      hasAudio: audio,
      loop: !preview && atEnd == 'loop',
      startAt: start,
      videoDelayMs: audio ? ((media['av_offset_ms'] as num?)?.toInt() ?? 0) : 0,
      onError: _sourceError,
      onEnd: preview || (atEnd != 'next' && atEnd != 'camera')
          ? null
          : () {
              // Only the video that's on air going on matters (not one already replaced)
              if (_onAir?['kind'] != 'file' || _program?.onAirSource != me) return;
              unawaited(atEnd == 'next' ? _takeNext() : _takeSpec({'kind': 'camera'}));
            },
    );
    return me;
  }

  // ----- A video's play controls and sound -----

  final RtpL16Stream _mediaRtp = RtpL16Stream(98);
  MediaFileFrames? _playing;

  /// A video's sound and the music are mixed into the one stream on the media port.
  late final MediaMixer _mixer = MediaMixer(
    send: (block) => _media.send(_mediaRtp.packet(block)),
    volume: () => ((state['voice'] as Map)['media_vol'] as num?)?.toDouble() ?? 1.0,
  );

  /// The video's own sound: half a second at most in hand, and no wait to start (its ffmpeg is already in real time).
  late final MixTrack _videoTrack = _mixer.track('video', capacityFrames: mixRate ~/ 2, prefillFrames: mixBlockFrames);

  // ----- Recording -----

  late final RecordingSession _recording = RecordingSession(
    state: state,
    wordCues: _wordCues,
    ffmpeg: () => _ffmpeg,
    broadcast: (m) => _broadcast(m, roles: {'guide'}),
    log: _log,
  );

  Future<void> _recordStart() async {
    if (_recording.recorder.on || _recording.busy) return;
    Map<String, dynamic>? onAir = _onAirDesc;
    final playing = _playing;
    if (onAir != null && onAir['kind'] == 'file' && onAir['loop'] != true && playing != null) {
      // A video that's been playing starts the recording where it's got to
      onAir = {...onAir, 'from_s': double.parse(playing.position.toStringAsFixed(2))};
    }
    final cur = _music.current;
    await _recording.start(
      onAir: onAir,
      onAirNow: _clipOfOnAir,
      music: cur == null || cur.leaving
          ? null
          : {'path': cur.path, 'from_s': double.parse(cur.position.toStringAsFixed(2)), 'gain': (state['music'] as Map)['vol'] ?? 0.8},
      videoPaused: (state['media'] as Map)['paused'] == true,
    );
    _broadcast(_summary(), roles: {'guide'});
  }

  Map<String, dynamic>? _onAirDesc;

  /// The clip the camera or test pattern on air is being kept in (for a recording), until another picture is taken.
  ClipWriter? _liveClip;

  /// Whether [spec] is something that has no file to name in a recording: the camera and the test pattern.
  bool _clippable(Map<String, dynamic>? spec) =>
      spec != null && (spec['kind'] == 'camera' || (spec['kind'] == 'builtin' && _builtins['${spec['id']}']?.$2 == null && _builtins.containsKey('${spec['id']}')));

  /// Starts a clip of [src], on air as [spec], and says what a recording's picture is: that clip, as the Python
  /// sender's recording has it (both eyes side by side, from the start). Null where there's no recording to keep it in.
  Map<String, dynamic>? _startClip(Map<String, dynamic>? spec, FrameSource? src) {
    if (src == null || !_clippable(spec)) return null;
    final clip = _recording.newClip();
    if (clip == null) return null;
    clipOf[src] = clip;
    _liveClip = clip;
    return {'kind': 'file', 'path': clip.path, 'layout': 'sbs', 'from_s': 0.0};
  }

  /// A recording that starts with the camera already on air.
  Map<String, dynamic>? _clipOfOnAir() {
    final d = _startClip(_onAir, _program?.onAirSource);
    if (d != null) _onAirDesc = d;
    return d;
  }

  /// What [src], the source made from [spec], is as a recording says it: a file or still (with where it is, kept by
  /// its path), a colour, or black. The camera and the test pattern are kept as a clip made while they're on air (black where no recording is on).
  Map<String, dynamic> _pictureOf(Map<String, dynamic> spec, FrameSource src) {
    final Map<String, dynamic> d;
    if (src is MediaFileFrames) {
      d = {'kind': 'file', 'path': src.path, 'layout': src.layout, 'from_s': double.parse(src.startAt.toStringAsFixed(2))};
    } else if (src is ImageFrames && spec['kind'] == 'image') {
      final im = state['image'] as Map;
      d = {
        'kind': 'image',
        'path': src.path,
        'layout': src.layout,
        'fit': im['fit'],
        'zoom': im['zoom'],
        'x': im['x'],
        'y': im['y'],
      };
    } else if (spec['kind'] == 'color') {
      d = {'kind': 'color', 'rgb': ((state['color'] as Map)['rgb'] as num).toInt()};
    } else if (spec['kind'] == 'builtin' && _builtins['${spec['id']}']?.$2 != null && config.builtinDir != null) {
      d = {
        'kind': 'file',
        'path': '${config.builtinDir}${Platform.pathSeparator}${_builtins['${spec['id']}']!.$2}',
        'layout': 'sbs',
        'from_s': 0.0,
        'loop': true,
      };
    } else {
      d = _startClip(spec, src) ?? {'kind': 'black'};
    }
    _onAirDesc = d;
    return d;
  }

  late final MusicPlayer _music = MusicPlayer(
    mixer: _mixer,
    ffmpeg: () => _ffmpeg,
    folder: _musicFolder,
    settings: () => state['music'] as Map<String, dynamic>,
    notify: _notifyGuides,
    duration: _duration,
    onEvent: (e) => _recording.recorder.musicEvent(e),
  );

  String _musicFolder() => _folderOr(config.musicDir, 'Music');

  String _mediaFolder() => _folderOr(config.mediaDir, 'Videos');

  /// The folder the Guide chose, else [fallback] in the user's home.
  String _folderOr(String? chosen, String fallback) {
    if (chosen != null && chosen.isNotEmpty) return chosen;
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
    return '$home${Platform.pathSeparator}$fallback';
  }

  void _cmdMusic(Map<String, dynamic> m, String key, void Function(String) act) {
    final v = m[key];
    if (v is String && v.isNotEmpty) act(v);
  }

  List<String> _musicList = const [];
  String _musicListDir = '';
  DateTime _musicAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _musicScanning = false;

  /// The sound files in the music folder, looked through in another isolate at most every 30 s.
  List<String> _musicFiles() {
    final dir = _musicFolder();
    if (dir != _musicListDir) {
      _musicListDir = dir;
      _musicList = const [];
      _musicAt = DateTime.fromMillisecondsSinceEpoch(0);
    }
    if (!_musicScanning && DateTime.now().difference(_musicAt).inSeconds >= 30) {
      _musicScanning = true;
      final t = Stopwatch()..start();
      _scanAudioAway(dir).then((list) {
        _musicList = list;
        _log('${list.length} music files in $dir, looked through in ${t.elapsedMilliseconds} ms');
      }, onError: (Object e) => _log("can't look through the music folder: $e")).whenComplete(() {
        _musicScanning = false;
        _musicAt = DateTime.now();
      });
    }
    return _musicList;
  }

  /// [src] is the video on air from now: its sound goes out, and the Guide's controls act on it.
  void _playOn(FrameSource src) {
    _playing?.onAudio = null;
    final m = src is MediaFileFrames ? src : null;
    _playing = m;
    _videoTrack.clear();
    m?.onAudio = _videoTrack.push;
    final media = state['media'] as Map;
    if (media['paused'] != false) _handleSet('media.paused', false);
  }

  Future<void> _cmdMediaSeek(Map<String, dynamic> m) async {
    final pos = (m['pos'] as num?)?.toDouble() ?? 0;
    await _playing?.seek(pos);
    _broadcast(_summary(), roles: {'guide'});
  }

  Future<void> _startVoice() async {
    if (!config.audio) {
      await _voice?.use(null);
      return;
    }
    try {
      _studio ??= makeStudio();
      _voiceProblem = null;
    } on StudioMissing catch (e) {
      _voiceProblem = e.why;
      return;
    }
    _applyVoice();
    final v = _voice ??= VoiceOut(_studio!, _audio)..onBlock = _recording.onVoice;
    final mic = config.mic;
    VoiceSource src;
    if (mic == '@unit') {
      src = _unit = UnitSource();
    } else if (mic == '@tone') {
      src = ToneSource();
    } else {
      src = MicSource(mic);
    }
    if (src is! UnitSource) _unit = null;
    await v.use(src);
  }

  // ----- What the Guide page is told -----

  Map<String, dynamic> _voiceMeters() {
    final s = _studio;
    if (s == null || !_live || !config.audio) {
      return {'mic_db': -100.0, 'out_db': -100.0, 'gate_open': false, 'voice_problem': _voiceProblem ?? _micProblem ?? ''};
    }
    final m = s.meter();
    double r(double v) => (v * 10).round() / 10;
    return {
      'mic_db': r(m.mic),
      'out_db': r(m.out),
      'gate_open': m.gate,
      'voice_problem': _micProblem ?? '',
      if (config.mic == '@unit' && _unit != null)
        'unit_voice': {'receiving': _unit!.receiving, 'buffer_ms': _unit!.bufferMs, 'underruns': _unit!.underruns},
    };
  }

  String? get _micProblem => _voice?.problem;

  Map<String, dynamic> _summary() => {
    'type': 'clients',
    'clients': [
      for (final c in _clients.values)
        if (c.role != null)
          {
            'id': c.id,
            'role': c.role,
            'name': c.name,
            'addr': c.addr,
            'key': c.key,
            'sig': c.sig,
            'allow': c.allow,
            'stats': c.stats,
            'toys': c.toys,
          },
    ],
    'session': {'on': _sessionToken != null, 'expires': _sessionExpires},
    'watching': _watched?.id,
    'recording': _recording.recorder.status(),
    'api': api.summary(),
    'scenes': _scenes.keys.toList()..sort(),
    'presets': defaults.presets.keys.toList(),
    ..._voiceMeters(),
    'media': {
      'dir': _mediaFolder(),
      'files': _videos(),
      'position': _playing?.position ?? 0,
      'duration': _playing?.duration ?? 0,
      'has_audio': _playing?.hasAudio ?? false,
      'images': _images(),
    },
    'switch': {
      'builtins': [for (final e in _builtins.entries) {'id': e.key, 'label': e.value.$1}],
      'queue': _queue,
      'cue': _cueSpec,
      'cue_duration': _cueDuration,
      'kinds': [],
      'transition': _transition(),
      // The same changeovers as switcher.py's, for the Guide's menu
      'effects': [
        {'id': 'fade', 'label': 'Fade', 'instant': false},
        {'id': 'dissolve', 'label': 'Dissolve', 'instant': false},
        {'id': 'cut', 'label': 'Cut', 'instant': true},
      ],
    },
    'music': {..._music.status(), 'files': _musicFiles(), 'level_db': double.parse(_mixer.levelDb.toStringAsFixed(1))},
  };

  List<String> _imageList = const [], _videoList = const [];
  String _imageDir = '';
  DateTime _imagesAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _scanning = false;

  /// The pictures in the media folder (relative names, sorted without regard to case). The folder is looked
  /// through in another isolate, at most every 10 s: a big one (a Pictures folder) would hold up the picture and
  /// the sound for as long as that takes if it were done here.
  List<String> _images() {
    _lookThroughMedia();
    return _imageList;
  }

  /// The videos in the media folder, from the same look as [_images].
  List<String> _videos() {
    _lookThroughMedia();
    return _videoList;
  }

  void _lookThroughMedia() {
    final dir = _mediaFolder();
    if (dir != _imageDir) {
      _imageDir = dir;
      _imageList = _videoList = const [];
      _imagesAt = DateTime.fromMillisecondsSinceEpoch(0);
    }
    if (!_scanning && DateTime.now().difference(_imagesAt).inSeconds >= 10) {
      _scanning = true;
      final t = Stopwatch()..start();
      _scanMediaAway(dir).then((found) {
        _imageList = found.images;
        _videoList = found.videos;
        _log('${found.images.length} pictures and ${found.videos.length} videos in the media folder ($dir), '
            'looked through in ${t.elapsedMilliseconds} ms');
      }, onError: (Object e) => _log("can't look through the media folder: $e")).whenComplete(() {
        _scanning = false;
        _imagesAt = DateTime.now();
      });
    }
  }

  void _tick() {
    if (_sessionToken != null && DateTime.now().millisecondsSinceEpoch / 1000 >= _sessionExpires) endSession();
    _broadcast(_summary(), roles: {'guide'});
  }

  /// This computer's addresses on the LAN, as Vessels may need them: no loopback, link-local or Docker.
  static Future<List<String>> localAddresses() async {
    final out = <String>[];
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      if (i.name.startsWith('docker') || i.name.startsWith('br-') || i.name.startsWith('veth')) continue;
      for (final a in i.addresses) {
        if (!a.isLoopback && !a.isLinkLocal) out.add(a.address);
      }
    }
    out.sort();
    return out;
  }
}

Future<({List<String> images, List<String> videos})> _scanMediaAway(String dir) => Isolate.run(() => scanMedia(dir));

/// Outside the class, so the isolate's closure doesn't take the sender (and its timers) with it.
Future<List<String>> _scanAudioAway(String dir) => Isolate.run(() => scanAudio(dir));

const _imageExts = {'.png', '.jpg', '.jpeg', '.webp', '.bmp', '.gif', '.tif', '.tiff'};
const _videoExts = {'.mp4', '.mkv', '.mov', '.webm', '.avi', '.m4v', '.ts', '.mts', '.m2ts', '.wmv', '.flv', '.mpg', '.mpeg'};

/// The pictures and the videos under [dir] as names relative to it (forward slashes), each sorted without regard to
/// case, from one walk of the folder: media.list_images and media.list_media.
({List<String> images, List<String> videos}) scanMedia(String dir) {
  final d = Directory(dir);
  final images = <String>[], videos = <String>[];
  if (!d.existsSync()) return (images: images, videos: videos);
  final base = d.path.endsWith(Platform.pathSeparator) ? d.path : '${d.path}${Platform.pathSeparator}';
  try {
    for (final e in d.listSync(recursive: true, followLinks: false)) {
      if (e is! File || !e.path.startsWith(base)) continue;
      final rel = e.path.substring(base.length);
      final name = rel.split(RegExp(r'[\\/]')).last;
      final dot = name.lastIndexOf('.');
      if (name.startsWith('.') || dot < 0) continue;
      final ext = name.substring(dot).toLowerCase();
      if (_imageExts.contains(ext)) {
        images.add(rel.replaceAll('\\', '/'));
      } else if (_videoExts.contains(ext)) {
        videos.add(rel.replaceAll('\\', '/'));
      }
    }
  } on FileSystemException catch (_) {}
  int byName(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
  images.sort(byName);
  videos.sort(byName);
  return (images: images, videos: videos);
}

/// The sender as the Guide API sees it.
class _ApiHost implements ApiHost {
  _ApiHost(this.s);
  final DartSender s;

  @override
  Map<String, dynamic> get state => s.state;
  @override
  bool get sessionOn => s._sessionToken != null;
  @override
  List<Map<String, dynamic>> get vessels => [
    for (final c in s._clients.values)
      if (c.role == 'vessel') {'id': c.id, 'name': c.name, 'toys': c.toys},
  ];
  @override
  Map<String, dynamic>? get onAir => s._onAirDesc;
  @override
  FutureOr<void> run(Map<String, dynamic> fields, CueOrigin origin) {
    s._runForApi(fields, origin);
  }
  @override
  void changed() => s._broadcast(s._summary(), roles: {'guide'});
  @override
  void cancelRamps(String label) => s._cancelRampsOf(label);
  @override
  void setState(String path, Object? value) {
    s._stopRamp(path);
    s._handleSet(path, value);
  }

  @override
  void sendToys(String vesselId, String b64) => s._cmdToys({'to': vesselId, 'v': b64});
  @override
  Map<String, dynamic> previewFacts() => s._previewFacts();
  @override
  Future<Uint8List?> previewJpeg(int maxBytes) => s._previewJpeg(maxBytes);
}


/// What the preview says it shows, as the Python sender's `X-HiveSight-Shows` has it: the picture on air and, while a
/// changeover to a newer one is going, that one too (`to`). [mixing] is whether the changeover to [now] is still going,
/// and [before] the picture it comes from.
({Map<String, dynamic>? onAir, Map<String, dynamic>? to}) previewShows(
    Map<String, dynamic>? now, Map<String, dynamic>? before, bool mixing) =>
    mixing && before != null ? (onAir: before, to: now) : (onAir: now, to: null);
