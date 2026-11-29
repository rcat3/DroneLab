// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'package:dronelab/comm/hivesight_recording.dart';
import 'package:dronelab/comm/hivesight_recording_writer.dart';
import 'package:dronelab/comm/hivesight_share.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Dirs extends Fake with MockPlatformInterfaceMixin implements PathProviderPlatform {
  final String path;
  _Dirs(this.path);
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

void main() {
  late Directory dir;
  late Recording rec;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('share');
    PathProviderPlatform.instance = _Dirs('${dir.path}/app');
    Directory('${dir.path}/app').createSync();
    final me = await Identity.fromSeed(List.filled(32, 5));
    // Some media so the file is bigger than the tail the preview reads
    // Some media so the file is bigger than the tail the preview reads
    final media = Uint8List.fromList(List.generate(300000, (i) => i * 7 % 256));
    final path = '${dir.path}/shared.hivesight';
    final signed = await signRecording(
      me: me,
      authorName: 'Sharer',
      title: 'Shared one',
      description: 'about it',
      timelineText: '{"events":[{"t":1,"type":"words","layer":0,"text":"hi"},{"t":3,"type":"end"}]}',
      media: {'media/pic.bin': {'size': media.length, 'sha256': crypto.sha256.convert(media).toString()}},
    );
    File(path).writeAsBytesSync(storedZip({
      'manifest.json': signed.manifest,
      'manifest.sig': Uint8List.fromList(utf8.encode(signed.sig)),
      'timeline.json': Uint8List.fromList(utf8.encode(signed.timeline)),
      'media/pic.bin': media,
    }));
    rec = await Recording.open(path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('what a code may hold', () {
    test('https anywhere, http only on the local network', () {
      expect(RecordingLink.parse('https://example.com/a/b.hivesight'), isNotNull);
      expect(RecordingLink.parse(' https://example.com/x \n'), isNotNull);
      expect(RecordingLink.parse('http://192.168.1.20:8080/r/ab/share.hivesight'), isNotNull);
      expect(RecordingLink.parse('http://10.0.0.5/x'), isNotNull);
      expect(RecordingLink.parse('http://172.20.1.1/x'), isNotNull);
      expect(RecordingLink.parse('http://example.com/x'), isNull);
      expect(RecordingLink.parse('http://8.8.8.8/x'), isNull);
      expect(RecordingLink.parse('http://172.40.1.1/x'), isNull);
      expect(RecordingLink.parse('ftp://example.com/x'), isNull);
      expect(RecordingLink.parse('https://user:pw@example.com/x'), isNull);
      expect(RecordingLink.parse('dronelab://hivesight?x=1'), isNull);
      expect(RecordingLink.parse('https://example.com/a b'), isNull);
      expect(RecordingLink.parse(''), isNull);
      expect(RecordingLink.problem('http://example.com/x'), contains('https'));
      expect(RecordingLink.problem('banana'), contains("isn't a link"));
    });
  });

  group('sharing over the local network', () {
    late RecordingShare share;
    late RecordingLink link;
    setUp(() async {
      share = await RecordingShare.start(rec);
      link = RecordingLink.parse(share.link('127.0.0.1'))!;
    });
    tearDown(() => share.stop());

    test('the other side looks at it before downloading, reading only a little', () async {
      final r = await previewRecording(link);
      expect(r.title, 'Shared one');
      expect(r.description, 'about it');
      expect(r.authorName, 'Sharer');
      expect(r.length, 3);
      expect(r.features, contains('words'));
      expect(r.bytes, rec.bytes);
      expect(share.sent, lessThan(rec.bytes ~/ 2), reason: 'the media must not be downloaded to look');
    });

    test('downloading keeps it as a recording, checked in full', () async {
      var ticks = 0;
      final got = await Download(link).run(() => ticks++);
      expect(got.id, rec.id);
      expect(got.title, 'Shared one');
      expect(ticks, greaterThan(0));
      expect(share.sent, greaterThanOrEqualTo(rec.bytes));
      expect((await Recording.imported()).map((r) => r.id), contains(rec.id));
      // nothing left over
      expect(Directory('${dir.path}/app/hivesight_recordings').listSync().map((e) => e.path), isNot(contains(endsWith('.part'))));
    });

    test('a link nobody was given gets nothing', () async {
      final wrong = Uri.parse(link.url.toString().replaceFirst('/r/', '/r/0'));
      final c = HttpClient();
      final res = await (await c.getUrl(wrong)).close();
      expect(res.statusCode, 404);
      await res.drain<void>();
      final res2 = await (await c.getUrl(link.url.replace(path: '/'))).close();
      expect(res2.statusCode, 404);
      await res2.drain<void>();
      c.close();
    });

    test('ranges: a piece, an open end, the last bytes, and what is out of range', () async {
      final bytes = File(rec.path).readAsBytesSync().toList();
      Future<(int, List<int>, String?)> get(String range) async {
        final c = HttpClient();
        final q = await c.getUrl(link.url);
        q.headers.set('range', range);
        final r = await q.close();
        final body = <int>[];
        await for (final x in r) {
          body.addAll(x);
        }
        c.close();
        return (r.statusCode, body, r.headers.value('content-range'));
      }

      var (st, body, cr) = await get('bytes=10-19');
      expect(st, 206);
      expect(body, bytes.sublist(10, 20));
      expect(cr, 'bytes 10-19/${bytes.length}');
      (st, body, cr) = await get('bytes=${bytes.length - 5}-');
      expect(st, 206);
      expect(body, bytes.sublist(bytes.length - 5));
      (st, body, cr) = await get('bytes=-7');
      expect(st, 206);
      expect(body, bytes.sublist(bytes.length - 7));
      (st, body, cr) = await get('bytes=0-${bytes.length + 1000}');
      expect(st, 206);
      expect(body.length, bytes.length);
      (st, _, cr) = await get('bytes=${bytes.length}-');
      expect(st, 416);
      expect(cr, 'bytes */${bytes.length}');
      (st, _, _) = await get('bytes=abc');
      expect(st, 416);
    });

    test('a file altered after signing is refused when downloaded', () async {
      await share.stop();
      final bytes = File(rec.path).readAsBytesSync();
      final at = utf8.decode(bytes, allowMalformed: true).indexOf('about it');
      bytes[at] = 'X'.codeUnitAt(0); // in the manifest
      final bad = File('${dir.path}/bad.hivesight')..writeAsBytesSync(bytes);
      final r = await Recording.open(rec.path); // the good one is still readable
      expect(r.title, 'Shared one');
      final altered = await RecordingShare.start(await _stub(bad.path, rec));
      addTearDown(altered.stop);
      final l = RecordingLink.parse(altered.link('127.0.0.1'))!;
      expect(previewRecording(l), throwsA(isA<RecordingException>()));
      expect(Download(l).run(() {}), throwsA(isA<RecordingException>()));
      expect((await Recording.imported()).where((x) => x.title == 'Shared one'), isEmpty);
    });
  });

  test('a link that is not there says so', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) {
      r.response.statusCode = 404;
      r.response.close();
    });
    addTearDown(() => server.close(force: true));
    final l = RecordingLink.parse('http://127.0.0.1:${server.port}/x.hivesight')!;
    await expectLater(previewRecording(l), throwsA(predicate((e) => e is RecordingException && e.message.contains('Nothing is at'))));
    await expectLater(Download(l).run(() {}), throwsA(predicate((e) => e is RecordingException && e.message.contains('Nothing is at'))));
  });

  test('a server with no ranges can be downloaded from but not looked at', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      await r.response.addStream(File(rec.path).openRead());
      await r.response.close();
    });
    addTearDown(() => server.close(force: true));
    final l = RecordingLink.parse('http://127.0.0.1:${server.port}/x.hivesight')!;
    await expectLater(previewRecording(l), throwsA(predicate((e) => e is RecordingException && e.message.contains('part of a file'))));
    expect((await Download(l).run(() {})).id, rec.id);
  });
}

/// A recording standing for the file at [path] (what a share serves).
Future<Recording> _stub(String path, Recording like) async => _At(path, like).recording;

class _At {
  final String path;
  final Recording like;
  _At(this.path, this.like);
  // RecordingShare only needs the path
  Recording get recording => _Fake(path, like);
}

class _Fake extends Fake implements Recording {
  @override
  final String path;
  final Recording like;
  _Fake(this.path, this.like);
}
