import 'dart:convert';
import 'dart:io';

import 'package:dronelab/comm/hivesight_media_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('rangeOf', () {
    test('no header is the whole file', () => expect(MediaServer.rangeOf(null, 100), (0, 99)));
    test('from a place to the end', () => expect(MediaServer.rangeOf('bytes=10-', 100), (10, 99)));
    test('between two places, cut at the end', () {
      expect(MediaServer.rangeOf('bytes=10-19', 100), (10, 19));
      expect(MediaServer.rangeOf('bytes=90-500', 100), (90, 99));
    });
    test('the last bytes', () {
      expect(MediaServer.rangeOf('bytes=-5', 100), (95, 99));
      expect(MediaServer.rangeOf('bytes=-500', 100), (0, 99));
    });
    test('what cannot be met', () {
      expect(MediaServer.rangeOf('bytes=100-', 100), isNull);
      expect(MediaServer.rangeOf('bytes=20-10', 100), isNull);
      expect(MediaServer.rangeOf('bytes=x-y', 100), isNull);
      expect(MediaServer.rangeOf('bytes=0-', 0), isNull);
    });
  });

  group('serving', () {
    late Directory dir;
    late File file;
    late MediaServer server;
    final inner = List.generate(5000, (i) => i % 251);

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mediaservertest');
      file = File('${dir.path}/bundle.hivesight');
      // 1000 bytes of other things, then the file, then 300 more
      await file.writeAsBytes([...List.filled(1000, 7), ...inner, ...List.filled(300, 9)]);
      server = MediaServer();
    });
    tearDown(() async {
      await server.close();
      await dir.delete(recursive: true);
    });

    Future<(int, List<int>, HttpHeaders)> get(String url, {String? range, String method = 'GET'}) async {
      final c = HttpClient();
      try {
        final r = await c.openUrl(method, Uri.parse(url));
        if (range != null) r.headers.set(HttpHeaders.rangeHeader, range);
        final res = await r.close();
        final body = await res.fold<List<int>>([], (a, b) => a..addAll(b));
        return (res.statusCode, body, res.headers);
      } finally {
        c.close(force: true);
      }
    }

    test('the file inside the bundle, whole', () async {
      final url = await server.urlFor('media/clip.mp4', file.path, 1000, inner.length);
      expect(MediaServer.isUrl(url), isTrue);
      final (code, body, h) = await get(url);
      expect(code, 200);
      expect(body, inner);
      expect(h.value('accept-ranges'), 'bytes');
      expect(h.contentType?.mimeType, 'video/mp4');
    });

    test('a range of it, counted from where the file starts', () async {
      final url = await server.urlFor('clip.mp4', file.path, 1000, inner.length);
      final (code, body, h) = await get(url, range: 'bytes=100-199');
      expect(code, 206);
      expect(body, inner.sublist(100, 200));
      expect(h.value('content-range'), 'bytes 100-199/${inner.length}');
      final (_, tail, _) = await get(url, range: 'bytes=-10');
      expect(tail, inner.sublist(inner.length - 10)); // never into the bytes after it
    });

    test('a range past the end is refused, and HEAD says the size', () async {
      final url = await server.urlFor('clip.mp4', file.path, 1000, inner.length);
      expect((await get(url, range: 'bytes=${inner.length}-')).$1, 416);
      final (code, body, h) = await get(url, method: 'HEAD');
      expect(code, 200);
      expect(body, isEmpty);
      expect(h.contentLength, inner.length);
    });

    test('an address without the key, or for no file, finds nothing', () async {
      final url = await server.urlFor('clip.mp4', file.path, 1000, inner.length);
      final u = Uri.parse(url);
      expect((await get(u.replace(pathSegments: ['wrong', ...u.pathSegments.skip(1)]).toString())).$1, 404);
      expect((await get(u.replace(pathSegments: [u.pathSegments[0], '99', 'x.mp4']).toString())).$1, 404);
    });
  });

  test('free space is told on this machine, and a copy that cannot fit is refused', () async {
    final free = await freeBytes(Directory.systemTemp);
    if (free == null) return; // no df here
    expect(free, greaterThan(0));
    await expectLater(requireSpace(Directory.systemTemp, free + (1 << 30)), throwsA(isA<NotEnoughSpace>()));
    await requireSpace(Directory.systemTemp, 1024);
    expect(utf8.encode(const NotEnoughSpace(3 << 20, 1 << 20).toString()), isNotEmpty);
  });
}
