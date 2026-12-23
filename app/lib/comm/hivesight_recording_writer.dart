/// Writing a HiveSight recording (.hivesight): the Guide's side. The sender
/// records the timeline; this names it, signs it with the Guide's key and
/// zips it. The format is in docs/development/hivesight-recordings.md and
/// is read back by hivesight_recording.dart and the sender's recording.py.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path_provider/path_provider.dart';

import 'hivesight_story.dart' show storyRequirement;
import 'hivesight_timeline.dart' show isEstimCue;
import 'hivesight_vars.dart';
import 'identity.dart';

/// The most a description can be.
const maxRecordingDescription = 2000;

final _domain = Uint8List.fromList([...utf8.encode('dronelab-hivesight-recording-v1'), 0]);

/// What a timeline uses, for the manifest: the same as recording.py's features_of.
Set<String> recordingFeatures(Map<String, dynamic> timeline) {
  final used = <String>{};
  final photic = (timeline['start'] as Map?)?['photic'];
  if (photic is Map && photic['on'] == true) used.add('light_pulse');
  for (final e in (timeline['events'] as List? ?? const [])) {
    final m = e as Map;
    final type = '${m['type']}';
    if (type == 'set' && m['path'] == 'photic.on' && m['value'] == true) used.add('light_pulse');
    if (type == 'ramp' && m['path'] == 'photic.on' && m['to'] == true) used.add('light_pulse');
    if (type.startsWith('words')) used.add('words');
    if (type == 'audio') used.add('${m['track']}');
    if (type == 'toys') used.add(isEstimCue(m) ? 'estim' : 'toys'); // E-stim has its own consent, apart from Vibe
    if (type == 'picture') {
      final kind = (m['source'] as Map?)?['kind'];
      if (kind == 'file') used.add('video');
      if (kind == 'image') used.add('images');
    }
  }
  return used;
}

/// What a player must be able to do to play the timeline as its author meant, for the manifest's `requires`:
/// the same as recording.py's requires_of. Words with `{{variables}}` need a player that fills them in; an older
/// one would show the braces.
List<String> recordingRequires(Map<String, dynamic> timeline) {
  for (final e in (timeline['events'] as List? ?? const [])) {
    final m = e as Map;
    if ('${m['type']}'.startsWith('words') && hasWordsVariables('${m['text'] ?? ''}')) {
      return [wordsVariablesRequirement];
    }
  }
  return const [];
}

double recordingLength(Map<String, dynamic> timeline) {
  var end = 0.0;
  for (final e in (timeline['events'] as List? ?? const [])) {
    final m = e as Map;
    final t = ((m['t'] as num?) ?? 0).toDouble() + (m['type'] == 'ramp' ? ((m['s'] as num?) ?? 0).toDouble() : 0);
    if (t > end) end = t;
  }
  return end;
}

/// A recording's manifest made and signed: what the sender writes into the file.
class SignedRecording {
  final Uint8List manifest;
  final String sig; // hex
  final String timeline; // the timeline's exact text
  final double length;
  const SignedRecording(this.manifest, this.sig, this.timeline, this.length);
}

/// Makes and signs the manifest for [timelineText] (the sender's timeline JSON) and
/// [media] (name -> {size, sha256}, the files it points at), by [me]. [origin] is
/// "hand", "live" or "script".
Future<SignedRecording> signRecording({
  required Identity me,
  required String authorName,
  required String title,
  required String description,
  required String timelineText,
  Map<String, Map<String, dynamic>> media = const {},
  String origin = 'live',
  DateTime? created,
}) async {
  final timeline = Map<String, dynamic>.from(jsonDecode(timelineText) as Map);
  timeline['format'] = 1;
  final text = jsonEncode(timeline);
  final tl = Uint8List.fromList(utf8.encode(text));
  final length = recordingLength(timeline);
  final (manifest, sig) = await _signManifest(
    me: me,
    authorName: authorName,
    title: title,
    description: description,
    idBytes: tl,
    length: length,
    features: recordingFeatures(timeline),
    requires: recordingRequires(timeline),
    files: {
      'timeline.json': {'kind': 'timeline', 'size': tl.length, 'sha256': crypto.sha256.convert(tl).toString()},
      for (final e in media.entries) e.key: {'kind': 'media', 'size': e.value['size'], 'sha256': e.value['sha256']},
    },
    origin: origin,
    created: created,
  );
  return SignedRecording(manifest, sig, text, length);
}

Future<(Uint8List, String)> _signManifest({
  required Identity me,
  required String authorName,
  required String title,
  required String description,
  required List<int> idBytes,
  required double length,
  required Set<String> features,
  required List<String> requires,
  required Map<String, Map<String, dynamic>> files,
  required String origin,
  DateTime? created,
}) async {
  if (description.length > maxRecordingDescription) throw ArgumentError('The description is too long');
  final manifest = Uint8List.fromList(
    utf8.encode(
      const JsonEncoder.withIndent(' ').convert({
        'format': 1,
        'id': crypto.sha256.convert([...idBytes, ...utf8.encode(title)]).toString().substring(0, 16),
        'title': title,
        'description': description,
        'author': {'key': _hex(me.publicKey), 'name': authorName},
        'created': (created ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000,
        'origin': origin,
        'length_s': double.parse(length.toStringAsFixed(3)),
        'features': (features.toList()..sort()),
        if (requires.isNotEmpty) 'requires': requires,
        'files': files,
      }),
    ),
  );
  return (manifest, _hex(await me.sign([..._domain, ...manifest])));
}

/// An interactive recording's manifest made and signed: [graph] is graph.json's text and [scenes] the scene
/// timelines' (file name in the recording -> text), as they will be written.
class SignedStory {
  final Uint8List manifest;
  final String sig; // hex
  final String graph;
  final Map<String, String> scenes;

  /// The scenes' lengths added up (a story's own length depends on its choices and loops).
  final double length;
  const SignedStory(this.manifest, this.sig, this.graph, this.scenes, this.length);
}

/// Makes and signs the manifest for a story: [graphText] (graph.json, whose scenes name the files of
/// [sceneTexts]) and [media], as [signRecording] does for one timeline. `requires` names `branching`.
Future<SignedStory> signStory({
  required Identity me,
  required String authorName,
  required String title,
  required String description,
  required String graphText,
  required Map<String, String> sceneTexts,
  Map<String, Map<String, dynamic>> media = const {},
  String origin = 'hand',
  DateTime? created,
}) async {
  final graph = Uint8List.fromList(utf8.encode(graphText));
  final scenes = <String, String>{};
  final files = <String, Map<String, dynamic>>{
    'graph.json': {'kind': 'story', 'size': graph.length, 'sha256': crypto.sha256.convert(graph).toString()},
  };
  final id = <int>[...graph];
  final features = <String>{};
  final requires = <String>{storyRequirement};
  var length = 0.0;
  for (final name in sceneTexts.keys.toList()..sort()) {
    final timeline = Map<String, dynamic>.from(jsonDecode(sceneTexts[name]!) as Map);
    timeline['format'] = 1;
    final text = jsonEncode(timeline);
    final bytes = Uint8List.fromList(utf8.encode(text));
    scenes[name] = text;
    files[name] = {'kind': 'timeline', 'size': bytes.length, 'sha256': crypto.sha256.convert(bytes).toString()};
    id.addAll(bytes);
    features.addAll(recordingFeatures(timeline));
    requires.addAll(recordingRequires(timeline));
    length += recordingLength(timeline);
  }
  for (final e in media.entries) {
    files[e.key] = {'kind': 'media', 'size': e.value['size'], 'sha256': e.value['sha256']};
  }
  final (manifest, sig) = await _signManifest(
    me: me,
    authorName: authorName,
    title: title,
    description: description,
    idBytes: id,
    length: length,
    features: features,
    requires: requires.toList()..sort(),
    files: files,
    origin: origin,
    created: created,
  );
  return SignedStory(manifest, sig, graphText, scenes, length);
}

/// Writes [path] as a recording with no media, here (the sender writes ones with media: it
/// has the files). Returns its length in seconds.
Future<double> writeRecording(
  String path, {
  required Identity me,
  required String authorName,
  required String title,
  required String description,
  required String timelineText,
  String origin = 'live',
  DateTime? created,
}) async {
  final r = await signRecording(
    me: me,
    authorName: authorName,
    title: title,
    description: description,
    timelineText: timelineText,
    origin: origin,
    created: created,
  );
  final zip = storedZip({
    'manifest.json': r.manifest,
    'manifest.sig': Uint8List.fromList(utf8.encode(r.sig)),
    'timeline.json': Uint8List.fromList(utf8.encode(r.timeline)),
  });
  await File(path).parent.create(recursive: true);
  await File(path).writeAsBytes(zip, flush: true);
  return r.length;
}

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

final List<int> _crcTable = List.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crcUpdate(int c, List<int> data) {
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c;
}

int _crc32(List<int> data) => _crcUpdate(0xFFFFFFFF, data) ^ 0xFFFFFFFF;

/// A zip of [files], nothing compressed (the files here are small; media later is added by
/// the same shape and would need zip64).
Uint8List storedZip(Map<String, Uint8List> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  void u16(BytesBuilder b, int v) => b.add([v & 255, v >> 8 & 255]);
  void u32(BytesBuilder b, int v) => b.add([v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255]);
  for (final e in files.entries) {
    final name = utf8.encode(e.key);
    final crc = _crc32(e.value);
    final at = out.length;
    u32(out, 0x04034b50);
    for (final v in [20, 0x0800, 0, 0, 0x21]) {
      u16(out, v); // version, flags (utf-8 names), stored, time, date (1980-01-01)
    }
    u32(out, crc);
    u32(out, e.value.length);
    u32(out, e.value.length);
    u16(out, name.length);
    u16(out, 0);
    out.add(name);
    out.add(e.value);
    u32(central, 0x02014b50);
    for (final v in [20, 20, 0x0800, 0, 0, 0x21]) {
      u16(central, v);
    }
    u32(central, crc);
    u32(central, e.value.length);
    u32(central, e.value.length);
    u16(central, name.length);
    for (final v in [0, 0, 0, 0]) {
      u16(central, v); // extra, comment, disk, internal attributes
    }
    u32(central, 0);
    u32(central, at);
    central.add(name);
  }
  final cdAt = out.length;
  out.add(central.toBytes());
  u32(out, 0x06054b50);
  for (final v in [0, 0, files.length, files.length]) {
    u16(out, v);
  }
  u32(out, central.length);
  u32(out, cdAt);
  u16(out, 0);
  return out.toBytes();
}

/// A file to go into a recording: its bytes are read from [from] ([offset], [size]) when written,
/// so a video is never held in memory.
class ZipSource {
  final String name;
  final String from;
  final int offset;
  final int size;

  /// Its CRC-32 if it's known (a file taken from another recording): otherwise it's read once to find it.
  final int? crc;
  const ZipSource(this.name, this.from, this.offset, this.size, [this.crc]);
}

Stream<List<int>> _chunks(RandomAccessFile f, int offset, int size) async* {
  await f.setPosition(offset);
  for (var left = size; left > 0;) {
    final b = await f.read(left < (1 << 20) ? left : (1 << 20));
    if (b.isEmpty) throw const FileSystemException('A file in the recording is cut short');
    left -= b.length;
    yield b;
  }
}

/// Writes a stored zip to [path] with [small] (in memory) first, then [media] copied from where they
/// lie. Uses zip64 for anything over 4 GB ([forceZip64] always, for tests). The file is made under a
/// temporary name and renamed, so a failure leaves nothing half-written.
Future<void> writeStoredZip(
  String path,
  Map<String, Uint8List> small,
  List<ZipSource> media, {
  bool forceZip64 = false,

  /// Hears how many bytes of the work (reading for a CRC where it isn't known, and writing) are done, of how many.
  void Function(int done, int total)? progress,
}) async {
  final total = media.fold<int>(0, (a, m) => a + m.size * (m.crc == null ? 2 : 1));
  var worked = 0;
  void worth(int n) {
    worked += n;
    progress?.call(worked, total);
  }

  final part = '$path.part';
  await File(path).parent.create(recursive: true);
  final out = await File(part).open(mode: FileMode.write);
  final central = BytesBuilder();
  var count = 0;
  var at = 0;
  Future<void> put(List<int> b) async {
    await out.writeFrom(b);
    at += b.length;
  }

  Uint8List u(int bytes, int v) {
    final b = ByteData(bytes);
    if (bytes == 2) b.setUint16(0, v, Endian.little);
    if (bytes == 4) b.setUint32(0, v, Endian.little);
    if (bytes == 8) b.setUint64(0, v, Endian.little);
    return b.buffer.asUint8List();
  }

  Future<void> entry(String name, int size, int crc, Stream<List<int>> data) async {
    final n = utf8.encode(name);
    final big = forceZip64 || size >= 0xFFFFFFFF;
    final offset = at;
    final bigOffset = forceZip64 || offset >= 0xFFFFFFFF;
    final extra = big ? [...u(2, 1), ...u(2, 16), ...u(8, size), ...u(8, size)] : const <int>[];
    await put([
      ...u(4, 0x04034b50),
      ...u(2, big ? 45 : 20),
      ...u(2, 0x0800),
      ...u(2, 0),
      ...u(2, 0),
      ...u(2, 0x21),
      ...u(4, crc),
      ...u(4, big ? 0xFFFFFFFF : size),
      ...u(4, big ? 0xFFFFFFFF : size),
      ...u(2, n.length),
      ...u(2, extra.length),
      ...n,
      ...extra,
    ]);
    await for (final b in data) {
      await put(b);
      if (size > 4096) worth(b.length);
    }
    final cx = [
      if (big) ...[...u(8, size), ...u(8, size)],
      if (bigOffset) ...u(8, offset),
    ];
    final cextra = cx.isEmpty ? const <int>[] : [...u(2, 1), ...u(2, cx.length), ...cx];
    central.add([
      ...u(4, 0x02014b50),
      ...u(2, 45),
      ...u(2, big || bigOffset ? 45 : 20),
      ...u(2, 0x0800),
      ...u(2, 0),
      ...u(2, 0),
      ...u(2, 0x21),
      ...u(4, crc),
      ...u(4, big ? 0xFFFFFFFF : size),
      ...u(4, big ? 0xFFFFFFFF : size),
      ...u(2, n.length),
      ...u(2, cextra.length),
      ...u(2, 0),
      ...u(2, 0),
      ...u(2, 0),
      ...u(4, 0),
      ...u(4, bigOffset ? 0xFFFFFFFF : offset),
      ...n,
      ...cextra,
    ]);
    count++;
  }

  try {
    for (final e in small.entries) {
      await entry(e.key, e.value.length, _crc32(e.value), Stream.value(e.value));
    }
    final readers = <String, RandomAccessFile>{};
    try {
      for (final m in media) {
        final f = readers[m.from] ??= await File(m.from).open();
        var crc = m.crc;
        if (crc == null) {
          var c = 0xFFFFFFFF;
          await for (final b in _chunks(f, m.offset, m.size)) {
            c = _crcUpdate(c, b);
            worth(b.length);
          }
          crc = c ^ 0xFFFFFFFF;
        }
        await entry(m.name, m.size, crc, _chunks(f, m.offset, m.size));
      }
    } finally {
      for (final f in readers.values) {
        await f.close();
      }
    }
    final cdAt = at;
    await put(central.toBytes());
    final cdSize = at - cdAt;
    final big = forceZip64 || cdAt >= 0xFFFFFFFF || count >= 0xFFFF;
    if (big) {
      final z = at;
      await put([
        ...u(4, 0x06064b50),
        ...u(8, 44),
        ...u(2, 45),
        ...u(2, 45),
        ...u(4, 0),
        ...u(4, 0),
        ...u(8, count),
        ...u(8, count),
        ...u(8, cdSize),
        ...u(8, cdAt),
        ...u(4, 0x07064b50),
        ...u(4, 0),
        ...u(8, z),
        ...u(4, 1),
      ]);
    }
    await put([
      ...u(4, 0x06054b50),
      ...u(2, 0),
      ...u(2, 0),
      ...u(2, big ? 0xFFFF : count),
      ...u(2, big ? 0xFFFF : count),
      ...u(4, big ? 0xFFFFFFFF : cdSize),
      ...u(4, big ? 0xFFFFFFFF : cdAt),
      ...u(2, 0),
    ]);
    await out.flush();
  } catch (_) {
    await out.close();
    final f = File(part);
    if (await f.exists()) await f.delete();
    rethrow;
  }
  await out.close();
  await File(part).rename(path);
}

/// A media file for a recording: [size] bytes of [path] from [offset] (a whole file, or a part of
/// another recording), named [name] (media/...) inside, with the hash the manifest keeps.
class EditedMedia {
  final String name;
  final String path;
  final int offset;
  final int size;
  final String sha256;

  /// Its CRC-32, when known (so writing it into a zip needn't read it again).
  final int? crc32;
  const EditedMedia(this.name, this.path, this.offset, this.size, this.sha256, {this.crc32});

  /// Reads [path] (all of it) to find its hash, for a file added to a recording. A file seen
  /// before (same path, size and time) comes straight from [_hashCache]. Otherwise the work is
  /// off the UI isolate: the CRC (slicing-by-8) in one, the SHA-256 by the system's own tool
  /// where there is one (about ten times Dart's speed), else in Dart.
  static Future<EditedMedia> fromFile(String name, String path, {void Function(double done)? onProgress}) async {
    final stat = await File(path).stat();
    if (stat.type != FileSystemEntityType.file) throw FileSystemException('Not a file', path);
    final size = stat.size;
    final key = '$path|$size|${stat.modified.millisecondsSinceEpoch}';
    final hit = await _hashCache.get(key);
    if (hit != null) {
      onProgress?.call(1);
      return EditedMedia(name, path, 0, size, hit.$1, crc32: hit.$2);
    }
    final native = _nativeSha256(path);
    final scan = _scan(path, size, wantSha: false, onProgress: onProgress);
    var sha = await native;
    final (dartSha, crc) = await scan;
    sha ??= dartSha ?? (await _scan(path, size, wantSha: true, wantCrc: false)).$1!;
    await _hashCache.put(key, sha, crc);
    return EditedMedia(name, path, 0, size, sha, crc32: crc);
  }

  /// SHA-256 of [path] by `sha256sum` / `shasum` / `certutil`, or null if that isn't there or fails.
  static Future<String?> _nativeSha256(String path) async {
    try {
      final (exe, args, re) = Platform.isWindows
          ? ('certutil', ['-hashfile', path, 'SHA256'], RegExp(r'^[0-9a-fA-F ]{64,}$', multiLine: true))
          : Platform.isMacOS
              ? ('shasum', ['-a', '256', path], RegExp(r'^[0-9a-f]{64}'))
              : ('sha256sum', ['--binary', '--', path], RegExp(r'^[0-9a-f]{64}'));
      final r = await Process.run(exe, args);
      if (r.exitCode != 0) return null;
      final m = re.firstMatch('${r.stdout}'.trimLeft());
      final h = m?.group(0)?.replaceAll(' ', '').toLowerCase();
      return h != null && h.length == 64 ? h : null;
    } catch (_) {
      return null;
    }
  }

  /// Reads [path] in an isolate for its CRC-32 and (if [wantSha]) SHA-256.
  static Future<(String?, int)> _scan(String path, int size,
      {required bool wantSha, bool wantCrc = true, void Function(double done)? onProgress}) async {
    final port = ReceivePort();
    await Isolate.spawn(_scanMain, [port.sendPort, path, size, wantSha, wantCrc]);
    try {
      await for (final m in port) {
        if (m is double) {
          onProgress?.call(m);
        } else if (m is List) {
          return (m[0] as String?, m[1] as int);
        } else if (m is String) {
          throw FileSystemException(m, path);
        }
      }
    } finally {
      port.close();
    }
    throw FileSystemException('The file could not be read', path);
  }
}

void _scanMain(List<Object?> a) {
  final out = a[0] as SendPort;
  final path = a[1] as String, size = a[2] as int;
  final wantSha = a[3] as bool, wantCrc = a[4] as bool;
  try {
    final f = File(path).openSync();
    try {
      final sink = _DigestOut();
      final input = wantSha ? crypto.sha256.startChunkedConversion(sink) : null;
      var crc = 0xFFFFFFFF, lastSent = 0.0, left = size;
      final buf = Uint8List(1 << 20);
      while (left > 0) {
        final n = f.readIntoSync(buf, 0, left < buf.length ? left : buf.length);
        if (n <= 0) throw const FileSystemException('The file is cut short');
        final view = Uint8List.sublistView(buf, 0, n);
        input?.add(view);
        if (wantCrc) crc = _crcFast(crc, view);
        left -= n;
        final done = 1 - left / size;
        if (done - lastSent >= 0.01) {
          lastSent = done;
          out.send(done);
        }
      }
      input?.close();
      out.send([wantSha ? sink.digest.toString() : null, crc ^ 0xFFFFFFFF]);
    } finally {
      f.closeSync();
    }
  } on FileSystemException catch (e) {
    out.send(e.osError?.message ?? e.message);
  } catch (e) {
    out.send('$e');
  }
}

/// [_crcUpdate], eight bytes a step.
final List<Uint32List> _crcTables = () {
  final t = [Uint32List.fromList(_crcTable)];
  for (var k = 1; k < 8; k++) {
    final p = t[k - 1], c = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      c[i] = (p[i] >> 8) ^ t[0][p[i] & 0xFF];
    }
    t.add(c);
  }
  return t;
}();

int _crcFast(int crc, Uint8List d) {
  final t0 = _crcTables[0], t1 = _crcTables[1], t2 = _crcTables[2], t3 = _crcTables[3];
  final t4 = _crcTables[4], t5 = _crcTables[5], t6 = _crcTables[6], t7 = _crcTables[7];
  var i = 0;
  final n8 = d.length - d.length % 8;
  for (; i < n8; i += 8) {
    final lo = crc ^ (d[i] | d[i + 1] << 8 | d[i + 2] << 16 | d[i + 3] << 24);
    crc = t7[lo & 0xFF] ^ t6[(lo >> 8) & 0xFF] ^ t5[(lo >> 16) & 0xFF] ^ t4[(lo >> 24) & 0xFF] ^
        t3[d[i + 4]] ^ t2[d[i + 5]] ^ t1[d[i + 6]] ^ t0[d[i + 7]];
  }
  for (; i < d.length; i++) {
    crc = t0[(crc ^ d[i]) & 0xFF] ^ (crc >> 8);
  }
  return crc;
}

/// Hashes of files already read, by "path|size|modified", kept in the app's support folder so
/// adding the same big clip again (or after a restart) is instant.
class _HashCache {
  Map<String, List<Object>>? _m;
  File? _file;

  Future<Map<String, List<Object>>> _load() async {
    if (_m != null) return _m!;
    _m = {};
    try {
      _file = File('${(await getApplicationSupportDirectory()).path}/media-hashes.json');
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString()) as Map;
        for (final e in j.entries) {
          final v = e.value as List;
          if (v.length == 2 && v[0] is String && v[1] is int) _m![e.key as String] = [v[0] as String, v[1] as int];
        }
      }
    } catch (_) {}
    return _m!;
  }

  Future<(String, int)?> get(String key) async {
    final v = (await _load())[key];
    return v == null ? null : (v[0] as String, v[1] as int);
  }

  Future<void> put(String key, String sha, int crc) async {
    final m = await _load();
    m.remove(key);
    m[key] = [sha, crc];
    while (m.length > 200) {
      m.remove(m.keys.first);
    }
    try {
      await _file?.writeAsString(jsonEncode(m));
    } catch (_) {}
  }
}

final _hashCache = _HashCache();

class _DigestOut implements Sink<crypto.Digest> {
  late crypto.Digest digest;
  @override
  void add(crypto.Digest data) => digest = data;
  @override
  void close() {}
}

/// A recording written to [path]: [timelineText] signed by [me], with those of [media] its cues use
/// copied in (the others are left out). Returns its length in seconds.
Future<double> writeEditedRecording(
  String path, {
  required Identity me,
  required String authorName,
  required String title,
  required String description,
  required String timelineText,
  required List<EditedMedia> media,
  String origin = 'hand',
  DateTime? created,
  bool forceZip64 = false,
  void Function(int done, int total)? progress,
}) async {
  final timeline = jsonDecode(timelineText) as Map;
  final used = <String>{
    for (final e in (timeline['events'] as List)) ...[
      if ((e as Map)['type'] == 'audio' && e['file'] is String) e['file'] as String,
      if (e['type'] == 'picture' && (e['source'] as Map?)?['file'] is String) (e['source'] as Map)['file'] as String,
    ],
  };
  final keep = [
    for (final m in media)
      if (used.contains(m.name)) m,
  ];
  final r = await signRecording(
    me: me,
    authorName: authorName,
    title: title,
    description: description,
    timelineText: timelineText,
    media: {
      for (final m in keep) m.name: {'size': m.size, 'sha256': m.sha256},
    },
    origin: origin,
    created: created,
  );
  await writeStoredZip(
    path,
    {
      'manifest.json': r.manifest,
      'manifest.sig': Uint8List.fromList(utf8.encode(r.sig)),
      'timeline.json': Uint8List.fromList(utf8.encode(r.timeline)),
    },
    [for (final m in keep) ZipSource(m.name, m.path, m.offset, m.size, m.crc32)],
    forceZip64: forceZip64,
    progress: progress,
  );
  return r.length;
}

/// A story written to [path]: [graphText] and its scenes' timelines ([sceneTexts], by the file names the graph
/// gives them), signed by [me], with those of [media] the scenes use copied in. Returns the scenes' lengths added up.
Future<double> writeStoryRecording(
  String path, {
  required Identity me,
  required String authorName,
  required String title,
  required String description,
  required String graphText,
  required Map<String, String> sceneTexts,
  List<EditedMedia> media = const [],
  String origin = 'hand',
  DateTime? created,
  bool forceZip64 = false,
  void Function(int done, int total)? progress,
}) async {
  final used = <String>{};
  for (final text in sceneTexts.values) {
    for (final e in ((jsonDecode(text) as Map)['events'] as List)) {
      if ((e as Map)['type'] == 'audio' && e['file'] is String) used.add(e['file'] as String);
      if (e['type'] == 'picture' && (e['source'] as Map?)?['file'] is String) used.add((e['source'] as Map)['file'] as String);
    }
  }
  final keep = [
    for (final m in media)
      if (used.contains(m.name)) m,
  ];
  final r = await signStory(
    me: me,
    authorName: authorName,
    title: title,
    description: description,
    graphText: graphText,
    sceneTexts: sceneTexts,
    media: {
      for (final m in keep) m.name: {'size': m.size, 'sha256': m.sha256},
    },
    origin: origin,
    created: created,
  );
  await writeStoredZip(
    path,
    {
      'manifest.json': r.manifest,
      'manifest.sig': Uint8List.fromList(utf8.encode(r.sig)),
      'graph.json': Uint8List.fromList(utf8.encode(r.graph)),
      for (final e in r.scenes.entries) e.key: Uint8List.fromList(utf8.encode(e.value)),
    },
    [for (final m in keep) ZipSource(m.name, m.path, m.offset, m.size, m.crc32)],
    forceZip64: forceZip64,
    progress: progress,
  );
  return r.length;
}
