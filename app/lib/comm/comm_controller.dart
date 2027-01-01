/// The comm channel on the phone: the board's voice goes to the Mumble
/// server as it is (no decoding or encoding), and everyone else's comes back
/// through the jitter buffers and the mixer to the headphones.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show HapticFeedback, rootBundle;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../toys/coyote_driver.dart' show coyoteFreqBalance, coyoteWidthBalance;
import '../toys/arbiter.dart';
import '../toys/channel_state.dart';
import 'channel_rules.dart';
import 'password_plan.dart';
import '../toys/estim_generator.dart';
import '../toys/estim_inbox.dart';
import '../toys/phone_estim.dart';
import '../toys/virtual_coyote_window.dart';
import '../toys/share_battery.dart';
import '../toys/share_host.dart';
import '../toys/share_messages.dart';
import '../toys/share_view.dart';
import '../toys/phone_toys.dart';
import 'audio_out.dart';
import 'auto_responder.dart';
import 'avatars.dart';
import 'background.dart';
import 'board_link.dart';
import 'unit_storage.dart';
import 'board_protocol.dart';
import 'calls.dart';
import 'capabilities.dart';
import 'rules.dart';
import 'invites.dart';
import 'sent_sounds.dart';
import 'hivesight_invite.dart';
import 'hivesight_power.dart';
import 'server_invites.dart';
import 'conversations.dart';
import 'notifier.dart';
import 'permissions.dart';
import 'phone_mic.dart';
import 'voice_fx.dart';
import 'photos.dart';
import 'unit_sounds.dart';
import 'firmware_update.dart';
import 'identity.dart';
import 'known_people.dart';
import 'jitter.dart';
import 'media_buttons.dart';
import 'message_details.dart';
import 'patterns.dart';
import 'recorder.dart';
import 'text_responder.dart';
import 'mumble_client.dart';

/// Who talking goes to: our server channel, our direct channel, or one
/// person, by who they are (KnownPerson.id).
class TalkTarget {
  final TalkTo kind;
  final String? personId;
  const TalkTarget.server()
      : kind = TalkTo.server,
        personId = null;
  const TalkTarget.direct()
      : kind = TalkTo.direct,
        personId = null;
  const TalkTarget.person(String id)
      : kind = TalkTo.person,
        personId = id;

  String get pref => personId == null ? kind.name : 'person:$personId';

  static TalkTarget fromPref(String? p) => p == 'direct'
      ? const TalkTarget.direct()
      : p != null && p.startsWith('person:')
          ? TalkTarget.person(p.substring('person:'.length))
          : const TalkTarget.server();

  @override
  bool operator ==(Object other) => other is TalkTarget && other.kind == kind && other.personId == personId;
  @override
  int get hashCode => Object.hash(kind, personId);
}

/// Which mic talks (Setup's Talking, Mic): the unit's, while it's
/// connected; the phone's (or computer's); or a Bluetooth headset's.
enum MicSource { unit, phone, headset }

/// How talking would go now.
enum TalkRoute { server, direct }

class ServerSettings {
  String host;
  int port;
  String username;
  String password;
  String name;                // what it's called in the saved list; empty for the address
  ServerSettings({this.host = '', this.port = 64738, this.username = '', this.password = '', this.name = ''});

  String get label => name.isNotEmpty ? name : host;
  bool sameServer(ServerSettings o) => host == o.host && port == o.port;

  Map<String, Object> toJson() => {'name': name, 'host': host, 'port': port, 'password': password};
  static ServerSettings fromJson(Map<String, dynamic> j) => ServerSettings(
      host: j['host'] as String? ?? '',
      port: (j['port'] as num?)?.toInt() ?? 64738,
      password: j['password'] as String? ?? '',
      name: j['name'] as String? ?? '');

  bool get complete => host.isNotEmpty && username.isNotEmpty;
}

/// The board's comm settings, as on its Comm Setup page (GET /api/comm).
class BoardCommSettings {
  final bool muteSpeaker;     // the speaker's off while it sends
  final int show;             // when it comes to the Comm screen: 1 sending, 2 hearing, 3 both
  final DirectSettings? direct;   // null on boards without direct comms
  final int voice;                // the comm channel's own voice effect, -1 for the speaker's
  final List<String> voices;      // the voice effects
  final int talkOn;               // before commVersion 11: the channel talked on, 0 the server's, 1 direct
  final String? housing;          // 'speaker' or 'low-profile'; null from older firmware
  // The speaker's off while it sends whatever muteSpeaker says, as the comm
  // channel has a voice effect of its own, different from the speaker's:
  // the unit runs one at a time
  final bool muteForced;
  const BoardCommSettings(this.muteSpeaker, this.show, this.direct, this.voice, this.voices, this.talkOn,
      [this.housing, this.muteForced = false]);

  /// Whether the housing has a speaker: not the low-profile model. Older
  /// firmware doesn't say, and is taken to have one, showing everything.
  bool get hasSpeaker => housing != 'low-profile';
}

/// Direct comms on the board (core/app/direct.h).
class DirectSettings {
  final bool on;
  final bool keyed;           // a group with a key; false for the open group
  final String group;
  final String name;          // what the other boards see it as
  final String id;            // the group's id, 8 hex digits
  final int channel;
  final bool longRange;
  final bool scanning;        // listening to the other channels for groups
  const DirectSettings(this.on, this.keyed, this.group, this.name, this.id, this.channel, this.longRange, this.scanning);
}

/// A direct comms group kept in the app: one made here, or joined.
class DirectGroup {
  final String name;
  final String passphrase;
  final String key;           // 32 hex digits, from the two
  final bool mine;            // made here
  final int channel;          // 1, 6 or 11
  final bool longRange;
  const DirectGroup(this.name, this.passphrase, this.key, this.mine, [this.channel = 6, this.longRange = true]);

  String get id => directGroupId(key);

  Map<String, Object> toJson() =>
      {'name': name, 'passphrase': passphrase, 'key': key, 'mine': mine, 'channel': channel, 'lr': longRange};
  static DirectGroup fromJson(Map<String, dynamic> j) => DirectGroup(j['name'] as String, j['passphrase'] as String,
      j['key'] as String, j['mine'] == true, (j['channel'] as num?)?.toInt() ?? 6, j['lr'] as bool? ?? true);
}

/// How a channel's radio is set up, to show: "frequency 6, Long Range".
String radioText(int channel, bool longRange) => 'frequency $channel${longRange ? ', Long Range' : ''}';

/// A group heard about over direct comms.
class HeardGroup {
  final String id;
  String name;
  int rssi;
  int boards;
  int channel;
  bool longRange;
  int seenMs;
  HeardGroup(this.id, this.name, this.rssi, this.boards, this.channel, this.longRange, this.seenMs);
}

/// A server text message's HTML, as plain text.
String plainText(String html) => html
    .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]*>'), '')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&')
    .trim();

/// A board heard over direct comms.
class NearbyBoard {
  final int id;
  String name;
  int rssi;
  bool talking;
  int seenMs;
  String firmware;    // its version, '' if not known
  String app;         // its phone's app's version, '' for none or not known
  Uint8List? key;     // its wearer's public key, checked by our board
  Capabilities? caps; // what its wearer lets others control, null if it hasn't said
  bool listening = true;  // it hears the group, so it's counted on it
  NearbyBoard(this.id, this.name, this.rssi, this.talking, this.seenMs, [this.firmware = '', this.app = '', this.key]);
}

class CommController extends ChangeNotifier {
  final BoardLink board = BoardLink();

  /// Pictures and sounds on their way to the unit's SD card, in the background.
  late final UnitStorage unitStorage = UnitStorage(board, voiceBusy: () {
    final st = board.status;
    return calls.isNotEmpty || (st != null && (st.sending || st.hearsVoice || st.recording));
  });
  ServerSettings server = ServerSettings();
  /// The servers kept for switching between, the current one among them.
  List<ServerSettings> savedServers = [];
  int bufferMs = 60;

  MumbleClient? mumble;
  bool _serverWanted = false;

  /// Who we are (identity.dart): null if the phone's secure storage
  /// couldn't be used, and then we're only a name.
  Identity? identity;

  /// Everyone we've come across, by who they are (known_people.dart).
  late final KnownPeople people = KnownPeople((json) => _prefs?.setString('knownPeople', json))
    ..onRenamed = (oldId, newId) {
      conversations.rekey(Conversation.personKey(oldId), Conversation.personKey(newId));
      conversations.renameWho(oldId, newId);
      permissions.renameWho(oldId, newId);
    };
  Timer? _reconnect;
  String? serverError;

  /// Texts and commands, to and from others, a conversation for each who
  /// with (see conversations.dart).
  final Conversations conversations = Conversations();
  final PatternLibrary patterns = PatternLibrary();

  /// The toys the phone runs itself, when there's no unit to (toys/phone_toys.dart).
  final PhoneToys phoneToys = PhoneToys();

  /// The e-stim box the phone runs, once its presets are loaded (toys/phone_estim.dart): units know nothing of
  /// e-stim, so it takes its commands whether or not one is connected.
  PhoneEstim? phoneEstim;

  /// The shared presets (toys/estim_presets.json), for sending and for playing.
  EstimLibrary? estimLibrary;

  /// Who may control what of ours, and the requests to (permissions.dart).
  late final Permissions permissions = Permissions(board);

  /// Notifications: texts that come in, and the unit's battery running low.
  final Notifier notifier = Notifier();
  bool _batteryWarned = false;

  late final Mixer mixer = Mixer(sampleRate: outputRate, newDecoder: OpusVoiceDecoder.new, targetMs: bufferMs);
  late final AudioOut _audio = AudioOut(mixer);

  /// How the sound out's kept up, for the developer commands (a computer's).
  Future<int> phoneUnderruns() => _audio.phoneUnderruns();

  String get audioOutHealth =>
      'Sound out: ${_audio.underruns} underruns, timer held up ${_audio.longestTickMs} ms at most, '
      'the card takes up to ${_audio.burstMs} ms at once, kept ${_audio.aheadMs} ms ahead';
  Timer? _talkingTimer;

  /// Who's talking on the channel, in the order they started. Counted from
  /// when their voice arrives, so the board's screen shows them at once.
  Set<int> talking = {};

  /// Those talking to us alone just now: whispered on the server, or sealed
  /// for us over direct comms.
  Set<int> talkingToUs = {};
  final Map<int, int> _heardAt = {};
  static const _talkingFor = 300;     // ms after their last packet

  /// Our own avatar, a square JPEG, sent to the server (and from there to
  /// everyone) and to the board.
  Uint8List? avatar;
  late final BoardAvatars _boardAvatars = BoardAvatars(board, _updateBoardScreen);

  // ----- The board's firmware -----

  /// The firmware the app carries, if it does (see firmware_update.dart).
  BundledFirmware? bundledFirmware;
  late final FirmwareUpdate firmwareUpdate = FirmwareUpdate(board);

  /// An update's going to the unit: nothing else is sent to it meanwhile,
  /// so the update has the link to itself.
  bool get _updating => firmwareUpdate.busy;

  /// How the board's firmware stands against the app's, once it's said.
  FirmwareStanding get firmwareStanding {
    final status = board.status;
    if (board.state != BoardState.connected || status == null) return FirmwareStanding.unknown;
    // Older than the app can update: only the web installer will do
    if (status.version < commVersionUpdate) return FirmwareStanding.needsInstaller;
    final b = bundledFirmware;
    final mine = releaseOf(board.firmware);
    final theirs = b == null ? null : releaseOf(b.version);
    if (board.firmware == null || mine == null || b == null || theirs == null || board.model != b.board) {
      return FirmwareStanding.unknown;
    }
    final c = compareReleases(mine, theirs);
    if (c < 0) return board.canUpdate ? FirmwareStanding.canUpdate : FirmwareStanding.needsInstaller;
    return c > 0 ? FirmwareStanding.newer : FirmwareStanding.current;
  }

  Future<void> updateFirmware() async {
    final b = bundledFirmware;
    if (b != null) await firmwareUpdate.run(b);
  }

  // The board's voice, numbered for Mumble in 10 ms frames, keeping the
  // board's gaps so listeners' decoders fill them in.
  int _seq = 0;
  int? _lastBoardSeq;
  bool _sendingToServer = false;

  StreamSubscription<BoardSound>? _soundSub;
  final List<StreamSubscription<Object?>> _mumbleSubs = [];
  SharedPreferences? _prefs;

  Future<void> init() async {
    board.appVersion = (await PackageInfo.fromPlatform()).version;
    bundledFirmware = await BundledFirmware.load();
    final p = _prefs = await SharedPreferences.getInstance();
    _commandCounter = p.getInt('commandCounter') ?? 0;
    server = ServerSettings(
      host: p.getString('host') ?? '',
      port: p.getInt('port') ?? 64738,
      username: p.getString('username') ?? '',
      password: p.getString('password') ?? '',
      name: p.getString('serverName') ?? '',
    );
    try {
      savedServers = [
        for (final j in jsonDecode(p.getString('savedServers') ?? '[]') as List) ServerSettings.fromJson(j as Map<String, dynamic>)
      ];
    } catch (e) {
      debugPrint('savedServers: $e');
    }
    if (server.host.isNotEmpty && !savedServers.any(server.sameServer)) savedServers.add(server);
    bufferMs = p.getInt('bufferMs') ?? 60;
    final a = p.getString('avatar');
    avatar = a == null ? null : base64Decode(a);
    people.load(p.getString('knownPeople'));
    try {
      identity = await Identity.load();
    } catch (e) {
      debugPrint('identity: $e');
    }
    channel = p.getString('channel');
    _talkTo = TalkTarget.fromPref(p.getString('talkTo'));
    talkTones = p.getBool('talkTones') ?? true;
    autoReconnectToys = p.getBool('autoReconnectToys') ?? true;
    phoneToys.autoReconnect = autoReconnectToys;
    autoOffMinutes = p.getInt('autoOffMinutes') ?? 0;
    _audio.stopWhenIdle = p.getBool('powerIdleAudio') ?? true;
    holdWakeLock = p.getBool('powerWakeLock') ?? true;
    holdWifiLock = p.getBool('powerWifiLock') ?? false;
    hsPower = HiveSightPower.load(p);
    developerOptions = p.getBool('developerOptions') ?? false;
    voiceResponder.on = developerOptions && (p.getBool('voiceResponder') ?? false);
    textResponder.on = developerOptions && (p.getBool('textResponder') ?? false);
    textResponder.echo = p.getBool('textEcho') ?? true;
    DevRemote.listen(this);
    ringInHeadphones = p.getBool('ringInHeadphones') ?? true;
    _phoneMic.gainDb = (p.getInt('phoneMicGainDb') ?? 0).clamp(0, PhoneMic.maxGainDb);
    micSource = MicSource.values.asNameMap()[p.getString('micSource')] ??
        ((p.getBool('headsetMic') ?? false) ? MicSource.headset : MicSource.unit);
    _unitVoiceKept = p.getBool('unitVoiceKept') ?? false;
    buttonStopsEstim = p.getBool('estimButtonStop') ?? false;
    buttonStopKey = p.getInt('estimButtonStopKey') ?? 0;
    buttonTalkKey = p.getInt('buttonTalkKey') ?? 0;
    phoneVoice = p.getString('phoneVoice');
    _phoneMic.voicePreset = phoneVoice == null ? -1 : VoiceFx.presets.indexOf(phoneVoice!);
    textTone = p.getBool('textTone') ?? true;
    attentionTone = p.getBool('attentionTone') ?? true;
    permissions.load(p);
    permissions.onNew = (r) {
      if (attentionTone) _tone(_callTones.attention());
      notifier.showPermissionRequest(r.name, r.what);
    };
    permissions.onNone = notifier.clearPermissionRequests;
    permissions.onPlaced = (r) {
      final c = conversations.all[r.shownIn] ?? personConversation(r.who);
      if (c.title.isEmpty) c.title = r.name;
      conversations.keep(c);
    };
    // The rules: who's muted is ours too, and a name clash is a warning
    permissions.mutedKeys = () => {
          for (final p in muted)
            if (p.key != null) p.key!.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        };
    permissions.clashOf = (key) {
      final who = people[KnownPerson.keyId([
        for (var i = 0; i + 1 < key.length; i += 2) int.parse(key.substring(i, i + 2), radix: 16),
      ])];
      return who != null && nameClash(who) != null;
    };
    phoneToys.mapping = () => permissions.rules.toys;
    phoneToys.unitUp = () => board.state == BoardState.connected;
    phoneToys.radioFree = () => board.state != BoardState.scanning && board.state != BoardState.connecting;
    phoneToys.onRememberedChanged = (ids) => p.setStringList('phoneToysRemembered', ids.toList());
    phoneToys.loadRemembered(p.getStringList('phoneToysRemembered') ?? const []);
    permissions.onRulesChanged = () {
      // New rules for taking turns: everyone starts over
      final turns = jsonEncode(permissions.rules.sharing.toJson());
      if (turns != _turnsJson) {
        _turnsJson = turns;
        arbiter.reset();
        shareHost.tick();
      }
      permissions.syncUnit();
      phoneToys.remap();
      if (permissions.rules.policy(RuleClass.estim) == Policy.off) phoneEstim?.disable();
      _syncPhoneCaps();
    };
    _turnsJson = jsonEncode(permissions.rules.sharing.toJson());
    _shareTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      _batteryHost.tick();
      _tellUnitTurns();
      _tellUnitEstim();
    });
    // A push held back by its gap goes as soon as the gap's over
    _pushTimer = Timer.periodic(const Duration(milliseconds: 150), (_) {
      if (shareHost.hasWatchers) shareHost.tick();
    });
    phoneToys.addListener(_syncPhoneCaps);
    await _loadEstim(p);
    try {
      final saved = jsonDecode(p.getString('unitSounds') ?? '{}') as Map<String, dynamic>;
      for (final e in UnitSoundEvent.values) {
        if (saved[e.name] case final String name) unitSounds[e] = name;
      }
    } catch (_) {}
    ringTone = p.getString('ringTone') ?? 'chirp';
    missedCalls.load(p.getString('missedCalls'));
    // Talking to someone alone takes a call, which doesn't outlast the app
    if (_talkTo.kind == TalkTo.person) _talkTo = const TalkTarget.server();
    groups.addAll([
      for (final g in jsonDecode(p.getString('directGroups') ?? '[]') as List<dynamic>)
        DirectGroup.fromJson(g as Map<String, dynamic>)
    ]);
    _directSoundSub = board.directSounds.listen(_onDirectSound);
    _directGroupSub = board.directGroups.listen(_onDirectGroup);
    _recordSub = board.recorded.listen((s) {
      if (_unitVoiceSink != null) {
        _unitVoicePacket(s);
      } else {
        _recorder?.add(s);
      }
    });
    recordEffect = p.getString('recordEffect');
    recordBeep = p.getBool('recordBeep') ?? false;
    recordForSending = p.getBool('recordForSending') ?? false;
    followAlong = p.getBool('followAlong') ?? false;
    _directPeerSub = board.directPeers.listen(_onDirectPeer);
    _directCapsSub = board.directCaps.listen(_onDirectCaps);
    _statesSub = board.states.listen((json) {
      final c = Capabilities.fromBoardState(json);
      if (c != null) _setMyCaps(c);
      _myVibeState(json);
      permissions.boardState(json);
      _favouritesState(json);
      _unitVoiceState(json);
    });
    _directAvatarSub = board.directAvatars.listen(_onDirectAvatar);
    _heardSub = board.heard.listen(_onBoardHeard);
    _unitShareSub = board.unitShares.listen(_onUnitShare);
    _unitStopSub = board.unitStops.listen(_onUnitStop);
    _unitTurnsSub = board.unitTurns.listen(_onUnitTurns);
    _copySub = board.copies.listen(_onCopy);
    _talkedSub = board.talked.listen(_onTalked);
    _talkHeldSub = board.talkHeld.listen((t) {
      final learning = _learningButton;
      if (learning != null && t.key != 0 && !learning.isCompleted) learning.complete(t.key);
      _onUnitTalkHeld(t.held);
      _onUnitButton(t.button);
    });
    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) => _callTick());
    if (Headset.supported) {
      _findHeadset();
      _headsetTimer = Timer.periodic(const Duration(seconds: 3), (_) => _findHeadset());
    }
    await conversations.load();
    await patterns.load();
    patterns.addListener(_syncFavourites);
    conversations.onSeen = notifier.clearTexts;
    await notifier.init();
    // Who's talking, kept up to date whether the voices come from the server
    // or over direct comms
    _talkingTimer ??= Timer.periodic(const Duration(milliseconds: 100), (_) {
      final now = DateTime.now().millisecondsSinceEpoch;
      _updateTalking(now);
      _checkAutoOff(now);
      _fixTalkTo();
      // The phone's mic, as links come and go (direct switched on or off)
      _checkPhoneTalk();
      _checkUnitMode();
      _sendMic();
      // The unit went while its button was held: let go
      if (_unitHeld && board.state != BoardState.connected) _onUnitTalkHeld(false);
      if (_unitButtonDown && board.state != BoardState.connected) _onUnitButton(false);
      if (_headsetMicWanted != (Headset.active != null)) _updateHeadsetMic();
      nearby.removeWhere((_, b) => now - b.seenMs > _nearbyFor);
      // Groups on other channels are only heard while scanning: keep them a while
      heardGroups.removeWhere((_, g) => now - g.seenMs > _heardGroupFor);
      _updateBoardScreen();   // and whether it's UDP, which changes by itself
    });
    mixer.targetMs = bufferMs;
    board.addListener(_onBoardChanged);
    _soundSub = board.sounds.listen(_onBoardSound);
    await loadOpus();
    notifyListeners();
    // Back to the server and the board from last time, unless they were
    // disconnected on purpose
    if (server.complete && (p.getBool('serverWanted') ?? false)) connectServer();
    final id = lastBoardId;
    if (id != null && (p.getBool('boardWanted') ?? true)) {
      await board.connect(id, lastBoardName ?? 'Board');
      await _updateBackground();
    }
  }

  /// Pick a new avatar from [picture] (any image), or take it away with null.
  /// Returns false if it isn't a picture.
  Future<bool> setAvatar(Uint8List? picture) async {
    Uint8List? a;
    if (picture != null) {
      a = await compute(avatarForMumble, picture);
      if (a == null) return false;
    }
    avatar = a;
    if (a == null) {
      await _prefs?.remove('avatar');
    } else {
      await _prefs?.setString('avatar', base64Encode(a));
    }
    mumble?.setAvatar(a);
    _updateBoardScreen();
    notifyListeners();
    return true;
  }

  /// The longest a name can be, in UTF-8 bytes: what the unit keeps of it
  /// for direct comms (DIRECT_NAME_MAX in core/app/direct.h, less its zero).
  static const nameMaxBytes = 15;

  /// What the others see us as: on the server, their app and display, and
  /// over direct comms. A new one's taken to the board, and to the server by
  /// joining it again. An empty name's not taken.
  Future<void> setName(String name) async {
    name = name.trim();
    if (name.isEmpty || name == server.username) return;
    server.username = name;
    await _prefs?.setString('username', name);
    notifyListeners();
    _nameBoard();
    if (_serverWanted && server.complete) await _connectServer();
  }

  String? get lastBoardId => _prefs?.getString('boardId');
  String? get lastBoardName => _prefs?.getString('boardName');

  Future<void> saveServer(ServerSettings s, int buffer) async {
    server = s;
    bufferMs = buffer;
    mixer.targetMs = buffer;
    final p = _prefs!;
    await p.setString('host', s.host);
    await p.setInt('port', s.port);
    await p.setString('username', s.username);
    await p.setString('password', s.password);
    await p.setString('serverName', s.name);
    await p.setInt('bufferMs', buffer);
    if (s.host.isNotEmpty) {
      final i = savedServers.indexWhere(s.sameServer);
      if (i < 0) {
        savedServers.add(s);
      } else {
        savedServers[i] = s;
      }
      await _storeSavedServers();
    }
    notifyListeners();
  }

  Future<void> _storeSavedServers() =>
      _prefs!.setString('savedServers', jsonEncode([for (final s in savedServers) s.toJson()]));

  /// Take [s] out of the saved list. The one in use stays in use.
  Future<void> forgetSavedServer(ServerSettings s) async {
    savedServers.removeWhere(s.sameServer);
    await _storeSavedServers();
    notifyListeners();
  }

  /// Switch to the saved server [s]: leave the one before, join this.
  Future<String?> switchServer(ServerSettings s) async {
    if (server.username.isEmpty) return 'Give yourself a name first, in Setup → Identity';
    final changed = !s.sameServer(server) || s.password != server.password;
    await saveServer(ServerSettings(host: s.host, port: s.port, username: server.username, password: s.password, name: s.name), bufferMs);
    if (changed && _serverWanted) await disconnectServer(forGood: false);
    await connectServer();
    return null;
  }

  // ----- The board -----

  Future<void> connectBoard(String id, String name) async {
    await _prefs?.setString('boardId', id);
    await _prefs?.setString('boardName', name);
    await _prefs?.setBool('boardWanted', true);
    await board.connect(id, name);
    await _updateBackground();
  }

  /// Hand the unit's toys to the phone: the unit lets them go, still remembered, and the phone looks
  /// for them straight away. Call it before disconnecting the unit.
  Future<void> handToysToPhone() async {
    if (board.state != BoardState.connected) return;
    try {
      await board.request('POST', '/api/releasetoys');
    } catch (_) {}
    await Future<void>.delayed(const Duration(seconds: 1)); // for their stop to go out
  }

  Future<void> disconnectBoard() async {
    await _prefs?.setBool('boardWanted', false);
    await board.disconnect();
    await _updateBackground();
  }

  void _onBoardChanged() {
    if (recording && !recordingFromPhone && board.state != BoardState.connected) stopRecording();    // the board's gone
    unawaited(_syncBoardHold());
    _checkDirectSince();
    if (board.state != BoardState.connected) _unitTracks = null;
    _checkBattery();
    _updateHeadset();
    _checkPhoneTalk();
    _updateHeadsetMic();
    _updateBoardScreen();
    _updateBoardSettings();
    notifyListeners();
  }

  // ----- The board's Comm Setup -----

  BoardCommSettings? boardSettings;
  Timer? _settingsTimer;

  /// Read them once the board's said its version, and every few seconds
  /// after, as they can be changed on the board too.
  void _updateBoardSettings() {
    final ready = board.state == BoardState.connected && board.firmware != null;
    if (!ready) {
      _settingsTimer?.cancel();
      _settingsTimer = null;
      boardSettings = null;
      _boardNameSent = null;
      _setMyCaps(board.state == BoardState.connected ? null : _phoneCaps());
      myVibeChannels = 0;
      myToys = const [];
      myToyBatteries = const [];
      _autoToysSent = null;
      permissions.boardGone();
      _unitFavourites = null;
      _sentFavourites = null;
      return;
    }
    if (_settingsTimer == null) {
      var ticks = 0;
      _settingsTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (_updating) return;      // nothing but the update, meanwhile
        _boardSettingsRequest('GET', '');
        if (++ticks % _askStateEvery == 0) _askBoardState();
      });
      _boardSettingsRequest('GET', '');
      _askBoardState();
    }
  }

  Future<void> _boardSettingsRequest(String method, String query) async {
    try {
      final a = await board.request(method, '/api/comm$query');
      if (a.status != 200) return;
      final v = jsonDecode(a.body) as Map<String, dynamic>;
      if (v['available'] != 1) return;
      final d = v['direct'] as Map<String, dynamic>?;
      boardSettings = BoardCommSettings(
          v['mute'] == 1,
          (v['show'] as num?)?.toInt() ?? 0,
          d == null
              ? null
              : DirectSettings(d['on'] == 1, d['keyed'] == 1, d['group'] as String? ?? '', d['name'] as String? ?? '',
                  d['id'] as String? ?? '', (d['channel'] as num?)?.toInt() ?? 6, d['lr'] == 1, d['scanning'] == 1),
          (v['voice'] as num?)?.toInt() ?? -1,
          [for (final n in (v['voices'] as List<dynamic>? ?? const [])) n as String],
          (v['talk'] as num?)?.toInt() ?? 0,
          v['housing'] as String?,
          v['mute_forced'] == 1);
      _checkJoined();
      _checkDirectSince();
      notifyListeners();
      _nameBoard();
    } catch (_) {}
  }

  /// The name sent to the board for direct comms, this connection.
  String? _boardNameSent;

  /// Have the board go by our server name over direct comms too, in
  /// whichever channel it's in: it's only told along with a channel
  /// otherwise, so one left in the open channel goes by its Bluetooth name.
  void _nameBoard() {
    final want = server.username;
    final have = boardSettings?.direct?.name;
    if (have == null || want.isEmpty || want == have || want == _boardNameSent) return;
    _boardNameSent = want;     // once: older firmware ignores it
    _boardSettingsRequest('POST', '?name=${Uri.encodeQueryComponent(want)}');
  }

  /// Change the board's: the speaker off while it sends, when it shows the
  /// Comm screen (1 sending, 2 hearing, 3 both), and the voice effect for
  /// what's sent (-1 for the speaker's).
  Future<void> setBoardSettings({bool? muteSpeaker, int? show, int? voice}) => _boardSettingsRequest('POST', [
        '?',
        if (muteSpeaker != null) 'mute=${muteSpeaker ? 1 : 0}&',
        if (show != null) 'show=$show&',
        if (voice != null) 'voice=$voice',
      ].join());

  // ----- Direct comms -----

  /// Groups made here or joined, kept with their passphrases to join again.
  final List<DirectGroup> groups = [];

  /// Groups heard about over the air, by id.
  final Map<String, HeardGroup> heardGroups = {};

  /// Boards heard over direct comms, by their id.
  final Map<int, NearbyBoard> nearby = {};

  /// Those nearby who'd hear the direct channel: not the ones whose wearers
  /// talk to the server or one person just now.
  Iterable<NearbyBoard> get directListeners => nearby.values.where((b) => b.listening);
  static const _nearbyFor = 7000;
  static const _heardGroupFor = 60000;

  StreamSubscription<DirectSound>? _directSoundSub;
  StreamSubscription<DirectPeer>? _directPeerSub;
  StreamSubscription<DirectCaps>? _directCapsSub;
  StreamSubscription<String>? _statesSub;
  StreamSubscription<Heard>? _heardSub;
  StreamSubscription<UnitShare>? _unitShareSub;
  StreamSubscription<UnitStop>? _unitStopSub;
  StreamSubscription<UnitTurns>? _unitTurnsSub;
  StreamSubscription<Talked>? _talkedSub;
  StreamSubscription<HeardCopy>? _copySub;
  StreamSubscription<DirectAvatarPiece>? _directAvatarSub;

  /// The avatars of boards heard over direct comms, as PNGs, by board id.
  final Map<int, Uint8List> directAvatars = {};
  final Map<int, ({Uint8List pixels, Set<int> got, int size, int pieces})> _avatarsComing = {};

  void _onDirectAvatar(DirectAvatarPiece p) {
    var a = _avatarsComing[p.id];
    if (a == null || a.size != p.size || a.pieces != p.pieces || p.piece == 0) {
      a = (pixels: Uint8List(p.size * p.size * 2), got: <int>{}, size: p.size, pieces: p.pieces);
      _avatarsComing[p.id] = a;
    }
    final at = p.piece * 200;
    if (at >= a.pixels.length) return;
    a.pixels.setRange(at, min(at + p.pixels.length, a.pixels.length), p.pixels);
    a.got.add(p.piece);
    if (a.got.length < a.pieces) return;
    _avatarsComing.remove(p.id);
    compute(directAvatarPng, (a.pixels, a.size)).then((png) {
      directAvatars[p.id] = png;
      notifyListeners();
    });
  }
  StreamSubscription<DirectGroupHeard>? _directGroupSub;
  final Map<int, (int, int)> _directSeq = {};     // sender: its last seq, and that counted on

  /// A direct sender's voice, kept apart from the server's sessions.
  static int directSession(int sender) => 0x40000000 | (sender & 0x3FFFFFFF);
  static bool isDirectSession(int session) => session & 0x40000000 != 0;

  /// Direct voice waits this much longer than the server's: a packet lost on
  /// the way comes again with the next one or two, 20 or 40 ms later.
  static const _directExtraMs = 40;

  // How direct comms' voices are doing, in the log every couple of seconds
  static const _logDirectStats = false;   // true to see them in the log
  int _directLogMs = 0;
  int _directPackets = 0;
  void _logDirect(int now) {
    if (!_logDirectStats) return;
    _directPackets++;
    if (now - _directLogMs < 2000) return;
    _directLogMs = now;
    for (final sp in mixer.speakers.values.where((sp) => isDirectSession(sp.session))) {
      debugPrint('direct ${talkerName(sp.session)}: ${sp.packets} packets, ${sp.lost} lost, '
          '${sp.underruns} underruns, ${sp.concealed * 10} ms made up, '
          '${sp.dropped * 1000 ~/ sp.sampleRate} ms dropped, '
          '${sp.queued * 1000 ~/ sp.sampleRate} ms queued ($_directPackets in)');
    }
    _directPackets = 0;
  }

  Future<void> setDirect(bool on) => _boardSettingsRequest('POST', '?direct=${on ? 1 : 0}');

  /// The group the board's in: one of [groups], or null for the open group
  /// or one set from another phone.
  DirectGroup? get currentGroup {
    final d = boardSettings?.direct;
    if (d == null || !d.keyed) return null;
    for (final g in groups) {
      if (g.id == d.id) return g;
    }
    return null;
  }

  Future<void> joinOpenGroup() {
    _markJoining('');
    return _setBoardGroup('', '', 6, true);
  }

  /// The direct channel being switched to, by its id ('' for the open
  /// channel), from the tap till the board says it's on it: for the lists
  /// to show it picked at once, and that it's on its way.
  String? joiningDirect;
  Timer? _joiningTimer;

  void _markJoining(String? id) {
    joiningDirect = id;
    _joiningTimer?.cancel();
    if (id != null) _joiningTimer = Timer(const Duration(seconds: 20), () => _markJoining(null));
    notifyListeners();
  }

  /// Whether the board's on the channel being switched to yet.
  void _checkJoined() {
    final want = joiningDirect, d = boardSettings?.direct;
    if (want == null || d == null) return;
    if (want.isEmpty ? !d.keyed : (d.keyed && d.id == want)) _markJoining(null);
  }

  /// Listen to the other channels for a few seconds, for the groups there.
  Future<void> scanDirect() async {
    await _boardSettingsRequest('POST', '?scan=1');
    // Catch up as it finishes: a couple of seconds a channel
    for (final s in const [3, 6, 9]) {
      Timer(Duration(seconds: s), () => _boardSettingsRequest('GET', ''));
    }
  }

  /// Join a group: by its name and passphrase. If it was heard over the air
  /// ([expectId]), the passphrase is checked against it first. Returns why
  /// not, or null once it's joined.
  Future<String?> joinGroup(String name, String passphrase,
      {String? expectId, bool mine = false, int channel = 6, bool longRange = true}) async {
    name = name.trim();
    if (name.isEmpty) return 'It needs a name';
    if (utf8.encode(name).length > 15) return 'That name is too long';
    if (passphrase.isEmpty) return 'It needs a passphrase';
    if (expectId != null) _markJoining(expectId);
    // One kept here has its key already: making it again is slow on purpose
    final kept = groups.where((o) => o.name == name && o.passphrase == passphrase).firstOrNull;
    final String key = kept != null ? kept.key : await compute(directKey, (name, passphrase));
    final g = DirectGroup(name, passphrase, key, mine || (kept?.mine ?? false), channel, longRange);
    if (expectId != null && g.id != expectId) {
      _markJoining(null);
      return "That's not the passphrase";
    }
    _markJoining(g.id);
    groups.removeWhere((o) => o.id == g.id);
    groups.add(g);
    await _saveGroups();
    await _setBoardGroup(key, name, channel, longRange);
    return null;
  }

  /// Make a new group, with a passphrase for the others to join with.
  Future<String?> createGroup(String name, String passphrase, int channel, bool longRange) async {
    final clash = heardGroups.values.any((h) => h.name == name.trim());
    if (clash) return 'A channel by that name is about already';
    return joinGroup(name, passphrase, mine: true, channel: channel, longRange: longRange);
  }

  /// Forget a group; the board goes back to the open group if it was in it.
  Future<void> deleteGroup(DirectGroup g) async {
    final current = currentGroup?.id == g.id;
    groups.removeWhere((o) => o.id == g.id);
    await _saveGroups();
    if (current) await joinOpenGroup();
    notifyListeners();
  }

  Future<void> _saveGroups() async {
    await _prefs?.setString('directGroups', jsonEncode([for (final g in groups) g.toJson()]));
  }

  Future<void> _setBoardGroup(String key, String name, int channel, bool longRange) {
    String q(String v) => Uri.encodeQueryComponent(v);
    return _boardSettingsRequest(
        'POST', '?key=$key&group=${q(name)}&name=${q(server.username)}&ch=$channel&lr=${longRange ? 1 : 0}');
  }

  void _onDirectGroup(DirectGroupHeard h) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final g = heardGroups[h.id];
    if (g == null) {
      heardGroups[h.id] = HeardGroup(h.id, h.name, h.rssi, h.boards, h.channel, h.longRange, now);
    } else {
      g
        ..name = h.name
        ..rssi = h.rssi
        ..boards = h.boards
        ..channel = h.channel
        ..longRange = h.longRange
        ..seenMs = now;
    }
    notifyListeners();
  }

  void _onDirectPeer(DirectPeer p) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final b = nearby[p.id];
    // New about, or back after a long while: its sound
    final last = _lastHeardUnit[p.id];
    _lastHeardUnit[p.id] = now;
    if (b == null && (last == null || now - last > nearbyAgainMs) && now - _directSinceMs > nearbySettleMs) {
      playUnitSound(UnitSoundEvent.nearby);
    }
    if (b == null) {
      nearby[p.id] = NearbyBoard(p.id, p.name, p.rssi, p.talking, now, p.firmware, p.app, p.key)..listening = p.listening;
    } else {
      b
        ..name = p.name
        ..listening = p.listening
        ..key = p.key
        ..firmware = p.firmware.isNotEmpty ? p.firmware : b.firmware
        ..app = p.app
        ..rssi = p.rssi
        ..talking = p.talking
        ..seenMs = now;
    }
    notifyListeners();
  }

  void _onDirectCaps(DirectCaps d) {
    final b = nearby[d.id];
    if (b == null || b.caps == d.caps) return;
    b.caps = d.caps;
    notifyListeners();
  }

  // ----- What we let others control -----

  /// Ours, from the board's state, as told to those on the server; null
  /// while there's no board, when nothing we're sent can be done.
  Capabilities? myCaps;
  final Map<int, Capabilities> _serverCaps = {};     // by session
  final Set<int> _capsSentTo = {};
  MumbleClient? _capsFor;

  /// The board's state, now and then (every [_askStateEvery] of the
  /// settings' reads), for what we let others control; the remote's
  /// requests bring it sooner, as it's changed there (BoardLink.states).
  static const _askStateEvery = 6;
  void _askBoardState() {
    if ((board.status?.version ?? 0) < commVersionRemote) return;
    board.request('GET', '/api/state').catchError((_) => RemoteAnswer(0, ''));
  }

  /// What we let others control with no unit: our Vibe toys, the phone's own, as the rules say (the
  /// unit says it from its own state). Null for none connected, or Vibe off.
  Capabilities? _phoneCaps() {
    if (inVesselView || phoneToys.connected.isEmpty) return null;
    final how = switch (permissions.rules.policy(RuleClass.vibe)) {
      Policy.off => null,
      Policy.ask => CapOpen.ask,
      Policy.anyone => CapOpen.open,
    };
    if (how == null) return null;
    final mapped = phoneToys.channelsMapped;
    return Capabilities({Capabilities.vibe: how}, {Capabilities.vibe: mapped | Capabilities.noReact});
  }

  void _syncPhoneCaps() {
    if (board.state != BoardState.connected) {
      _setMyCaps(_phoneCaps());
    } else {
      _publishCaps(); // the unit's own are kept; e-stim is the phone's, so it's added to them
    }
  }

  /// What the unit or the phone's toys offer, before e-stim is added.
  Capabilities? _baseCaps;

  void _setMyCaps(Capabilities? c) {
    _baseCaps = c;
    _publishCaps();
  }

  /// E-stim is offered while the box is connected, the wearer has calibrated, and it isn't Off: by
  /// asking only, never open.
  Capabilities? _withEstim(Capabilities? c) =>
      Capabilities.withEstim(c, ready: phoneEstim?.ready ?? false, on: permissions.rules.policy(RuleClass.estim) != Policy.off);

  void _publishCaps({bool force = false}) {
    // Nothing is offered while a session's view is open: our toys are the Guide's alone
    final c = inVesselView ? null : _withEstim(_baseCaps);
    if (c == myCaps && !force) return;
    myCaps = c;
    _capsSentTo.clear();
    final m = mumble;
    if (m != null) _advertiseCaps(m);
    notifyListeners();
  }

  /// Tell those on the server what we let others control: everyone as it
  /// changes, and each who comes.
  void _advertiseCaps(MumbleClient m) {
    final mine = m.mySession;
    if (m.state != MumbleState.connected || mine == null) return;
    if (_capsFor != m) {
      _capsFor = m;
      _capsSentTo.clear();
      _serverCaps.clear();
    }
    _capsSentTo.removeWhere((s) => !m.users.containsKey(s));
    _serverCaps.removeWhere((s, _) => !m.users.containsKey(s));
    final to = [for (final s in m.users.keys) if (s != mine && !_capsSentTo.contains(s)) s];
    if (to.isEmpty) return;
    _capsSentTo.addAll(to);
    m.sendPluginData(to, Capabilities.dataId, (myCaps ?? Capabilities.none).encode());
  }

  /// What someone lets others control, as they've said: on the server, or
  /// their board over direct comms. Null if they haven't (an older app or
  /// firmware).
  Capabilities? capabilitiesOf({MumbleUser? user, NearbyBoard? board}) =>
      (user == null ? null : _serverCaps[user.session]) ?? board?.caps;

  void _onDirectSound(DirectSound d) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final b = nearby[d.sender];
    if (b != null && personOfBoard(b).muted) return;
    // Its seq wraps at 65536: count on past that, in the server's 10 ms frames
    final prev = _directSeq[d.sender];
    int counted;
    if (prev == null || d.first) {
      counted = d.seq;
    } else {
      var delta = (d.seq - prev.$1) & 0xFFFF;
      if (delta >= 0x8000) delta -= 0x10000;
      counted = prev.$2 + delta;
    }
    _directSeq[d.sender] = (d.seq, counted);
    final heard = _audible(directSession(d.sender), d.alone);
    _logVoice(directSession(d.sender), d.alone, heard);
    _heard(directSession(d.sender), d.last, alone: d.alone);
    if (!heard) return;
    if (talkTo.kind == TalkTo.direct) voiceResponder.heard(directSession(d.sender), direct: true, opus: d.opus, last: d.last);
    _audio.start();
    mixer.receive(directSession(d.sender), counted * 2, d.opus, d.last, now, extraMs: _directExtraMs);
    _logDirect(now);
  }

  /// A talker's name, whether they're on the server or heard directly.
  String talkerName(int session) {
    if (isDirectSession(session)) {
      for (final b in nearby.values) {
        if (directSession(b.id) == session) return b.name;
      }
      return 'Nearby';
    }
    return mumble?.users[session]?.name ?? '?';
  }

  // ----- Who talking goes to -----

  /// Who talking goes to: our channel on the server, our direct channel, or
  /// one person, by who they are. Kept for next time. Firmware from before
  /// commVersion 11 can't talk to one person: it talks to the server's
  /// channel meanwhile.
  TalkTarget get talkTo => _talkTo.kind == TalkTo.person && board.status != null && !boardTalksTo
      ? const TalkTarget.server()
      : _talkTo;
  TalkTarget _talkTo = const TalkTarget.server();

  /// The firmware takes who to talk to (commVersion 11); before it, only
  /// which channel, as "talk on" the server or direct comms.
  bool get boardTalksTo => (board.status?.version ?? 0) >= commVersionTalkTo;

  /// Whether talking can go to one person alone: the unit's firmware takes
  /// it, or there's no unit and the phone's mic talks.
  bool get canTalkToPerson => phoneMicTalks || boardTalksTo;

  Future<void> setTalkTo(TalkTarget t) async {
    _talkTo = _picked = t;
    await _prefs?.setString('talkTo', t.pref);
    _updateBoardScreen();
    notifyListeners();
  }

  /// What was picked to talk to, which [talkTo] goes back to once it's
  /// there again after standing in for it.
  TalkTarget? _picked;

  /// Whether talking to it is there to pick: the server's channel while
  /// connected, the direct channel while direct's on, someone while
  /// there's a call with them.
  bool _talkable(TalkTarget t) => switch (t.kind) {
        TalkTo.server => _serverUp,
        TalkTo.direct => _directOn,
        TalkTo.person => calls.containsKey(t.personId),
      };

  DateTime _deafSentAt = DateTime(0);

  /// On the server we hear it only while talking to it (or to one person
  /// over it), so we're deafened otherwise: the rest then don't count us
  /// as there, and wonder less why nobody answers.
  void _syncDeaf() {
    final m = mumble;
    if (m == null || m.state != MumbleState.connected || m.mySession == null || m.users[m.mySession] == null) return;
    final t = talkTo;
    final hears = t.kind == TalkTo.server || (t.kind == TalkTo.person && talkRoute != TalkRoute.direct);
    if (m.iAmDeaf == !hears) return;
    final now = DateTime.now();
    if (now.difference(_deafSentAt).inSeconds < 2) return;   // till the server's answered
    _deafSentAt = now;
    m.setSelfDeaf(!hears);
  }

  /// What's picked went (the server disconnected, direct went off): talk
  /// to the first that's there, the server's channel, then direct, or to
  /// nothing if neither is; and back to what was picked once it's there
  /// again. Every tenth of a second, with the rest.
  void _fixTalkTo() {
    _syncDeaf();
    final picked = _picked ?? _talkTo;
    TalkTarget? next;
    if (_talkable(picked)) {
      if (_talkTo != picked) next = picked;
    } else if (!_talkable(_talkTo)) {
      for (final t in const [TalkTarget.server(), TalkTarget.direct()]) {
        if (_talkable(t)) {
          next = t;
          break;
        }
      }
    }
    if (next == null || next == _talkTo) return;
    _talkTo = next;
    _updateBoardScreen();
    notifyListeners();
  }

  /// Whether talking would reach who it's for now, and how: null if nobody
  /// would hear it. One person goes over direct comms if their board's
  /// about, as the board decides, else over the server.
  TalkRoute? get talkRoute {
    final m = mumble;
    switch (talkTo.kind) {
      case TalkTo.server:
        return _serverUp && m!.channelListeners.isNotEmpty ? TalkRoute.server : null;
      case TalkTo.direct:
        return _directOn && directListeners.isNotEmpty ? TalkRoute.direct : null;
      case TalkTo.person:
        final id = talkTo.personId!;
        if (!(calls[id]?.connected ?? false)) return null;     // not till they've answered
        final b = directBoard(id);
        if (b != null && b.key != null && boardTalksTo && _pairKeys.containsKey(Identity.idOf(b.key!))) {
          return TalkRoute.direct;
        }
        return serverUser(id) != null ? TalkRoute.server : null;
    }
  }

  bool get _directOn => board.state == BoardState.connected && (boardSettings?.direct?.on ?? false);

  /// What talking goes to, by name: the channel's, or the person's.
  String get talkToName => switch (talkTo.kind) {
        TalkTo.server => mumble?.channels[mumble?.myChannel] ?? 'Server',
        TalkTo.direct => switch (boardSettings?.direct) {
            final d? => d.keyed ? d.group : 'Open channel',
            null => 'Direct',
          },
        TalkTo.person => people[talkTo.personId!]?.name ?? '?',
      };

  Uint8List? _sentTalkTo;
  int? _sentTalkOn;       // to firmware before commVersion 11

  /// Tell the board who talking goes to, when it changes; and the server who
  /// to whisper to, ahead of talking, as it's set over TCP and the voice may
  /// go over UDP.
  void _sendTalkTo() {
    final t = talkTo;
    // One person, once they've answered: till then, nobody, so the board
    // refuses to talk
    final inCall = t.kind == TalkTo.person && (calls[t.personId!]?.connected ?? false);
    final u = inCall ? serverUser(t.personId!) : null;
    if (!boardTalksTo) {
      // Older firmware: the channel, as talking on the server or direct
      final on = t.kind == TalkTo.direct ? 1 : 0;
      if (boardSettings != null && boardSettings!.talkOn != on && _sentTalkOn != on) {
        _sentTalkOn = on;
        _boardSettingsRequest('POST', '?talk=$on');
      }
      return;
    }
    final msg = talkToMessage(t.kind,
        key: t.kind == TalkTo.person
            ? (inCall ? people[t.personId!]?.key : null) ?? Uint8List(Identity.keyLength)
            : null,
        onServer: u != null,
        name: talkToName);
    if (_sentTalkTo == null || !listEquals(msg, _sentTalkTo)) {
      _sentTalkTo = msg;
      board.send(msg);
    }
  }

  /// The server's told who to whisper to, ahead of talking, as it's set
  /// over TCP and the voice may go over UDP: one person once they've
  /// answered, else our channel. With a unit or without.
  void _updateWhisper() {
    final t = talkTo;
    final inCall = t.kind == TalkTo.person && (calls[t.personId!]?.connected ?? false);
    final u = inCall ? serverUser(t.personId!) : null;
    mumble?.whisperTo(u == null ? null : [u.session]);
  }

  // ----- Keys shared with one other, for talking to them alone directly -----

  /// Made as their boards are heard, by their key's id; and those the board
  /// has, in the order they were first heard, the oldest going once there
  /// are more than it keeps.
  final Map<String, (Uint8List, Uint8List)> _pairKeys = {};   // their public key, and the one we share
  final Set<String> _pairsMaking = {};
  final List<String> _pairsWanted = [];
  String? _sentPairs;

  void _sendPairs() {
    final me = identity;
    if (me == null || !boardTalksTo) return;
    for (final b in nearby.values) {
      final key = b.key;
      if (key == null) continue;
      final id = Identity.idOf(key);
      if (!_pairsWanted.contains(id)) _pairsWanted.add(id);
      if (!_pairKeys.containsKey(id) && _pairsMaking.add(id)) {
        me.pairKey(key).then((k) {
          // None for this key (our own, on another unit, or not a key): it stays marked as tried, or
          // _updateBoardScreen would ask again straight away, and again, without end.
          if (k == null) return;
          _pairsMaking.remove(id);
          _pairKeys[id] = (key, k);
          _updateBoardScreen();
        });
      }
    }
    while (_pairsWanted.length > _pairsMax) {
      _pairsWanted.removeAt(0);
    }
    final pairs = [for (final id in _pairsWanted) ?_pairKeys[id]];
    final now = pairs.map((p) => Identity.idOf(p.$1)).join(',');
    if (now != _sentPairs) {
      _sentPairs = now;
      for (final m in pairsMessages(pairs, board.maxWrite)) {
        board.send(m);
      }
    }
  }

  static const _pairsMax = 12;    // DIRECT_PAIRS_MAX

  /// Lets a test make the pairs' keys without a unit's screen to update.
  @visibleForTesting
  void sendPairs() => _sendPairs();

  // ----- Developer options (hidden till the app's version is tapped) -----

  /// Whether Setup shows them. Kept for next time.
  bool developerOptions = false;

  Future<void> setDeveloperOptions(bool on) async {
    developerOptions = on;
    await _prefs?.setBool('developerOptions', on);
    if (!on) {
      await setVoiceResponder(false);
      await setTextResponder(false);
    }
    notifyListeners();
  }

  /// Texts echoed back where they came, and commands taken in private ones
  /// (text_responder.dart).
  late final textResponder = TextResponder(this);

  Future<void> setTextResponder(bool on) async {
    textResponder.on = on;
    await _prefs?.setBool('textResponder', on);
    notifyListeners();
  }

  Future<void> setTextEcho(bool on) async {
    textResponder.echo = on;
    await _prefs?.setBool('textEcho', on);
    notifyListeners();
  }

  /// Texts typed here lately (not the responder's), so a responder doesn't
  /// echo another's echo of ours.
  final Map<String, int> _sentTexts = {};
  static const _sentTextsFor = 60000;   // ms

  bool sentLately(String text) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _sentTexts.removeWhere((_, at) => now - at > _sentTextsFor);
    return _sentTexts.containsKey(text);
  }

  /// Each transmission heard on the channel talked to, sent back a second
  /// after it ends (auto_responder.dart). Not in a call.
  late final voiceResponder = VoiceResponder(_responderSend)..onChange = notifyListeners;

  Future<void> setVoiceResponder(bool on) async {
    voiceResponder.on = on;
    await _prefs?.setBool('voiceResponder', on);
    notifyListeners();
  }

  /// Whether the voice responder can send back over direct comms: the
  /// board's firmware takes our voice for it.
  bool get boardTakesDirectVoice => _directOn && (board.status?.version ?? 0) >= commVersionDirectVoice;

  /// A packet of the voice responder's: to the server as ours, or to the
  /// board to send over direct comms. Not while we're talking ourselves.
  Future<bool> _responderSend(bool direct, Uint8List opus, {required bool first, required bool last}) async {
    if (hushed) return false;
    if (direct) {
      if (!boardTakesDirectVoice) return false;
      return board.sendFast(directVoiceMessage(opus, first: first, last: last), tries: 3, wait: const Duration(milliseconds: 5));
    }
    final m = mumble;
    if (m == null || m.state != MumbleState.connected || _sendingToServer) return false;
    m.sendVoice(_seq, opus, last: last);
    _seq += max(1, opusPacketMs(opus) ~/ 10);
    return true;
  }

  // ----- Power saving (experimental) -----

  bool get stopAudioWhenIdle => _audio.stopWhenIdle;

  Future<void> setStopAudioWhenIdle(bool on) async {
    _audio.stopWhenIdle = on;
    await _prefs?.setBool('powerIdleAudio', on);
    notifyListeners();
  }

  Future<void> setHoldWakeLock(bool on) async {
    holdWakeLock = on;
    await _prefs?.setBool('powerWakeLock', on);
    await applyBackgroundLocks();
    await _updateBackground();
    notifyListeners();
  }

  Future<void> setHoldWifiLock(bool on) async {
    holdWifiLock = on;
    await _prefs?.setBool('powerWifiLock', on);
    await applyBackgroundLocks();
    await _updateBackground();
    notifyListeners();
  }

  // ----- HiveSight view power saving (experimental) -----

  /// What the Vessel view (a recording or a session, on this phone) does to save power; it reads them
  /// from the saved settings as it opens, so a change shows from the next time it opens.
  HiveSightPower hsPower = const HiveSightPower();

  Future<void> setHiveSightPower(HiveSightPower p) async {
    hsPower = p;
    final prefs = _prefs;
    if (prefs != null) await p.save(prefs);
    notifyListeners();
  }

  // ----- Switching off when forgotten -----

  /// Minutes without anything happening (the app not on screen, nobody
  /// talking, no texts) after which HiveMind switches itself off, so a
  /// forgotten app doesn't run the battery down. 0: never.
  int autoOffMinutes = 0;
  int _lastActiveMs = DateTime.now().millisecondsSinceEpoch;

  Future<void> setAutoOffMinutes(int minutes) async {
    autoOffMinutes = minutes;
    _lastActiveMs = DateTime.now().millisecondsSinceEpoch;
    await _prefs?.setInt('autoOffMinutes', minutes);
    notifyListeners();
  }

  void _checkAutoOff(int now) {
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed || talking.isNotEmpty || sendingNow) {
      _lastActiveMs = now;
      return;
    }
    if (autoOffMinutes <= 0 || now - _lastActiveMs < autoOffMinutes * 60000) return;
    _lastActiveMs = now;
    if (_serverWanted) unawaited(disconnectServer());
    if (board.state != BoardState.off) unawaited(disconnectBoard());
  }

  // ----- Tones for talking -----

  /// Two short notes up as talking starts, and down as it ends, in the
  /// headphones, for push to talk (not voice mode). Kept for next time.
  bool talkTones = true;

  /// Whether toys connected by hand come back by themselves when turned on, on the phone and on the
  /// unit (it costs some battery to look for them). The app keeps it and tells the unit. On to start with.
  bool autoReconnectToys = true;
  bool? _autoToysSent;

  Future<void> setAutoReconnectToys(bool on) async {
    autoReconnectToys = on;
    phoneToys.autoReconnect = on;
    await _prefs?.setBool('autoReconnectToys', on);
    _syncAutoToys();
    notifyListeners();
  }

  /// The unit has it as it's set here.
  void _syncAutoToys() {
    if (board.state != BoardState.connected || _autoToysSent == autoReconnectToys) return;
    _autoToysSent = autoReconnectToys;
    board.request('POST', '/api/autotoys?on=${autoReconnectToys ? 1 : 0}').catchError((_) => RemoteAnswer(0, ''));
  }

  Future<void> setTalkTones(bool on) async {
    talkTones = on;
    await _prefs?.setBool('talkTones', on);
    notifyListeners();
  }

  /// A transmission started, ended or was refused: tones for it. Refused,
  /// a low buzz, whatever's set, as nobody hears you; but none of them for
  /// voice mode, which starts at each word.
  void _onTalked(Talked t) {
    if (t.byVoice) return;
    final Int16List tone;
    switch (t.what) {
      case Talked.refused:
        tone = mixer.refusedTone();
      case Talked.started || Talked.ended:
        if (!talkTones && !headsetTalking) return;   // the headphones' button always has them
        tone = mixer.chirp(rising: t.what == Talked.started, level: 0.12);
      default:
        return;
    }
    _audio.start();
    mixer.playTone(tone);
  }

  // ----- Sounds on the unit (unit_sounds.dart) -----

  /// The sound file picked for each event, by its name on the SD card.
  /// Kept for next time.
  final Map<UnitSoundEvent, String> unitSounds = {};
  final Map<UnitSoundEvent, int> _unitSoundAt = {};
  final Map<int, int> _lastHeardUnit = {};      // boards heard over direct, by id: when last
  int _directSinceMs = 0;
  bool _directWasOn = false;

  /// The unit's sound files, by name, as it lists them; null till asked.
  List<String>? _unitTracks;

  /// A board newly there, or direct newly on, hears everyone about at once:
  /// none of them counts as new for a little while.
  void _checkDirectSince() {
    final on = board.state == BoardState.connected && (boardSettings?.direct?.on ?? false);
    if (on && !_directWasOn) _directSinceMs = DateTime.now().millisecondsSinceEpoch;
    _directWasOn = on;
  }

  /// Whether the unit can play them: it has a speaker and the sound player.
  bool get unitCanPlay =>
      board.state == BoardState.connected && board.status != null && (boardSettings?.hasSpeaker ?? false);

  /// The unit's sound files, asked for again if [fresh]: the SD card's, not
  /// the sounds others sent, which come after them.
  Future<List<String>> unitTracks({bool fresh = false}) async {
    if (!fresh && _unitTracks != null) return _unitTracks!;
    try {
      final a = await board.request('GET', '/api/tracks');
      if (a.status == 200) {
        final v = jsonDecode(a.body) as Map<String, dynamic>;
        final all = [for (final t in v['tracks'] as List<dynamic>? ?? const []) t as String];
        final sent = ((v['sent'] as num?)?.toInt() ?? 0).clamp(0, all.length);
        _unitTracks = all.sublist(0, all.length - sent);
      }
    } catch (_) {}
    return _unitTracks ?? const [];
  }

  Future<void> setUnitSound(UnitSoundEvent e, String? track) async {
    if (track == null) {
      unitSounds.remove(e);
    } else {
      unitSounds[e] = track;
    }
    await _prefs?.setString('unitSounds', jsonEncode({for (final s in unitSounds.entries) s.key.name: s.value}));
    notifyListeners();
  }

  /// Play a sound file on the unit, once, by name.
  Future<void> chimeOnUnit(String track) async {
    if (!unitCanPlay) return;
    final i = (await unitTracks()).indexOf(track);
    if (i >= 0) await board.request('POST', '/api/sound?chime=$i');
  }

  /// Stop a sound the unit's playing for something, part way.
  Future<void> stopChimeOnUnit() async {
    if (unitCanPlay) await board.request('POST', '/api/sound?chimestop=1');
  }

  /// Whether the unit's playing one of those sounds just now; null if it
  /// couldn't be asked.
  Future<bool?> unitChiming() async {
    try {
      final a = await board.request('GET', '/api/chime');
      if (a.status != 200) return null;
      return (jsonDecode(a.body) as Map<String, dynamic>)['chime'] == 1;
    } catch (_) {
      return null;
    }
  }

  /// Something happened: its sound on the unit, if one's picked, and not
  /// just played for the same.
  void playUnitSound(UnitSoundEvent e) {
    final track = unitSounds[e];
    if (track == null || !unitCanPlay || hushed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - (_unitSoundAt[e] ?? 0) < unitSoundGapMs) return;
    _unitSoundAt[e] = now;
    chimeOnUnit(track).catchError((_) {});
  }

  // ----- Whose voice is heard -----

  /// Only the one talked to is heard: the server's channel, the direct
  /// channel, or the person we're in a call with, so it's clear who's to be
  /// answered. [alone] is a voice for us alone (whispered, or sealed with
  /// our pair's key).
  bool _audible(int session, bool alone) {
    final t = talkTo;
    switch (t.kind) {
      case TalkTo.server:
        return !isDirectSession(session) && !alone;
      case TalkTo.direct:
        return isDirectSession(session) && !alone;
      case TalkTo.person:
        return alone && _personOfSession(session) == t.personId && (calls[t.personId!]?.connected ?? false);
    }
  }

  /// Each transmission as it starts: who, whether to us alone, and whether
  /// it's played, in `adb logcat -s flutter`.
  void _logVoice(int session, bool alone, bool heard) {
    if (_heardAt.containsKey(session)) return;
    debugPrint('voice: ${talkerName(session)}${alone ? ' (alone)' : ''} '
        '${heard ? 'played' : 'not played'}, talking to ${talkTo.pref}');
  }

  /// Who a talker is, by who they are, on the server or heard directly.
  String? _personOfSession(int session) {
    if (isDirectSession(session)) {
      for (final b in nearby.values) {
        if (directSession(b.id) == session) return personOfBoard(b).id;
      }
      return null;
    }
    final u = mumble?.users[session];
    return u == null ? null : personOfUser(u).id;
  }

  // ----- Calls (calls.dart) -----

  /// Calls, by who with: ringing, answered, or ours ringing at theirs.
  final Map<String, Call> calls = {};

  /// Calls not answered, by who from, shown by their name till seen to.
  late final MissedCalls missedCalls = MissedCalls((json) => _prefs?.setString('missedCalls', json));

  /// Ring in the headphones too, with this tone (calls.dart's ringTones).
  /// Kept for next time.
  bool ringInHeadphones = true;
  String ringTone = 'chirp';

  /// Someone's started calling: for the app to show it, wherever it is.
  final _incomingCalls = StreamController<Call>.broadcast();
  Stream<Call> get incomingCalls => _incomingCalls.stream;

  /// What happened to a call, to say: declined, no answer, ended.
  final _callNotices = StreamController<String>.broadcast();
  Stream<String> get callNotices => _callNotices.stream;

  Timer? _callTimer;
  late final CallTones _callTones = CallTones(mixer.sampleRate);

  /// Talked to before a call, to go back to after it.
  TalkTarget? _beforeCall;

  /// The same signal comes over the server and directly: once.
  final Map<String, int> _callSignalsSeen = {};

  /// A tone in the headphones as a text comes in. Kept for next time.
  bool textTone = true;

  Future<void> setTextTone(bool on) async {
    textTone = on;
    await _prefs?.setBool('textTone', on);
    notifyListeners();
  }

  /// Play the text tone, to hear what it's like.
  void previewTextTone() => _tone(_callTones.text());

  /// A tone in the headphones when something needs seeing to: a permission
  /// request. Kept for next time.
  bool attentionTone = true;

  Future<void> setAttentionTone(bool on) async {
    attentionTone = on;
    await _prefs?.setBool('attentionTone', on);
    notifyListeners();
  }

  void previewAttentionTone() => _tone(_callTones.attention());

  Future<void> setRing({bool? headphones, String? tone}) async {
    if (headphones != null) {
      ringInHeadphones = headphones;
      await _prefs?.setBool('ringInHeadphones', headphones);
    }
    if (tone != null && ringTones.containsKey(tone)) {
      ringTone = tone;
      await _prefs?.setString('ringTone', tone);
    }
    notifyListeners();
  }

  /// Play the ring tone, to hear what it's like.
  void previewRing(String tone) => _tone(_callTones.ring(tone));

  /// Play a call tone by name, for the developer commands: false if there's
  /// no such tone.
  bool playCallTone(String name) {
    final t = switch (name) {
      'ringback' => _callTones.ringBack(),
      'ring' => _callTones.ring(ringTone),
      'connected' => _callTones.connected(),
      'ended' => _callTones.ended(),
      'text' => _callTones.text(),
      _ => null,
    };
    if (t == null) return false;
    _tone(t);
    return true;
  }

  void _tone(Int16List t) {
    _audio.start();
    mixer.playTone(t);
  }

  /// Whether someone can be called: they've a key to sign for, and are on
  /// the server or nearby. Null if they can, or why not.
  String? whyNotCall(String personId) {
    if (hushed) return 'Not during a HiveSight session';
    final name = people[personId]?.name ?? 'They';
    if (serverUser(personId) == null && directBoard(personId) == null) return '$name is out of reach';
    if (isPlainMumble(personId)) return null;     // a whisper line
    if (_keyOf(personId) == null) return "$name can't take calls: their unit's firmware needs updating";
    if (identity == null) return "Calls need this phone's identity, which couldn't be made";
    return null;
  }

  /// Someone on the server with plain Mumble, not the app: no key of
  /// theirs to sign for, so no ringing; a call with them is a whisper line.
  bool isPlainMumble(String personId) => _keyOf(personId) == null && serverUser(personId) != null;

  /// Call someone: their app rings, and talking goes to them once they
  /// answer. Returns why not, or null.
  String? startCall(String personId) {
    final c = calls[personId];
    if (c != null) {
      if (c.state == CallState.ringing) answerCall(personId);
      _goToCall(personId);
      return null;
    }
    final why = whyNotCall(personId);
    if (why != null) return why;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (isPlainMumble(personId)) {
      // Their Mumble can't ring: the line's open at once, whispered
      calls[personId] = Call(personId, 0, CallState.connected, outgoing: true, nowMs: now, plain: true);
      _clearMissed(personId);
      _tone(_callTones.connected());
      _goToCall(personId);
      return null;
    }
    final call = calls[personId] = Call(personId, Random().nextInt(0x7FFFFFFF), CallState.calling, outgoing: true, nowMs: now)
      ..lastSentMs = now;
    _clearMissed(personId);
    _sendCall(personId, CallOp.ring, call.id);
    _tone(_callTones.ringBack());
    _goToCall(personId);
    return null;
  }

  /// Answer someone ringing.
  void answerCall(String personId) {
    final c = calls[personId];
    if (c == null || c.state != CallState.ringing) return;
    c
      ..state = CallState.connected
      ..lastHeardMs = DateTime.now().millisecondsSinceEpoch;
    _sendCall(personId, CallOp.answer, c.id);
    notifier.clearCall(personId);
    mixer.stopTones();
    _tone(_callTones.connected());
    _clearMissed(personId);
    _goToCall(personId);
  }

  /// Hang up, decline, or give up calling.
  void endCall(String personId) {
    final c = calls.remove(personId);
    if (c == null) return;
    _sendCall(personId, c.state == CallState.ringing ? CallOp.decline : CallOp.hangup, c.id);
    notifier.clearCall(personId);
    mixer.stopTones();
    _callOver(personId, null);
  }

  /// Who we're talking to in a call just now, if we are: a call coming in
  /// meanwhile is call waiting.
  String? get inCallWith {
    final t = talkTo;
    return t.kind == TalkTo.person && (calls[t.personId!]?.connected ?? false) ? t.personId : null;
  }

  /// Missed calls from someone, seen to.
  void _clearMissed(String personId) {
    if (missedCalls.clear(personId)) {
      notifier.clearMissed(personId);
      notifyListeners();
    }
  }

  void clearMissed(String personId) => _clearMissed(personId);

  /// Talk to them, from whatever was talked to before.
  void _goToCall(String personId) {
    if (talkTo.kind != TalkTo.person) _beforeCall = talkTo;
    setTalkTo(TalkTarget.person(personId));
  }

  /// A call's over: back to the channel talked to before, if it was being
  /// talked to, and say why if there's a [why].
  void _callOver(String personId, String? why) {
    if (talkTo.kind == TalkTo.person && talkTo.personId == personId) {
      setTalkTo(_beforeCall ?? const TalkTarget.server());
    }
    if (why != null) _callNotices.add(why);
    _updateBoardScreen();
    notifyListeners();
  }

  /// A call's signal, signed for them alone, over both ways that reach them.
  void _sendCall(String personId, int op, int id) =>
      _sendToOne(personId, OthersCommand.callSignal(op, id));

  /// A command for one person alone, signed for them, both ways that reach
  /// them. False if neither does, or they've no key.
  bool _sendToOne(String personId, OthersCommand what) {
    final key = _keyOf(personId);
    if (key == null) return false;
    final cmd = newCommand(what).withScope(OthersCommand.scopeOne);
    final u = serverUser(personId);
    final b = directBoard(personId);
    final direct = b != null && b.key != null && boardTakesCommands;
    if (u != null) _toServer(mumble!, cmd, [u.session], theirKey: key);
    if (direct) _toDirect(cmd, to: b);
    return u != null || direct;
  }

  // ----- Invitations to a direct channel (invites.dart) -----

  /// Someone's invited us: for the app to ask whether to join.
  final _invitations = StreamController<Invitation>.broadcast();
  Stream<Invitation> get invitations => _invitations.stream;
  final Map<String, int> _invitesSeen = {};

  /// The direct channel the board's on, if it's one with a passphrase kept
  /// here, to invite others to.
  DirectGroup? get invitableGroup {
    final d = board.state == BoardState.connected ? boardSettings?.direct : null;
    if (d == null || !d.keyed) return null;
    for (final g in groups) {
      if (g.id == d.id) return g;
    }
    return null;
  }

  /// Whether they can be invited: null if they can, or why not.
  String? whyNotInvite(String personId) {
    final name = people[personId]?.name ?? 'They';
    if (serverUser(personId) == null && directBoard(personId) == null) return '$name is out of reach';
    if (_keyOf(personId) == null) return "$name's app or firmware can't take invitations";
    return null;
  }

  /// Invite them to [g]: they're asked, and join without its passphrase.
  /// Returns why not, or null once it's gone.
  Future<String?> invite(String personId, DirectGroup g) async {
    final why = whyNotInvite(personId);
    if (why != null) return why;
    final pair = await identity?.pairKey(_keyOf(personId)!);
    if (pair == null) return "Couldn't make a key for them";
    final sealed = await sealInvitation(pair, g.name, g.passphrase, g.channel, g.longRange);
    if (sealed == null) return "That channel's name and passphrase are too long to send";
    if (!_sendToOne(personId, OthersCommand.inviteTo(sealed))) return '${people[personId]?.name} is out of reach';
    conversations.add(personConversation(personId),
        ConversationEntry(from: '', mine: true, kind: ConversationEntry.text, body: 'Invited to the direct channel ${g.name}'));
    return null;
  }

  Future<void> _onInvitation(KnownPerson who, Uint8List sealed) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    _invitesSeen.removeWhere((_, at) => now - at > 30000);
    final tag = base64Encode(sealed.sublist(0, sealed.length < 12 ? sealed.length : 12));
    if (_invitesSeen.putIfAbsent(tag, () => now) != now) return;     // the other way's copy
    final key = who.key;
    final pair = key == null ? null : await identity?.pairKey(key);
    if (pair == null) return;
    final got = await openInvitation(pair, sealed);
    if (got == null) {
      debugPrint('invitation from ${who.name}: not one for us');
      return;
    }
    final (name, passphrase, channel, longRange) = got;
    final c = personConversation(who.id);
    conversations.add(c, ConversationEntry(
        from: who.name, who: who.id, mine: false, kind: ConversationEntry.text,
        body: 'Invited you to the direct channel $name'));
    _notifyText(c);
    _invitations.add(Invitation(who.id, who.name, name, passphrase, channel, longRange));
  }

  // ----- Invitations to the server (server_invites.dart) -----

  /// Ours, to send: the server set up here, or null if there's none.
  ServerInvite? get serverInvite =>
      server.host.isEmpty ? null : ServerInvite(server.host, server.port, server.password);

  /// Whether a conversation can be sent an invitation to our server: any,
  /// over direct comms or the server, with a server set up here.
  bool canInviteToServer(Conversation c) => serverInvite != null;

  /// Whether what goes to a conversation can be read by anyone nearby: the
  /// open direct channel, which nothing's encrypted on, and one person
  /// reached over it (as a text goes both ways, over the server too).
  bool readableNearby(Conversation c) {
    final d = boardSettings?.direct;
    if (d == null || d.keyed) return false;
    return switch (c.kind) {
      ConversationKind.direct || ConversationKind.everyone => _directUp,
      ConversationKind.person => directBoard(personOf(c)) != null,
      ConversationKind.server => false,
    };
  }

  /// Send them an invitation to our server, as a text. False if it
  /// couldn't go.
  bool inviteToServer(Conversation c) {
    final i = serverInvite;
    if (i == null || !canInviteToServer(c)) return false;
    return sendText(c, i.text, typed: false);
  }

  /// Whether we're on [i]'s server already, or joining it.
  bool joinedServer(ServerInvite i) =>
      _serverWanted && server.host == i.host && server.port == i.port && server.password == i.password;

  /// Join the server [i] is for: set up for it, in place of the one before,
  /// and connected. Returns why not, or null once it's connecting.
  Future<String?> joinServer(ServerInvite i) async {
    if (server.username.isEmpty) return 'Give yourself a name first, in Setup → Identity';
    if (joinedServer(i)) return null;
    final changed = server.host != i.host || server.port != i.port || server.password != i.password;
    final known = savedServers.where((k) => k.host == i.host && k.port == i.port);
    await saveServer(
        ServerSettings(
            host: i.host, port: i.port, username: server.username, password: i.password, name: known.isEmpty ? '' : known.first.name),
        bufferMs);
    if (changed && _serverWanted) await disconnectServer(forGood: false);
    await connectServer();
    return null;
  }

  void _onCallSignal(KnownPerson who, Uint8List data) {
    if (data.length < 5) return;
    final op = data[0];
    final id = data[1] | (data[2] << 8) | (data[3] << 16) | (data[4] << 24);
    final now = DateTime.now().millisecondsSinceEpoch;
    _callSignalsSeen.removeWhere((_, at) => now - at > 2000);
    if (_callSignalsSeen.putIfAbsent('${who.id}:$op:$id', () => now) != now) return;
    final name = who.name;
    var c = calls[who.id];
    if (c != null && c.id == id) c.lastHeardMs = now;
    switch (op) {
      case CallOp.ring:
        if (c != null && c.id == id) {
          if (c.connected) _sendCall(who.id, CallOp.answer, id);    // our answer was lost
          break;
        }
        if (c != null && c.outgoing && c.state == CallState.calling) {
          // Both called at once: take theirs, answered
          calls[who.id] = c = Call(who.id, id, CallState.connected, outgoing: false, nowMs: now);
          _sendCall(who.id, CallOp.answer, id);
          mixer.stopTones();
          _tone(_callTones.connected());
          _goToCall(who.id);
          break;
        }
        calls[who.id] = c = Call(who.id, id, CallState.ringing, outgoing: false, nowMs: now);
        if (hushed) {
          // A HiveSight session: turned down, and kept as missed (once: their app rings again
          // every few seconds till it hears), with nothing to say so meanwhile
          _sendCall(who.id, CallOp.decline, id);
          calls.remove(who.id);
          if (_heldCalls.add('${who.id}:$id')) missedCalls.add(who.id);
          break;
        }
        final busyWith = inCallWith;
        notifier.showCall(who.id, name, avatarOf(who.id),
            inCallWith: busyWith == null ? null : people[busyWith]?.name ?? '?');
        if (busyWith != null) {
          _tone(_callTones.waiting());
        } else if (ringInHeadphones) {
          _tone(_callTones.ring(ringTone));
        }
        _incomingCalls.add(c);
        playUnitSound(UnitSoundEvent.call);
      case CallOp.answer:
        if (c != null && c.id == id && c.state == CallState.calling) {
          c.state = CallState.connected;
          mixer.stopTones();
          _tone(_callTones.connected());
        }
      case CallOp.decline || CallOp.hangup:
        if (c == null || c.id != id) break;
        calls.remove(who.id);
        notifier.clearCall(who.id);
        mixer.stopTones();
        if (!c.outgoing && c.state == CallState.ringing) {
          _missed(c);
          break;
        }
        if (c.connected || c.outgoing) _tone(_callTones.ended());
        _callOver(who.id, c.connected ? 'Call with $name ended' : '$name declined the call');
        return;
      case CallOp.hold:
        if (c != null && c.id == id && c.connected) {
          c.theyHoldMs = now;
          if (talkTo.kind == TalkTo.person && talkTo.personId == who.id) _tone(_callTones.hold());
        }
      case CallOp.resume:
        if (c != null && c.id == id) c.theyHoldMs = null;
    }
    _updateBoardScreen();
    notifyListeners();
  }

  /// Someone's call that wasn't answered.
  void _missed(Call c) {
    calls.remove(c.personId);
    notifier.clearCall(c.personId);
    missedCalls.add(c.personId);
    final name = people[c.personId]?.name ?? '?';
    notifier.showMissed(c.personId, name, missedCalls[c.personId]?.$1 ?? 1, avatarOf(c.personId));
    _callOver(c.personId, 'Missed call from $name');
  }

  /// Every second: ring again, give up, say we're away, notice they've gone.
  void _callTick() {
    if (calls.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final c in calls.values.toList()) {
      final here = talkTo.kind == TalkTo.person && talkTo.personId == c.personId;
      final name = people[c.personId]?.name ?? '?';
      switch (c.state) {
        case CallState.calling:
          if (now - c.startedMs > CallTiming.giveUpMs) {
            calls.remove(c.personId);
            _sendCall(c.personId, CallOp.hangup, c.id);
            _tone(_callTones.ended());
            _callOver(c.personId, 'No answer from $name');
            continue;
          }
          if (now - c.lastSentMs >= CallTiming.resendMs) {
            c.lastSentMs = now;
            _sendCall(c.personId, CallOp.ring, c.id);
            if (here) _tone(_callTones.ringBack());
          }
        case CallState.ringing:
          if (now - c.lastHeardMs > CallTiming.ringGoneMs) {
            _missed(c);
            continue;
          }
          // Call waiting while we're talking in another call; else the ring
          if (inCallWith != null) {
            if ((now - c.startedMs) % CallTiming.waitingEveryMs < 1000) _tone(_callTones.waiting());
          } else if (ringInHeadphones && (now - c.startedMs) % CallTiming.resendMs < 1000) {
            _tone(_callTones.ring(ringTone));
          }
        case CallState.connected:
          // Away, talking somewhere else: say so every few seconds, for
          // their hold beeps; and once back
          if (!here && now - c.lastSentMs >= CallTiming.holdEveryMs) {
            c
              ..lastSentMs = now
              ..holding = true;
            _sendCall(c.personId, CallOp.hold, c.id);
          } else if (here && c.holding) {
            c.holding = false;
            _sendCall(c.personId, CallOp.resume, c.id);
          }
          if (c.theyHoldMs != null && now - c.theyHoldMs! > CallTiming.holdGoneMs) {
            c.theyHoldMs = null;
            changed = true;
          }
          // Out of reach a while: it's over
          final reachable = serverUser(c.personId) != null || directBoard(c.personId) != null;
          if (reachable) {
            c.lostMs = null;
          } else if ((c.lostMs ??= now) < now - CallTiming.lostForMs) {
            calls.remove(c.personId);
            _tone(_callTones.ended());
            _callOver(c.personId, 'Call with $name dropped: out of reach');
            continue;
          }
      }
    }
    if (changed) notifyListeners();
  }

  // ----- Recording -----

  /// A sync beep to start a recording from the unit's mic (or not). Kept
  /// for next time.
  bool recordBeep = false;

  /// The voice effect recorded through, by name, or null for the one the
  /// mic has now ([recordEffectShown]). Comms are off while it records, so
  /// it's the recording's own, whether the speaker's or HiveMind's is set
  /// to another: the unit runs it on its speaker's effect while it records
  /// (commVersion 22), and the phone's mic on its own. Kept for next time.
  String? recordEffect;

  /// The effects there are to record through, from the mic that talks: the
  /// unit's, or the phone's (none on a platform without them).
  List<String> get recordEffects => phoneMicTalks
      ? (VoiceFx.available ? VoiceFx.presets : const [])
      : boardSettings?.voices ?? const [];

  /// The one it records through: [recordEffect], or else what the mic has
  /// now, the unit speaker's or the phone's (Natural, for none).
  String? get recordEffectShown {
    final list = recordEffects;
    if (list.isEmpty) return null;
    if (recordEffect != null && list.contains(recordEffect)) return recordEffect;
    final now = phoneMicTalks ? phoneVoice : (unitPreset != null && unitPreset! < list.length ? list[unitPreset!] : null);
    return now != null && list.contains(now) ? now : list.first;
  }

  Future<void> setRecordEffect(String? name) async {
    recordEffect = name;
    if (name == null) {
      await _prefs?.remove('recordEffect');
    } else {
      await _prefs?.setString('recordEffect', name);
    }
    notifyListeners();
  }

  /// Stop recording at [soundMaxMs], the longest a sound sent to others'
  /// speakers plays. Kept for next time.
  bool recordForSending = false;

  Recorder? _recorder;
  StreamSubscription<BoardSound>? _recordSub;
  Timer? _recordTick;
  bool _resumeServer = false;
  bool _resumeDirect = false;
  bool get recording => _recorder != null;
  Duration get recordingLength => _recorder?.length ?? Duration.zero;

  /// The recording's from the phone's mic (or the headset's), as Setup's
  /// Mic has it, not the unit's.
  bool recordingFromPhone = false;
  int _phoneVoiceBefore = -1;

  // ----- The unit's voice effect on its speaker, from its /api/state -----

  /// The speaker's preset, and whether it's playing the voice effect (Play
  /// on speaker); null till the unit's said, or without a speaker.
  int? unitPreset;
  bool? unitSpeakerOn;

  void _unitVoiceState(String json) {
    try {
      final v = (jsonDecode(json) as Map<String, dynamic>)['voice'] as Map<String, dynamic>?;
      final fitted = v != null && v['fitted'] == 1;
      final preset = fitted ? (v['preset'] as num?)?.toInt() : null;
      final on = fitted ? v['speaker'] == 1 : null;
      if (preset == unitPreset && on == unitSpeakerOn) return;
      unitPreset = preset;
      unitSpeakerOn = on;
      notifyListeners();
    } catch (_) {}
  }

  /// Play the voice effect on the unit's speaker, or not (its Play on
  /// speaker): off, it can't feed back into the mic.
  Future<void> setUnitSpeaker(bool on) async {
    unitSpeakerOn = on;
    notifyListeners();
    try {
      await board.request('POST', '/api/voice?speaker=${on ? 1 : 0}');
    } catch (_) {}
    _askBoardState();
  }

  /// How loud it is, as it records or would: the phone mic's level (after
  /// its effect), or the unit's ([watchRecordLevel]).
  ValueListenable<double> get recordLevel => (recording ? recordingFromPhone : phoneMicTalks) ? micLevel : unitLevel;

  /// The recording last made, and those before it.
  List<Recording> recordings = [];

  Future<void> setRecordOptions({bool? beep, bool? forSending}) async {
    if (beep != null) recordBeep = beep;
    if (forSending != null) recordForSending = forSending;
    await _prefs?.setBool('recordBeep', recordBeep);
    await _prefs?.setBool('recordForSending', recordForSending);
    notifyListeners();
  }

  Future<void> loadRecordings() async {
    recordings = await listRecordings();
    notifyListeners();
  }

  /// Start recording, from the mic that talks (Setup's Mic): the unit's,
  /// through its effect, or the phone's (or the headset's), through the
  /// phone's. Comms stop meanwhile (the server and direct comms), and start
  /// again afterwards. Returns why not, or null.
  Future<String?> startRecording() async {
    if (recording) return null;
    if (unitVoiceOn) return "The display unit's microphone is in use for HiveSight";
    final phone = phoneMicTalks;
    if (!phone) {
      if (board.state != BoardState.connected || board.status == null) return 'Connect to the board first';
      if (board.status!.version < 3) return "The board's firmware is too old to record";
    }
    holdToTalk(false);
    _resumeServer = _serverWanted;
    _resumeDirect = boardSettings?.direct?.on ?? false;
    if (_serverWanted) await disconnectServer(forGood: false);
    if (_resumeDirect) await setDirect(false);
    final r = _recorder = await Recorder.start(OpusVoiceDecoder(),
        limit: recordForSending ? const Duration(milliseconds: soundMaxMs) : null);
    recordingFromPhone = phone;
    final effect = recordEffectShown;
    if (phone) {
      // Through the recording's effect, the phone's own back after
      _phoneVoiceBefore = _phoneMic.voicePreset;
      if (effect != null) _phoneMic.voicePreset = VoiceFx.presets.indexOf(effect);
      _phoneMic.onAudio = r.addPcm;
      // The unit's speaker sounds the same, so it doesn't spoil it
      if (effect != null && board.state == BoardState.connected) {
        final list = boardSettings?.voices ?? const <String>[];
        await board.send(recordMessage(true, preset: list.indexOf(effect), speakerOnly: true));
      }
      if (!await startMicMeter('recording')) {
        if (board.state == BoardState.connected) await board.send(recordMessage(false, speakerOnly: true));
        _phoneMic.onAudio = null;
        _phoneMic.voicePreset = _phoneVoiceBefore;
        _recorder = null;
        await r.finish();
        await r.file.delete();
        if (_resumeDirect && board.state == BoardState.connected) await setDirect(true);
        if (_resumeServer) await connectServer();
        notifyListeners();
        return phoneMicError ?? 'The microphone would not open';
      }
    } else {
      final list = boardSettings?.voices ?? const <String>[];
      await board.send(recordMessage(true, preset: effect == null ? null : list.indexOf(effect), beep: recordBeep));
    }
    _recordTick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_recorder?.full ?? false) {
        stopRecording();
      } else {
        notifyListeners();
      }
    });
    notifyListeners();
    return null;
  }

  /// Stop, finish the file, and start comms again as they were.
  Future<void> stopRecording() async {
    final r = _recorder;
    if (r == null || _recordTick == null) return;     // none, or stopping already
    _recordTick?.cancel();
    _recordTick = null;
    if (recordingFromPhone) {
      _phoneMic.onAudio = null;
      _phoneMic.voicePreset = _phoneVoiceBefore;
      if (board.state == BoardState.connected) await board.send(recordMessage(false, speakerOnly: true));
      await stopMicMeter('recording');
    } else {
      await board.send(recordMessage(false));
      await Future<void>.delayed(const Duration(milliseconds: 300));   // the last few packets
    }
    _recorder = null;
    await r.finish();
    if (_resumeDirect && board.state == BoardState.connected) await setDirect(true);
    if (_resumeServer) await connectServer();
    await loadRecordings();
  }

  // ----- The unit's microphone, dry, for HiveSight's Guide -----

  /// Where the unit's dry voice goes (48 kHz, mono), while it's wanted.
  void Function(Int16List pcm)? _unitVoiceSink;
  OpusVoiceDecoder? _unitVoiceDecoder;
  int? _unitVoiceSeq;

  bool get unitVoiceOn => _unitVoiceSink != null;

  /// Why the unit's microphone can't be had now, or null.
  String? get unitVoiceProblem {
    if (board.state != BoardState.connected || board.status == null) return 'No display unit connected';
    if (board.status!.version < commVersionDryRecord) return "The display unit's firmware is too old for this";
    if (recording) return 'Recording now';
    return null;
  }

  /// The unit's microphone with no effect on it (the Guide's effects are
  /// made elsewhere), streamed as a recording is, to [sink]. While it
  /// streams, the unit doesn't talk on HiveMind; the server stays connected
  /// (HiveSight holds HiveMind voice itself, with [hush]). Called again while
  /// on, it asks the unit again (after it reconnects). Returns why not, or
  /// null.
  Future<String?> startUnitVoice(void Function(Int16List pcm) sink) async {
    final why = unitVoiceProblem;
    if (why != null) return why;
    if (_unitVoiceSink == null) {
      holdToTalk(false);
      _unitVoiceDecoder = OpusVoiceDecoder();
    }
    _unitVoiceSink = sink;
    _unitVoiceSeq = null;
    await board.send(recordMessage(true, dry: true));
    notifyListeners();
    return null;
  }

  Future<void> stopUnitVoice() async {
    if (_unitVoiceSink == null) return;
    _unitVoiceSink = null;
    _unitVoiceDecoder = null;
    if (board.state == BoardState.connected) await board.send(recordMessage(false));
    notifyListeners();
  }

  void _unitVoicePacket(BoardSound s) {
    final sink = _unitVoiceSink, dec = _unitVoiceDecoder;
    if (sink == null || dec == null) return;
    // Missing packets made up first, from this one's error correction, as the recorder does
    final last = _unitVoiceSeq;
    if (last != null && !s.first) {
      final gap = ((s.seq - last) & 0xFFFF) - 1;
      if (gap > 0 && gap < 50 && s.opus.isNotEmpty) sink(dec.decode(s.opus, fec: true, lossMs: gap * boardFrameMs));
    }
    _unitVoiceSeq = s.seq;
    if (s.opus.isNotEmpty) sink(dec.decode(s.opus));
  }

  /// The recording playing, if one is.
  File? playing;
  Timer? _playTimer;

  Future<void> play(Recording r) async {
    stopPlaying();
    final samples = await readRecording(r.file);
    await _audio.start();
    mixer.playTone(samples);
    playing = r.file;
    _playTimer = Timer(Duration(milliseconds: samples.length * 1000 ~/ outputRate + 200), stopPlaying);
    notifyListeners();
  }

  void stopPlaying() {
    if (playing == null) return;
    mixer.stopTones();
    playing = null;
    _playTimer?.cancel();
    notifyListeners();
  }

  /// Renames a recording; returns why it couldn't be, or null.
  Future<String?> renameRecording(Recording r, String name) async {
    if (playing?.path == r.file.path) stopPlaying();
    final why = await renameRecordingFile(r, name);
    await loadRecordings();
    return why;
  }

  Future<void> deleteRecording(Recording r) async {
    if (playing?.path == r.file.path) stopPlaying();
    await r.file.delete();
    await loadRecordings();
  }

  // ----- Channels -----

  /// The channel picked, by its path ("Root / Group A"), joined each time
  /// the app connects; null for wherever the server puts it.
  String? channel;
  bool _channelTried = false;     // this connection

  Future<void> joinChannel(int id) async {
    final m = mumble;
    if (m == null) return;
    channel = id == 0 ? null : m.channelPath(id);
    if (channel == null) {
      await _prefs?.remove('channel');
    } else {
      await _prefs?.setString('channel', channel!);
    }
    _channelTried = true;
    m.joinChannel(id);
    notifyListeners();
  }

  /// Once connected, go to the picked channel, if it's there.
  void _joinPickedChannel(MumbleClient m) {
    final want = channel;
    if (_channelTried || want == null || m.state != MumbleState.connected || m.mySession == null) return;
    for (final id in m.channels.keys) {
      if (m.channelPath(id) == want) {
        _channelTried = true;
        if (m.myChannel != id) m.joinChannel(id);
        return;
      }
    }
  }

  // ----- Muting people, here only -----

  /// Those muted: they aren't played, nor shown talking on the board. Kept
  /// by who they are (known_people.dart), not their session, which changes
  /// each time they connect.
  Iterable<KnownPerson> get muted => people.muted;

  Future<void> setMuted(String personId, bool mute) async {
    if (people[personId] == null || people[personId]!.muted == mute) return;
    people.setMuted(personId, mute);
    final m = mumble;
    if (mute && m != null) {
      // Stop them now, mid-sentence
      for (final u in m.users.values.where((u) => personOfUser(u).id == personId)) {
        mixer.remove(u.session);
        _heardAt.remove(u.session);
      }
      _updateTalking(DateTime.now().millisecondsSinceEpoch);
    }
    _updateBoardScreen();
    notifyListeners();
  }

  /// Muted: not played, nor shown talking, and their texts and commands
  /// ignored (the board ignores the commands, the app the rest).
  bool isMuted(String personId) => people[personId]?.muted ?? false;

  /// Become whoever an exported code is (Identity.exportCode), in place of
  /// who we were: back on the server as them. Returns what's wrong with the
  /// code, or null.
  Future<String?> importIdentity(String code) async {
    try {
      identity = await Identity.import(code);
    } on FormatException catch (e) {
      return e.message;
    }
    await _identityChanged();
    return null;
  }

  /// A new identity in place of ours, to everyone a new person. Returns
  /// what's wrong, or null.
  Future<String?> newIdentity() async {
    try {
      identity = await Identity.create();
    } catch (e) {
      return "Couldn't keep a new identity: $e";
    }
    await _identityChanged();
    return null;
  }

  Future<void> _identityChanged() async {
    // The pairs' keys, and those there were none for, were as who we were
    _pairKeys.clear();
    _pairsMaking.clear();
    // And the unit's told who we are now, not only when it next connects
    _sentIdentity = false;
    _sentPairs = null;
    _updateBoardScreen();
    if (_serverWanted) await _connectServer();
    notifyListeners();
  }

  // ----- Who people are -----

  /// Someone on the server, by their certificate (known_people.dart).
  KnownPerson personOfUser(MumbleUser u) => people.onServer(u.certHash, u.name);

  /// A board heard over direct comms: by its wearer's key, which their app
  /// signed for it, or only its name without one.
  KnownPerson personOfBoard(NearbyBoard b) => b.key != null ? people.byKey(b.key!, b.name) : people.named(b.name);

  bool _sessionMuted(int session) {
    final u = mumble?.users[session];
    return u != null && personOfUser(u).muted;
  }

  /// Someone known before by the name [p] goes by, who isn't [p]: a warning
  /// that [p] may be passing as them.
  KnownPerson? nameClash(KnownPerson p) => people.clashes(p);

  /// Someone who was [old] has a new identity, [now]: the new one's them
  /// from now on, and the old one's forgotten (see KnownPeople.replace).
  void acceptNewIdentity(KnownPerson old, KnownPerson now) {
    people.replace(old.id, now.id);
    _updateBoardScreen();
    notifyListeners();
  }

  /// Who a conversation's line is from, as it's shown: their name, with a
  /// warning if it's someone else using a name someone had first.
  String fromLabel(ConversationEntry e) {
    final who = people[e.who];
    return who != null && nameClash(who) != null ? '⚠ ${e.from}' : e.from;
  }

  /// Ours, as sent to everyone on the server, once it's made for this one.
  Uint8List? _announcement;
  MumbleClient? _announcementFor;
  final Set<int> _announcedTo = {};

  /// Tell those on the server who we are, signed, as they're seen: everyone
  /// there as we arrive, then each who comes after.
  Future<void> _announce(MumbleClient m) async {
    final me = identity, fp = m.fingerprint, mine = m.mySession;
    if (me == null || fp == null || mine == null || m.state != MumbleState.connected) return;
    if (_announcementFor != m) {
      _announcementFor = m;
      _announcedTo.clear();
      _announcement = null;
      _announcement = await IdentityAnnouncement.make(me, fp);
    }
    final data = _announcement;
    if (data == null || m != mumble) return;
    final to = [for (final s in m.users.keys) if (s != mine && !_announcedTo.contains(s)) s];
    if (to.isEmpty) return;
    _announcedTo.addAll(to);
    m.sendPluginData(to, IdentityAnnouncement.dataId, data);
  }

  /// Someone's told us who they are: believed if it's signed by the key it
  /// gives, for the certificate the server says they have, on this server.
  Future<void> _onAnnouncement(MumbleClient m, MumblePluginData d) async {
    final a = await IdentityAnnouncement.read(d.data);
    final u = m.users[d.sender];
    if (a == null || u == null || u.certHash != a.certificateHash || a.serverFingerprint != m.fingerprint) {
      debugPrint('identity: a bad announcement from ${u?.name ?? d.sender}');
      return;
    }
    people.bind(a.publicKey, a.certificateHash, u.name);
    notifyListeners();
  }

  // ----- The board's Comm screen -----

  Uint8List? _sentServer;
  Uint8List? _sentHearing;
  bool _sentIdentity = false;
  int? _boundId;      // the board's direct id we've signed it's ours for

  /// Tell the board how the server's doing and who's talking, when it
  /// changes, and all of it when the board's newly there. Avatars go as
  /// they're needed: ours and those talking first, then everyone else's.
  void _updateBoardScreen() {
    _updateWhisper();
    // Nothing for the unit's screen while it's updating: it's out of
    // service, and all it sends then is the update. Sent afresh after.
    if (_updating) return;
    _boardAvatars.update();
    if (board.state != BoardState.connected || board.status == null) {
      _sentServer = _sentHearing = _sentTalkTo = null;
      _sentTalkOn = null;
      _sentPairs = null;
      _sentIdentity = false;
      _boundId = null;
      return;
    }
    _sendTalkTo();
    _sendPairs();
    final keys = (board.status?.version ?? 0) >= commVersionKeys;
    // Who we are, and that the board's ours, for its hello over direct comms
    final me = identity;
    if (keys && me != null) {
      if (!_sentIdentity) {
        _sentIdentity = true;
        _boundId = null;
        board.send(identityMessage(me.publicKey));
      }
      final id = board.status?.directId;
      if (id != null && id != _boundId) {
        _boundId = id;
        me.sign(boardBindingSigned(id)).then((sig) {
          if (_boundId == id && board.state == BoardState.connected) board.send(bindingMessage(sig));
        });
      }
    }
    // Our rules, who's muted among them, for the unit to go by
    permissions.syncUnit();
    _syncFavourites();
    final m = mumble;
    final link = m == null
        ? (_serverWanted ? ServerLink.connecting : ServerLink.off)
        : m.state == MumbleState.connected
            ? ServerLink.connected
            : m.state == MumbleState.connecting || _serverWanted
                ? ServerLink.connecting
                : ServerLink.off;
    final connected = link == ServerLink.connected;
    final talkers = [
      for (final s in talking.where((s) => _audible(s, talkingToUs.contains(s))))
        if (isDirectSession(s))
          Talker(talkerName(s), _boardAvatars.slotFor(_textureOf(talkerName(s)), soon: true), true)
        else if (connected)
          Talker(m!.users[s]?.name ?? '?', _boardAvatars.slotFor(m.users[s]?.texture, soon: true))
    ];
    final server = serverMessage(link,
        udp: connected && m!.udpActive,
        others: connected ? m!.channelUsers.length : 0,
        channel: connected ? (m!.channels[m.myChannel] ?? '') : '',
        ownAvatar: _boardAvatars.slotFor(avatar, soon: true));
    if (connected) {
      for (final u in m!.channelUsers) {
        _boardAvatars.slotFor(u.texture);   // ready for when they talk
      }
    }
    if (_sentServer == null || !listEquals(server, _sentServer)) {
      _sentServer = server;
      board.send(server);
    }
    final hearing = hearingMessage(talkers);
    if (_sentHearing == null || !listEquals(hearing, _sentHearing)) {
      _sentHearing = hearing;
      board.send(hearing);
    }
  }

  /// A name's Mumble avatar, for someone heard directly.
  Uint8List? _textureOf(String name) {
    final m = mumble;
    if (m == null) return null;
    for (final u in m.users.values) {
      if (u.name == name) return u.texture;
    }
    return null;
  }

  /// Someone's voice came: they're talking, from now if they weren't.
  void _heard(int session, bool last, {bool alone = false}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (alone) {
      talkingToUs.add(session);
    } else {
      talkingToUs.remove(session);
    }
    if (last) {
      _heardAt.remove(session);
    } else {
      _heardAt[session] = now;
    }
    _updateTalking(now);
  }

  void _updateTalking(int now) {
    _heardAt.removeWhere((_, at) => now - at > _talkingFor);
    final next = <int>{
      for (final s in talking)
        if (_heardAt.containsKey(s)) s,
      for (final s in _heardAt.keys)
        if (!talking.contains(s)) s,
    };
    talkingToUs.retainAll(next);
    if (!setEquals(next, talking)) {
      talking = next;
      _updateBoardScreen();
      notifyListeners();
    }
  }

  // ----- Talking with the headphones' button -----

  static const headsetTalkLimit = Duration(minutes: 2);
  late final MediaButtons _media = MediaButtons(_onHeadsetPress);
  bool headsetTalking = false;
  Timer? _headsetLimit;

  /// The headphones' button works while there's a board to talk through and
  /// a server to talk to, and the app's playing.
  void _updateHeadset() {
    // Something to talk on: the server, or the unit (direct comms)
    final on = mumble?.state == MumbleState.connected || board.state == BoardState.connected;
    if (on) {
      _media.start();
    } else {
      _media.stop();
      _setHeadsetTalking(false, chirp: false);
    }
  }

  /// The app's Hold to talk. Letting go stops the talking however it
  /// started, the headphones' button included, so the button's next press
  /// starts afresh.
  void holdToTalk(bool held) {
    if (held) {
      if (hushed) return;
      _talk(true);
    } else if (headsetTalking) {
      _setHeadsetTalking(false);    // sets the board's talk off too
    } else {
      _talk(false);
    }
  }

  /// Talk, or stop: through the unit when it's connected, else from the
  /// phone's own mic.
  void _talk(bool talk) {
    if (talk && hushed) return;
    if (phoneMicTalks) {
      _setPhoneTalk(talk);
    } else {
      board.setTalk(talk);
    }
  }

  /// A HiveSight Vessel's view is open on this phone: HiveMind voice is held
  /// for as long as it is (see [hush]).
  bool inVesselView = false;

  /// Why HiveMind voice is held: 'vessel' (a Vessel's view is open here),
  /// 'guide' (this computer's Guide has a HiveSight session on).
  final Set<String> _hush = {};
  int _boardHold = 0;       // what the unit's been told (holdMessage: 0 not held, 1 held, 2 held and toys locked), on this connection
  final Set<String> _heldCalls = {};    // calls turned down while held, "person:call id"

  /// HiveMind voice held: nothing's played (voices, from the server or
  /// direct comms, and tones), nothing of ours goes out (the app's talk, the
  /// headphones' button, the unit's own button or voice mode: the unit's held
  /// too), and calls are turned down, kept as missed with no notice, so
  /// nothing breaks the session's mood or goes out by accident. Texts carry
  /// on, and the server and direct comms stay up, for sessions that ride
  /// them.
  bool get hushed => _hush.isNotEmpty;

  Future<void> hush(String why, bool on) async {
    final was = hushed;
    if (on ? !_hush.add(why) : !_hush.remove(why)) return;
    mixer.hushed = hushed;
    if (!hushed) _heldCalls.clear();
    if (hushed && !was) {
      mixer.stopTones();
      _setHeadsetTalking(false, chirp: false);
      _talk(false);
      for (final id in calls.keys.toList()) {
        endCall(id);
      }
    }
    await _syncBoardHold();
    notifyListeners();
  }

  /// The unit held while HiveMind voice is, told again when it reconnects.
  Future<void> _syncBoardHold() async {
    if (board.state != BoardState.connected) {
      _boardHold = 0;
      return;
    }
    final version = board.status?.version ?? 0;
    if (version < commVersionHold) return;
    final want = !hushed ? 0 : (inVesselView && version >= commVersionToyLock) ? 2 : 1;
    if (_boardHold == want) return;
    _boardHold = want;
    await board.send(holdMessage(hushed, toysLocked: want == 2));
  }

  /// A unit too old to lock its own toys (before [commVersionToyLock]) still takes Vibe from direct comms in a
  /// session: the app can only say so.
  bool get unitToysUnlockable =>
      inVesselView && board.state == BoardState.connected && (board.status?.version ?? 0) < commVersionToyLock;

  /// A HiveSight session's view is open: no toy of ours takes commands from anyone on HiveMind, whatever the rules
  /// say, a STOP included (it comes from people with no eyes on the wearer, or for some other channel); only the
  /// session's Guide (HiveSight toys) and the wearer's own buttons drive and stop them. What others were running stops as it
  /// opens (not the wearer's STOP: no lock-out, the Guide must be able to play), and nothing is offered to them.
  void setVesselView(bool on) {
    if (on == inVesselView) return;
    inVesselView = on;
    viewStopped = false; // a STOP before this view, or in the last one, isn't this one's
    if (on) {
      _stopVibes();
      _stopEstim();
    }
    _publishCaps(force: true);
    unawaited(hush('vessel', on));
    unawaited(_syncBoardHold());
    notifyListeners();
  }

  /// Whether a command is for a toy, the screen or the speaker, and so not taken in a session: a set, a pattern's
  /// part or a STOP, words, a picture, a sound.
  static bool _playsToys(int op) =>
      op == OthersCommand.message ||
      op == OthersCommand.clear ||
      op == OthersCommand.picture ||
      op == OthersCommand.sound ||
      op == OthersCommand.vibeSet ||
      op == OthersCommand.vibePart ||
      op == OthersCommand.estimSet ||
      op == OthersCommand.vibeStop ||
      op == OthersCommand.estimStop;

  /// Whether [h] is a toy, Display or Sounds command that wasn't done because a session's view is open.
  bool _refusedInSession(Heard h) =>
      inVesselView && !h.done && const [Heard.vibe, Heard.estim, Heard.display, Heard.sound].contains(h.what) &&
      h.data.isNotEmpty && _playsToys(h.data[0]);

  /// A toy command that came while a session's view is open: not done, and said so in the command log (not as a
  /// request for permission, and no conversation line).
  void _refuseInSession(bool direct, int scope, String from, Uint8List key, Uint8List what, int? counter) {
    final heard = switch (what[0]) {
      OthersCommand.estimSet || OthersCommand.estimStop => Heard.estim,
      OthersCommand.message || OthersCommand.clear || OthersCommand.picture => Heard.display,
      OthersCommand.sound => Heard.sound,
      _ => Heard.vibe,
    };
    _onHeard(Heard(direct, false, heard, scope, from, key, what, counter));
  }

  void _onHeadsetPress() {
    if (hushed) return;
    // Headphones send a press, not a hold: each press starts or stops
    _setHeadsetTalking(!headsetTalking);
  }

  void _setHeadsetTalking(bool talk, {bool chirp = true}) {
    if (talk == headsetTalking) return;
    headsetTalking = talk;
    _talk(talk);
    // The board says when it starts and ends (and refuses), for the tones,
    // from commVersion 11; before that, a chirp for each press. The phone's
    // mic has its own.
    if (chirp && !phoneMicTalks && !boardTalksTo) mixer.playTone(mixer.chirp(rising: talk));
    _headsetLimit?.cancel();
    if (talk) {
      // In case it's left on: it would keep sending everything
      _headsetLimit = Timer(headsetTalkLimit, () => _setHeadsetTalking(false));
    }
    notifyListeners();
  }

  void _onBoardSound(BoardSound s) {
    // The phone's mic is talking to the server: not both at once
    if (phoneSending && _phoneSendingRoute == TalkRoute.server) return;
    // HiveMind voice held: the unit's own talking doesn't go out either
    if (hushed) return;
    final m = mumble;
    if (m == null || m.state != MumbleState.connected) {
      _lastBoardSeq = null;
      return;
    }
    final last = _lastBoardSeq;
    if (last != null) {
      _seq += 2 * ((s.seq - last) & 0xFFFF);
    }
    _lastBoardSeq = s.seq;
    if (s.opus.isEmpty && !s.last) return;
    m.sendVoice(_seq, s.opus, last: s.last);
    final sending = !s.last;
    if (sending != _sendingToServer) {
      _sendingToServer = sending;
      notifyListeners();
    }
  }

  bool get sendingToServer => _sendingToServer;

  // ----- Which mic talks: the unit's, the phone's, or a headset's -----

  late final PhoneMic _phoneMic = PhoneMic(_onPhonePacket);

  /// The mic picked in Setup. Kept for next time. The unit's needs one
  /// connected: without, the phone's talks.
  MicSource micSource = MicSource.unit;

  Future<void> setMicSource(MicSource m) async {
    micSource = m;
    _headsetTriedMs = 0;
    _modeSentMs = 0;
    await _prefs?.setString('micSource', m.name);
    _checkPhoneTalk();
    _checkUnitMode();
    _sendMic();
    notifyListeners();
    await _updateHeadsetMic();
  }

  /// The unit's mic talks: it's picked and connected.
  bool get unitMicTalks => board.state == BoardState.connected && micSource == MicSource.unit;

  /// Talking goes from the phone's own mic (or the headset's), push to
  /// talk: no unit connected, or the phone's picked. To the server, or
  /// with a unit, over direct comms through it.
  bool get phoneMicTalks => !unitMicTalks;

  /// The unit was in voice mode as the phone's mic was picked, so it goes
  /// back to it once the unit's mic is. Kept, as the unit keeps its mode.
  bool _unitVoiceKept = false;
  int _modeSentMs = 0;

  /// No voice mode on the unit while the phone's mic talks: the unit would
  /// send whatever it heard as well. Push to talk instead (its own talk
  /// button still talks through it), and voice mode back after. Every
  /// tenth of a second, as the unit's mode can be changed on it too.
  void _checkUnitMode() {
    if (board.state != BoardState.connected || _updating) return;
    final mode = board.status?.mode;
    if (mode == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _modeSentMs < 2000) return;       // till the unit's status says it took it
    if (phoneMicTalks && mode == BoardMode.voice) {
      _modeSentMs = now;
      _unitVoiceKept = true;
      _prefs?.setBool('unitVoiceKept', true);
      board.setMode(BoardMode.pushToTalk);
    } else if (unitMicTalks && _unitVoiceKept) {
      _modeSentMs = now;
      _unitVoiceKept = false;
      _prefs?.setBool('unitVoiceKept', false);
      if (mode != BoardMode.voice) board.setMode(BoardMode.voice);
    }
  }

  StreamSubscription<TalkHeld>? _talkHeldSub;

  /// The unit's talk button (or screen) is held, for the phone's mic.
  bool _unitHeld = false;

  /// The unit's talk button is the phone's E-stim STOP, not a talk button (Setup → E-stim). Kept for next time.
  bool buttonStopsEstim = false;

  Future<void> setButtonStopsEstim(bool on) async {
    buttonStopsEstim = on;
    await _prefs?.setBool('estimButtonStop', on);
    _sendMic();
    notifyListeners();
  }

  /// Which key of the unit's remote is STOP and which talks, from learning them; 0 for any of them. Kept for next time.
  int buttonStopKey = 0, buttonTalkKey = 0;

  Completer<int>? _learningButton;

  /// Whether the next press on the unit's remote is being waited for.
  bool get learningButton => _learningButton != null;

  /// Waits for a key on the unit's remote to be pressed (none talks or stops meanwhile) and makes it STOP, or the
  /// talk button with [forStop] false; the other loses it if it had the same. Returns its number, or 0 if it timed
  /// out or [cancelLearn] was called.
  Future<int> learnButton({required bool forStop, Duration wait = const Duration(seconds: 20)}) async {
    final done = _learningButton = Completer<int>();
    _sendMic();
    notifyListeners();
    final key = await done.future.timeout(wait, onTimeout: () => 0);
    _learningButton = null;
    if (key != 0) {
      if (forStop) {
        buttonStopKey = key;
        if (buttonTalkKey == key) buttonTalkKey = 0;
      } else {
        buttonTalkKey = key;
        if (buttonStopKey == key) buttonStopKey = 0;
      }
      await _prefs?.setInt('estimButtonStopKey', buttonStopKey);
      await _prefs?.setInt('buttonTalkKey', buttonTalkKey);
    }
    _sendMic();
    notifyListeners();
    return key;
  }

  void cancelLearn() {
    final c = _learningButton;
    if (c != null && !c.isCompleted) c.complete(0);
  }

  /// Every key does it again: STOP's, or talking's.
  Future<void> forgetButtonKey({required bool stop}) async {
    if (stop) {
      buttonStopKey = 0;
      await _prefs?.setInt('estimButtonStopKey', 0);
    } else {
      buttonTalkKey = 0;
      await _prefs?.setInt('buttonTalkKey', 0);
    }
    _sendMic();
    notifyListeners();
  }

  /// Pair the unit's remote button, stop trying, or forget it: the unit does it, as from its own screen.
  void remoteButton(RemoteButtonAction a) {
    if (board.state == BoardState.connected) board.send(buttonMessage(a));
  }

  bool _unitButtonDown = false;

  /// Its talk button went down or up while it's set as STOP: down is a STOP, once per press.
  void _onUnitButton(bool down) {
    if (down == _unitButtonDown) return;
    _unitButtonDown = down;
    // Pressing it to choose it is not a STOP
    if (down && (!buttonStopsEstim || _learningButton != null)) return;
    stopPressed(down);
  }

  // ----- The wearer's STOP -----

  /// Everything the wearer's own phone runs, toys and box: whether any was playing and has been stopped since.
  bool get stopLocked => phoneToys.locked || (phoneEstim?.locked ?? false) || _unitLocked;

  /// Something of ours is playing, or about to: the floating STOP shows.
  bool get stopActive => phoneToys.active || (phoneEstim?.active ?? false) || (unitArbitrates && _unitPlaying);

  /// Bumped at every STOP and allow: a screen with levels of its own sets them to 0 then.
  int stopEpoch = 0;

  /// How many times the wearer has pressed STOP (not allowed): a HiveSight recording that is playing pauses on each.
  int wearerStops = 0;

  /// The wearer pressed STOP while a HiveSight view was open and hasn't allowed commands since. Unlike the toys' own
  /// locks (which only engage if something was playing) this holds either way, so the Guide or a recording can't
  /// start anything after a STOP, and it covers the unit's toys, which take the view's commands as the wearer's own.
  bool viewStopped = false;

  /// A STOP of the wearer's is standing, whichever of the toys it was pressed for.
  bool get toysStopped => stopLocked || viewStopped;

  /// The wearer's STOP, from the screen, the unit's button or a controller: every toy stops, and commands from
  /// others don't play until [allowCommands].
  void stopEverything() => _stopEverything(true);

  void _stopEverything(bool tellUnit) {
    wearerStops++;
    if (inVesselView) viewStopped = true;
    phoneToys.stopByWearer();
    phoneEstim?.stopByWearer();
    // A unit stops too and keeps commands out until allowed (it asked the phone to, if it was the unit's STOP)
    if (unitArbitrates) {
      _unitLocked = true;
      if (tellUnit) board.send(unitStopMessage());
    }
    // Every turn ends, and the state says everything is off
    arbiter.stopByWearer(locks: stopLocked);
    shareHost.record(Capabilities.estim,
        ShareHost.estimBody(shareHost.body(Capabilities.estim), Uint8List.fromList([OthersCommand.estimStop])));
    shareHost.record(Capabilities.vibe, Uint8List(0));
    stopEpoch++;
    notifyListeners();
    // Heard as well as felt: a tablet doesn't buzz. Out of the headphones if they're on, else the speaker
    if (!hushed) _tone(_callTones.stopped());
  }

  /// The wearer allows commands again: from 0, so nothing jumps to where it was.
  void allowCommands() => _allowCommands(true);

  void _allowCommands(bool tellUnit) {
    final was = stopLocked || viewStopped;
    viewStopped = false;
    if (_unitLocked) {
      _unitLocked = false;
      if (tellUnit && unitArbitrates) board.send(unitAllowMessage());
    }
    phoneToys.allow();
    phoneEstim?.allow();
    arbiter.allow();
    shareHost.tick();
    stopEpoch++;
    notifyListeners();
    if (was && !hushed) _tone(_callTones.allowed());
  }

  /// A STOP button went down or up (the unit's remote, or a controller's button): down stops everything, and held
  /// for [estimAllowHold] allows commands again, without getting the phone out.
  void stopPressed(bool down) {
    _allowHold?.cancel();
    _allowHold = null;
    if (!down) return;
    stopEverything();
    _allowHold = Timer(estimAllowHold, () {
      if (stopLocked) {
        allowCommands();
        HapticFeedback.heavyImpact();
      }
    });
  }

  Timer? _allowHold;

  /// How long the STOP is held to allow commands again.
  static const estimAllowHold = Duration(seconds: 5);

  /// Tell the unit which mic talks (commVersion 15), when it changes and
  /// as it connects: with the phone's, its talk button talks from it.
  /// And whether the phone's mic is sending, for the unit's screen to show
  /// it as its own (TX, the ring), and a refusal to show once.
  (bool, bool, bool, bool, int, int)? _sentPhoneMic;
  bool _refusedToSend = false;

  void _sendMic() {
    if (_updating) return;
    if (board.state != BoardState.connected || (board.status?.version ?? 0) < commVersionPhoneMic) {
      _sentPhoneMic = null;
      _refusedToSend = false;
      return;
    }
    final phone = phoneMicTalks;
    final stop = buttonStopsEstim && board.status!.version >= commVersionButtonStop;
    final now = (phone, phone && phoneSending, stop, _learningButton != null, buttonStopKey, buttonTalkKey);
    if (_sentPhoneMic == now && !_refusedToSend) return;
    _sentPhoneMic = now;
    board.send(micMessage(
        phone: phone, sending: now.$2, refused: _refusedToSend && phone, buttonStop: stop, learn: now.$4, stopKey: now.$5, talkKey: now.$6));
    _refusedToSend = false;
  }

  /// The unit's talk button or screen, held or let go, while the phone's
  /// mic talks: as the app's own button. Sent again each second while held.
  void _onUnitTalkHeld(bool held) {
    if (held == _unitHeld) return;
    _unitHeld = held;
    if (!phoneMicTalks) return;
    holdToTalk(held);
  }

  /// The headset's picked for the phone's mic (Android).
  bool get headsetMic => micSource == MicSource.headset && Headset.supported;

  /// The talk button (or headphones' button) is held down for the phone's
  /// mic; and whether the mic's open and sending.
  bool _phoneHeld = false;
  bool phoneSending = false;

  /// Where the phone mic's talking goes, while it does.
  TalkRoute? _phoneSendingRoute;
  bool _phoneFirst = false;

  /// The board's voice effect on the phone's mic, by preset name (as the
  /// board names them), or null for none. Kept for next time.
  String? phoneVoice;

  Future<void> setPhoneVoice(String? name) async {
    phoneVoice = name;
    _phoneMic.voicePreset = name == null ? -1 : VoiceFx.presets.indexOf(name);
    if (name == null) {
      await _prefs?.remove('phoneVoice');
    } else {
      await _prefs?.setString('phoneVoice', name);
    }
    notifyListeners();
  }

  /// The phone mic's boost, in dB. Kept for next time, on each phone.
  int get phoneMicGainDb => _phoneMic.gainDb;

  Future<void> setPhoneMicGain(int db) async {
    _phoneMic.gainDb = db.clamp(0, PhoneMic.maxGainDb);
    await _prefs?.setInt('phoneMicGainDb', _phoneMic.gainDb);
    notifyListeners();
  }

  /// A Bluetooth headset there is to talk from, by name; null for none.
  /// Looked for every few seconds (Android), for Setup's Mic and the Record
  /// tab to offer it only while there's one.
  String? headsetThere;
  Timer? _headsetTimer;

  /// Picked and gone (turned off, or out of reach), the phone's mic is
  /// picked in its place, rather than a headset that isn't there.
  Future<void> _findHeadset() async {
    final found = await Headset.find();
    if (found == null && micSource == MicSource.headset) {
      headsetThere = null;
      await setMicSource(MicSource.phone);
      return;
    }
    if (found == headsetThere) return;
    headsetThere = found;
    notifyListeners();
  }

  /// The headset in call mode for its mic just now, by name.
  String? get headsetMicName => Headset.active;

  Future<void> _headsetMicBusy = Future.value();
  int _headsetTriedMs = 0;

  /// Put the headset in call mode while it's picked and there's a link to
  /// talk on (or the level's being tried), else back to media: one change
  /// at a time.
  bool get _headsetMicWanted => headsetMic && phoneMicTalks && (phoneMicCanTalk || _phoneMic.metering);

  Future<void> _updateHeadsetMic() => _headsetMicBusy = _headsetMicBusy.then((_) async {
        final want = _headsetMicWanted;
        if (want == (Headset.active != null)) return;
        if (want) {
          // None there: the phone's mic, trying again every few seconds
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - _headsetTriedMs < 5000) return;
          _headsetTriedMs = now;
          if (await Headset.start() == null) return;
        } else {
          await Headset.stop();
        }
        await _audio.setVoiceCall(want);
        await _phoneMic.reopen();     // for the mic it's to use now
        notifyListeners();
      });

  /// Open the phone's mic for its level, for [why] ('setup', 'record' or
  /// 'recording'): [micLevel] moves, nothing's sent. It stays open while
  /// any of them wants it.
  Future<bool> startMicMeter(String why) async {
    _meterWanted.add(why);
    final ok = await _phoneMic.startMeter();
    phoneMicError = ok ? null : _phoneMic.error;
    if (!ok) _meterWanted.remove(why);
    await _updateHeadsetMic();
    if (ok && await _phoneMic.hasPermission()) await _updateBackground();
    notifyListeners();
    return ok;
  }

  Future<void> stopMicMeter(String why) async {
    if (!_meterWanted.remove(why) || _meterWanted.isNotEmpty) return;
    await _phoneMic.stopMeter();
    await _updateHeadsetMic();
    notifyListeners();
  }

  final Set<String> _meterWanted = {};

  /// The unit's voice level, as it's sent or recorded (after its effect and
  /// gain), while it's asked for ([watchRecordLevel]); -60 for nothing.
  final unitLevel = ValueNotifier<double>(-60);
  StreamSubscription<VoiceLevel>? _levelSub;
  Timer? _levelAsk;
  bool _levelPhone = false;     // the phone mic's meter's open for the Record tab

  /// The Record tab's showing, or not: its meter's live while it is, from
  /// whichever mic records, the phone's (opened for it) or the unit's
  /// (asked for its level every few seconds). Called as it builds, and
  /// again as the mic changes.
  void watchRecordLevel(bool on) {
    final phone = on && phoneMicTalks;
    final unit = on && !phoneMicTalks && board.state == BoardState.connected;
    if (phone != _levelPhone) {
      _levelPhone = phone;
      phone ? startMicMeter('record') : stopMicMeter('record');
    }
    if (unit && _levelAsk == null) {
      _levelSub ??= board.levels.listen((l) => unitLevel.value = max(l.db, unitLevel.value - 6));
      board.send(levelMessage(true));
      _levelAsk = Timer.periodic(const Duration(seconds: 3), (_) {
        if (board.state == BoardState.connected) board.send(levelMessage(true));
      });
    } else if (!unit && _levelAsk != null) {
      _levelAsk!.cancel();
      _levelAsk = null;
      if (board.state == BoardState.connected) board.send(levelMessage(false));
      unitLevel.value = -60;
    }
  }

  ValueListenable<double> get micLevel => _phoneMic.level;

  /// Why the phone's mic didn't talk last time, till it does.
  String? phoneMicError;

  /// Whether we're talking now: the phone's mic, or the unit's.
  bool get sendingNow =>
      phoneSending || (board.state == BoardState.connected && (board.status?.sending ?? false));

  /// The unit takes the phone's voice to send over direct comms.
  bool get _unitSendsPhoneVoice => boardTakesDirectVoice;

  /// The phone's mic has a link to talk on: the server, or direct comms
  /// through the unit.
  bool get phoneMicCanTalk => _serverUp || _unitSendsPhoneVoice;

  /// How the phone mic's talking would go now, null if nobody would hear
  /// it. Over direct only to the channel: the unit sends the phone's voice
  /// to everyone on it, so one person alone goes over the server, as a
  /// whisper, even with their unit nearby.
  TalkRoute? get phoneTalkRoute {
    final t = talkTo;
    switch (t.kind) {
      case TalkTo.server:
        return talkRoute;
      case TalkTo.direct:
        return talkRoute == TalkRoute.direct && _unitSendsPhoneVoice ? TalkRoute.direct : null;
      case TalkTo.person:
        if (!(calls[t.personId!]?.connected ?? false)) return null;
        return _serverUp && serverUser(t.personId!) != null ? TalkRoute.server : null;
    }
  }

  /// How talking would go now, with whichever mic talks.
  TalkRoute? get myTalkRoute => phoneMicTalks ? phoneTalkRoute : talkRoute;

  Future<void> _setPhoneTalk(bool talk) async {
    if (talk == _phoneHeld) return;
    _phoneHeld = talk;
    final alone = talkTo.kind == TalkTo.person;
    if (!talk) {
      if (!phoneSending) {
        await _phoneMic.stop();     // still opening: it lets go
        return;
      }
      await _phoneMic.stop();       // sends the last packet
      final direct = _phoneSendingRoute == TalkRoute.direct;
      phoneSending = false;
      _phoneSendingRoute = null;
      _sendingToServer = false;
      _onTalked(Talked(Talked.ended, false, direct, alone));
      notifyListeners();
      _sendMic();
      return;
    }
    // Nobody would hear it (as the unit does it): the buzz, and no mic
    final route = phoneTalkRoute;
    if (route == null) {
      _phoneHeld = false;
      _refusedToSend = true;
      _onTalked(Talked(Talked.refused, false, false, alone));
      _sendMic();
      return;
    }
    final first = !(await _phoneMic.hasPermission());
    if (!_phoneHeld) return;        // let go while asking
    _phoneSendingRoute = route;
    _phoneFirst = true;
    final opened = await _phoneMic.start(
        bitrate: route == TalkRoute.direct ? PhoneMic.directBitrate : PhoneMic.serverBitrate);
    if (!_phoneHeld || !opened) {
      if (!opened && _phoneMic.error != null) {
        phoneMicError = _phoneMic.error;
        _phoneHeld = false;
        _onTalked(Talked(Talked.refused, false, false, alone));
        notifyListeners();
      }
      if (!phoneSending) _phoneSendingRoute = null;
      return;
    }
    phoneMicError = null;
    phoneSending = true;
    _sendingToServer = route == TalkRoute.server;
    _onTalked(Talked(Talked.started, false, route == TalkRoute.direct, alone));
    notifyListeners();
    _sendMic();
    // Newly allowed: the background service takes the mic from now, for
    // talking with the screen off
    if (first) await _updateBackground();
  }

  void _onPhonePacket(Uint8List opus, {required bool last}) {
    switch (_phoneSendingRoute) {
      case TalkRoute.server:
        final m = mumble;
        if (m == null || m.state != MumbleState.connected) return;
        _lastBoardSeq = null;
        m.sendVoice(_seq, opus, last: last);
        _seq += 2;      // 20 ms, in Mumble's 10 ms frames
      case TalkRoute.direct:
        if (!_unitSendsPhoneVoice || opus.length > directVoiceMax) return;
        board.sendFast(directVoiceMessage(opus, first: _phoneFirst, last: last),
            tries: 3, wait: const Duration(milliseconds: 5));
        _phoneFirst = false;
      case null:
        return;
    }
  }

  /// Stop the phone's mic when it can't talk any more: the unit's mic
  /// took over, or the link it talks on went.
  void _checkPhoneTalk() {
    if (!_phoneHeld && !phoneSending) return;
    final gone = switch (_phoneSendingRoute) {
      TalkRoute.server => !_serverUp,
      TalkRoute.direct => !_unitSendsPhoneVoice,
      null => false,
    };
    if (!phoneMicTalks || gone) {
      if (headsetTalking) {
        _setHeadsetTalking(false, chirp: false);
      } else {
        _setPhoneTalk(false);
      }
    }
  }

  // ----- Commands for others' boards (core/app/others.h) -----

  /// What commands are called in Mumble's plugin data.
  static const commandDataId = 'dronelab-command';

  /// Our last command's counter: our clock in ms, but always more than the
  /// last, so a board can tell an old one played back. Kept, in case the
  /// clock goes back.
  int _commandCounter = 0;

  /// True if the board takes commands for others.
  bool get boardTakesCommands =>
      board.state == BoardState.connected && (board.status?.version ?? 0) >= commVersionKeys;

  /// A command, numbered: sent again as it is, it's only done once.
  OthersCommand newCommand(OthersCommand cmd) {
    _commandCounter = max(_commandCounter + 1, DateTime.now().millisecondsSinceEpoch);
    _prefs?.setInt('commandCounter', _commandCounter);
    return cmd.withCounter(_commandCounter);
  }

  /// Commands go out in order, each signed as it goes.
  Future<void> _sending = Future.value();

  void _sendSigned(OthersCommand cmd, List<int> context, void Function(Uint8List signed) send) {
    final me = identity;
    if (me == null) return;
    _sending = _sending.then((_) async {
      final body = cmd.body(me.publicKey);
      final sig = await me.sign(OthersCommand.signedPart(context, body));
      send(Uint8List.fromList([...body, ...sig]));
    }).catchError((Object e) => debugPrint('command: $e'));
  }

  static List<int> _unhex(String hex) =>
      [for (var i = 0; i + 1 < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];

  /// What a command to a channel on the server is signed for: the server's
  /// certificate and the channel.
  List<int> _serverChannelContext(MumbleClient m) =>
      OthersCommand.contextServerChannel(_unhex(m.fingerprint ?? ''), m.myChannel);

  // ----- Who may command a server channel (HiveMind Control, phase 4b) -----

  /// The rules of the server channel we're in, from its description: open if it isn't known or can't be read.
  ChannelRules get serverChannelRules => mumble == null ? ChannelRules.open : _rulesOf(mumble!);

  /// The rules of the channel [m] is in: none taken while its description is still being fetched.
  static ChannelRules _rulesOf(MumbleClient m) =>
      m.descriptionPending(m.myChannel) ? ChannelRules.loading : ChannelRules.parse(m.channelDescriptions[m.myChannel]);

  /// Whether we may send commands to the whole server channel we're in.
  bool get mayCommandServerChannel {
    final r = serverChannelRules;
    final me = identity;
    return me == null ? r.isOpen : r.allows(me.id);
  }

  /// Whether the channel's rules keep us from sending commands to the conversation [c] (a server channel).
  bool commandsBlocked(Conversation c) => c.kind == ConversationKind.server && !mayCommandServerChannel;

  /// What a commander is called here: who we know them as, or the name in the description, or their id.
  String commanderName(Commander c) {
    if (identity?.id == c.id) return 'you';
    final known = people['k:${c.id}']?.name ?? '';
    return known.isNotEmpty ? known : (c.name.isNotEmpty ? c.name : c.id.substring(0, 8));
  }

  /// Whether the server lets us change the channel's description, and so who may command it.
  bool get canEditServerChannelRules {
    final m = mumble;
    return m != null && _serverUp && m.canWrite(m.myChannel);
  }

  /// Make the channel's rules these, in its description (the server says no if we may not, see [MumbleClient.denied]).
  /// Returns false if we couldn't try: its description isn't all here yet.
  bool setServerChannelRules(ChannelRules rules) {
    final m = mumble;
    if (m == null || !_serverUp || m.descriptionPending(m.myChannel)) return false;
    m.setChannelDescription(m.myChannel, rules.applyTo(m.channelDescriptions[m.myChannel]));
    return true;
  }

  int _permissionsAsked = -1;
  final Map<String, int> _dropLogged = {};

  /// Whether a command to the whole channel is taken: not from someone the channel's rules keep out. One dropped is
  /// logged (a line for each sender and reason in 10 s, not one for each step of a slider) and is no request.
  bool _channelTakes(MumbleClient m, ReadCommand cmd, String name) {
    const at = OthersCommand.headerLength;
    if (cmd.body.length <= at || !OthersCommand.isChannelCommand(cmd.body[at])) return true;
    final rules = _rulesOf(m);
    if (rules.allows(Identity.idOf(cmd.key))) return true;
    final why = rules.unknown
        ? "Not done: this channel's settings aren't known yet"
        : rules.blocked
            ? 'Not done: this channel takes no commands sent to it'
            : "Not done: only this channel's commanders can send to it";
    final hex = _hexOf(cmd.key);
    final now = _nowMs();
    if (now - (_dropLogged['$hex:$why'] ?? 0) > 10000) {
      _dropLogged['$hex:$why'] = now;
      permissions.log(LogEntry(DateTime.now(), name, describeCommand(Uint8List.sublistView(cmd.body, at), mine: false),
          key: hex, via: 'Cloud', scope: 'To the channel', outcome: why));
    }
    return false;
  }

  /// Lets a test hand a command to [_onPluginData] without a server.
  @visibleForTesting
  void handlePluginData(MumbleClient m, MumblePluginData d) => _onPluginData(m, d);

  /// A command from someone on the server: checked, then on to the board,
  /// which decides whether to do it.
  void _onPluginData(MumbleClient m, MumblePluginData d) {
    if (d.id == IdentityAnnouncement.dataId) {
      _onAnnouncement(m, d);
      return;
    }
    if (d.id == Capabilities.dataId) {
      final c = Capabilities.decode(d.data);
      if (c != null && m.users.containsKey(d.sender) && _serverCaps[d.sender] != c) {
        _serverCaps[d.sender] = c;
        notifyListeners();
      }
      return;
    }
    if (d.id != commandDataId) return;
    final u = m.users[d.sender];
    final cmd = ReadCommand.parse(d.data);
    final me = identity;
    if (u == null || u.name.isEmpty || cmd == null || me == null) return;
    final context = switch (cmd.scope) {
      OthersCommand.scopeEveryone => OthersCommand.contextEveryone(),
      OthersCommand.scopeChannel => _serverChannelContext(m),
      OthersCommand.scopeOne => OthersCommand.contextOne(me.publicKey),
      _ => null,
    };
    if (context == null) return;
    Identity.verify(cmd.key, OthersCommand.signedPart(context, cmd.body), cmd.signature).then((good) {
      if (!good) {
        debugPrint('command: a bad signature from ${u.name}, dropped');
        return;
      }
      final who = people.byKey(cmd.key, u.name);
      if (who.muted) return;
      // A call's signal is the app's own
      const at = OthersCommand.headerLength;
      if (cmd.body.length > at && cmd.body[at] == OthersCommand.call) {
        if (cmd.scope == OthersCommand.scopeOne) _onCallSignal(who, Uint8List.sublistView(cmd.body, at + 1));
        return;
      }
      if (cmd.body.length > at && cmd.body[at] == OthersCommand.reaction) {
        _onReaction(who, Uint8List.sublistView(cmd.body, at + 1));
        return;
      }
      if (cmd.body.length > at && cmd.body[at] == OthersCommand.invite) {
        if (cmd.scope == OthersCommand.scopeOne) _onInvitation(who, Uint8List.sublistView(cmd.body, at + 1));
        return;
      }
      // A broadcast is for texts (and their reactions): it carries no command
      if (cmd.scope == OthersCommand.scopeEveryone) return;
      if (cmd.scope == OthersCommand.scopeChannel && !_channelTakes(m, cmd, u.name)) return;
      if (inVesselView && cmd.body.length > at && _playsToys(cmd.body[at])) {
        _refuseInSession(false, cmd.scope, u.name, cmd.key, Uint8List.sublistView(cmd.body, at), cmd.counter);
        return;
      }
      if (cmd.body.length > at && (cmd.body[at] == OthersCommand.estimStop || cmd.body[at] == OthersCommand.estimSet)) {
        _estimCommand(u.name, cmd);
        return;
      }
      if (cmd.body.length > at && cmd.body[at] >= OthersCommand.shareWatch && cmd.body[at] <= OthersCommand.shareBattery) {
        if (cmd.scope == OthersCommand.scopeOne) {
          _onShare(who, u.name, cmd.key, cmd.counter, Uint8List.sublistView(cmd.body, OthersCommand.headerLength),
              server: cmd);
        }
        return;
      }
      if (boardTakesCommands) {
        board.send(commandFromServer(u.name, cmd.body));
      } else if (board.state != BoardState.connected) {
        _phoneCommand(u.name, cmd);
      }
    });
  }

  Future<void> _loadEstim(SharedPreferences p) async {
    try {
      final lib = EstimLibrary.parse(await rootBundle.loadString('lib/toys/estim_presets.json'));
      estimLibrary = lib;
      final e = PhoneEstim(lib)
        ..remembered = p.getString('estimBox')
        ..onRememberedChanged = ((id) => id == null ? p.remove('estimBox') : p.setString('estimBox', id))
        ..safetyVersion = p.getInt('estimSafety') ?? 0
        ..onSafetyChanged = ((v) => p.setInt('estimSafety', v))
        ..feelFreq = p.getInt('estimFeelFreq') ?? coyoteFreqBalance
        ..feelWidth = p.getInt('estimFeelWidth') ?? coyoteWidthBalance
        ..onFeelChanged = (f, w) {
          p.setInt('estimFeelFreq', f);
          p.setInt('estimFeelWidth', w);
        };
      e.addListener(_syncPhoneCaps);
      // Without an answer awaited, and never queued: a frame that finds the last one still going is dropped (the unit
      // counts them by its counter), so what the unit shows is never old. Queued, they'd pile up and lag by seconds.
      var traceSeq = 0;
      var traceBusy = false;
      e.onTrace = (la, pa, lb, pb) {
        final st = board.status;
        if (traceBusy || board.state != BoardState.connected || !(st?.wantsEstimTrace ?? false) ||
            st!.version < commVersionEstimTrace) {
          return;
        }
        traceBusy = true;
        board.sendFast(unitEstimTraceMessage(traceSeq++, la, pa, lb, pb), tries: 1).whenComplete(() => traceBusy = false);
      };
      if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) VirtualCoyoteWindow(e.virtual);
      phoneEstim = e;
    } catch (err) {
      debugPrint('estim: no presets: $err');
    }
  }

  /// An e-stim command, taken whether or not a unit is connected (it's ours alone): decided by the rules
  /// (E-stim never goes to Anyone), played on the box, and said like any other heard.
  void _estimCommand(String from, ReadCommand cmd) {
    const at = OthersCommand.headerLength;
    if (cmd.body.length <= at) return;
    _estimTake(from, cmd.key, cmd.counter, cmd.scope, Uint8List.sublistView(cmd.body, at), direct: false);
  }

  /// An e-stim command, from the server or, [direct]ly, passed up by the unit (which has checked its signature).
  void _estimTake(String from, Uint8List key, int counter, int scope, Uint8List what, {required bool direct}) {
    if (inVesselView && what.isNotEmpty && _playsToys(what[0])) {
      _refuseInSession(direct, scope, from, key, what, counter);
      return;
    }
    final hex = _hexOf(key);
    final done = _estimInbox.take(hex, counter, scope, what, name: from);
    if (done == null) return;
    _onHeard(Heard(direct, done, Heard.estim, scope, from, key, what, counter));
  }

  /// How long a command heard over direct comms took, by the sender's clock (its counter): in the log, to see where
  /// the time goes (the clocks of two devices agree to some tens of ms).
  void _logLatency(Heard h) {
    final c = h.counter;
    if (c == null) return;
    final what = h.data.isEmpty ? 0 : h.data[0];
    debugPrint('direct: 0x${what.toRadixString(16)} from ${h.from} took ${_nowMs() - c} ms');
  }

  /// What the unit heard: E-stim and sharing messages that came over direct comms are the phone's to answer, and
  /// the rest is as it always was.
  void _onBoardHeard(Heard h) {
    if (h.direct && (h.what == Heard.estim || h.what == Heard.share)) {
      _logLatency(h);
      final who = people.byKey(h.key, h.from);
      if (who.muted || h.counter == null) return;
      if (h.what == Heard.estim) {
        _estimTake(h.from, h.key, h.counter!, h.scope, h.data, direct: true);
      } else if (h.scope == OthersCommand.scopeOne) {
        _onShare(who, h.from, h.key, h.counter!, h.data);
      }
      return;
    }
    _onHeard(h);
  }

  late final EstimInbox _estimInbox = EstimInbox(() => permissions.rules, () => phoneEstim,
      arbiter: arbiter,
      now: _nowMs,
      onApplied: (key, what) {
        shareHost.record(Capabilities.estim, ShareHost.estimBody(shareHost.body(Capabilities.estim), what),
            fromKey: key);
        // A STOP from someone allowed stops every class of toy
        if (what.isNotEmpty && what[0] == OthersCommand.estimStop) _stopVibes();
      });

  /// The box stops (not locking, and costing nobody a turn), as when a Vibe STOP from someone allowed comes.
  void _stopEstim() {
    final e = phoneEstim;
    if (e == null) return;
    e.stopAll();
    shareHost.record(Capabilities.estim,
        ShareHost.estimBody(shareHost.body(Capabilities.estim), Uint8List.fromList([OthersCommand.estimStop])));
  }

  /// Every Vibe toy stops, on the unit or the phone, as when an E-stim STOP from someone allowed comes.
  void _stopVibes() {
    final stop = Uint8List.fromList([OthersCommand.vibeStop]);
    if (board.state == BoardState.connected) board.send(commandOwn(stop));
    phoneToys.apply(stop);
    shareHost.record(Capabilities.vibe, Uint8List(0));
  }

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  /// Commands already taken or refused here (by whose and which), so one that comes again isn't done twice.
  final Set<String> _phoneSeen = {};
  final Map<String, int> _phoneCounters = {};

  /// A command for our toys with no unit to take it, decided as the unit does (core/app/others.c):
  /// by the rules, then done on the phone's own toys, and said like any other heard. Only Vibe
  /// toys: the display and sounds are the unit's.
  void _phoneCommand(String from, ReadCommand cmd) {
    const at = OthersCommand.headerLength;
    if (cmd.body.length <= at) return;
    final what = Uint8List.sublistView(cmd.body, at);
    final op = what[0];
    if (op != OthersCommand.vibeStop && op != OthersCommand.vibeSet && op != OthersCommand.vibePart) return;
    final hex = cmd.key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    if (!_phoneSeen.add('$hex:${cmd.counter}')) return;
    if (_phoneSeen.length > 128) _phoneSeen.remove(_phoneSeen.first);
    if (op != OthersCommand.vibePart) {
      // Newer than the last, or it's an old one played back
      if (cmd.counter <= (_phoneCounters[hex] ?? 0)) return;
      _phoneCounters[hex] = cmd.counter;
    }
    final done = permissions.rules.decide(RuleClass.vibe, hex,
            muted: false,
            channel: cmd.scope == OthersCommand.scopeChannel) ==
        Decision.taken;
    var taken = done;
    // Someone else's turn: not taken (a part is only the definition of a pattern, and goes with its set)
    if (taken && op != OthersCommand.vibePart &&
        arbiter.admit(Capabilities.vibe, hex, from, _nowMs(),
                stop: op == OthersCommand.vibeStop, channel: cmd.scope == OthersCommand.scopeChannel) ==
            Verdict.locked) {
      taken = false;
    }
    if (taken && op != OthersCommand.vibePart && !phoneToys.rejects(what)) {
      phoneToys.apply(what);
      shareHost.record(Capabilities.vibe, ShareHost.vibeBody(shareHost.body(Capabilities.vibe), what), fromKey: hex);
    }
    // A STOP from someone allowed stops every class of toy, and takes or costs no turn
    if (taken && op == OthersCommand.vibeStop) _stopEstim();
    _onHeard(Heard(false, taken, Heard.vibe, cmd.scope, from, cmd.key, what, cmd.counter));
  }

  // ----- Sharing the toys' state with senders (toys/share_*.dart) -----

  /// Who may send to our toys now, and what they're doing as the senders watching are told it.
  late final Arbiter arbiter = Arbiter(() => permissions.rules.sharing);
  late final ShareHost shareHost = ShareHost(arbiter,
      send: _shareToPerson, clock: _nowMs, pushGap: (h) => serverUser(h) != null ? ShareHost.pushEvery : directPushEvery,
      log: debugPrint);
  Timer? _shareTimer, _pushTimer;
  late final BatteryHost _batteryHost = BatteryHost(
      send: _shareToPerson,
      clock: _nowMs,
      devices: deviceBatteries,
      allowed: (hex, cls) => permissions.rules.decide(cls, hex, muted: false, channel: false) == Decision.taken);
  String _turnsJson = '';

  /// A sharing message to someone: over the server if they're on it, and otherwise over direct comms, to their board
  /// (in the room a direct command has, so a long one is cut down, and paced: see [_directShares]). One way, not
  /// both: these come often.
  void _shareToPerson(String personId, Uint8List what) {
    final key = _keyOf(personId);
    if (key == null) return;
    final u = serverUser(personId);
    final m = mumble;
    if (u != null && m != null) {
      _toServer(m, newCommand(OthersCommand.sharing(what)).withScope(OthersCommand.scopeOne), [u.session], theirKey: key);
      return;
    }
    final b = directBoard(personId);
    if (b == null || b.key == null || !boardTakesCommands) {
      debugPrint('share: no way to reach ${people[personId]?.name ?? personId} (server ${u != null}, direct ${b != null})');
      return;
    }
    const room = OthersCommand.whatMax - 1;
    var fit = fitting(what, room);
    // A state and the access for the same revision go as one command: each costs the unit's radio 300 ms
    final isState = what[0] == OthersCommand.shareState, isAccess = what[0] == OthersCommand.shareAccess;
    if (isState || isAccess) {
      for (final q in _directShares) {
        final other = q.what;
        if (q.person != personId || other.length < 6 || other[1] != what[1]) continue;
        if (other[0] != (isState ? OthersCommand.shareAccess : OthersCommand.shareState)) continue;
        if (!_sameBytes(other, 2, what, 2, 4)) continue;
        final both = isState ? ShareBoth.combine(what, other, room) : ShareBoth.combine(other, what, room);
        if (both != null) {
          _directShares.remove(q);
          fit = both;
        }
        break;
      }
    }
    if (fit == null) return;
    // A newer one of the same kind for the same person takes the place of one still waiting: a
    // state, an access and the two together are one kind
    int kind(Uint8List w) => w[0] == OthersCommand.shareAccess || w[0] == OthersCommand.shareBoth ? OthersCommand.shareState : w[0];
    final fitKind = kind(fit);
    bool same(String person, Uint8List w) =>
        person == personId && kind(w) == fitKind && (fitKind == OthersCommand.shareWatch || fitKind == OthersCommand.shareBattery || w[1] == fit![1]);
    _directShares.removeWhere((q) => same(q.person, q.what));
    _directShares.add((person: personId, what: fit));
    _directShareTimer ??= Timer.periodic(directShareEvery, (_) => _sendDirectShare());
    // Now, if the radio's had its turn since the last: after this call's other messages are in (a state's access)
    // (a unit's state and its access reach us as two messages, so a lone one waits a moment for the other)
    final alone = fit[0] == OthersCommand.shareState || fit[0] == OthersCommand.shareAccess;
    Timer(alone ? const Duration(milliseconds: 60) : Duration.zero, () {
      if (_nowMs() - _directShareAt >= directShareEvery.inMilliseconds) _sendDirectShare();
    });
  }

  int _directShareAt = 0;

  static bool _sameBytes(Uint8List a, int ai, Uint8List b, int bi, int n) {
    for (var i = 0; i < n; i++) {
      if (a[ai + i] != b[bi + i]) return false;
    }
    return true;
  }

  /// Sharing messages waiting to go over direct comms, one at a time: the unit that hears them checks each one's
  /// signature, which takes a while, and holds only a few.
  final List<({String person, Uint8List what})> _directShares = [];
  Timer? _directShareTimer;
  /// A unit sends one copy of one command every 100 ms and each goes out three times (direct.c), so it can take a
  /// command every 300 ms; more only waits in its queue of 8, where nothing can be taken back.
  static const directShareEvery = Duration(milliseconds: 300);

  /// Pushes to a watcher over direct comms: a state with its access is one command, 300 ms of the unit's time (it was
  /// two, and 2 s, before 0x5C).
  static const directPushEvery = 500;

  void _sendDirectShare() {
    final now = _nowMs();
    if (_directShares.isEmpty) {
      _directShareTimer?.cancel();
      _directShareTimer = null;
      return;
    }
    final q = _directShares.removeAt(0);
    _directShareAt = now;
    final b = directBoard(q.person);
    if (b == null || b.key == null || !boardTakesCommands) return;
    _toDirect(newCommand(OthersCommand.sharing(q.what)).withScope(OthersCommand.scopeOne), to: b);
  }

  /// End [keyHex]'s turns now, and stop what they set in the classes they held. Returns whether they held any.
  bool endTurn(String keyHex) {
    if (unitArbitrates) board.send(unitEndTurnMessage(_unhexKey(keyHex)));
    final held = arbiter.remove(keyHex);
    if (held.isEmpty) return false;
    if (held.contains(Capabilities.estim)) {
      phoneEstim?.stopAll();
      shareHost.record(Capabilities.estim,
          ShareHost.estimBody(shareHost.body(Capabilities.estim), Uint8List.fromList([OthersCommand.estimStop])));
    }
    if (held.contains(Capabilities.vibe) && board.state != BoardState.connected) {
      phoneToys.apply(Uint8List.fromList([OthersCommand.vibeStop]));
      shareHost.record(Capabilities.vibe, Uint8List(0));
    }
    shareHost.tick();
    notifyListeners();
    return true;
  }

  /// Whether a unit decides who may send to Vibe, Display and Sounds (commVersionTurns): the phone keeps E-stim.
  bool get unitArbitrates => board.state == BoardState.connected && (board.status?.version ?? 0) >= commVersionTurns;

  /// The wearer's STOP is on at the unit: as it last said, or as we told it.
  bool _unitLocked = false;

  /// One of the unit's toys is set to do something, as it last said: the floating STOP shows for it.
  bool _unitPlaying = false;

  /// Who is watching, by key: how to reach them when the unit has something to tell them.
  final Map<String, String> _shareHandles = {};

  /// The unit has something for a sender watching its toys: it can't sign it, so we do, and send it.
  void _onUnitShare(UnitShare s) {
    final handle = _shareHandles[_hexOf(s.key)];
    if (handle != null) _shareToPerson(handle, s.what);
  }

  /// The unit's STOP, or allowing: ours too, for what we run (and the unit isn't told what it said).
  void _onUnitStop(UnitStop s) {
    if (s.playing != _unitPlaying) {
      _unitPlaying = s.playing;
      notifyListeners();
    }
    if (s.locked == _unitLocked) return;
    if (s.locked) {
      _unitLocked = true;
      _stopEverything(false);
    } else {
      _allowCommands(false);
    }
  }

  List<TurnHolder> _unitHolders = [];

  /// Who holds turns on the unit, with one rule for all, in pieces: when all have come, they count against ours, and
  /// the unit wins if we've given the last slot away too.
  void _onUnitTurns(UnitTurns t) {
    if (t.first) _unitHolders = [];
    _unitHolders.addAll(t.holders);
    if (!t.last) return;
    arbiter.yields = true;
    final ended = arbiter.setMirror([for (final h in _unitHolders) (key: _hexOf(h.key), name: h.name)], _nowMs());
    if (ended.isNotEmpty) {
      // Their turns are gone: what they set stops
      _stopEstim();
      shareHost.tick();
    }
    notifyListeners();
  }

  bool? _estimTold;
  int _estimToldAt = 0;

  /// With a unit, whether this phone offers E-stim, for it to say to boards nearby over direct comms (the server
  /// hears it from us): when it changes and every 30 s while we do (the unit stops saying it after 90 s).
  void _tellUnitEstim() {
    if (board.state != BoardState.connected || (board.status?.version ?? 0) < commVersionDirectShare) {
      _estimTold = null;
      return;
    }
    final offered = myCaps?.has(Capabilities.estim) ?? false;
    final now = _nowMs();
    if (offered == _estimTold && (!offered || now - _estimToldAt < 30000)) return;
    _estimTold = offered;
    _estimToldAt = now;
    board.send(unitEstimMessage(offered));
  }

  String _lastHolders = '';
  int _holdersAt = 0;

  /// With a unit, and one rule for all: tell it who holds turns here, when that changes and every 30 s while any.
  void _tellUnitTurns() {
    final now = _nowMs();
    if (!unitArbitrates) {
      if (_lastHolders.isNotEmpty || _unitHolders.isNotEmpty) {
        _unitHolders = [];
        arbiter.setMirror(const [], now);
      }
      _lastHolders = '';
      _holdersAt = 0;
      _unitPlaying = false;
      _unitLocked = false;
      return;
    }
    final mine = arbiter.localHolders();
    final sig = mine.map((h) => h.key).join(',');
    if (sig == _lastHolders && _holdersAt != 0 && (mine.isEmpty || now - _holdersAt < 30000)) return;
    // The unit forgets a list after 90 s, and we first have to have said one
    if (sig.isEmpty && _lastHolders.isEmpty && _holdersAt != 0) return;
    _lastHolders = sig;
    _holdersAt = now;
    for (final m in unitTurnsMessages([for (final h in mine) TurnHolder(Uint8List.fromList(_unhexKey(h.key)), h.name)])) {
      board.send(m);
    }
  }

  static String _hexOf(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  static List<int> _unhexKey(String hex) => [for (var i = 0; i + 1 < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];

  /// The sharing messages taken lately, by who and which: once each, whatever order they come in (a direct one's
  /// repeat can come after the next message). Older state is dropped by its revision, not here.
  final Set<String> _shareSeen = {};

  /// A sharing message from [who], on the server or (no [server]) heard by the unit over direct comms (which has
  /// answered a watch for what it decides itself): a watch is ours to answer; state and access are the wearer's, for
  /// a page we have open for them.
  void _onShare(KnownPerson who, String name, Uint8List key, int counter, Uint8List what, {ReadCommand? server}) {
    if (what.isEmpty) return;
    final hex = _hexOf(key);
    if (!_shareSeen.add('$hex:$counter')) return;
    if (_shareSeen.length > 128) _shareSeen.remove(_shareSeen.first);
    switch (what[0]) {
      case OthersCommand.shareWatch:
        final w = ShareWatch.parse(what);
        if (w == null) return;
          if (w.have.isEmpty) _controlLeft(who.id);
        final rules = permissions.rules;
        bool may(int cls) =>
            rules.decide(cls, hex, muted: false, channel: false) == Decision.taken;
        // Vibe is the phone's to arbitrate only while no unit runs the toys
        final allowed = {
          if (may(Capabilities.estim)) Capabilities.estim,
          if (may(Capabilities.vibe) && board.state != BoardState.connected) Capabilities.vibe,
        };
        // What the unit answers for (Vibe, once there's one) isn't said here, nor is it for a class they may have
        final mine = {Capabilities.estim, if (!unitArbitrates) Capabilities.vibe};
        shareHost.onWatch(hex, who.id, name, w, allowed, mine: mine);
        _batteryHost.onWatch(hex, who.id, w);
        // A unit that decides for Vibe, Display and Sounds is told too (with a leave, and what's not E-stim's); one that
        // told us of the watch has it already, and is to reach them through us
        if (w.have.isEmpty || w.have.keys.any((c) => c != Capabilities.estim)) {
          if (unitArbitrates) {
            _shareHandles[hex] = who.id;
            if (server != null) board.send(commandFromServer(name, server.body));
          }
        }
      case OthersCommand.shareRequest:
        // The sender's button: listed as a request, as a command that wasn't allowed would be
        final r = ShareRequest.parse(what);
        if (r == null || !const [Capabilities.estim, Capabilities.vibe, Capabilities.display, Capabilities.sounds].contains(r.cls)) {
          return;
        }
        permissions.refused(r.cls, key, name, who.id,
            channel: false,
            what: 'Asked for permission to control your toys',
            conversation: personConversation(who.id).key);
      case OthersCommand.shareState:
        final s = ShareState.parse(what);
        if (s != null) _shareViews[hex]?.view.onState(s);
      case OthersCommand.shareAccess:
        final a = ShareAccess.parse(what);
        if (a != null) _shareViews[hex]?.view.onAccess(a);
      case OthersCommand.shareBattery:
        final b = ShareBattery.parse(what);
        if (b != null) _shareViews[hex]?.view.onBattery(b);
      case OthersCommand.shareBoth:
        final both = ShareBoth.split(what);
        if (both != null) {
          _shareViews[hex]?.view.onState(both.$1);
          _shareViews[hex]?.view.onAccess(both.$2);
        }
    }
  }

  final Map<String, ({ShareView view, int pages})> _shareViews = {};

  /// What was last commanded to each channel, heard or sent (not the wearers' state: see toys/channel_state.dart).
  final ChannelStates channelStates = ChannelStates();

  /// A Toys page for [personId] is open: watch their toys, and be told what they do and who may send. Null if we can't
  /// (no key of theirs, or the server isn't there). Give it back with [unwatchShared].
  ShareView? watchShared(String personId) {
    final key = _keyOf(personId);
    if (key == null || identity == null) return null;
    final hex = key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final have = _shareViews[hex];
    if (have != null) {
      _shareViews[hex] = (view: have.view, pages: have.pages + 1);
      return have.view;
    }
    final view = ShareView(
      wearerKey: hex,
      send: (w) => _shareToPerson(personId, w.encode()),
      every: () => serverUser(personId) != null ? ShareWatch.watchEvery : ShareWatch.watchEveryDirect,
      sendRequest: (r) => _shareToPerson(personId, r.encode()),
    );
    _shareViews[hex] = (view: view, pages: 1);
    view.start();
    return view;
  }

  void unwatchShared(ShareView view) {
    final have = _shareViews[view.wearerKey];
    if (have == null || have.view != view) return;
    if (have.pages > 1) {
      _shareViews[view.wearerKey] = (view: view, pages: have.pages - 1);
      return;
    }
    _shareViews.remove(view.wearerKey);
    view.dispose();
  }

  // ----- Conversations -----

  bool get _serverUp => mumble?.state == MumbleState.connected;
  bool get _directUp => boardTakesCommands && (boardSettings?.direct?.on ?? false);

  /// Everyone who can hear us, by any means.
  Conversation get everyoneConversation =>
      conversations.get(Conversation.everyoneKey(), ConversationKind.everyone, 'Broadcast');

  /// Our channel on the server, and our direct comms channel, while we're
  /// on them.
  Conversation? get serverConversation {
    final m = mumble;
    if (m == null || !_serverUp) return null;
    final channel = m.channelPath(m.myChannel);
    return conversations.get(Conversation.serverKey(channel), ConversationKind.server, channel);
  }

  Conversation? get directConversation {
    final d = boardSettings?.direct;
    if (!_directUp || d == null) return null;
    return conversations.get(Conversation.directKey(d.id), ConversationKind.direct, d.keyed ? d.group : 'Open channel');
  }

  /// Someone's conversation, by who they are (KnownPerson.id).
  Conversation personConversation(String personId) => conversations.get(
      Conversation.personKey(personId), ConversationKind.person, people[personId]?.name ?? '');

  static String personOf(Conversation c) => c.key.substring('person:'.length);

  /// Someone, by who they are: on the server (anywhere on it), or heard
  /// nearby.
  MumbleUser? serverUser(String personId) {
    final m = mumble;
    if (m == null || !_serverUp) return null;
    for (final u in m.users.values) {
      if (u.session != m.mySession && personOfUser(u).id == personId) return u;
    }
    return null;
  }

  NearbyBoard? directBoard(String personId) {
    if (!_directUp) return null;
    for (final b in nearby.values) {
      if (personOfBoard(b).id == personId) return b;
    }
    return null;
  }

  /// Whether a conversation can be sent to now.
  bool isOnline(Conversation c) => switch (c.kind) {
        ConversationKind.everyone => _serverUp || _directUp,
        ConversationKind.server => serverConversation?.key == c.key,
        ConversationKind.direct => directConversation?.key == c.key,
        ConversationKind.person => serverUser(personOf(c)) != null || directBoard(personOf(c)) != null,
      };

  static int _scopeOf(Conversation c) => switch (c.kind) {
        ConversationKind.everyone => OthersCommand.scopeEveryone,
        ConversationKind.server || ConversationKind.direct => OthersCommand.scopeChannel,
        ConversationKind.person => OthersCommand.scopeOne,
      };

  static String _html(String text) =>
      text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('\n', '<br>');

  /// Over direct comms: to every board in our group, signed for everyone or
  /// for the group's channel, or to one board, signed for its wearer.
  void _toDirect(OthersCommand cmd, {NearbyBoard? to}) {
    final List<int> context;
    if (to != null) {
      if (to.key == null) return;     // nobody we can sign for
      context = OthersCommand.contextOne(to.key!);
    } else if (cmd.scope == OthersCommand.scopeChannel) {
      context = OthersCommand.contextDirectChannel(_unhex(boardSettings?.direct?.id ?? ''));
    } else {
      context = OthersCommand.contextEveryone();
    }
    _sendSigned(cmd, context, (signed) => board.send(commandToDirect(to == null ? const [] : [to.id], signed)));
  }

  /// Over the server, to these sessions.
  void _toServer(MumbleClient m, OthersCommand cmd, List<int> sessions, {Uint8List? theirKey}) {
    if (sessions.isEmpty) return;
    final context = switch (cmd.scope) {
      OthersCommand.scopeChannel => _serverChannelContext(m),
      OthersCommand.scopeOne => OthersCommand.contextOne(theirKey!),
      _ => OthersCommand.contextEveryone(),
    };
    _sendSigned(cmd, context, (signed) => m.sendPluginData(sessions, commandDataId, signed));
  }

  /// Someone's key, by who they are, if they've one.
  Uint8List? _keyOf(String personId) => people[personId]?.key;

  /// Text a conversation: over the server as a Mumble text message (to the
  /// channel, or to one person), and over direct comms as one of ours.
  /// Returns false if it couldn't go anywhere.
  bool sendText(Conversation c, String text, {bool typed = true}) {
    text = text.trim();
    if (text.isEmpty) return false;
    final m = mumble;
    var sent = false;
    // Over direct comms: in one command, or in parts if it's long, numbered
    // now, so the first's counter is the text's id, the same over the server
    final textId = Random().nextInt(0x10000);
    final parts = [for (final part in OthersCommand.sendText(text, id: textId)) newCommand(part).withScope(_scopeOf(c))];
    final msgId = parts.first.counter;
    void toDirect({NearbyBoard? to}) {
      for (final part in parts) {
        _toDirect(part, to: to);
      }
    }
    final idMark = _idMark(msgId);
    // How it went, for its details
    final now = DateTime.now().millisecondsSinceEpoch;
    final routes = <MessageRoute>[];
    void toServer(String html, {int? session}) {
      if (session == null) {
        m!.sendText(html);
      } else {
        m!.sendTextTo(session, html);
      }
      routes.add(_serverRoute(m, now, utf8.encode(html).length, alone: session != null));
      sent = true;
    }
    void toDirectRoute({NearbyBoard? to}) {
      toDirect(to: to);
      routes.add(MessageRoute(MessageRoute.direct, now,
          channel: _directInfo?.name ?? '',
          bytes: utf8.encode(text).length,
          radio: _directInfo,
          sends: directCommandSends,
          packets: [
            for (final (i, p) in parts.indexed)
              RadioPacket(i, p.counter,
                  directFrameBytes(OthersCommand.headerLength + p.what.length + OthersCommand.signatureLength,
                      targets: to == null ? 0 : 1))
          ]));
      sent = true;
    }
    switch (c.kind) {
      case ConversationKind.everyone:
        if (_serverUp) toServer(_html(text) + _everyoneMark + idMark);
        if (_directUp) toDirectRoute();
      case ConversationKind.server:
        if (serverConversation?.key == c.key) toServer(_html(text) + idMark);
      case ConversationKind.direct:
        if (directConversation?.key == c.key) toDirectRoute();
      case ConversationKind.person:
        // Both ways they can be reached: they keep the first that comes
        final u = serverUser(personOf(c));
        final b = directBoard(personOf(c));
        if (u != null) toServer(_html(text) + idMark, session: u.session);
        if (b != null && b.key != null) toDirectRoute(to: b);
    }
    if (sent) {
      if (typed) _sentTexts[text] = now;
      conversations.add(c, ConversationEntry(
          from: '', mine: true, kind: ConversationEntry.text, body: text, ref: _myRef('$msgId'),
          details: MessageDetails(_scopeOf(c), routes)));
    }
    return sent;
  }

  /// Whether a photo can go to a conversation now: over the server only,
  /// to its channel, or to someone on it.
  bool canSendPhoto(Conversation c) {
    final m = mumble;
    if (!_serverUp || !m!.allowHtml) return false;
    return switch (c.kind) {
      ConversationKind.everyone => true,
      ConversationKind.server => serverConversation?.key == c.key,
      ConversationKind.person => serverUser(personOf(c)) != null,
      ConversationKind.direct => false,
    };
  }

  /// Send a photo (any picture) to a conversation, over the server, made
  /// small enough for it. Returns why not, or null once it's gone.
  Future<String?> sendPhoto(Conversation c, Uint8List picture) async {
    if (!canSendPhoto(c)) return 'Photos go over the server: not on it just now';
    final m = mumble!;
    final jpeg = await compute(shrinkPhoto, (picture, m.imageMessageLength));
    if (jpeg == null) return "That photo couldn't be made small enough for the server";
    if (!canSendPhoto(c)) return 'The server went meanwhile';
    final msgId = newCommand(OthersCommand.stopAll()).counter;    // a number of ours, for its id
    final html = photoMessage(jpeg) + _idMark(msgId);
    switch (c.kind) {
      case ConversationKind.everyone:
        m.sendText(html + _everyoneMark);
      case ConversationKind.server:
        m.sendText(html);
      case ConversationKind.person:
        m.sendTextTo(serverUser(personOf(c))!.session, html);
      case ConversationKind.direct:
        return 'Photos go over the server only';
    }
    final name = await conversations.savePhoto(jpeg, 'jpeg');
    if (name != null) {
      conversations.add(c, ConversationEntry(
          from: '', mine: true, kind: ConversationEntry.photo, body: name, ref: _myRef('$msgId:p0')));
    }
    return null;
  }

  // ----- Pictures on others' displays -----

  /// Marks a server text as a picture for displays, which the receiving
  /// app gives its unit rather than putting in the conversation.
  static const _displayMark = '<!-- dl-display -->';

  /// Put a picture of ours on the displays of those in a conversation, for
  /// [seconds] (0 until they move on): over the server only, as a text
  /// with the picture, then the command that shows it, by its hash. Returns
  /// why not, or null once it's gone.
  Future<String?> sendDisplayPicture(Conversation c, Uint8List picture, int seconds) async {
    if (!canSendPhoto(c)) return 'Your own pictures go over the server: not on it just now';
    final m = mumble!;
    final made = await compute(displayPicture, (picture, m.imageMessageLength));
    if (made == null) {
      return "That picture can't go on a display: too big (a GIF can be up to $displayGifSide px across)";
    }
    if (!canSendPhoto(c)) return 'The server went meanwhile';
    final (bytes, kind) = made;
    final hash = sha256.convert(bytes).bytes;
    final html = '<img src="data:image/${kind == pictureGif ? 'gif' : 'jpeg'};base64,${base64Encode(bytes)}" />'
        '$_displayMark';
    switch (c.kind) {
      case ConversationKind.everyone:
        m.sendText(html + _everyoneMark);
      case ConversationKind.server:
        m.sendText(html);
      case ConversationKind.person:
        final u = serverUser(personOf(c));
        if (u == null) return 'They aren\'t on the server just now';
        m.sendTextTo(u.session, html);
      case ConversationKind.direct:
        return 'Your own pictures go over the server only';
    }
    // After the picture, which the server passes on first
    sendCommandTo(c, newCommand(OthersCommand.showPicture(hash: hash, seconds: seconds)), serverOnly: true);
    return null;
  }

  /// Pictures for our display that have come over the server, by their
  /// hash (hex): what they are, and when they came, kept a while for the
  /// command that shows them; and the commands come first, waiting for
  /// theirs.
  final Map<String, (Uint8List, int, int)> _displayPictures = {};
  final Map<String, int> _picturesWanted = {};
  static const _picturesFor = 120000;   // ms
  Future<void> _picturesSending = Future.value();

  void _prunePictures() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _displayPictures.removeWhere((_, v) => now - v.$3 > _picturesFor);
    _picturesWanted.removeWhere((_, at) => now - at > _picturesFor);
    while (_displayPictures.length > 4) {
      _displayPictures.remove(_displayPictures.keys.first);
    }
  }

  /// A picture for our display, as it came over the server.
  void _onDisplayPicture(Uint8List bytes, String ext) {
    _prunePictures();
    final key = sha256.convert(bytes).toString();
    final kind = ext == 'gif' ? pictureGif : pictureJpeg;
    _displayPictures[key] = (bytes, kind, DateTime.now().millisecondsSinceEpoch);
    if (_picturesWanted.remove(key) != null) _givePicture(key);
  }

  /// Our unit took a command to show a picture sent it: it's given the
  /// picture, now or once it comes.
  void _onPictureShown(Uint8List op) {
    if (op.length != 4 + 32 || op[3] != OthersCommand.pictureSent) return;
    _prunePictures();
    final key = op.sublist(4).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    if (_displayPictures.containsKey(key)) {
      _givePicture(key);
    } else {
      _picturesWanted[key] = DateTime.now().millisecondsSinceEpoch;
    }
  }

  /// Give the unit a picture, one at a time, a few pieces at a time, each
  /// few waiting for the unit to say it's got them.
  void _givePicture(String key) {
    final p = _displayPictures[key];
    if (p == null) return;
    _picturesSending = _picturesSending.then((_) async {
      if (board.state != BoardState.connected || (board.status?.version ?? 0) < commVersionPictures) return;
      final hash = [for (var i = 0; i < key.length; i += 2) int.parse(key.substring(i, i + 2), radix: 16)];
      final pieces = pictureMessages(p.$1, p.$2, hash, board.maxWrite);
      for (final piece in pieces) {
        final wantsAck = piece[1] & 4 != 0 || piece[1] & 2 != 0;
        final ack = wantsAck ? board.pictureAcks.firstWhere((a) => !a.sound).timeout(const Duration(seconds: 5)) : null;
        if (!await board.sendFast(piece)) {
          ack?.ignore();
          return;
        }
        if (ack != null) {
          try {
            final a = await ack;
            if (!a.ok) {
              debugPrint('picture: the unit didn\'t take it');
              return;
            }
          } catch (_) {
            debugPrint('picture: the unit didn\'t answer');
            return;
          }
        }
      }
    });
  }

  // ----- Sounds from others' speakers -----

  /// Marks a server text as a sound for units' speakers, which the
  /// receiving app gives its unit rather than putting in the conversation.
  static const _soundMark = '<!-- dl-sound -->';

  /// The most a sound can be: what the unit takes, and the server too, in
  /// base64, with the rest of the text.
  int get soundRoom {
    final chars = mumble?.imageMessageLength ?? 0;
    // Less the speaker picture it goes in, and the words (sent_sounds.dart)
    return chars <= 0 ? soundMaxBytes : min(soundMaxBytes, (chars - 3072) * 3 ~/ 4);
  }

  /// Play a sound of ours ([soundFor] made it) from the speakers of those
  /// in a conversation: over the server only, as a text with the sound,
  /// then the command that plays it, by its hash. Returns why not, or null
  /// once it's gone.
  Future<String?> sendSound(Conversation c, SentSound sound, {int visualizer = 0}) async {
    if (!canSendPhoto(c)) return 'Sounds go over the server: not on it just now';
    final m = mumble!;
    final html = soundMessage(sound) + _soundMark;
    if (m.imageMessageLength > 0 && html.length > m.imageMessageLength) {
      return "That's too big for the server (it takes ${m.imageMessageLength ~/ 1365} KB at most)";
    }
    switch (c.kind) {
      case ConversationKind.everyone:
        m.sendText(html + _everyoneMark);
      case ConversationKind.server:
        m.sendText(html);
      case ConversationKind.person:
        final u = serverUser(personOf(c));
        if (u == null) return 'They aren\'t on the server just now';
        m.sendTextTo(u.session, html);
      case ConversationKind.direct:
        return 'Sounds go over the server only';
    }
    // After the sound, which the server passes on first
    sendCommandTo(c, newCommand(OthersCommand.playSound(sha256.convert(sound.bytes).bytes, visualizer: visualizer)),
        serverOnly: true);
    return null;
  }

  /// Sounds for our unit that have come over the server, by their hash
  /// (hex), as pictures are: what they are, and when they came; and the
  /// commands that came first, waiting for theirs.
  final Map<String, (Uint8List, int, int)> _sentSounds = {};
  final Map<String, int> _soundsWanted = {};
  Future<void> _soundsSending = Future.value();

  void _pruneSounds() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _sentSounds.removeWhere((_, v) => now - v.$3 > _picturesFor);
    _soundsWanted.removeWhere((_, at) => now - at > _picturesFor);
    while (_sentSounds.length > 4) {
      _sentSounds.remove(_sentSounds.keys.first);
    }
  }

  /// A sound for our unit, as it came over the server.
  void _onSentSound(Uint8List bytes, int kind) {
    if (bytes.isEmpty || bytes.length > soundMaxBytes) return;
    _pruneSounds();
    final key = sha256.convert(bytes).toString();
    _sentSounds[key] = (bytes, kind, DateTime.now().millisecondsSinceEpoch);
    if (_soundsWanted.remove(key) != null) _giveSound(key);
  }

  /// Our unit took a command to play a sound sent it: it's given the
  /// sound, now or once it comes.
  void _onSoundPlayed(Uint8List op) {
    if (op.length != 1 + 1 + 32 || op[0] != OthersCommand.sound) return;
    _pruneSounds();
    final key = op.sublist(2).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    if (_sentSounds.containsKey(key)) {
      _giveSound(key);
    } else {
      _soundsWanted[key] = DateTime.now().millisecondsSinceEpoch;
    }
  }

  /// Give the unit a sound, as a picture's given, one at a time.
  void _giveSound(String key) {
    final p = _sentSounds[key];
    if (p == null) return;
    _soundsSending = _soundsSending.then((_) async {
      if (board.state != BoardState.connected || (board.status?.version ?? 0) < commVersionSounds) return;
      final hash = [for (var i = 0; i < key.length; i += 2) int.parse(key.substring(i, i + 2), radix: 16)];
      for (final piece in soundMessages(p.$1, p.$2, hash, board.maxWrite)) {
        final wantsAck = piece[1] & 4 != 0 || piece[1] & 2 != 0;
        final ack = wantsAck ? board.pictureAcks.firstWhere((a) => a.sound).timeout(const Duration(seconds: 5)) : null;
        if (!await board.sendFast(piece)) {
          ack?.ignore();
          return;
        }
        if (ack != null) {
          try {
            if (!(await ack).ok) {
              debugPrint('sound: the unit didn\'t take it');
              return;
            }
          } catch (_) {
            debugPrint('sound: the unit didn\'t answer');
            return;
          }
        }
      }
    });
  }

  /// A hidden mark on a server text, for the app's id for it: who wrote it
  /// and their number for it. Mumble's own apps don't show it.
  String _idMark(int msgId) => identity == null ? '' : '<!-- dl-id:${identity!.id}:$msgId -->';
  static final _idOf = RegExp(r'<!-- dl-id:([0-9a-f]{16}):(\d+) -->');

  /// Our own text's or photo's id.
  String _myRef(String id) => identity == null ? '' : messageRef(identity!.id, id);

  /// React to a text or photo, with an emoji, or none to take ours back:
  /// shown here at once, and sent to whoever the conversation reaches.
  void react(Conversation c, ConversationEntry e, String? emoji) {
    if (e.ref.isEmpty) return;
    if (emoji == null || e.reactions[''] == emoji) {
      e.reactions.remove('');
      emoji = null;
    } else {
      e.reactions[''] = emoji;
    }
    conversations.changed();
    final ref = _unhex(e.ref);
    sendCommandTo(c, newCommand(OthersCommand.reactTo(ref, emoji ?? '')), log: false);
  }

  /// Someone reacted to a text or photo, wherever it is.
  void _onReaction(KnownPerson who, Uint8List data) {
    if (data.length < 8) return;
    final ref = data.sublist(0, 8).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final found = conversations.byRef(ref);
    if (found == null) return;
    final emoji = utf8.decode(data.sublist(8), allowMalformed: true);
    final e = found.$2;
    if (emoji.isEmpty) {
      e.reactions.remove(who.id);
    } else {
      e.reactions[who.id] = emoji;
    }
    conversations.changed();
  }

  /// Send a command (for their Terminals or Vibe toys) to a
  /// conversation: everyone in it, whichever ways reach them. Returns false
  /// if it couldn't go anywhere.
  bool sendCommandTo(Conversation c, OthersCommand command, {bool log = true, bool serverOnly = false}) {
    // A broadcast is for texts: only a reaction to one goes with it
    if (c.kind == ConversationKind.everyone && command.what.isNotEmpty && command.what[0] != OthersCommand.reaction) {
      return false;
    }
    // A server channel that doesn't have us among its commanders, or takes no commands: nothing is sent to it
    if (c.kind == ConversationKind.server && command.what.isNotEmpty &&
        OthersCommand.isChannelCommand(command.what[0]) && !mayCommandServerChannel) {
      return false;
    }
    final cmd = command.withScope(_scopeOf(c));
    final m = mumble;
    var sent = false;
    void toServer(List<int> sessions, {Uint8List? theirKey}) {
      if (sessions.isEmpty) return;
      _toServer(m!, cmd, sessions, theirKey: theirKey);
      sent = true;
    }
    void toDirect({NearbyBoard? to}) {
      if (serverOnly) return;
      _toDirect(cmd, to: to);
      sent = true;
    }
    final channelSessions = _serverUp ? [for (final u in m!.channelUsers) u.session] : const <int>[];
    switch (c.kind) {
      case ConversationKind.everyone:
        if (_serverUp) toServer(channelSessions);
        if (_directUp) toDirect();
      case ConversationKind.server:
        if (serverConversation?.key == c.key) toServer(channelSessions);
      case ConversationKind.direct:
        if (directConversation?.key == c.key) toDirect();
      case ConversationKind.person:
        // Both ways they can be reached, signed for them alone: their board
        // does it once, by whichever way first comes that they allow
        final key = _keyOf(personOf(c));
        final u = serverUser(personOf(c));
        final b = directBoard(personOf(c));
        if (u != null && key != null) toServer([u.session], theirKey: key);
        if (b != null && b.key != null) toDirect(to: b);
    }
    // What we told a channel (also a slider's many small commands, which aren't logged)
    if (sent && c.kind != ConversationKind.person) {
      final k = _kindOf(cmd.what);
      if (k == ConversationEntry.vibe || k == ConversationEntry.estim) {
        channelStates.record(c.key, k == ConversationEntry.estim ? Capabilities.estim : Capabilities.vibe, cmd.what, '',
            _nowMs(), mine: true);
      }
    }
    if (sent && log) {
      final op = cmd.what;
      final kind = _kindOf(op);
      if (kind == ConversationEntry.vibe || kind == ConversationEntry.estim) {
        _controlActivity(c, '', '', mine: true);
      } else {
        conversations.add(c, ConversationEntry(from: '', mine: true, kind: kind, body: describeCommand(op, mine: true)));
      }
    }
    return sent;
  }

  // ----- HiveMind Control sessions in the conversations -----

  /// Who is sending toy commands (or whom we are), by conversation and person: noted in the conversation when it
  /// starts, and when it ends (they leave the controls, or send nothing for [_controlIdle]).
  final Map<String, _ControlSession> _controlSessions = {};
  Timer? _controlTimer;
  static const _controlIdle = Duration(minutes: 2);

  void _controlActivity(Conversation c, String who, String from, {required bool mine}) {
    final key = '${c.key}\n${mine ? '' : who}';
    final s = _controlSessions[key];
    if (s != null) {
      s.last = DateTime.now();
      return;
    }
    _controlSessions[key] = _ControlSession(c, who, from, mine);
    conversations.add(c, ConversationEntry(
        from: from, who: who, mine: mine, kind: ConversationEntry.control, body: 'started a HiveMind Control session'));
    _controlTimer ??= Timer.periodic(const Duration(seconds: 5), (_) => _controlTick());
  }

  void _controlTick() {
    final now = DateTime.now();
    for (final k in [..._controlSessions.keys]) {
      if (now.difference(_controlSessions[k]!.last) >= _controlIdle) _controlEnd(k);
    }
  }

  void _controlEnd(String key) {
    final s = _controlSessions.remove(key);
    if (s == null) return;
    conversations.add(s.c, ConversationEntry(
        from: s.from, who: s.who, mine: s.mine, kind: ConversationEntry.control, body: 'ended the HiveMind Control session'));
    if (_controlSessions.isEmpty) {
      _controlTimer?.cancel();
      _controlTimer = null;
    }
  }

  /// [who] has left the controls: their sessions end now.
  void _controlLeft(String who) {
    for (final k in [..._controlSessions.keys]) {
      final s = _controlSessions[k]!;
      if (!s.mine && s.who == who) _controlEnd(k);
    }
  }

  // ----- Following along, on our own toys -----

  /// The Vibe channels our own unit's toys follow, those connected, as
  /// /api/state's "mapped" says, whatever we let others do; 0 for none.
  int myVibeChannels = 0;

  /// The toys connected to our own unit: the name people know them by (a Lush, not a model number), and how
  /// hard they're running, 0 to 100. For the {{toys}} variables in a HiveSight session's words.
  List<(String, int)> myToys = const [];

  /// The same toys' batteries: name, the channels it follows (a bit each) and percent (-1 not known). For a
  /// HiveSight Guide who may use them.
  List<(String, int, int)> myToyBatteries = const [];

  /// The Vibe toys a sender's commands would run (the unit's, or with no unit the phone's own) that say their
  /// battery: name, channels (a bit each), percent.
  List<(String, int, int)> get vibeBatteries => [
        for (final (name, channels, battery) in board.state == BoardState.connected
            ? myToyBatteries
            : [
                for (final t in phoneToys.connected)
                  (
                    t.model,
                    t.outputs.fold<int>(
                        0, (m, o) => o.channel >= 0 && o.channel < OthersCommand.vibeChannels ? m | (1 << o.channel) : m),
                    t.battery
                  ),
              ])
          if (battery >= 0 && battery <= 100) (name, channels, battery),
      ];

  /// Those and the E-stim box, as senders watching are told of them.
  List<DeviceBattery> deviceBatteries() => [
        for (final (name, channels, battery) in vibeBatteries) DeviceBattery(Capabilities.vibe, name, battery, channels),
        if ((phoneEstim?.battery ?? -1) >= 0) DeviceBattery(Capabilities.estim, 'E-stim box', phoneEstim!.battery),
      ];

  void _myVibeState(String json) {
    try {
      final j = jsonDecode(json);
      if (j is! Map<String, dynamic> || j['mapped'] is! num) return;
      final mapped = (j['mapped'] as num).toInt() & OthersCommand.allChannels;
      // The unit's own look for toys is as it's set here
      if (_autoToysSent == null || (j['auto'] is num && ((j['auto'] as num) != 0) != autoReconnectToys)) {
        _autoToysSent = null;
        _syncAutoToys();
      }
      final toys = <(String, int)>[];
      final batteries = <(String, int, int)>[];
      for (final d in (j['devices'] as List? ?? const [])) {
        if (d is! Map || d['state'] != 'connected') continue;
        final name = '${d['model'] ?? d['name'] ?? ''}'.trim();
        if (name.isEmpty) continue;
        // The phone can take it over when the unit's gone
        if (d['addr'] case final String addr when addr.length == 12) phoneToys.rememberFromUnit(addr.toLowerCase());
        var level = 0, channels = 0;
        for (final o in (d['outputs'] as List? ?? const [])) {
          if (o is! Map) continue;
          final c = (o['channel'] as num?)?.toInt() ?? -1;
          if (c >= 0 && c < OthersCommand.vibeChannels) channels |= 1 << c;
          final max = (o['max'] as num?)?.toInt() ?? 0;
          final l = (o['level'] as num?)?.toInt() ?? 0;
          if (max > 0) level = level > l * 100 ~/ max ? level : l * 100 ~/ max;
        }
        toys.add((name, level.clamp(0, 100)));
        batteries.add((name, channels, (d['battery'] as num?)?.toInt() ?? -1));
      }
      var same = mapped == myVibeChannels && toys.length == myToys.length;
      for (var i = 0; same && i < toys.length; i++) {
        same = toys[i] == myToys[i];
      }
      if (same && listEquals(batteries, myToyBatteries)) return;
      myToyBatteries = batteries;
      myVibeChannels = mapped;
      myToys = toys;
      notifyListeners();
    } catch (_) {}
  }

  /// Whether our own toys can follow along with what we send others'.
  bool get canFollowAlong =>
      board.state == BoardState.connected &&
      (board.status?.version ?? 0) >= commVersionFollow &&
      myVibeChannels != 0;

  /// Whether they do, as picked on the Toys page: kept.
  bool followAlong = false;

  void setFollowAlong(bool on) {
    followAlong = on;
    _prefs?.setBool('followAlong', on);
    notifyListeners();
  }

  /// Whether what's sent others' toys now goes to ours too.
  bool get followingAlong => followAlong && canFollowAlong;

  /// A Vibe command for our own toys, as we send it others, when we follow
  /// along.
  void runOwn(OthersCommand cmd) {
    if (followingAlong) board.send(commandOwn(cmd.what));
  }

  /// A Vibe or E-stim command from this phone's own Toys page, played on the phone's own toys and box with no
  /// one's say: the wearer is the sender. E-stim still waits for the limits to be set and the box to be there.
  void runOnPhone(OthersCommand cmd) {
    final what = cmd.what;
    if (what.isEmpty) return;
    switch (what[0]) {
      case OthersCommand.vibeStop || OthersCommand.vibeSet:
        phoneToys.apply(what);
        shareHost.record(Capabilities.vibe, ShareHost.vibeBody(shareHost.body(Capabilities.vibe), what));
      case OthersCommand.estimStop:
        stopEverything();   // the wearer's own STOP on this phone: every toy
      case OthersCommand.estimSet:
        if (phoneEstim?.apply(what) ?? false) {
          shareHost.record(Capabilities.estim, ShareHost.estimBody(shareHost.body(Capabilities.estim), what));
        }
    }
  }

  // ----- Favourite patterns, on the unit -----

  /// The hash of the favourites the unit has, as /api/state says, and how
  /// much room it has for them (0: it needs flashing over USB to keep them).
  String? _unitFavourites;
  String? _sentFavourites;
  int unitFavouritesRoom = 0;

  bool get unitTakesFavourites =>
      board.state == BoardState.connected && (board.status?.version ?? 0) >= commVersionFavourites;

  /// Whether the unit has our favourites as they are now.
  bool get unitFavouritesUpToDate => _unitFavourites != null && _unitFavourites == _favouritesHash().$1;

  /// What goes to the unit: as much as fits there (16 KB until it's said).
  (Uint8List, List<PatternEntry>) favouritesForUnit() =>
      patterns.favouritesDocument(unitFavouritesRoom > 0 ? unitFavouritesRoom : 16384);

  (String, Uint8List) _favouritesHash() {
    final (doc, _) = favouritesForUnit();
    return (fnv1a(doc).toRadixString(16).padLeft(8, '0'), doc);
  }

  void _favouritesState(String json) {
    try {
      final j = jsonDecode(json);
      if (j is! Map<String, dynamic> || j['favs'] is! String) return;
      final room = (j['favmax'] as num?)?.toInt() ?? 0;
      if (j['favs'] == _unitFavourites && room == unitFavouritesRoom) return;
      _unitFavourites = j['favs'] as String;
      unitFavouritesRoom = room;
      notifyListeners();
      _syncFavourites();
    } catch (_) {}
  }

  /// Give the unit our favourites if it hasn't them as they are.
  void _syncFavourites() {
    if (!unitTakesFavourites || _unitFavourites == null) return;
    final (hash, doc) = _favouritesHash();
    if (hash == _unitFavourites) {
      _sentFavourites = hash;
      return;
    }
    if (hash == _sentFavourites) return;      // on its way
    _sentFavourites = hash;
    for (final piece in favouritesMessages(doc, board.maxWrite)) {
      board.send(piece);
    }
    // For the unit to say it has them
    Future.delayed(const Duration(milliseconds: 800), () {
      if (unitTakesFavourites) board.request('GET', '/api/state').catchError((_) => RemoteAnswer(0, ''));
    });
  }

  // ----- Custom patterns playing on others' toys -----

  /// How often the custom patterns we're playing on others' toys go again,
  /// for anyone who missed them: their boards hold off till they have one.
  static const patternAgainEvery = Duration(seconds: 30);

  /// Those playing, by the conversation they're played to.
  final Map<String, (Conversation, List<VibePattern>)> _playing = {};
  Timer? _patternsAgain;

  /// Send a custom pattern's definition to a conversation, in parts, before
  /// the set that plays it.
  /// With [own], to our own toys as well, following along.
  void sendPattern(Conversation c, VibePattern p, {bool own = false}) {
    final def = p.encode();
    for (final part in OthersCommand.patternParts(def, VibePattern.hashOf(def))) {
      final cmd = newCommand(part);
      sendCommandTo(c, cmd, log: false);
      if (own) runOwn(cmd);
    }
  }

  /// The custom patterns playing on a conversation's toys now, none when
  /// they're stopped: sent again every [patternAgainEvery] while they play.
  void setPlayingPatterns(Conversation c, List<VibePattern> ps) {
    if (ps.isEmpty) {
      _playing.remove(c.key);
    } else {
      _playing[c.key] = (c, List.of(ps));
    }
    if (_playing.isEmpty) {
      _patternsAgain?.cancel();
      _patternsAgain = null;
    } else {
      _patternsAgain ??= Timer.periodic(patternAgainEvery, (_) {
        for (final (c, ps) in _playing.values) {
          if (!isOnline(c)) continue;
          for (final p in ps) {
            sendPattern(c, p);
          }
        }
      });
    }
  }

  static String _kindOf(Uint8List op) => op.isEmpty
      ? ConversationEntry.vibe
      : op[0] == OthersCommand.estimStop || op[0] == OthersCommand.estimSet
          ? ConversationEntry.estim
      : op[0] == OthersCommand.message || op[0] == OthersCommand.clear || op[0] == OthersCommand.picture
          ? ConversationEntry.display
          : op[0] == OthersCommand.sound
              ? ConversationEntry.sound
              : ConversationEntry.vibe;

  /// A command's capability, by what the board heard (Heard.*); null for a
  /// text and the like.
  static int? _capOf(int what) => switch (what) {
        Heard.display => Capabilities.display,
        Heard.vibe => Capabilities.vibe,
        Heard.sound => Capabilities.sounds,
        Heard.estim => Capabilities.estim,
        _ => null,
      };

  // ----- Texts' details: how each came or went (message_details.dart) -----

  /// How many times the board sends each command over direct comms
  /// (direct.c's COMMAND_SENDS), as nothing says it came.
  static const directCommandSends = 3;

  /// Copies of commands heard over direct comms, by the sender's key's id
  /// and the command's counter, with when the first came: kept a while for
  /// the details of the texts they carry, whose packets share the list, so
  /// copies that come after it's shown are in it too.
  final Map<String, (int, List<RadioCopy>)> _copies = {};
  final Set<String> _copiesShown = {};      // those in a text's details
  static const _copiesFor = 120000;    // ms

  void _onCopy(HeardCopy c) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _copies.removeWhere((k, v) {
      final old = now - v.$1 > _copiesFor;
      if (old) _copiesShown.remove(k);
      return old;
    });
    final k = '${c.keyId}:${c.counter}';
    _copies.putIfAbsent(k, () => (now, <RadioCopy>[])).$2.add(RadioCopy(c.broadcast, c.rssi, c.hops, c.bytes, now));
    if (_copiesShown.contains(k)) conversations.changed();
  }

  /// The direct channel the board's on, as it is now.
  DirectChannelInfo? get _directInfo {
    final d = boardSettings?.direct;
    return d == null ? null : DirectChannelInfo(d.keyed ? d.group : 'Open channel', d.id, d.keyed, d.channel, d.longRange, d.name);
  }

  /// How a text came over the server, or went.
  MessageRoute _serverRoute(MumbleClient m, int atMs, int bytes, {required bool alone}) => MessageRoute(
      MessageRoute.server, atMs,
      channel: alone ? '' : m.channelPath(m.myChannel), bytes: bytes, host: '${m.host}:${server.port}');

  /// How a text came over direct comms: each of its packets, with the copies
  /// of it heard.
  MessageRoute _directRoute(Heard h) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final keyId = Identity.idOf(h.key);
    final counters = h.parts ?? (h.counter == null ? const <int?>[] : [h.counter]);
    final packets = <RadioPacket>[];
    int? first;
    for (final (i, counter) in counters.indexed) {
      if (counter == null) {
        packets.add(RadioPacket(i, null, 0));
        continue;
      }
      final k = '$keyId:$counter';
      final copies = _copies.putIfAbsent(k, () => (now, <RadioCopy>[])).$2;
      _copiesShown.add(k);
      for (final c in copies) {
        if (first == null || c.atMs < first) first = c.atMs;
      }
      packets.add(RadioPacket(i, counter, copies.isEmpty ? 0 : copies.first.bytes, copies));
    }
    return MessageRoute(MessageRoute.direct, first ?? now,
        channel: _directInfo?.name ?? '',
        bytes: h.data.length,
        radio: _directInfo,
        sends: directCommandSends,
        packets: packets);
  }

  /// A text that came again, the other way: its way added to the one shown.
  void _addRoute(String ref, MessageRoute route) {
    final found = conversations.byRef(ref);
    if (found == null) return;
    final e = found.$2;
    if (e.details == null) return;
    e.details!.routes.add(route);
    conversations.changed();
  }

  /// Texts lately, so one that comes both over the server and directly
  /// shows once: by its id ([id], messageRef), the same whichever way it
  /// came, so the same words sent twice show twice; or for one with none,
  /// from a Mumble app, by who and what it says.
  final Map<String, int> _recentTexts = {};     // till when, ms
  static const _sameTextFor = 10000;   // ms, by its words
  static const _sameIdFor = 90000;     // ms, by its id: a long text's parts can come 30 s behind

  bool _seenText(String from, String text, {String? id}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _recentTexts.removeWhere((_, until) => now > until);
    final byId = id != null && id.isNotEmpty;
    final key = byId ? 'id:$id' : '$from\n$text';
    if (_recentTexts.containsKey(key)) return true;
    _recentTexts[key] = now + (byId ? _sameIdFor : _sameTextFor);
    return false;
  }

  /// A text's come in: a notification, unless its conversation's on screen.
  void _notifyText(Conversation c) {
    _lastActiveMs = DateTime.now().millisecondsSinceEpoch;
    // A HiveSight session: it's there, unread, with nothing to say so meanwhile
    if (hushed) return;
    // In the headphones, whether it's on screen or not; and on the unit
    if (textTone) _tone(_callTones.text());
    playUnitSound(UnitSoundEvent.text);
    final visible = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (visible && conversations.open == c.key) return;
    final unread = c.entries.length < c.unread ? c.entries : c.entries.sublist(c.entries.length - c.unread);
    final texts = [
      for (final e in unread)
        if ((e.kind == ConversationEntry.text || e.kind == ConversationEntry.photo) && !e.mine) e
    ];
    final last = texts.length > 6 ? texts.sublist(texts.length - 6) : texts;
    final group = c.kind != ConversationKind.person;
    notifier.showTexts(c.key, c.title,
        [
          for (final e in last)
            (fromLabel(e), e.kind == ConversationEntry.photo ? '📷 Photo' : PatternShare.preview(ServerInvite.preview(HiveSightInvite.preview(e.body))), e.time, _avatarByName(e.from))
        ],
        group: group);
  }

  /// Someone's avatar, by who they are: theirs on the server, or their
  /// board's.
  Uint8List? avatarOf(String personId) =>
      serverUser(personId)?.texture ?? (directBoard(personId) == null ? null : directAvatars[directBoard(personId)!.id]);

  /// For a notification, by the name on a text: theirs, if they're about.
  Uint8List? _avatarByName(String name) {
    for (final u in mumble?.users.values ?? const <MumbleUser>[]) {
      if (u.name == name && u.texture != null) return u.texture;
    }
    for (final b in nearby.values) {
      if (b.name == name && directAvatars[b.id] != null) return directAvatars[b.id];
    }
    return null;
  }

  /// The unit's battery: a notification once it's down to 15%, gone again
  /// once it's charging or back over 20%.
  void _checkBattery() {
    final s = board.status;
    final pct = board.state == BoardState.connected ? s?.battery : null;
    if (pct == null) return;
    if (!_batteryWarned && pct <= 15 && !s!.charging) {
      _batteryWarned = true;
      notifier.showBattery(pct);
    } else if (_batteryWarned && (s!.charging || pct > 20)) {
      _batteryWarned = false;
      notifier.clearBattery();
    }
  }

  /// Marks a server text as one for everyone who can hear us, for others'
  /// apps; Mumble's own apps don't show it.
  static const _everyoneMark = '<!-- everyone -->';

  /// A text message on the server: to our channel, or to us alone.
  void _onServerText(MumbleText t) {
    final u = t.session == null ? null : mumble?.users[t.session];
    final who = u == null ? people.named(t.from) : personOfUser(u);
    if (who.muted) return;
    if (t.message.contains(_soundMark)) {
      // For our unit's speaker, not the conversation: what plays it says so
      for (final (kind, bytes) in soundsIn(t.message)) {
        _onSentSound(bytes, kind);
      }
      return;
    }
    final (photos, rest) = photosIn(t.message);
    if (t.message.contains(_displayMark)) {
      // For our display, not the conversation: what shows it says so
      for (final (ext, bytes) in photos) {
        _onDisplayPicture(bytes, ext);
      }
      return;
    }
    // Its id: from the app, by who wrote it and their number for it;
    // from plain Mumble, by their name and what it says
    final mark = _idOf.firstMatch(rest);
    final text = plainText(rest.replaceAll(_idOf, ''));
    String refOf(String part, String plain) =>
        mark != null ? messageRef(mark.group(1)!, '${mark.group(2)}$part') : messageRef('name:${t.from}', plain);
    final m = mumble;
    if (m == null) return;
    final route = _serverRoute(m, DateTime.now().millisecondsSinceEpoch, utf8.encode(t.message).length, alone: t.private);
    final scope = t.private
        ? OthersCommand.scopeOne
        : t.message.contains(_everyoneMark)
            ? OthersCommand.scopeEveryone
            : OthersCommand.scopeChannel;
    if (photos.isEmpty && _seenText(who.id, text, id: mark != null ? refOf('', '') : null)) {
      _addRoute(refOf('', 'text:$text'), route);
      return;
    }
    final c = t.private
        ? personConversation(who.id)
        : t.message.contains(_everyoneMark)
            ? everyoneConversation
            : (serverConversation ?? everyoneConversation);
    if (text.isNotEmpty) {
      final e = ConversationEntry(
          from: t.from, who: who.id, mine: false, kind: ConversationEntry.text, body: text, ref: refOf('', 'text:$text'),
          details: MessageDetails(scope, [route]));
      conversations.add(c, e);
      textResponder.received(c, e);
    }
    // Each photo kept as a file, in order after the words
    for (final (i, (ext, bytes)) in photos.indexed) {
      final ref = refOf(':p$i', 'photo:${sha256.convert(bytes).toString().substring(0, 16)}');
      conversations.savePhoto(bytes, ext).then((name) {
        if (name == null) return;
        conversations.add(c, ConversationEntry(
            from: t.from, who: who.id, mine: false, kind: ConversationEntry.photo, body: name, ref: ref,
            details: MessageDetails(scope, [route])));
        _notifyText(c);
      });
    }
    if (text.isNotEmpty) _notifyText(c);
  }

  /// What someone sent our board, as it passes it on: into the conversation
  /// it was for.
  /// Long texts' parts, as they come, by who and the text's id: put back
  /// together once they're all here, or shown as far as they go if some
  /// haven't come after a while, as over direct comms nothing sends a lost
  /// one again.
  final Map<String, PartialText> _textParts = {};
  final Map<String, int> _textsDone = {};       // those shown, so late parts are dropped
  static const _partsFor = Duration(seconds: 30);

  Heard? _textFromParts(Heard h) {
    final d = h.data;
    if (d.length < 4 || d[2] >= d[3]) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    _textsDone.removeWhere((_, at) => now - at > 2 * _partsFor.inMilliseconds);
    final key = '${Identity.idOf(h.key)}:${d[0] | (d[1] << 8)}';
    if (_textsDone.containsKey(key)) return null;
    final got = _textParts.putIfAbsent(key, () {
      final p = PartialText(h, d[3]);
      p.timer = Timer(_partsFor, () => _flushText(key));
      return p;
    });
    got.parts[d[2]] = Uint8List.sublistView(d, 4);
    got.counters[d[2]] = h.counter;
    if (d[2] == 0) got.firstCounter = h.counter;     // the text's id
    if (got.parts.length < got.count) return null;
    (got.timer as Timer?)?.cancel();
    _textParts.remove(key);
    _textsDone[key] = now;
    return got.text();
  }

  /// A long text some of whose parts never came: what did, with a gap for
  /// each run that's missing.
  void _flushText(String key) {
    final got = _textParts.remove(key);
    if (got == null) return;
    _textsDone[key] = DateTime.now().millisecondsSinceEpoch;
    _onHeard(got.text());
  }

  /// The conversation something heard belongs in.
  Conversation _conversationOf(Heard h, String personId) => switch (h.scope) {
        OthersCommand.scopeOne => personConversation(personId),
        OthersCommand.scopeChannel => (h.direct ? directConversation : serverConversation) ?? everyoneConversation,
        _ => everyoneConversation,
      };

  void _onHeard(Heard h) {
    // A Vibe STOP the unit did, from someone allowed: the box stops too
    if (h.what == Heard.vibe && h.done && h.data.isNotEmpty && h.data[0] == OthersCommand.vibeStop) _stopEstim();
    // A part of a pattern played on our toys: kept, once it's all here, not
    // said in the conversation (the set that plays it is)
    if (h.what == Heard.vibe && h.data.isNotEmpty && h.data[0] == OthersCommand.vibePart) {
      if (h.done) {
        patterns.heardPart(Uint8List.sublistView(h.data, 1), h.from);
      } else if (inVesselView) {
        final who = people.byKey(h.key, h.from);
        permissions.heard(Capabilities.vibe, h.key, h.from, who.id,
            done: false, muted: who.muted, direct: h.direct, scope: h.scope, session: true,
            what: describeCommand(h.data, mine: false));
      }
      return;
    }
    if (h.what == Heard.textPart) {
      final whole = _textFromParts(h);
      if (whole == null) return;
      h = whole;
    }
    // Who, by the key they signed it with
    final who = people.byKey(h.key, h.from);
    final cap = _capOf(h.what);
    if (who.muted) {
      if (cap != null) {
        permissions.heard(cap, h.key, h.from, who.id,
            done: h.done, muted: true, direct: h.direct, scope: h.scope, what: describeCommand(h.data, mine: false));
      }
      return;
    }
    if (h.what == Heard.call) {
      if (h.scope == OthersCommand.scopeOne) _onCallSignal(who, h.data);
      return;
    }
    if (h.what == Heard.invite) {
      if (h.scope == OthersCommand.scopeOne) _onInvitation(who, h.data);
      return;
    }
    if (h.what == Heard.reaction) {
      _onReaction(who, h.data);
      return;
    }
    // Logged, and one not taken for want of being allowed is a request
    if (cap != null) {
      permissions.heard(cap, h.key, h.from, who.id,
          done: h.done,
          muted: false,
          direct: h.direct,
          scope: h.scope,
          session: _refusedInSession(h),
          what: describeCommand(h.data, mine: false),
          conversation: _conversationOf(h, who.id).key);
      if (_refusedInSession(h)) return;     // in the command log only: nothing breaks into a session
    }
    final c = _conversationOf(h, who.id);
    final ref = h.counter == null ? '' : messageRef(Identity.idOf(h.key), '${h.counter}');
    final route = h.what != Heard.text
        ? null
        : h.direct
            ? _directRoute(h)
            : MessageRoute(MessageRoute.server, DateTime.now().millisecondsSinceEpoch, bytes: h.data.length);
    if (h.what == Heard.text && _seenText(who.id, h.textOf, id: h.counter == null ? null : ref)) {
      _addRoute(ref, route!);
      return;
    }
    // Toy commands aren't lines here (the command log has each): a session of them is noted when it starts and ends
    if (h.what == Heard.vibe || h.what == Heard.estim) {
      // What a channel was last told, whether or not our toys took it
      if (h.scope != OthersCommand.scopeOne) {
        channelStates.record(c.key, h.what == Heard.estim ? Capabilities.estim : Capabilities.vibe, h.data, h.from, _nowMs());
      }
      if (h.done) _controlActivity(c, who.id, h.from, mine: false);
      if (h.done && h.what == Heard.vibe) playUnitSound(UnitSoundEvent.vibe);
      return;
    }
    final e = h.what == Heard.text
        ? ConversationEntry(
            from: h.from,
            who: who.id,
            mine: false,
            kind: ConversationEntry.text,
            body: h.textOf,
            ref: ref,
            details: MessageDetails(h.scope, [route!]))
        : ConversationEntry(
            from: h.from,
            who: who.id,
            mine: false,
            kind: _kindOf(h.data),
            body: describeCommand(h.data, mine: false),
            done: h.done);
    // Refused by one way, then done when it came the other: done, once
    final last = c.entries.isEmpty ? null : c.entries.last;
    if (e.done &&
        last != null &&
        !last.done &&
        !last.mine &&
        last.who == e.who &&
        last.kind == e.kind &&
        last.body == e.body &&
        e.time.difference(last.time) < const Duration(seconds: 5)) {
      c.entries.removeLast();
      if (c.unread > 0) c.unread--;
    }
    conversations.add(c, e);
    if (e.done && h.what == Heard.display && h.data.isNotEmpty && h.data[0] == OthersCommand.picture) {
      _onPictureShown(h.data);
    }
    if (e.done && h.what == Heard.sound) _onSoundPlayed(h.data);
    if (h.what == Heard.text) _notifyText(c);
    textResponder.received(c, e);
    if (e.done && h.what == Heard.vibe) playUnitSound(UnitSoundEvent.vibe);
    if (e.done && h.what == Heard.display) playUnitSound(UnitSoundEvent.display);
  }

  // ----- The server -----

  Future<void> connectServer() async {
    if (!server.complete) return;
    _serverWanted = true;
    await _prefs?.setBool('serverWanted', true);
    await _updateBackground();
    await _connectServer();
  }

  Future<void> _connectServer() async {
    _reconnect?.cancel();
    if (!_serverWanted) return;
    _closeMumble();
    refusedName = null;
    final planKey = PasswordPlan.keyOf(server.host, server.port, server.username);
    final sendsPassword = _passwordPlan.sends(planKey);
    final m = MumbleClient(
        host: server.host,
        port: server.port,
        username: server.username,
        password: sendsPassword ? server.password : '',
        identity: identity)
      ..avatar = avatar;
    mumble = m;
    serverError = null;
    _updateBoardScreen();
    _mumbleSubs.add(m.changes.listen((_) => _onMumbleChanged(m)));
    _mumbleSubs.add(m.voice.listen((v) {
      if (_sessionMuted(v.session)) return;
      final heard = _audible(v.session, v.alone);
      _logVoice(v.session, v.alone, heard);
      _heard(v.session, v.last, alone: v.alone);
      if (!heard) return;
      if (talkTo.kind == TalkTo.server) voiceResponder.heard(v.session, direct: false, opus: v.opus, last: v.last);
      _audio.start();   // it stops after a minute of quiet
      mixer.receive(v.session, v.seq, v.opus, v.last, DateTime.now().millisecondsSinceEpoch);
    }));
    _mumbleSubs.add(m.texts.listen(_onServerText));
    _mumbleSubs.add(m.pluginData.listen((d) => _onPluginData(m, d)));
    notifyListeners();
    try {
      await m.connect(checkCertificate: (fp) => _checkPin(fp));
      await _audio.start();

    } on MumbleException catch (e) {
      // A registered name has no password, and one in the settings keeps it out: once more without it
      if (_passwordPlan.rejected(planKey, m.rejectType,
          sentPassword: sendsPassword && server.password.isNotEmpty,
          hasPassword: server.password.isNotEmpty,
          hasIdentity: identity != null)) {
        return _connectServer();
      }
      serverError = e.message;
      _checkNameRefused(m);
      _scheduleReconnect();
    }
    notifyListeners();
  }

  /// Which servers and names go without the password: the server turned it away for a registered name.
  late final PasswordPlan _passwordPlan = PasswordPlan(
      _prefs?.getStringList('noPassword') ?? const [], (s) => _prefs?.setStringList('noPassword', s.toList()));

  /// The name the server turned away, when it did: not tried again, as
  /// trying again won't help. Changing the name (setName) tries that.
  String? refusedName;

  /// Characters in [name] a server may not take: Mumble's, as it comes,
  /// only takes plain ASCII letters, digits, spaces and punctuation.
  static List<String> unusualCharacters(String name) =>
      {for (final r in name.runes) if (r < 0x20 || r > 0x7E) String.fromCharCode(r)}.toList();

  /// Why the server turned the name away, in more words than its own.
  String get refusedNameHelp {
    final odd = unusualCharacters(refusedName ?? '');
    return odd.isEmpty
        ? 'Ask whoever runs the server which names it takes.'
        : "It may not take ${odd.join(' or ')} in a name: many servers only take plain letters, digits and "
            'punctuation. Change your name, or ask whoever runs the server to allow it.';
  }

  void _checkNameRefused(MumbleClient m) {
    if (m.rejectType != MumbleClient.rejectInvalidUsername) return;
    refusedName = server.username;
    serverError = 'The server won\'t take the name "${server.username}"';
  }

  /// Trust the server's certificate the first time, and refuse it if it
  /// changes after that: someone else could be pretending to be the server.
  bool _checkPin(String fingerprint) {
    final key = 'pin:${server.host}:${server.port}';
    final pinned = _prefs?.getString(key);
    if (pinned == null) {
      _prefs?.setString(key, fingerprint);
      return true;
    }
    return pinned == fingerprint;
  }

  /// Forget the server's certificate, after it really has changed.
  Future<void> forgetCertificate() async {
    await _prefs?.remove('pin:${server.host}:${server.port}');
    serverError = null;
    notifyListeners();
  }

  void _onMumbleChanged(MumbleClient m) {
    if (m != mumble) return;
    if (m.state != MumbleState.connected) _channelTried = false;
    // What we may do in the channel we're in (the server says it as we join, and when it changes)
    if (m.state != MumbleState.connected) {
      _permissionsAsked = -1;
    } else if (m.mySession != null && m.users[m.mySession] != null && m.myChannel != _permissionsAsked) {
      _permissionsAsked = m.myChannel;
      m.queryPermissions(m.myChannel);
    }
    _joinPickedChannel(m);
    _announce(m);
    _advertiseCaps(m);
    // Forget those who left
    for (final session in mixer.speakers.keys.toList()) {
      if (!isDirectSession(session) && !m.users.containsKey(session)) mixer.remove(session);
    }
    _updateHeadset();
    _checkPhoneTalk();
    _updateHeadsetMic();
    _updateBoardScreen();
    if (m.state == MumbleState.disconnected && _serverWanted) {
      serverError = m.error;
      _checkNameRefused(m);
      _scheduleReconnect();
    }
    notifyListeners();
  }

  void _scheduleReconnect() {
    _reconnect?.cancel();
    if (_serverWanted && refusedName == null && !(serverError ?? '').contains('certificate')) {
      _reconnect = Timer(const Duration(seconds: 5), _connectServer);
    }
  }

  void _closeMumble() {
    for (final s in _mumbleSubs) {
      s.cancel();
    }
    _mumbleSubs.clear();
    mumble?.close();
    mumble = null;
  }

  /// Leave the server: for good, to stay off when the app starts next, or
  /// just for now, as for a recording.
  Future<void> disconnectServer({bool forGood = true}) async {
    _serverWanted = false;
    if (forGood) await _prefs?.setBool('serverWanted', false);
    _reconnect?.cancel();
    _closeMumble();
    _updateHeadset();
    _checkPhoneTalk();
    _updateHeadsetMic();
    talking = {};
    _heardAt.clear();
    _updateBoardScreen();
    // Direct comms can carry on without the server
    final direct = boardSettings?.direct?.on ?? false;
    if (!direct) await _audio.stop();
    for (final session in mixer.speakers.keys.toList()) {
      if (!isDirectSession(session)) mixer.remove(session);
    }
    await _updateBackground();
    notifyListeners();
  }

  bool get serverWanted => _serverWanted;

  // ----- Running with the screen off -----

  Future<void> _updateBackground() async {
    final on = _serverWanted || board.state != BoardState.off;
    if (on) {
      // The mic too, once it's allowed, for talking without a unit
      await startBackground(microphone: await _phoneMic.hasPermission());
    } else {
      await stopBackground();
    }
  }

  @override
  void dispose() {
    _shareTimer?.cancel();
    _pushTimer?.cancel();
    _directShareTimer?.cancel();
    _controlTimer?.cancel();
    for (final v in _shareViews.values) {
      v.view.dispose();
    }
    phoneToys.dispose();
    phoneEstim?.dispose();
    _callTimer?.cancel();
    _soundSub?.cancel();
    _directSoundSub?.cancel();
    _directPeerSub?.cancel();
    _directCapsSub?.cancel();
    _statesSub?.cancel();
    _headsetTimer?.cancel();
    _levelAsk?.cancel();
    _levelSub?.cancel();
    _heardSub?.cancel();
    _unitShareSub?.cancel();
    _unitStopSub?.cancel();
    _unitTurnsSub?.cancel();
    _copySub?.cancel();
    _talkedSub?.cancel();
    _talkHeldSub?.cancel();
    _directAvatarSub?.cancel();
    _directGroupSub?.cancel();
    _recordSub?.cancel();
    _talkingTimer?.cancel();
    _phoneMic.dispose();
    Headset.stop();
    disconnectServer(forGood: false);
    board.disconnect();
    super.dispose();
  }
}

/// The board's firmware, against the one the app carries.
enum FirmwareStanding {
  unknown,          // not said yet, a development build, another kind of board, or the app carries none
  current,          // the same release
  canUpdate,        // older, and the app can update it
  needsInstaller,   // older, and too old for the app to update: the web installer
  newer,            // newer than the app's: the app wants updating
}


/// A run of toy commands from one person (or ours to them), as the conversation notes it.
class _ControlSession {
  final Conversation c;
  final String who, from;
  final bool mine;
  DateTime last = DateTime.now();
  _ControlSession(this.c, this.who, this.from, this.mine);
}
