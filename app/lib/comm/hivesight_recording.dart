/// HiveSight recordings (.hivesight) on the Vessel: reading one, checking
/// its signature and files, and keeping the ones imported. The format is
/// described in docs/development/hivesight-recordings.md; the sender's
/// recording.py writes it.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path_provider/path_provider.dart';

import 'hivesight_recording_writer.dart' show EditedMedia;
import 'hivesight_story.dart';
import 'hivesight_timeline.dart';
import 'hivesight_vars.dart' show wordsVariablesRequirement;
import 'identity.dart';
import 'known_people.dart';

/// In front of the manifest's bytes when it's signed.
final _domain = Uint8List.fromList([...utf8.encode('dronelab-hivesight-recording-v1'), 0]);

/// A recording that can't be used, in words for the person.
class RecordingException implements Exception {
  final String message;

  /// Whether it was getting to a link that failed, not what was found there.
  final bool unreachable;
  const RecordingException(this.message, {this.unreachable = false});
  @override
  String toString() => message;
}

class _Entry {
  final int offset; // of the file's bytes in the zip (-1: not looked up, a preview only needs three)
  final int size;

  /// The CRC-32 the zip's directory keeps for it: a recording written from this one needn't read the file to find it.
  final int crc;
  const _Entry(this.offset, this.size, [this.crc = 0]);
}

/// Somewhere a recording's bytes can be read from, a piece at a time: a file, or a link.
abstract class ByteSource {
  Future<int> length();
  Future<Uint8List> read(int position, int count);
  Future<void> close();
}

class _FileBytes implements ByteSource {
  final RandomAccessFile f;
  _FileBytes(this.f);
  @override
  Future<int> length() => f.length();
  @override
  Future<Uint8List> read(int position, int count) async {
    await f.setPosition(position);
    return f.read(count);
  }

  @override
  Future<void> close() => f.close();
}

/// A recording's manifest, checked.
class Recording {
  /// The manifest `requires` entries this app can play (see [fromSource]).
  static const supportedRequires = <String>{wordsVariablesRequirement, storyRequirement};

  /// Where it is.
  final String path;
  final String id;
  final String title;
  final String description;
  final List<int> authorKey;
  final String authorName;
  final DateTime created;

  /// "hand", "live" or "script".
  final String origin;
  final double length;

  /// What it uses: 'light_pulse', 'words', later 'toys', 'voice', 'video'...
  final Set<String> features;

  /// The size of the file.
  final int bytes;
  final Map<String, Map<String, dynamic>> _files;
  final Map<String, _Entry> _entries;

  Recording._(
    this.path,
    this.id,
    this.title,
    this.description,
    this.authorKey,
    this.authorName,
    this.created,
    this.origin,
    this.length,
    this.features,
    this.bytes,
    this._files,
    this._entries,
  );

  bool get usesLightPulse => features.contains('light_pulse');

  /// An interactive recording: graph.json and its scenes' timelines, not one timeline.json.
  bool get isStory => _entries.containsKey('graph.json');

  /// The author's id as the people list knows them.
  String get authorId => KnownPerson.keyId(authorKey);

  /// The author's key as hex (what Permissions keeps).
  String get authorHex => authorKey.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// The author's short id for naming someone we don't know.
  String get authorShort => '⬡ ${Identity.idOf(authorKey)}';

  /// Reads [path] and checks the manifest's signature and the timeline's
  /// hash. Throws [RecordingException] for anything wrong. The other
  /// files' hashes are [verifyFiles]'s (they can be a lot to read).
  static Future<Recording> open(String path) async {
    final src = _FileBytes(await File(path).open());
    try {
      return await fromSource(src, path, bytes: await File(path).length());
    } finally {
      await src.close();
    }
  }

  /// A recording's manifest read from [f] (a link's, say) and checked as [open] does, without the
  /// files' contents: for showing what it is before it is downloaded. [label] says where it is.
  static Future<Recording> fromSource(ByteSource f, String label, {int? bytes, bool lookUpAll = true}) async {
    final path = label;
    try {
      final entries = await _readDirectory(
        f,
        only: lookUpAll ? null : const {'manifest.json', 'manifest.sig', 'timeline.json', 'graph.json'},
      );
      final story = entries.containsKey('graph.json');
      for (final need in ['manifest.json', 'manifest.sig', if (!story) 'timeline.json']) {
        if (!entries.containsKey(need)) throw RecordingException('$need is missing');
      }
      Future<Uint8List> read(String name) async => f.read(entries[name]!.offset, entries[name]!.size);

      final manifestBytes = await read('manifest.json');
      final Map<String, dynamic> m;
      try {
        m = jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
      } on FormatException {
        throw const RecordingException("The manifest can't be read");
      }
      if (m['format'] != 1) throw const RecordingException('This is a newer kind of recording than this app knows');
      // What the player must be able to do for the recording to play as its author meant (the manifest's
      // optional `requires`). An app that doesn't know one refuses the recording rather than playing it
      // wrongly: a player skips cue types it doesn't know. Nothing is required yet; a feature that changes how
      // a recording plays (branching on inputs, say) names itself here, and is added to [supportedRequires]
      // in the version that can play it.
      final needs = [for (final x in (m['requires'] as List? ?? const [])) '$x'];
      final unknown = needs.where((x) => !supportedRequires.contains(x)).toList();
      if (unknown.isNotEmpty) {
        throw RecordingException(
          'This recording needs something this app can\'t do yet (${unknown.join(', ')}). Update the app to play it',
        );
      }
      final author = m['author'] as Map<String, dynamic>? ?? const {};
      final key = _unhex(author['key'] as String? ?? '');
      final sig = _unhex(utf8.decode(await read('manifest.sig')).trim());
      if (!await Identity.verify(key, [..._domain, ...manifestBytes], sig)) {
        throw const RecordingException("The signature doesn't match: it has been altered");
      }
      final files = <String, Map<String, dynamic>>{
        for (final e in (m['files'] as Map<String, dynamic>? ?? const {}).entries)
          e.key: e.value as Map<String, dynamic>,
      };
      // The timeline (or, for a story, its graph and the scenes that can be read here) is checked now; the
      // rest of the files' hashes are [verifyFiles]'s.
      final main = story ? 'graph.json' : 'timeline.json';
      final tl = files[main];
      if (tl == null || crypto.sha256.convert(await read(main)).toString() != tl['sha256']) {
        throw RecordingException(story ? 'The story has been altered' : 'The timeline has been altered');
      }
      if (story) {
        for (final e in files.entries) {
          if (e.key.startsWith('scenes/') &&
              entries[e.key] != null &&
              entries[e.key]!.offset >= 0 &&
              crypto.sha256.convert(await read(e.key)).toString() != e.value['sha256']) {
            throw RecordingException('${e.key} has been altered');
          }
        }
      }
      for (final name in files.keys) {
        if (!entries.containsKey(name)) throw RecordingException('$name is missing');
      }
      return Recording._(
        path,
        '${m['id']}',
        '${m['title'] ?? ''}',
        '${m['description'] ?? ''}',
        key,
        '${author['name'] ?? ''}',
        DateTime.fromMillisecondsSinceEpoch(((m['created'] as num?) ?? 0).toInt() * 1000),
        '${m['origin'] ?? 'hand'}',
        ((m['length_s'] as num?) ?? 0).toDouble(),
        {for (final x in (m['features'] as List? ?? const [])) '$x'},
        bytes ?? await f.length(),
        files,
        entries,
      );
    } on FormatException {
      throw const RecordingException("This isn't a HiveSight recording");
    }
  }

  /// Checks every file's size and hash (once, when imported): the media can
  /// be gigabytes, so it's read in pieces.
  ///
  /// [onProgress] hears the bytes checked so far and the total.
  Future<void> verifyFiles({void Function(int done, int total)? onProgress}) async {
    final total = _files.keys.fold<int>(0, (a, k) => a + _entries[k]!.size);
    var checked = 0;
    final f = await File(path).open();
    try {
      for (final e in _files.entries) {
        final at = _entries[e.key]!;
        if (at.size != e.value['size']) throw RecordingException('${e.key} has been altered');
        final sink = _DigestSink();
        final input = crypto.sha256.startChunkedConversion(sink);
        await f.setPosition(at.offset);
        for (var left = at.size; left > 0;) {
          final chunk = await f.read(left < (4 << 20) ? left : (4 << 20));
          if (chunk.isEmpty) throw RecordingException('${e.key} is cut short');
          input.add(chunk);
          left -= chunk.length;
          checked += chunk.length;
          onProgress?.call(checked, total);
        }
        input.close();
        if (sink.digest.toString() != e.value['sha256']) throw RecordingException('${e.key} has been altered');
      }
    } finally {
      await f.close();
    }
  }

  /// The media files, ready to be written into another recording.
  List<EditedMedia> get mediaFiles => [
    for (final e in mediaInfo.entries)
      EditedMedia(
        e.key,
        path,
        mediaRanges[e.key]![0],
        mediaRanges[e.key]![1],
        '${e.value['sha256']}',
        crc32: _entries[e.key]!.crc,
      ),
  ];

  /// What the manifest says of each media file: name -> {size, sha256}.
  Map<String, Map<String, dynamic>> get mediaInfo => {
    for (final e in _files.entries)
      if (e.key.startsWith('media/')) e.key: e.value,
  };

  /// Where each media file's bytes lie in the recording: name -> [offset, size]. The view plays
  /// them from there, so a long video is never unpacked.
  Map<String, List<int>> get mediaRanges => {
    for (final e in _entries.entries)
      if (e.key.startsWith('media/')) e.key: [e.value.offset, e.value.size],
  };

  /// The timeline's JSON text. A story has none (it has scenes): the story editor reads those through [storyGraph],
  /// and the manager's title-and-ending and trim work on single timelines.
  Future<String> timelineText() async {
    if (isStory) throw const RecordingException('This is an interactive recording: it has scenes, not one timeline');
    return _text('timeline.json');
  }

  /// A story's graph.json text and its scenes' texts (by their file names in the recording), as they are kept.
  Future<(String, Map<String, String>)> storyTexts() async {
    if (!isStory) throw const RecordingException('This is not an interactive recording');
    return (
      await _text('graph.json'),
      {
        for (final name in _entries.keys)
          if (name.startsWith('scenes/')) name: await _text(name),
      },
    );
  }

  Future<String> _text(String name) async {
    final f = await File(path).open();
    try {
      final e = _entries[name]!;
      await f.setPosition(e.offset);
      return utf8.decode(await f.read(e.size));
    } finally {
      await f.close();
    }
  }

  /// A story's graph and scenes, read and checked: errors in it (a goto to a scene that isn't there...) are a
  /// [RecordingException]; warnings are left to the editor. With [lenient] the errors are left to the editor too (it
  /// opens a story to put its mistakes right). A recording that isn't a story is one scene.
  Future<StoryGraph> storyGraph({bool lenient = false}) async {
    if (!isStory) return StoryGraph.single(TimelineDoc.parse(await _text('timeline.json')));
    final texts = <String, String>{};
    for (final name in _entries.keys) {
      if (name.startsWith('scenes/')) texts[name] = await _text(name);
    }
    try {
      final g = StoryGraph.parse(await _text('graph.json'), (file) {
        final t = texts[file];
        if (t == null || file.split('/').contains('..')) throw FormatException('$file is missing');
        return t;
      });
      final bad = g.validate(media: mediaInfo.keys.toSet()).where((i) => i.error).toList();
      if (bad.isNotEmpty && !lenient) throw RecordingException('This story has a mistake in it: ${bad.first}');
      return g;
    } on FormatException catch (e) {
      throw RecordingException("This story can't be read (${e.message})");
    }
  }

  /// Where the Vessel keeps the recordings imported.
  static Future<Directory> folder() async {
    final base = await getApplicationDocumentsDirectory();
    return Directory('${base.path}/hivesight_recordings').create(recursive: true);
  }

  /// Copies [source] in (after checking it all), as the recording it is.
  static Future<Recording> import(String source, {void Function(int done, int total)? onProgress}) async {
    final r = await Recording.open(source);
    await r.verifyFiles(onProgress: onProgress);
    final dest = '${(await folder()).path}/${_safe(r.id)}.hivesight';
    if (source != dest) await File(source).copy(dest);
    return Recording.open(dest);
  }

  /// A recording that has been downloaded to [part] (a file inside [folder], so it can be moved in
  /// without copying): checked in full, then kept as the recording it is. The file is gone if it
  /// isn't one.
  static Future<Recording> importDownloaded(String part, {void Function(int done, int total)? onProgress}) async {
    try {
      final r = await Recording.open(part);
      await r.verifyFiles(onProgress: onProgress);
      final dest = '${(await folder()).path}/${_safe(r.id)}.hivesight';
      await File(part).rename(dest);
      return await Recording.open(dest);
    } on RecordingException {
      await File(part).delete();
      rethrow;
    }
  }

  /// What's been imported, newest first. Anything that no longer checks out is left out.
  static Future<List<Recording>> imported() async {
    final out = <Recording>[];
    await for (final e in (await folder()).list()) {
      if (e is! File || !e.path.endsWith('.hivesight')) continue;
      try {
        out.add(await Recording.open(e.path));
      } on RecordingException {
        // leave it
      }
    }
    out.sort((a, b) => b.created.compareTo(a.created));
    return out;
  }

  /// Takes this recording away.
  Future<void> remove() => File(path).delete();

  /// What the Vessel's view reads, written where it can: the timeline, or for a story its graph.json beside
  /// the scenes it names (checked first). Returns the path of the file to open.
  Future<String> stageTimeline() async {
    final dir = await Directory('${(await getTemporaryDirectory()).path}/hivesight_player').create(recursive: true);
    if (!isStory) {
      final f = File('${dir.path}/timeline.json');
      await f.writeAsString(await timelineText());
      return f.path;
    }
    final g = await storyGraph();
    final out = await Directory('${dir.path}/story').create(recursive: true);
    for (final s in g.scenes.values) {
      final f = File('${out.path}/${s.file}');
      await f.parent.create(recursive: true);
      await f.writeAsString(s.doc.toText());
    }
    final f = File('${out.path}/graph.json');
    await f.writeAsString(g.toText());
    return f.path;
  }

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  static Uint8List _unhex(String s) {
    if (s.length.isOdd) throw const RecordingException("The signature can't be read");
    try {
      return Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
    } on FormatException {
      throw const RecordingException("The signature can't be read");
    }
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  late crypto.Digest digest;
  @override
  void add(crypto.Digest data) => digest = data;
  @override
  void close() {}
}

/// The names in a zip and where their bytes are (only stored files: a
/// recording's are never compressed). Handles zip64.
Future<Map<String, _Entry>> _readDirectory(ByteSource f, {Set<String>? only}) async {
  const bad = RecordingException("This isn't a HiveSight recording");
  final len = await f.length();
  if (len < 22) throw bad;
  final tailLen = len < 65557 ? len : 65557;
  final tail = await f.read(len - tailLen, tailLen);
  final t = ByteData.sublistView(tail);
  var eocd = -1;
  for (var i = tail.length - 22; i >= 0; i--) {
    if (t.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw bad;
  var count = t.getUint16(eocd + 10, Endian.little);
  var cdSize = t.getUint32(eocd + 12, Endian.little);
  var cdOffset = t.getUint32(eocd + 16, Endian.little);
  if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
    // zip64: the locator just before the end record points at the record with the real numbers
    if (eocd < 20 || t.getUint32(eocd - 20, Endian.little) != 0x07064b50) throw bad;
    final at = t.getUint64(eocd - 20 + 8, Endian.little);
    final z = ByteData.sublistView(await f.read(at, 56));
    if (z.getUint32(0, Endian.little) != 0x06064b50) throw bad;
    count = z.getUint64(32, Endian.little);
    cdSize = z.getUint64(40, Endian.little);
    cdOffset = z.getUint64(48, Endian.little);
  }
  if (cdOffset + cdSize > len) throw bad;
  final cd = await f.read(cdOffset, cdSize);
  final c = ByteData.sublistView(cd);
  final found = <String, _Entry>{};
  var p = 0;
  for (var n = 0; n < count; n++) {
    if (p + 46 > cd.length || c.getUint32(p, Endian.little) != 0x02014b50) throw bad;
    final method = c.getUint16(p + 10, Endian.little);
    final crc = c.getUint32(p + 16, Endian.little);
    var size = c.getUint32(p + 24, Endian.little);
    var offset = c.getUint32(p + 42, Endian.little);
    final nameLen = c.getUint16(p + 28, Endian.little);
    final extraLen = c.getUint16(p + 30, Endian.little);
    final commentLen = c.getUint16(p + 32, Endian.little);
    final name = utf8.decode(cd.sublist(p + 46, p + 46 + nameLen));
    if (size == 0xFFFFFFFF || offset == 0xFFFFFFFF || c.getUint32(p + 20, Endian.little) == 0xFFFFFFFF) {
      var x = p + 46 + nameLen;
      final end = x + extraLen;
      while (x + 4 <= end) {
        final id = c.getUint16(x, Endian.little), sz = c.getUint16(x + 2, Endian.little);
        if (id == 0x0001) {
          // the 64-bit values come in this order, only for those that were 0xFFFFFFFF
          var y = x + 4;
          if (c.getUint32(p + 24, Endian.little) == 0xFFFFFFFF) {
            size = c.getUint64(y + 0, Endian.little);
            y += 8;
          }
          if (c.getUint32(p + 20, Endian.little) == 0xFFFFFFFF) y += 8; // compressed size: equal to the size, stored
          if (c.getUint32(p + 42, Endian.little) == 0xFFFFFFFF) offset = c.getUint64(y, Endian.little);
        }
        x += 4 + sz;
      }
    }
    if (method != 0) throw const RecordingException("This recording's files are compressed: it can't be played");
    // The file's bytes start after its local header
    if (only != null && !only.contains(name)) {
      found[name] = _Entry(-1, size, crc);
    } else {
      final lh = ByteData.sublistView(await f.read(offset, 30));
      if (lh.getUint32(0, Endian.little) != 0x04034b50) throw bad;
      found[name] = _Entry(offset + 30 + lh.getUint16(26, Endian.little) + lh.getUint16(28, Endian.little), size, crc);
    }
    p += 46 + nameLen + extraLen + commentLen;
  }
  return found;
}
