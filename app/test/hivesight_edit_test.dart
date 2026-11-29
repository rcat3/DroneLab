// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dronelab/comm/hivesight_recording.dart';
import 'package:dronelab/comm/hivesight_recording_writer.dart';
import 'package:dronelab/comm/hivesight_timeline.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:dronelab/ui/guide/timeline_editor.dart' show mediaKindOf;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late Recording rec;
  late Identity me;
  final video = Uint8List.fromList(List.generate(200000, (i) => i * 7 % 256));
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
          '{"events":[{"t":0,"type":"picture","source":{"kind":"file","file":"media/video.mp4"},'
          '"transition":{"effect":"cut","s":0}},{"t":2,"type":"audio","track":"music","file":"media/song.ogg"},'
          '{"t":8,"type":"end"}]}',
      media: {'media/video.mp4': info(video), 'media/song.ogg': info(song)},
    );
    File('${dir.path}/o.hivesight').writeAsBytesSync(
      storedZip({
        'manifest.json': signed.manifest,
        'manifest.sig': Uint8List.fromList(utf8.encode(signed.sig)),
        'timeline.json': Uint8List.fromList(utf8.encode(signed.timeline)),
        'media/video.mp4': video,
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
      media: rec.mediaFiles,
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
      expect(r.mediaInfo.keys, ['media/video.mp4']);
      expect(r.features, {'video'});
      expect(File('${dir.path}/e.hivesight.part').existsSync(), isFalse);
      // Python's zip reader agrees (it checks every CRC)
      final py = await Process.run('python3', [
        '-c',
        'import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; print(",".join(z.namelist()))',
        '${dir.path}/e.hivesight',
      ]);
      expect(py.exitCode, 0, reason: '${py.stderr}');
      expect('${py.stdout}'.trim(), 'manifest.json,manifest.sig,timeline.json,media/video.mp4');
    });
  }

  test('trimming keeps the media the earlier cues use, and the new length', () async {
    await edited(false, (d) => d.trim(5));
    final r = await Recording.open('${dir.path}/e.hivesight');
    await r.verifyFiles();
    expect(r.mediaInfo.keys.toSet(), {'media/video.mp4', 'media/song.ogg'});
    expect(r.length, 5);
  });

  test('a recording made from nothing, with files from disk, is a valid recording', () async {
    File('${dir.path}/pic.png').writeAsBytesSync(video.sublist(0, 5000));
    File('${dir.path}/tune.ogg').writeAsBytesSync(song);
    final pic = await EditedMedia.fromFile('media/pic.png', '${dir.path}/pic.png');
    final tune = await EditedMedia.fromFile('media/tune.ogg', '${dir.path}/tune.ogg');
    final unused = await EditedMedia.fromFile('media/unused.ogg', '${dir.path}/tune.ogg');
    final doc = TimelineDoc({}, [
      {
        't': 0.0,
        'type': 'picture',
        'source': {'kind': 'image', 'file': pic.name, 'layout': 'mono'},
        'transition': {'effect': 'cut', 's': 0},
      },
      {'t': 1.0, 'type': 'audio', 'track': 'music', 'file': tune.name, 'from_s': 0.0},
      {'t': 6.0, 'type': 'end'},
    ]);
    expect(doc.problems({pic.name, tune.name}), isEmpty);
    await writeEditedRecording(
      '${dir.path}/n.hivesight',
      me: me,
      authorName: 'Me',
      title: 'From nothing',
      description: '',
      timelineText: doc.toText(),
      media: [pic, tune, unused],
    );
    final r = await Recording.open('${dir.path}/n.hivesight');
    await r.verifyFiles();
    expect(r.mediaInfo.keys.toSet(), {'media/pic.png', 'media/tune.ogg'});
    expect(r.features, {'images', 'music'});
    expect(mediaKindOf('a.MP4'), 'video');
    expect(mediaKindOf('a.txt'), isNull);
    final py = await Process.run('python3', [
      '-I',
      '-c',
      'import sys; sys.path.insert(0, sys.argv[1]); import recording; m, t = recording.verify(sys.argv[2]); print(m["title"])',
      '${Directory.current.parent.path}/tools/hivesight-sender',
      '${dir.path}/n.hivesight',
    ]);
    expect('${py.stdout}'.trim(), 'From nothing', reason: '${py.stderr}');
  });

  test('saving over the original keeps its media and time, and changes only what was asked', () async {
    final path = '${dir.path}/o.hivesight';
    await writeEditedRecording(
      path,
      me: me,
      authorName: 'Me',
      title: 'Renamed',
      description: 'about it',
      timelineText: await rec.timelineText(),
      media: rec.mediaFiles,
      origin: rec.origin,
      created: rec.created,
    );
    final r = await Recording.open(path);
    await r.verifyFiles();
    expect(r.title, 'Renamed');
    expect(r.description, 'about it');
    expect(r.created, rec.created);
    expect(r.mediaInfo.keys.toSet(), {'media/video.mp4', 'media/song.ogg'});
    expect(File('$path.part').existsSync(), isFalse);
  });
}
