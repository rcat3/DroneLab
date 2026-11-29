import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dronelab/comm/hivesight_recording.dart';
import 'package:dronelab/comm/hivesight_recording_writer.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:flutter_test/flutter_test.dart';

/// A stored zip of [files], by hand (no CRCs: the reader doesn't use them).
Uint8List zip(Map<String, List<int>> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  void u16(BytesBuilder b, int v) => b.add([v & 255, v >> 8 & 255]);
  void u32(BytesBuilder b, int v) => b.add([v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255]);
  for (final e in files.entries) {
    final name = utf8.encode(e.key);
    final at = out.length;
    u32(out, 0x04034b50);
    for (final v in [20, 0, 0, 0, 0]) {
      u16(out, v);
    }
    u32(out, 0); // crc
    u32(out, e.value.length);
    u32(out, e.value.length);
    u16(out, name.length);
    u16(out, 0);
    out.add(name);
    out.add(e.value);
    u32(central, 0x02014b50);
    for (final v in [20, 20, 0, 0, 0, 0]) {
      u16(central, v);
    }
    u32(central, 0);
    u32(central, e.value.length);
    u32(central, e.value.length);
    u16(central, name.length);
    for (final v in [0, 0, 0]) {
      u16(central, v);
    }
    u16(central, 0); // internal attributes
    u32(central, 0); // external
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

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('rec'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<Uint8List> make({String title = 'T', List<int>? timeline, List<String>? requires}) async {
    final id = await Identity.fromSeed(List.filled(32, 7));
    final tl = timeline ?? utf8.encode('{"format":1,"events":[{"t":0,"type":"end"}]}');
    final manifest = utf8.encode(
      jsonEncode({
        'format': 1,
        'id': 'abc',
        'title': title,
        'author': {'key': hex(id.publicKey), 'name': 'Me'},
        'created': 1,
        'length_s': 1.5,
        'features': ['words'],
        if (requires != null) 'requires': requires,
        'files': {
          'timeline.json': {'size': tl.length, 'sha256': crypto.sha256.convert(tl).toString(), 'kind': 'timeline'},
        },
      }),
    );
    final sig = await id.sign([...utf8.encode('dronelab-hivesight-recording-v1'), 0, ...manifest]);
    return zip({'manifest.json': manifest, 'manifest.sig': utf8.encode(hex(sig)), 'timeline.json': tl});
  }

  test('a good recording opens and its files check', () async {
    final f = File('${dir.path}/a.hivesight')..writeAsBytesSync(await make());
    final r = await Recording.open(f.path);
    expect(r.title, 'T');
    expect(r.authorName, 'Me');
    expect(r.length, 1.5);
    expect(r.features, {'words'});
    await r.verifyFiles();
    expect(await r.timelineText(), contains('"end"'));
  });

  test('a recording that requires something this app lacks is refused, one with none opens', () async {
    final f = File('${dir.path}/r.hivesight')..writeAsBytesSync(await make(requires: ['branching']));
    expect(
      Recording.open(f.path),
      throwsA(isA<RecordingException>().having((e) => e.toString(), 'text', contains('branching'))),
    );
    final g = File('${dir.path}/s.hivesight')..writeAsBytesSync(await make(requires: []));
    expect((await Recording.open(g.path)).title, 'T');
  });

  test('an edited manifest is refused', () async {
    final bytes = await make();
    final at = utf8.decode(bytes, allowMalformed: true).indexOf('"title":"T"');
    bytes[at + 9] = 'U'.codeUnitAt(0);
    final f = File('${dir.path}/b.hivesight')..writeAsBytesSync(bytes);
    expect(Recording.open(f.path), throwsA(isA<RecordingException>()));
  });

  test('an edited timeline is refused', () async {
    final bytes = await make();
    final at = utf8.decode(bytes, allowMalformed: true).indexOf('"end"');
    bytes[at + 1] = 'E'.codeUnitAt(0);
    final f = File('${dir.path}/c.hivesight')..writeAsBytesSync(bytes);
    expect(Recording.open(f.path), throwsA(isA<RecordingException>()));
  });

  test('something that is not a recording is refused', () async {
    final f = File('${dir.path}/d.hivesight')..writeAsStringSync('not a zip at all, just text that goes on a bit');
    expect(Recording.open(f.path), throwsA(isA<RecordingException>()));
  });

  test('a recording the Guide writes opens, and says what it uses', () async {
    final me = await Identity.fromSeed(List.filled(32, 9));
    final out = Platform.environment['WRITE_DIR'] ?? dir.path; // set to check it from Python
    final path = '$out/written.hivesight';
    final len = await writeRecording(
      path,
      me: me,
      authorName: 'Guide',
      title: 'Kept',
      description: 'Some words\nand a pulse',
      timelineText:
          '{"start":{"photic":{"on":false}},"events":[{"t":1,"type":"words","layer":0,"text":"hi"},'
          '{"t":2.5,"type":"set","path":"photic.on","value":true},{"t":4,"type":"end"}]}',
    );
    expect(len, 4);
    final r = await Recording.open(path);
    await r.verifyFiles();
    expect(r.title, 'Kept');
    expect(r.description, 'Some words\nand a pulse');
    expect(r.authorName, 'Guide');
    expect(r.features, {'words', 'light_pulse'});
    expect(r.length, 4);
    expect(r.origin, 'live');
  });

  // The sender's recording.py writes the same format: set REC_DIR to a folder of its .hivesight files
  test("recordings made by the sender's script open", () async {
    final d = Platform.environment['REC_DIR'];
    if (d == null) return;
    var n = 0;
    for (final e in Directory(d).listSync().whereType<File>().where((e) => e.path.endsWith('.hivesight'))) {
      final r = await Recording.open(e.path);
      await r.verifyFiles();
      expect(r.authorName, 'Test Author');
      n++;
    }
    expect(n, greaterThan(0));
  });
}
