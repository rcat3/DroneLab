// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dronelab/comm/hivesight_recording.dart';
import 'package:dronelab/comm/hivesight_recording_writer.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late Recording rec;
  late Identity me;
  final film = Uint8List.fromList(List.generate(200000, (i) => i * 7 % 256));
  final song = Uint8List.fromList(List.generate(50000, (i) => i * 13 % 256));

  Map<String, dynamic> info(Uint8List b) => {'size': b.length, 'sha256': crypto.sha256.convert(b).toString()};

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('edit');
    me = await Identity.fromSeed(List.filled(32, 9));
    final signed = await signRecording(
      me: me,
      authorName: 'First',
      title: 'Original',
      description: '',
      timelineText:
          '{"events":[{"t":0,"type":"picture","source":{"kind":"file","file":"media/film.mp4"},'
          '"transition":{"effect":"cut","s":0}},{"t":2,"type":"audio","track":"music","file":"media/song.ogg"},'
          '{"t":8,"type":"end"}]}',
      media: {'media/film.mp4': info(film), 'media/song.ogg': info(song)},
    );
    File('${dir.path}/o.hivesight').writeAsBytesSync(
      storedZip({
        'manifest.json': signed.manifest,
        'manifest.sig': Uint8List.fromList(utf8.encode(signed.sig)),
        'timeline.json': Uint8List.fromList(utf8.encode(signed.timeline)),
        'media/film.mp4': film,
        'media/song.ogg': song,
      }),
    );
    rec = await Recording.open('${dir.path}/o.hivesight');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> edited(bool zip64, void Function(TimelineDoc) change) async {
    final doc = TimelineDoc.parse(await rec.timelineText());
    change(doc);
    await writeEditedRecording(
      '${dir.path}/e.hivesight',
      me: me,
      authorName: 'Editor',
      title: 'Edited',
      description: 'd',
      timelineText: doc.toText(),
      mediaInfo: rec.mediaInfo,
      mediaRanges: rec.mediaRanges,
      sourcePath: rec.path,
      forceZip64: zip64,
    );
  }

  for (final zip64 in [false, true]) {
    test('an edited recording keeps the media its cues use (zip64: $zip64)', () async {
      await edited(zip64, (d) => d.events.removeWhere((e) => e['type'] == 'audio'));
      final r = await Recording.open('${dir.path}/e.hivesight');
      await r.verifyFiles();
      expect(r.title, 'Edited');
      expect(r.authorName, 'Editor');
      expect(r.mediaInfo.keys, ['media/film.mp4']);
      expect(r.features, {'video'});
      expect(File('${dir.path}/e.hivesight.part').existsSync(), isFalse);
      // Python's zip reader agrees (it checks every CRC)
      final py = await Process.run('python3', [
        '-c',
        'import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; print(",".join(z.namelist()))',
        '${dir.path}/e.hivesight',
      ]);
      expect(py.exitCode, 0, reason: '${py.stderr}');
      expect('${py.stdout}'.trim(), 'manifest.json,manifest.sig,timeline.json,media/film.mp4');
    });
  }

  test('trimming keeps the media the earlier cues use, and the new length', () async {
    await edited(false, (d) => d.trim(5));
    final r = await Recording.open('${dir.path}/e.hivesight');
    await r.verifyFiles();
    expect(r.mediaInfo.keys.toSet(), {'media/film.mp4', 'media/song.ogg'});
    expect(r.length, 5);
  });
}
