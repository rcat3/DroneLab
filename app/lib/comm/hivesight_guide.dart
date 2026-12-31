/// The Guide's side of HiveSight, on a computer: the sender
/// (tools/hivesight-sender, a Python/GStreamer program carried beside the
/// app as dronelab-unit is) started as a helper, and the Guide page's link
/// to it.
///
/// The sender listens for the Guide page on 127.0.0.1 only, with a token
/// written to its stdin, and for Vessels over TLS with this identity's
/// HiveSight certificate. The Guide page starts a session (a token and when
/// it ends), and invitations carry that token; ending the session drops
/// every Vessel. Its settings are one tree with dotted keys, the same as
/// the Vessel's Params.kt.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_profile.dart';
import 'comm_controller.dart';
import 'guide_presets.dart';
import 'guide_settings.dart';
import 'hivesight_api.dart';
import 'conversations.dart';
import 'hivesight_invite.dart';
import 'hivesight_recording_writer.dart';
import 'hivesight_toys.dart';
import 'hivesight_words.dart';
import 'identity.dart';
import 'media_tools.dart';
import 'monitor_out.dart';
import 'sender/camera.dart';
import 'sender/camera_controls.dart';
import 'sender/dart_sender.dart';
import 'sender/sender_settings.dart';
import 'sender/studio.dart';

/// How the sender's camera, microphone and media are set up: given to it
/// when it starts.
class SenderOptions {
  final String camera; // a V4L2 device; '' for the test pattern
  final String format; // mjpeg or yuyv
  final int width, height, fps;
  final String layout; // sbs or mono
  final String mic; // a PipeWire/PulseAudio source; '' for the default
  final bool audio; // the Guide's voice at all
  final String mediaDir; // '' for ~/Videos
  final String musicDir; // '' for ~/Music
  final bool program360; // a 360 session: one equirectangular picture, not two eyes side by side
  final String size360; // its size, WxH (2:1, multiples of 4): smaller where the computer can't keep up with the full one

  /// The sizes offered for a 360 session, the full one first.
  static const sizes360 = {'3840x1920': '3840×1920 (full)', '2880x1440': '2880×1440 (lighter)', '1920x960': '1920×960 (lightest)'};

  const SenderOptions({
    this.camera = '',
    this.format = 'mjpeg',
    this.width = 2560,
    this.height = 720,
    this.fps = 30,
    this.layout = 'sbs',
    this.mic = '',
    this.audio = true,
    this.mediaDir = '',
    this.musicDir = '',
    this.program360 = false,
    this.size360 = '3840x1920',
  });

  SenderOptions copyWith({
    String? camera,
    String? format,
    int? width,
    int? height,
    int? fps,
    String? layout,
    String? mic,
    bool? audio,
    String? mediaDir,
    String? musicDir,
    bool? program360,
    String? size360,
  }) => SenderOptions(
    camera: camera ?? this.camera,
    format: format ?? this.format,
    width: width ?? this.width,
    height: height ?? this.height,
    fps: fps ?? this.fps,
    layout: layout ?? this.layout,
    mic: mic ?? this.mic,
    audio: audio ?? this.audio,
    mediaDir: mediaDir ?? this.mediaDir,
    musicDir: musicDir ?? this.musicDir,
    program360: program360 ?? this.program360,
    size360: size360 ?? this.size360,
  );

  Map<String, Object> toJson() => {
    'camera': camera,
    'format': format,
    'width': width,
    'height': height,
    'fps': fps,
    'layout': layout,
    'mic': mic,
    'audio': audio,
    'mediaDir': mediaDir,
    'musicDir': musicDir,
    'program360': program360,
    'size360': size360,
  };

  static SenderOptions fromJson(Map<String, dynamic> j) => SenderOptions(
    camera: j['camera'] as String? ?? '',
    format: j['format'] as String? ?? 'mjpeg',
    width: (j['width'] as num?)?.toInt() ?? 2560,
    height: (j['height'] as num?)?.toInt() ?? 720,
    fps: (j['fps'] as num?)?.toInt() ?? 30,
    layout: j['layout'] as String? ?? 'sbs',
    mic: j['mic'] as String? ?? '',
    audio: j['audio'] as bool? ?? true,
    mediaDir: j['mediaDir'] as String? ?? '',
    musicDir: j['musicDir'] as String? ?? '',
    program360: j['program360'] as bool? ?? false,
    size360: sizes360.containsKey(j['size360']) ? j['size360'] as String : '3840x1920',
  );

  List<String> get args => [
    if (camera.isEmpty) '--test-pattern' else ...['--device', camera, '--format', format],
    '--width',
    '$width',
    '--height',
    '$height',
    '--fps',
    '$fps',
    '--layout',
    layout,
    if (!audio) '--no-audio' else if (mic.isNotEmpty) ...['--mic', mic],
    if (mediaDir.isNotEmpty) ...['--media-dir', mediaDir],
    if (musicDir.isNotEmpty) ...['--music-dir', musicDir],
    if (program360) ...['--program', '360', if (size360 != '3840x1920') ...['--program-size', size360]],
  ];
}

/// A camera, as the sender lists them.
class SenderCamera {
  final String path, name;
  final List<({String format, int width, int height, List<int> fps})> modes;
  const SenderCamera(this.path, this.name, this.modes);
}

/// One of a camera's own controls (exposure, brightness, power line frequency...).
class CameraControl {
  final int id;
  final String name;
  final String type; // int, bool, menu or button
  final int min, max, step, defaultValue, value;
  final List<({int value, String label})> menu;
  final bool readOnly;

  /// The camera has it switched off for now (manual exposure off while auto's on, say).
  final bool inactive;
  const CameraControl(this.id, this.name, this.type, this.min, this.max, this.step, this.defaultValue, this.value,
      this.menu, this.readOnly, this.inactive);

  factory CameraControl.fromJson(Map<String, dynamic> j) => CameraControl(
    (j['id'] as num).toInt(),
    j['name'] as String,
    j['type'] as String,
    (j['min'] as num).toInt(),
    (j['max'] as num).toInt(),
    (j['step'] as num).toInt(),
    (j['default'] as num).toInt(),
    ((j['value'] ?? j['default']) as num).toInt(),
    [
      for (final m in (j['menu'] as List<dynamic>? ?? const []))
        (value: (m['value'] as num).toInt(), label: m['label'] as String),
    ],
    j['readonly'] as bool? ?? false,
    j['inactive'] as bool? ?? false,
  );
}

/// A Vessel connected to the session.
class GuideVessel {
  final String id; // the sender's: their address and port
  final String name; // their phone's own name for itself
  final String addr;
  final Uint8List? key; // their identity, if they signed for it
  final bool verified; // signed for this session by that key
  final bool lightPulse; // they allow us the light pulse
  final Map<String, dynamic> stats;
  final VesselToysInfo? toys; // what their unit and permissions let us do with their toys, once they've said
  const GuideVessel(this.id, this.name, this.addr, this.key, this.verified, this.lightPulse, this.stats, {this.toys});

  /// Who they are, as known_people has them, if they're signed.
  String? get personId => key != null && verified ? 'k:${Identity.idOf(key!)}' : null;
}

class _Step {
  final Map<String, Object?> before;
  final Map<String, Object> after;
  DateTime at;
  _Step(this.before, this.after, this.at);
}

/// Something this computer needs for the sender, and the packages that provide it.
class SetupItem {
  final String label;

  /// What it's for.
  final String why;
  final List<String> packages;

  /// What the check saw, for the curious.
  final String detail;
  const SetupItem(this.label, this.why, this.packages, [this.detail = '']);
}

enum SenderState { stopped, starting, running, failed }

class HiveSightGuide extends ChangeNotifier implements GuideSettings {
  final CommController comm;
  HiveSightGuide._(this.comm);

  static HiveSightGuide? _one;
  static HiveSightGuide of(CommController comm) => _one ??= HiveSightGuide._(comm);

  /// The Vessels' TLS port: fixed, so invitations stay good when the sender
  /// restarts.
  static const vesselPort = 8443;

  /// The system's Python: the one with GStreamer's bindings, as distributions
  /// package them (a conda or venv python3 on the PATH usually hasn't).
  static const python = '/usr/bin/python3';

  /// Linux runs the Python sender (GStreamer pipelines); Windows runs the Dart one (comm/sender/), which
  /// doesn't make the picture yet. Elsewhere there's no Guide.
  static bool get supported => (Platform.isLinux && script != null) || usesDartSender;

  /// The sender is in this app (comm/sender/dart_sender.dart), not Python's: Windows, or Linux with
  /// DL_DART_SENDER=1 in the environment (to compare the two on one machine).
  static bool get usesDartSender => Platform.isWindows || Platform.environment['DL_DART_SENDER'] == '1';

  /// The microphone choice that means the display unit's (the sender's
  /// voice_input.UNIT_SOURCE).
  static const unitSource = '@unit';

  /// The voice effects for the sender: the app's own libdronelab_fx.
  static String? get fxLibrary {
    final f = File('${File(Platform.resolvedExecutable).parent.path}/lib/libdronelab_fx.so');
    return f.existsSync() ? f.path : null;
  }

  static String? get script {
    final f = File('${File(Platform.resolvedExecutable).parent.path}/hivesight-sender/hivesight_sender.py');
    return f.existsSync() ? f.path : null;
  }

  // ----- The sender -----

  SenderState state = SenderState.stopped;

  /// Why it isn't running, when it failed.
  String? problem;

  /// What this computer still needs to run it, as found by the last check (empty: nothing, or not
  /// checked yet).
  List<SetupItem> missing = const [];

  /// The packages to install for [missing] (the whole set when the check couldn't be made).
  List<String> get missingPackages => {for (final m in missing) ...m.packages}.toList();

  /// Whether the check has been made yet.
  bool setupChecked = false;

  /// Setting this computer up (installing what's missing) is under way, with its output so far.
  bool settingUp = false;
  final List<String> setupOutput = [];

  /// Its last lines of output, for when something's wrong.
  final List<String> output = [];

  SenderOptions options = const SenderOptions();
  List<SenderCamera> cameras = const [];
  List<({String name, String label})> mics = const [];

  Process? _process;
  DartSender? _dart;
  bool _stopping = false;
  int _guidePort = 0;

  /// Where Vessels can reach this computer: the sender's list at its start,
  /// then this computer's own, read again (see [refreshAddrs]).
  List<String> addrs = const [];
  final String _guideToken = _randomToken();

  SharedPreferences? _prefs;

  Future<void> _load() async {
    if (_prefs != null) return;
    _prefs = await SharedPreferences.getInstance();
    try {
      final j = _prefs!.getString('hiveSightSender');
      if (j != null) options = SenderOptions.fromJson(jsonDecode(j) as Map<String, dynamic>);
    } catch (_) {}
  }

  /// Use [o] from now on. A new camera, mode, microphone or media folder
  /// changes over while it runs, the Vessels staying connected, and with
  /// [useCamera] the camera's what they see; turning the voice on or off
  /// restarts it (a session carries on).
  Future<void> setOptions(SenderOptions o, {bool useCamera = false}) async {
    await _load();
    final old = options;
    options = o;
    await _prefs!.setString('hiveSightSender', jsonEncode(o.toJson()));
    notifyListeners();
    // (a change of the 360 picture's size starts the sender again too, like the switch: the picture is made at one size)
    final sameSize = !o.program360 || o.size360 == old.size360;
    if (state == SenderState.running && linked && o.audio == old.audio && o.program360 == old.program360 && sameSize) {
      _send({
        'type': 'capture',
        'device': o.camera,
        'format': o.format,
        'width': o.width,
        'height': o.height,
        'fps': o.fps,
        'layout': o.layout,
        'mic': o.mic,
        'media_dir': o.mediaDir,
        'music_dir': o.musicDir,
      });
      if (useCamera) this.useCamera();
    } else if (state == SenderState.running || state == SenderState.starting) {
      await restart();
    }
  }

  void _say(String line) {
    if (usesDartSender) debugPrint('sender: $line'); // the app's own log, for when the page can't be read
    output.add(line);
    if (output.length > 200) output.removeRange(0, output.length - 200);
  }

  /// What this computer lacks for the sender, in words a person can follow (check_setup.py, run
  /// with the system's Python). Only what's required is returned.
  Future<List<SetupItem>> checkMissing() async {
    final s = script;
    if (s == null) return const [];
    final check = '${File(s).parent.path}/check_setup.py';
    try {
      final r = await Process.run(python, [check]);
      if (r.exitCode != 0) throw const ProcessException(python, []);
      final j = jsonDecode((r.stdout as String).trim().split('\n').last) as Map<String, dynamic>;
      return [
        for (final c in j['checks'] as List<dynamic>)
          if (c['ok'] != true && c['required'] == true)
            SetupItem(c['label'] as String, c['why'] as String, [
              for (final p in c['packages'] as List<dynamic>) p as String,
            ], c['detail'] as String? ?? ''),
      ];
    } on ProcessException {
      // No Python 3 at its usual place, or the check itself failed
      return const [
        SetupItem('Python 3', 'running the sender', [
          'python3',
          'python3-gi',
        ], "/usr/bin/python3 isn't there or won't run"),
      ];
    } on FormatException {
      return const [
        SetupItem('Python 3', 'running the sender', ['python3'], "the setup check didn't answer"),
      ];
    }
  }

  /// Check again what's missing, for the Guide page to say so before anyone presses Start.
  Future<void> refreshSetup() async {
    if (!supported || state == SenderState.running || state == SenderState.starting || settingUp) return;
    missing = await checkMissing();
    setupChecked = true;
    if (missing.isEmpty && state == SenderState.failed && _failedForSetup) {
      state = SenderState.stopped;
      problem = null;
    }
    notifyListeners();
  }

  bool _failedForSetup = false;

  /// The commands that install what's missing, written out in full for someone to read, copy and run
  /// themselves (what the installer script runs, for just the missing packages).
  String get installCommands => 'sudo apt-get update\nsudo apt-get install -y ${missingPackages.join(' ')}';

  /// The command that installs everything, for a terminal.
  String get installCommand {
    final s = script;
    return s == null ? '' : 'sudo sh ${File(s).parent.path}/install-dependencies.sh';
  }

  /// Install what's missing: the system asks for the administrator's password in its own box
  /// (pkexec), then the sender starts if the Guide page is waiting for it. Why not, or null.
  Future<String?> setUpThisComputer() async {
    final s = script;
    if (s == null || settingUp) return null;
    final installer = '${File(s).parent.path}/install-dependencies.sh';
    settingUp = true;
    setupOutput.clear();
    notifyListeners();
    String? why;
    try {
      final p = await Process.start('pkexec', ['/bin/sh', installer]);
      void take(List<int> b) {
        for (final l in utf8.decode(b, allowMalformed: true).split(RegExp(r'[\r\n]+'))) {
          if (l.trim().isEmpty) continue;
          setupOutput.add(l);
          if (setupOutput.length > 300) setupOutput.removeRange(0, setupOutput.length - 300);
        }
        notifyListeners();
      }

      p.stdout.listen(take);
      p.stderr.listen(take);
      final code = await p.exitCode;
      if (code == 126 || code == 127 && setupOutput.isEmpty) {
        why = 'The password was not given, so nothing was installed.';
      } else if (code != 0) {
        why =
            "The installation didn't finish (exit code $code). Its last lines are below; "
            'you can also run it yourself: $installCommand';
      }
    } on ProcessException {
      why =
          "This computer can't ask for the password itself. Run this in a terminal, then press Check again: "
          '$installCommand';
    }
    settingUp = false;
    state = SenderState.stopped;
    problem = null;
    missing = await checkMissing();
    setupChecked = true;
    if (why == null && missing.isNotEmpty) {
      why =
          'It installed, but ${missing.map((m) => m.label).join(', ')} still ${missing.length == 1 ? "isn't" : "aren't"} found.';
    }
    notifyListeners();
    if (why == null) start();
    return why;
  }

  /// The cameras and microphones, as the sender finds them.
  Future<void> listDevices() async {
    if (usesDartSender) return _listDartDevices();
    final s = script;
    if (s == null) return;
    try {
      final r = await Process.run(python, [s, '--list-devices-json']);
      if (r.exitCode != 0) return;
      final j = jsonDecode((r.stdout as String).trim().split('\n').last) as Map<String, dynamic>;
      cameras = [
        for (final c in j['cameras'] as List<dynamic>)
          SenderCamera(c['path'] as String, c['name'] as String, [
            for (final m in c['modes'] as List<dynamic>)
              (
                format: m['format'] as String,
                width: (m['width'] as num).toInt(),
                height: (m['height'] as num).toInt(),
                fps: [for (final f in m['fps'] as List<dynamic>) (f as num).toInt()],
              ),
          ]),
      ];
      mics = [for (final m in j['mics'] as List<dynamic>) (name: m['name'] as String, label: m['label'] as String)];
      notifyListeners();
    } catch (_) {}
  }

  /// The controls of the camera at [path], as it has them now; null if they can't be read.
  Future<List<CameraControl>?> cameraControls(String path) =>
      usesDartSender ? _dshowControls(_dshow.list(path)) : _cameraControls(['--camera-controls', path]);

  /// Set one control, and read them all back (setting one can change others: auto exposure, say).
  Future<List<CameraControl>?> setCameraControl(String path, int id, int value) =>
      usesDartSender ? _dshowControls(_dshow.set(path, id, value)) : _cameraControls(['--camera-set', path, '$id', '$value']);

  /// Every control of the camera at [path] to its default (Windows: in one call, auto switches last).
  Future<List<CameraControl>?> resetCameraControls(String path) async {
    if (usesDartSender) return _dshowControls(_dshow.reset(path));
    final now = await cameraControls(path);
    if (now == null) return null;
    List<CameraControl>? last = now;
    for (final c in now) {
      if (!c.readOnly && c.type != 'button' && c.value != c.defaultValue) {
        last = await setCameraControl(path, c.id, c.defaultValue) ?? last;
      }
    }
    return cameraControls(path);
  }

  /// Windows: the camera's own controls through DirectShow (camera_controls.dart).
  late final DirectShowControls _dshow = DirectShowControls(log: _say);

  Future<List<CameraControl>?> _dshowControls(Future<List<Map<String, dynamic>>?> asked) async {
    final j = await asked;
    return j == null ? null : [for (final c in j) CameraControl.fromJson(c)];
  }

  Future<List<CameraControl>?> _cameraControls(List<String> args) async {
    final s = script;
    if (s == null) return null;
    try {
      final r = await Process.run(python, [s, ...args]);
      if (r.exitCode != 0) return null;
      final j = jsonDecode((r.stdout as String).trim().split('\n').last) as List<dynamic>;
      return [for (final c in j) CameraControl.fromJson(c as Map<String, dynamic>)];
    } catch (_) {
      return null;
    }
  }

  Future<void> start() async {
    if (state == SenderState.running || state == SenderState.starting) return;
    if (usesDartSender) return _startDart();
    final s = script, me = comm.identity;
    if (s == null || me == null) {
      _fail(s == null ? "The HiveSight sender isn't in this build of the app" : 'This computer has no identity yet');
      return;
    }
    await _load();
    state = SenderState.starting;
    problem = null;
    output.clear();
    notifyListeners();
    missing = await checkMissing();
    setupChecked = true;
    if (missing.isNotEmpty) {
      _failedForSetup = true;
      _fail('This computer needs a few more things before HiveSight can start.');
      return;
    }
    _failedForSetup = false;
    final dir = Directory('${(await AppProfile.files()).path}/hivesight');
    await dir.create(recursive: true);
    final cert = me.hiveSightCertificate;
    final certFile = File('${dir.path}/guide-cert.pem'), keyFile = File('${dir.path}/guide-key.pem');
    await certFile.writeAsBytes(cert.certificatePem);
    await keyFile.writeAsBytes(cert.privateKeyPem);
    if (!Platform.isWindows) await Process.run('chmod', ['600', keyFile.path]);
    _stopping = false;
    try {
      final p = await Process.start(python, [
        '-u',
        s,
        '--cert',
        certFile.path,
        '--key',
        keyFile.path,
        '--vessel-port',
        '$vesselPort',
        '--scenes',
        '${dir.path}/scenes.json',
        '--api-tokens',
        '${dir.path}/api-tokens.json',
        if (fxLibrary != null) ...['--fx-lib', fxLibrary!],
        ...options.args,
      ]);
      _process = p;
      // The session too, if one's on: its Vessels come straight back
      final ss = session;
      p.stdin.writeln(
        jsonEncode({
          'guide_token': _guideToken,
          if (ss != null) 'session': {'token': ss.token, 'expires': ss.expires.millisecondsSinceEpoch / 1000},
        }),
      );
      await p.stdin.flush();
      p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (line.startsWith('HIVESIGHT ')) {
          try {
            final j = jsonDecode(line.substring(10)) as Map<String, dynamic>;
            _guidePort = (j['guide_port'] as num).toInt();
            addrs = [for (final a in j['addrs'] as List<dynamic>) a as String];
            state = SenderState.running;
            notifyListeners();
            _connect();
            _unitTimer?.cancel();
            _unitTimer = Timer.periodic(const Duration(seconds: 1), (_) => _reconcileUnit());
            _addrTimer?.cancel();
            _addrTimer = Timer.periodic(const Duration(seconds: 5), (_) => refreshAddrs());
          } catch (_) {}
        } else {
          _say(line);
        }
      });
      p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(_say);
      unawaited(
        p.exitCode.then((code) async {
          if (_process != p) return;
          _process = null;
          _closeLink();
          if (_stopping) {
            state = SenderState.stopped;
            notifyListeners();
          } else {
            // Stopped by itself: a missing piece is the usual reason, and worth a plain answer
            final lacks = await checkMissing();
            if (lacks.isNotEmpty) {
              missing = lacks;
              _failedForSetup = true;
              _fail('This computer needs a few more things before HiveSight can start.');
              return;
            }
            final last = output.lastWhere((l) => l.trim().isNotEmpty, orElse: () => 'it stopped ($code)');
            _fail('The sender stopped: ${last.replaceFirst(RegExp(r'^\d\d:\d\d:\d\d \w+\s+'), '')}');
          }
        }),
      );
    } on ProcessException catch (e) {
      _fail("Couldn't start the sender: ${e.message}");
    }
  }

  void _fail(String why) {
    state = SenderState.failed;
    problem = why;
    notifyListeners();
  }

  /// Stop it, and end the session unless [keepSession] (a restart: its
  /// Vessels come back on their own, with the same invitation).
  Future<void> stop({bool keepSession = false}) async {
    final d = _dart;
    if (d != null) return _stopDart(d, keepSession);
    final p = _process;
    if (p == null) {
      state = SenderState.stopped;
      notifyListeners();
      return;
    }
    _stopping = true;
    _unitTimer?.cancel();
    _unitTimer = null;
    _addrTimer?.cancel();
    _addrTimer = null;
    await comm.stopUnitVoice();
    await comm.hush('guide', false);
    if (!keepSession) await endSession();
    _closeLink();
    await p.stdin.close(); // the sender stops when its stdin closes
    final done = await p.exitCode.timeout(
      const Duration(seconds: 4),
      onTimeout: () {
        p.kill();
        return -1;
      },
    );
    if (done == -1) await p.exitCode;
  }


  // ----- The Dart sender (Windows) -----

  /// The microphones as the `record` package finds them, and the cameras as the platform's capture adapter does.
  Future<void> _listDartDevices() async {
    final rec = AudioRecorder();
    try {
      mics = [for (final d in await rec.listInputDevices()) (name: d.id, label: d.label)];
    } catch (_) {
      mics = const [];
    } finally {
      await rec.dispose();
    }
    final cap = CaptureAdapter.forThisPlatform();
    cameras = cap == null
        ? const []
        : [
            for (final c in await cap.list(mediaTool('ffmpeg')))
              SenderCamera(c.id, c.name, [for (final m in c.modes) (format: m.format, width: m.width, height: m.height, fps: m.fps)]),
          ];
    notifyListeners();
  }

  Future<void> _startDart() async {
    final me = comm.identity;
    if (me == null) {
      _fail('This computer has no identity yet');
      return;
    }
    await _load();
    state = SenderState.starting;
    problem = null;
    output.clear();
    missing = const [];
    setupChecked = true;
    notifyListeners();
    final dir = Directory('${(await AppProfile.files()).path}/hivesight');
    await dir.create(recursive: true);
    final cert = me.hiveSightCertificate;
    _stopping = false;
    try {
      final d = DartSender(
        certPem: cert.certificatePem,
        keyPem: cert.privateKeyPem,
        guideToken: _guideToken,
        defaults: await SenderDefaults.load(),
        makeStudio: Studio.open,
        vesselPort: vesselPort,
        config: SenderConfig(
            audio: options.audio,
            mic: options.mic,
            mediaDir: options.mediaDir.isEmpty ? null : options.mediaDir,
            musicDir: options.musicDir.isEmpty ? null : options.musicDir,
            calibrationDir: Platform.environment['HIVESIGHT_CAMERA_CALIBRATION'] ?? '${dir.path}/camera-calibration',
            program360: options.program360,
            size360: options.size360,
            camera: CameraSetup(
                device: options.camera,
                format: options.format,
                width: options.width,
                height: options.height,
                fps: options.fps,
                layout: options.layout),
            builtinDir: '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}builtin'),
        scenesPath: '${dir.path}/scenes.json',
        apiTokensPath: '${dir.path}/api-tokens.json',
        log: _say,
      );
      final ss = session;
      await d.start(session: ss == null ? null : (token: ss.token, expires: ss.expires));
      _dart = d;
      _guidePort = d.guidePort;
      addrs = await DartSender.localAddresses();
      state = SenderState.running;
      notifyListeners();
      _connect();
      _unitTimer?.cancel();
      _unitTimer = Timer.periodic(const Duration(seconds: 1), (_) => _reconcileUnit());
      _addrTimer?.cancel();
      _addrTimer = Timer.periodic(const Duration(seconds: 5), (_) => refreshAddrs());
    } on SocketException catch (e) {
      _fail(
        "Couldn't listen for Vessels on port $vesselPort (is another copy of the Guide running?): "
        '${e.osError?.message ?? e.message}',
      );
    } catch (e) {
      _fail("Couldn't start the sender: $e");
    }
  }

  Future<void> _stopDart(DartSender d, bool keepSession) async {
    _stopping = true;
    _unitTimer?.cancel();
    _unitTimer = null;
    _addrTimer?.cancel();
    _addrTimer = null;
    await comm.stopUnitVoice();
    await comm.hush('guide', false);
    if (!keepSession) await endSession();
    _closeLink();
    await d.stop();
    _dart = null;
    state = SenderState.stopped;
    notifyListeners();
  }

  Future<void> restart() async {
    await stop(keepSession: true);
    await start();
  }

  // ----- The link to it -----

  WebSocket? _ws;
  @override
  bool get linked => _ws != null;
  Timer? _retry;

  Future<void> _connect() async {
    _retry?.cancel();
    if (state != SenderState.running) return;
    try {
      final ws = await WebSocket.connect('ws://127.0.0.1:$_guidePort/ws');
      _ws = ws;
      ws.add(jsonEncode({'type': 'hello', 'role': 'guide', 'token': _guideToken}));
      ws.listen(_onMessage, onDone: _onLinkDone, onError: (_) => _onLinkDone());
      final s = session;
      if (s != null) _send({'type': 'session', 'token': s.token, 'expires': s.expires.millisecondsSinceEpoch / 1000});
      notifyListeners();
    } catch (_) {
      _retry = Timer(const Duration(seconds: 1), _connect);
    }
  }

  void _onLinkDone() {
    _ws = null;
    words.stopTiming();
    notifyListeners();
    if (state == SenderState.running && !_stopping) _retry = Timer(const Duration(seconds: 1), _connect);
  }

  final _monitor = MonitorOut();

  void _closeLink() {
    _monitor.stop();
    _retry?.cancel();
    _ws?.close();
    _ws = null;
  }

  void _send(Map<String, Object?> m) => _ws?.add(jsonEncode(m));

  // ----- The display unit's microphone as the voice -----

  /// The Guide's voice is the display unit's microphone (Sender panel).
  bool get usesUnit => options.audio && options.mic == unitSource;

  /// Why the unit's microphone isn't coming, while it's the voice, or null.
  String? unitProblem;

  /// From the sender: the unit's voice is arriving.
  bool unitReceiving = false;

  Timer? _unitTimer;
  Timer? _addrTimer;
  DateTime _unitAsked = DateTime.fromMillisecondsSinceEpoch(0);

  /// HiveMind voice is held while a session's on (CommController.hush):
  /// nothing of HiveMind's plays or goes out, so it doesn't distract the
  /// Guide or reach a Vessel; the server stays up for sessions that ride it.
  /// And the unit's microphone, while it's the voice and a session is on
  /// (the sender only sends the voice then): started, asked again if the
  /// unit isn't recording (it reconnected), or stopped.
  Future<void> _reconcileUnit() async {
    final inSession = state == SenderState.running && session != null;
    await comm.hush('guide', inSession);
    final want = usesUnit && inSession;
    if (!want) {
      unitProblem = null;
      if (comm.unitVoiceOn) await comm.stopUnitVoice();
      return;
    }
    final before = unitProblem;
    unitProblem = comm.unitVoiceProblem;
    final streaming = comm.unitVoiceOn && (comm.board.status?.recording ?? false);
    if (unitProblem == null && !streaming && DateTime.now().difference(_unitAsked) > const Duration(seconds: 3)) {
      _unitAsked = DateTime.now();
      unitProblem = await comm.startUnitVoice(_sendUnitPcm);
    }
    if (unitProblem != before) notifyListeners();
  }

  void _sendUnitPcm(Int16List pcm) {
    final ws = _ws;
    if (ws == null) return;
    final out = Uint8List(1 + pcm.lengthInBytes);
    out[0] = 0x01; // the sender's MSG_UNIT_VOICE: 16-bit little-endian PCM, 48 kHz
    out.setRange(1, out.length, pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes));
    ws.add(out);
  }

  // ----- What it says -----

  /// The settings, by dotted key ("spiral.speed").
  final Map<String, Object?> values = {};

  /// Every setting's default, as the sender says.
  final Map<String, Object?> defaults = {};

  /// The Guide's own presets for the panels, kept on this computer.
  final GuidePresets presetStore = GuidePresets();
  List<GuideVessel> vessels = const [];

  /// Script access (the Guide API): the switch, tokens, clients, any that dropped.
  ScriptsState scripts = const ScriptsState();

  /// A token just made: shown once, then cleared with [dismissNewToken].
  NewScriptToken? newToken;
  List<String> scenes = const [], presets = const [];
  double micDb = -100, outDb = -100;
  bool gateOpen = false;

  /// Why the sender has no voice (its effects library missing), or ''.
  String voiceProblem = '';
  String mediaDir = '';
  List<String> mediaFiles = const [];
  double mediaPosition = 0, mediaDuration = 0;
  bool mediaHasAudio = false;
  List<String> mediaImages = const [];

  /// The switcher's queue, and what's picked to go on next (a map: kind, file or rgb).
  List<Map<String, dynamic>> queue = const [];
  Map<String, dynamic>? cueSpec;
  bool _cueLocal = false; // the pick just made, until the sender says it has it
  bool transitioning = false;
  String transitionPhase = '';

  /// The source being changed to (kind, file...), while a changeover or the wait for it goes on.
  Map<String, dynamic>? transitionTo;

  /// The ways to change over, as the sender has them (so a new one it learns shows up here), and
  /// where each video that went off air was left.
  List<({String id, String label, bool instant})> effects = const [
    (id: 'fade', label: 'Fade', instant: false),
    (id: 'dissolve', label: 'Dissolve', instant: false),
    (id: 'cut', label: 'Cut', instant: true),
  ];
  Map<String, double> resume = const {};

  /// The sender's built-in sources (the test pattern, the logos), how long the cued video is, and the
  /// files the Guide picked from outside the folders (shown above the folder's own).
  List<({String id, String label})> builtins = const [];
  double cueDuration = 0;
  final Map<String, List<String>> chosen = {'file': [], 'image': [], 'music': []};

  /// The music: the folder and its files, the queue, what's playing, the level going out.
  String musicDir = '';
  List<String> musicFiles = const [];
  List<String> musicQueue = const [];
  Map<String, dynamic>? musicNow;
  double musicLevelDb = -100;

  /// The latest preview frame from the watched Vessel (both eyes, flat), JPEG.
  Uint8List? preview;

  /// The Vessel whose picture and sound the preview has ([watch] picks another).
  String? watching;

  /// What's cued to go on next, as the sender sees it (both eyes, small), JPEG.
  Uint8List? nextPreview;

  /// Something the sender said for the Guide to see.
  final notices = StreamController<String>.broadcast();

  /// A 2:1 video was picked in an ordinary session: the file's name, so the page can offer a 360° session.
  final offer360 = StreamController<String>.broadcast();

  /// Who comes and goes: "Pup joined", "Pup left", for a brief note that doesn't get in the way.
  final presence = StreamController<String>.broadcast();
  bool _clientsSeen = false;
  final Set<String> _saidLeft = {};

  /// The sender is recording what's done (Record in the top bar), and for how long.
  bool recording = false;
  double recordElapsed = 0;

  /// A timeline just recorded, waiting to be named and kept (null once it is).
  ({
    String timeline,
    bool scripted,
    Map<String, Map<String, dynamic>> media,
    String? trimmedTimeline,
    Map<String, Map<String, dynamic>>? trimmedMedia,
  })?
  recorded;

  /// While the sender gets a stopped recording ready (checking and cutting its videos): what it's doing,
  /// and how far along, 0 to 1 (null: no way to say).
  ({String text, double? fraction})? preparing;

  void startRecording() => command('record_start');
  void stopRecording() => command('record_stop');

  Completer<String?>? _saving;

  /// Has the sender write [path] from what was just recorded and the signed manifest, which
  /// it can take a while for a long video. Null when it's done, or why not.
  Future<String?> saveRecorded(String path, SignedRecording r, {bool trim = false}) {
    _saving = Completer<String?>();
    command('record_save', {
      'path': path,
      'manifest': base64Encode(r.manifest),
      'sig': r.sig,
      'timeline': r.timeline,
      if (trim) 'trim': true,
    });
    return _saving!.future.timeout(const Duration(minutes: 30), onTimeout: () => 'The sender never said it was saved');
  }

  final Map<String, bool> _verified = {};

  void _onMessage(dynamic data) {
    if (data is List<int>) {
      if (data.isNotEmpty && data[0] == 0x01) {
        preview = Uint8List.fromList(data.sublist(1));
        notifyListeners();
      } else if (data.isNotEmpty && data[0] == 0x02) {
        // What's cued, small; nothing after the byte: nothing cued
        nextPreview = data.length > 1 ? Uint8List.fromList(data.sublist(1)) : null;
        notifyListeners();
      } else if (data.isNotEmpty && data[0] == 0x03) {
        // The Vessel's sound, while "Listen" is on
        if (flag('preview.audio')) {
          _monitor.feed(Uint8List.fromList(data.sublist(1)));
        } else {
          _monitor.stop();
        }
      }
      return;
    }
    Map<String, dynamic> m;
    try {
      m = jsonDecode(data as String) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    switch (m['type']) {
      case 'state':
        values.clear();
        (m['state'] as Map<String, dynamic>).forEach((section, v) {
          if (v is Map<String, dynamic>) v.forEach((k, x) => values['$section.$k'] = x);
        });
        notifyListeners();
      case 'set':
        values[m['path'] as String] = m['value'];
        notifyListeners();
      case 'preset_values':
        // Every setting's default, for the reset buttons
        defaults.clear();
        (m['defaults'] as Map<String, dynamic>? ?? const {}).forEach((section, v) {
          if (v is Map<String, dynamic>) v.forEach((k, x) => defaults['$section.$k'] = x);
        });
        // What each built-in voice preset comes to, to compare the voice with
        presetStore.setBuiltInVoice({
          for (final e in (m['presets'] as Map<String, dynamic>).entries)
            e.key: {for (final v in (e.value as Map<String, dynamic>).entries) 'voice.${v.key}': v.value as Object},
        });
      case 'notice':
        notices.add(m['text'] as String? ?? '');
      case 'offer_360':
        offer360.add(m['file'] as String? ?? '');
      case 'recording_prep':
        final of = (m['of'] as num?)?.toDouble() ?? 0;
        preparing = (
          text: '${m['text']}',
          fraction: of > 0 ? ((m['done'] as num).toDouble() / of).clamp(0.0, 1.0) : null,
        );
        notifyListeners();
      case 'recorded':
        // The sender has stopped recording: the page names it and keeps it
        preparing = null;
        recorded = (
          timeline: jsonEncode(m['timeline']),
          scripted: m['scripted'] == true,
          media: {
            for (final e in (m['media'] as Map<String, dynamic>? ?? const {}).entries)
              e.key: Map<String, dynamic>.from(e.value as Map),
          },
          // the same with each video cut down to the part used, when that saves anything
          trimmedTimeline: m['trimmed'] == null ? null : jsonEncode((m['trimmed'] as Map)['timeline']),
          trimmedMedia: m['trimmed'] == null
              ? null
              : {
                  for (final e in ((m['trimmed'] as Map)['media'] as Map).entries)
                    '${e.key}': Map<String, dynamic>.from(e.value as Map),
                },
        );
        notifyListeners();
      case 'record_saved':
        final why = (m['error'] as String?) ?? '';
        preparing = null; // the writing's progress is over
        notifyListeners();
        _saving?.complete(why.isEmpty ? null : why);
        _saving = null;
      case 'api_token':
        newToken = NewScriptToken(m['name'] as String? ?? '', m['token'] as String? ?? '');
        notifyListeners();
      case 'vessel_left':
        // They used the exit gesture in the headset
        final who = vessels.where((v) => v.id == m['id']);
        _saidLeft.add('${m['id']}');
        presence.add('${who.isEmpty ? 'A Vessel' : nameOf(who.first)} left the session');
      case 'clients':
        _onClients(m);
    }
  }

  void _onClients(Map<String, dynamic> m) {
    final s = _session;
    final before = vessels;
    if (m['watching'] != watching) {
      watching = m['watching'] as String?;
      preview = null; // the last one's picture isn't this one's
    }
    vessels = [
      for (final c in m['clients'] as List<dynamic>)
        if ((c as Map<String, dynamic>)['role'] == 'vessel') _vessel(c, s),
    ];
    // Those who came or went since the last list; the first one's only what was already here
    if (_clientsSeen) {
      final was = {for (final v in before) v.id};
      final now = {for (final v in vessels) v.id};
      for (final v in vessels) {
        if (!was.contains(v.id)) presence.add('${nameOf(v)} joined');
      }
      for (final v in before) {
        if (!now.contains(v.id) && !_saidLeft.remove(v.id)) presence.add('${nameOf(v)} left');
      }
    }
    _clientsSeen = true;
    toys.vesselChanged();
    final api = m['api'];
    if (api is Map<String, dynamic>) scripts = ScriptsState.fromJson(api);
    scenes = [for (final x in m['scenes'] as List<dynamic>? ?? const []) x as String];
    presets = [for (final x in m['presets'] as List<dynamic>? ?? const []) x as String];
    micDb = (m['mic_db'] as num?)?.toDouble() ?? -100;
    outDb = (m['out_db'] as num?)?.toDouble() ?? -100;
    gateOpen = m['gate_open'] == true;
    voiceProblem = m['voice_problem'] as String? ?? '';
    unitReceiving = (m['unit_voice'] as Map<String, dynamic>?)?['receiving'] == true;
    final media = m['media'] as Map<String, dynamic>? ?? const {};
    mediaDir = media['dir'] as String? ?? '';
    mediaFiles = [for (final f in media['files'] as List<dynamic>? ?? const []) f as String];
    mediaPosition = (media['position'] as num?)?.toDouble() ?? 0;
    mediaDuration = (media['duration'] as num?)?.toDouble() ?? 0;
    mediaHasAudio = media['has_audio'] == true;
    mediaImages = [for (final f in media['images'] as List<dynamic>? ?? const []) f as String];
    final sw = m['switch'] as Map<String, dynamic>? ?? const {};
    queue = [for (final q in sw['queue'] as List<dynamic>? ?? const []) Map<String, dynamic>.from(q as Map)];
    final cueNow = sw['cue'];
    if (!_cueLocal) cueSpec = cueNow is Map ? Map<String, dynamic>.from(cueNow) : null;
    effects = [
      for (final e in sw['effects'] as List<dynamic>? ?? const [])
        (id: (e as Map)['id'] as String, label: e['label'] as String, instant: e['instant'] == true),
    ];
    resume = {
      for (final e in (sw['resume'] as Map<String, dynamic>? ?? const {}).entries) e.key: (e.value as num).toDouble(),
    };
    builtins = [
      for (final b in sw['builtins'] as List<dynamic>? ?? const [])
        (id: (b as Map)['id'] as String, label: b['label'] as String),
    ];
    cueDuration = (sw['cue_duration'] as num?)?.toDouble() ?? 0;
    final tr = sw['transition'] as Map<String, dynamic>?;
    transitioning = tr != null;
    transitionPhase = tr?['phase'] as String? ?? '';
    transitionTo = tr?['to'] is Map ? Map<String, dynamic>.from(tr!['to'] as Map) : null;
    final mu = m['music'] as Map<String, dynamic>? ?? const {};
    musicDir = mu['dir'] as String? ?? '';
    musicFiles = [for (final f in mu['files'] as List<dynamic>? ?? const []) f as String];
    musicQueue = [for (final f in mu['queue'] as List<dynamic>? ?? const []) f as String];
    musicNow = mu['current'] is Map ? Map<String, dynamic>.from(mu['current'] as Map) : null;
    musicLevelDb = (mu['level_db'] as num?)?.toDouble() ?? -100;
    final rec = m['recording'] as Map<String, dynamic>? ?? const {};
    recording = rec['on'] == true;
    recordElapsed = (rec['elapsed'] as num?)?.toDouble() ?? 0;
    // The sender's ended it (its time's up)
    final on = (m['session'] as Map<String, dynamic>?)?['on'] == true;
    if (!on && s != null && s.expires.isBefore(DateTime.now())) _session = null;
    notifyListeners();
  }

  GuideVessel _vessel(Map<String, dynamic> c, ({String token, DateTime expires})? s) {
    final keyHex = c['key'] as String? ?? '', sigHex = c['sig'] as String? ?? '';
    final key = _unhex(keyHex), sig = _unhex(sigHex);
    final me = comm.identity;
    var ok = false;
    if (key != null && sig != null && s != null && me != null) {
      final k = '$keyHex/$sigHex/${s.token}';
      final known = _verified[k];
      if (known == null) {
        _verified[k] = false;
        Identity.verify(key, HiveSightInvite.joinMessage(s.token, me.hiveSightCertificate.fingerprint), sig).then((v) {
          _verified[k] = v;
          notifyListeners();
        });
      } else {
        ok = known;
      }
    }
    final allow = c['allow'] as Map<String, dynamic>? ?? const {};
    return GuideVessel(
      c['id'] as String,
      c['name'] as String? ?? '',
      c['addr'] as String? ?? '',
      key,
      ok,
      allow['light_pulse'] == true,
      c['stats'] as Map<String, dynamic>? ?? const {},
      toys: VesselToysInfo.of(c['toys']),
    );
  }

  /// A Vessel's name: theirs as known here, if they signed, or their phone's.
  String nameOf(GuideVessel v) {
    final id = v.personId;
    final p = id == null ? null : comm.people[id];
    if (p != null && p.name.isNotEmpty) return p.name;
    // Not someone we know (one who joined by a code, say): their phone's name
    // for itself, with their key's short id, which is what tells them apart
    final short = v.key != null && v.verified ? '⬡ ${Identity.idOf(v.key!).substring(0, 8)}' : '';
    final own = v.name.isEmpty ? (short.isEmpty ? v.addr : '') : v.name;
    return [own, short].where((x) => x.isNotEmpty).join(' ');
  }

  // ----- Changing things -----

  final Map<String, Object> _pending = {};
  final Map<String, Timer> _throttle = {};

  /// Set [path] to [value]: shown at once, and sent, a slider's at most
  /// every 50 ms with its last value sent last. A change made by hand, so
  /// it can be undone.
  @override
  void set(String path, Object value) {
    _record({path: values[path]}, {path: value});
    setQuiet(path, value);
  }

  /// [set], but not a step to undo: what the Guide page does by itself
  /// (the fades of a transition, BLACKOUT, the mic's mute).
  void setQuiet(String path, Object value) {
    values[path] = value;
    notifyListeners();
    if (_throttle.containsKey(path)) {
      _pending[path] = value;
      return;
    }
    _send({'type': 'set', 'path': path, 'value': value});
    _throttle[path] = Timer(const Duration(milliseconds: 50), () {
      _throttle.remove(path);
      final v = _pending.remove(path);
      if (v != null) setQuiet(path, v);
    });
  }

  /// Set [values] at once: all shown, and sent as one change (the sender
  /// applies the voice and sends the state once).
  @override
  void setMany(Map<String, Object> values) {
    _record({for (final p in values.keys) p: this.values[p]}, values);
    _sendMany(values);
  }

  void _sendMany(Map<String, Object> values) {
    for (final e in values.entries) {
      this.values[e.key] = e.value;
      _pending.remove(e.key);
    }
    notifyListeners();
    _send({'type': 'set_many', 'values': values});
  }

  // ----- Undo and redo -----

  final List<_Step> _undo = [], _redo = [];
  static const _maxSteps = 200;

  /// What changes by itself or isn't a setting to go back on.
  static bool _notHistory(String path) =>
      path.startsWith('media.') || path.startsWith('preview.') || path == 'voice.mute' || path.startsWith('live.');

  void _record(Map<String, Object?> before, Map<String, Object> after) {
    final b = <String, Object?>{}, a = <String, Object>{};
    for (final p in after.keys) {
      if (_notHistory(p) || before[p] == null || before[p] == after[p]) continue;
      b[p] = before[p];
      a[p] = after[p]!;
    }
    if (a.isEmpty) return;
    final now = DateTime.now();
    final last = _undo.isEmpty ? null : _undo.last;
    // A slider moving is one step: the same single setting again soon after
    if (last != null &&
        a.length == 1 &&
        last.after.length == 1 &&
        last.after.containsKey(a.keys.first) &&
        now.difference(last.at) < const Duration(milliseconds: 700)) {
      last.after[a.keys.first] = a.values.first;
      last.at = now;
      _redo.clear();
      notifyListeners();
      return;
    }
    _undo.add(_Step(b, a, now));
    if (_undo.length > _maxSteps) _undo.removeAt(0);
    _redo.clear();
    notifyListeners();
  }

  @override
  bool get canUndo => _undo.isNotEmpty;
  @override
  bool get canRedo => _redo.isNotEmpty;

  @override
  void undo() {
    if (_undo.isEmpty) return;
    final s = _undo.removeLast();
    _redo.add(s);
    _sendMany({for (final e in s.before.entries) e.key: e.value!});
  }

  @override
  void redo() {
    if (_redo.isEmpty) return;
    final s = _redo.removeLast();
    _undo.add(s..at = DateTime.fromMillisecondsSinceEpoch(0));
    _sendMany(Map.of(s.after));
  }

  @override
  Object? value(String path) => values[path];
  @override
  Iterable<String> get paths => values.keys;
  @override
  num number(String path, [num or = 0]) => values[path] is num ? values[path] as num : or;
  @override
  bool flag(String path) => values[path] == true;
  @override
  String text(String path) => values[path]?.toString() ?? '';

  /// BLACKOUT: the view faded to black and the light pulse stopped, or back.
  bool get blackedOut => number('fx.fade', 1) < 0.5;
  void blackout() {
    if (blackedOut) {
      setQuiet('fx.fade', 1.0);
    } else {
      setQuiet('fx.fade', 0.0);
      setQuiet('photic.on', false);
    }
  }

  /// Words: phrase lists, and their cues timed from here.
  late final GuideWords words = GuideWords(command, () => linked);

  /// Toys: the Vibe commands for one Vessel's toys.
  late final GuideToys toys = GuideToys(this);

  /// Send a Vibe command's bytes to [v], whose phone gives it to their unit if they allow it.
  void sendToys(GuideVessel v, List<int> what) => command('toys', {'to': v.id, 'v': toysWire(what)});

  /// For the toys, which hold state the page shows, to say it's changed.
  void toysChanged() => notifyListeners();

  void command(String type, [Map<String, Object?> more = const {}]) => _send({'type': type, ...more});
  void playFile(String name) => command('media_play', {'file': name});

  void useCamera() => command('media_camera');

  /// Script access: who may connect (off, this computer, the network).
  void setScripts(ScriptsMode mode) => command('api_mode', {'mode': mode.name});

  /// Make a token for a script; it comes back once, as [newToken]. [days]: until it stops working.
  void makeToken(String name, List<String> scopes, {int? days}) =>
      command('api_token_create', {'name': name, 'scopes': scopes, 'days': ?days});
  void revokeToken(String id) => command('api_token_revoke', {'id': id});
  void disconnectScript(String id) => command('api_disconnect', {'id': id});

  /// A script that dropped: fade the session back up, or leave it as it is.
  void resumeScript(String id) => command('api_resume', {'id': id});
  void leaveScript(String id) => command('api_discard', {'id': id});
  void dismissNewToken() {
    newToken = null;
    notifyListeners();
  }

  void seek(double s) => command('media_seek', {'pos': s});
  void saveScene(String name) => command('scene_save', {'name': name});
  void loadScene(String name) => command('scene_load', {'name': name});
  void deleteScene(String name) => command('scene_delete', {'name': name});
  void watch(GuideVessel v) => command('watch', {'id': v.id});

  void remove(GuideVessel v) {
    if (toys.target == v.id) toys.stop();
    command('kick', {'id': v.id});
  }

  // ----- The video switcher: the sender changes the picture over, by a cut, a fade or a dissolve -----

  /// A source as the sender takes it.
  static Map<String, dynamic> fileSpec(String f) => {'kind': 'file', 'file': f};
  static Map<String, dynamic> imageSpec(String f) => {'kind': 'image', 'file': f};
  static Map<String, dynamic> colorSpec(int rgb) => {'kind': 'color', 'rgb': rgb};
  static const cameraSpec = {'kind': 'camera'};
  static const blackSpec = {'kind': 'black'};
  static Map<String, dynamic> builtinSpec(String id) => {'kind': 'builtin', 'id': id};

  /// A file's name for showing: a file picked from anywhere has its whole path.
  static String baseName(String f) => f.split(RegExp(r'[/\\]')).last;

  /// A video is on (one of the folder's, or a built-in one: the test pattern has no length).
  bool get liveIsFile => text('media.source') == 'file' || (text('media.source') == 'builtin' && mediaDuration > 0);
  String get liveKind => text('media.source').isEmpty ? 'black' : text('media.source');
  String get liveFile => const ['file', 'image', 'builtin'].contains(liveKind) ? text('media.file') : '';

  static bool sameSpec(Map<String, dynamic>? a, Map<String, dynamic>? b) =>
      a != null &&
      b != null &&
      a['kind'] == b['kind'] &&
      a['file'] == b['file'] &&
      a['rgb'] == b['rgb'] &&
      a['id'] == b['id'];

  /// Where the cued video will start: as set, or where it was left, or the start.
  double get cueStart {
    final c = cueSpec;
    if (c == null || c['kind'] != 'file') return 0;
    return (c['start'] as num?)?.toDouble() ?? resume[c['file']] ?? 0;
  }

  /// The cued video starts at [s] seconds.
  void setCueStart(double s) {
    final c = cueSpec;
    if (c != null && c['kind'] == 'file') cue({...c, 'start': s < 0 ? 0.0 : s});
  }

  /// Files picked from outside the folders: shown with the folder's, cued or played.
  void choose(String kind, List<String> paths) {
    final l = chosen[kind]!;
    for (final p in paths.reversed) {
      l.remove(p);
      l.insert(0, p);
    }
    notifyListeners();
  }

  /// Pick what goes on next: the sender looks at it (nextPreview) but doesn't put it on.
  void cue(Map<String, dynamic>? spec) {
    cueSpec = spec;
    _cueLocal = true;
    Timer(const Duration(seconds: 1), () => _cueLocal = false);
    notifyListeners();
    command('cue', {'spec': spec});
  }

  /// Put [spec] on, by the effect set (Fade, Dissolve or Cut).
  void take(Map<String, dynamic> spec) {
    if (sameSpec(cueSpec, spec)) cueSpec = null;
    command('take', {'spec': spec});
  }

  /// The effect set, or a cut.
  void takeCue({bool cut = false}) {
    final c = cueSpec;
    if (c == null) return;
    if (cut) setQuiet('switch.effect', 'cut');
    take(c);
  }

  void goCamera() => take(cameraSpec);
  void goBlack() => take(blackSpec);
  void nextQueued() => command('next');

  /// A video goes on from the start, not from where it was left.
  void startOver(String file) {
    resume = {...resume}..remove(file);
    notifyListeners();
    command('resume_clear', {'file': file});
  }

  void queueAdd(Map<String, dynamic> spec) => command('queue_add', {'spec': spec});
  void queueRemove(int i) => command('queue_remove', {'index': i});
  void queueMove(int from, int to) => command('queue_move', {'from': from, 'to': to});
  void queueClear() => command('queue_clear');

  /// Whether Play would bring the picked file on, rather than play or pause the one on.
  bool get playTakesCue {
    final c = cueSpec;
    return c != null && c['kind'] == 'file' && !(liveKind == 'file' && c['file'] == liveFile);
  }

  /// Whether Play can do anything: a video's on, or one's picked.
  bool get canPlay => liveIsFile || (cueSpec?['kind'] == 'file');

  void playOrPause() {
    if (playTakesCue) {
      take(cueSpec!);
    } else if (liveIsFile) {
      set('media.paused', !flag('media.paused'));
    }
  }

  /// Jump [s] seconds on or back in the video that's on.
  void skip(double s) => seek((mediaPosition + s).clamp(0, mediaDuration).toDouble());

  // ----- Music -----

  void musicPlay(String f) => command('music_play', {'file': f});
  void musicAdd(String f) => command('music_add', {'file': f});
  void musicRemove(int i) => command('music_remove', {'index': i});
  void musicMove(int from, int to) => command('music_move', {'from': from, 'to': to});
  void musicClear() => command('music_clear');
  void musicNext() => command('music_next');
  void musicPause(bool on) => command('music_pause', {'paused': on});
  void musicSeek(double s) => command('music_seek', {'pos': s});
  void musicStop() => command('music_stop');

  // ----- The session -----

  ({String token, DateTime expires})? _session;
  ({String token, DateTime expires})? get session =>
      _session != null && _session!.expires.isAfter(DateTime.now()) ? _session : null;

  /// Start one: [HiveSightInvite.lifetime] from now.
  void startSession() {
    _invited.clear();
    _session = (token: _randomToken(), expires: DateTime.now().add(HiveSightInvite.lifetime));
    _send({'type': 'session', 'token': _session!.token, 'expires': _session!.expires.millisecondsSinceEpoch / 1000});
    notifyListeners();
    unawaited(_reconcileUnit());
  }

  /// End it: every Vessel's dropped, and the invitations no longer work.
  Future<void> endSession() async {
    final s = _session;
    if (s == null) return;
    _session = null;
    _send({'type': 'session_end'});
    notifyListeners();
    unawaited(_reconcileUnit());
    // Tell those invited, so their invitations lose the Join button (not
    // needed once it's run out: they show that themselves)
    if (s.expires.isAfter(DateTime.now())) {
      for (final key in _invited) {
        final c = comm.conversations.all[key];
        if (c != null) comm.sendText(c, HiveSightInvite.endText(s.token), typed: false);
      }
    }
    _invited.clear();
  }

  /// The conversations invited to this session.
  final Set<String> _invited = {};

  /// The addresses a Vessel could reach us at, from [all] (this computer's
  /// IPv4 addresses): the sender's rule (hivesight_sender.py's local_ips),
  /// every one but loopback, link-local and Docker's bridge, sorted.
  @visibleForTesting
  static List<String> lanAddresses(Iterable<String> all) {
    final out = <String>{};
    for (final a in all) {
      final p = a.split('.');
      if (p.length != 4 || p.any((x) => int.tryParse(x) == null)) continue;
      if (a.startsWith('127.') || a.startsWith('169.254.') || a.startsWith('172.17.')) continue;
      out.add(a);
    }
    return out.toList()..sort();
  }

  /// Read this computer's addresses again, as a router or a phone's hotspot
  /// may have been joined since the sender started: so invitations and
  /// codes carry them as they are now. Unchanged if the list can't be read.
  Future<void> refreshAddrs() async {
    if (state != SenderState.running) return;
    try {
      final all = <String>[
        for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
          for (final a in i.addresses) a.address,
      ];
      final now = lanAddresses(all);
      if (!listEquals(now, addrs)) {
        addrs = now;
        notifyListeners();
      }
    } on SocketException {
      // keep what we had
    }
  }

  /// The invitation to the session as it is now (current addresses), or
  /// null if there's no session or no way to reach us.
  Future<HiveSightInvite?> currentInvite() async {
    final s = session, me = comm.identity;
    if (s == null || me == null || state != SenderState.running) return null;
    await refreshAddrs();
    if (addrs.isEmpty) return null;
    return HiveSightInvite.make(me, hosts: addrs, port: vesselPort, token: s.token, expires: s.expires);
  }

  /// Invite a conversation, as a text: false if there's no session, or it
  /// couldn't go.
  Future<bool> invite(Conversation c) async {
    final i = await currentInvite();
    if (i == null) return false;
    if (!comm.sendText(c, i.text, typed: false)) return false;
    _invited.add(c.key);
    return true;
  }

  bool get canInvite => session != null && state == SenderState.running && addrs.isNotEmpty;

  /// Invite a conversation, starting the sender and a session first if
  /// need be: why not, or null once it's sent.
  Future<String?> inviteStarting(Conversation c) async {
    final why = await startSessionAnyway();
    if (why != null) return why;
    return await invite(c) ? null : "Couldn't send it: ${c.title} can't be reached just now";
  }

  /// Start the sender and a session if they aren't on: why not, or null
  /// once there's a session and an address to reach it at.
  Future<String?> startSessionAnyway() async {
    if (state != SenderState.running) {
      await start();
      final done = Completer<void>();
      void check() {
        if (state != SenderState.starting && !done.isCompleted) done.complete();
      }

      addListener(check);
      check();
      await done.future.timeout(const Duration(seconds: 20), onTimeout: () {});
      removeListener(check);
      if (state != SenderState.running) {
        if (missing.isNotEmpty) {
          return 'This computer is missing ${missing.map((m) => m.label).join(', ')}. '
              'Open the HiveSight Guide and press "Set up this computer".';
        }
        return problem ?? "The HiveSight sender didn't start";
      }
    }
    await refreshAddrs();
    if (addrs.isEmpty) return "This computer isn't on a network the Vessel can reach";
    if (session == null) startSession(); // sent now, or when the link's up
    return null;
  }

  static String _randomToken() {
    final r = Random.secure();
    return base64Url.encode(List.generate(18, (_) => r.nextInt(256))).replaceAll('=', '');
  }

  static Uint8List? _unhex(String s) {
    if (s.isEmpty || s.length.isOdd) return null;
    try {
      return Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
    } catch (_) {
      return null;
    }
  }
}
