/// Writing a HiveSight recording (.hivesight): the Guide's side. The sender
/// records the timeline; this names it, signs it with the Guide's key and
/// zips it. The format is in docs/development/hivesight-recordings.md and
/// is read back by hivesight_recording.dart and the sender's recording.py.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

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
    if (type == 'toys') used.add('toys');
    if (type == 'picture') {
      final kind = (m['source'] as Map?)?['kind'];
      if (kind == 'file') used.add('video');
      if (kind == 'image') used.add('images');
    }
  }
  return used;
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
  if (description.length > maxRecordingDescription) throw ArgumentError('The description is too long');
  final timeline = Map<String, dynamic>.from(jsonDecode(timelineText) as Map);
  timeline['format'] = 1;
  final text = jsonEncode(timeline);
  final tl = Uint8List.fromList(utf8.encode(text));
  final length = recordingLength(timeline);
  final manifest = Uint8List.fromList(
    utf8.encode(
      const JsonEncoder.withIndent(' ').convert({
        'format': 1,
        'id': crypto.sha256.convert([...tl, ...utf8.encode(title)]).toString().substring(0, 16),
        'title': title,
        'description': description,
        'author': {'key': _hex(me.publicKey), 'name': authorName},
        'created': (created ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000,
        'origin': origin,
        'length_s': double.parse(length.toStringAsFixed(3)),
        'features': (recordingFeatures(timeline).toList()..sort()),
        'files': {
          'timeline.json': {'kind': 'timeline', 'size': tl.length, 'sha256': crypto.sha256.convert(tl).toString()},
          for (final e in media.entries) e.key: {'kind': 'media', 'size': e.value['size'], 'sha256': e.value['sha256']},
        },
      }),
    ),
  );
  final sig = _hex(await me.sign([..._domain, ...manifest]));
  return SignedRecording(manifest, sig, text, length);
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

int _crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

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
