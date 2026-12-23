/// Serves files that lie inside a recording (a video in a `.hivesight`, which is a zip with the files stored, not
/// compressed) to the preview's players, in place: a player asks `http://127.0.0.1:port/...` for a byte range and gets
/// that range of the recording's file, so a long video is never copied out to a temporary folder (a 4 GB one filled
/// the temporary folder, which may be memory, and crashed the app). The players that read it (the video player,
/// ffmpeg) know how to ask for ranges.
///
/// It listens on the loopback address only, and each address carries a random key made when it started, so nothing
/// else on the computer can ask it for a recording's files by guessing.
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';

class MediaServer {
  HttpServer? _server;
  final _key = _newKey();
  final _routes = <String, _Route>{};

  static String _newKey() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// The part of an address a [MediaServer] makes, to tell it from a path.
  static bool isUrl(String location) => location.startsWith('http://127.0.0.1:');

  /// An address for [size] bytes at [offset] in [path], called [name] (its ending says what kind of file it is).
  /// Starts the server the first time.
  Future<String> urlFor(String name, String path, int offset, int size) async {
    final s = _server ??= await _start();
    final id = '${_routes.length}';
    final file = name.split('/').last;
    _routes[id] = _Route(path, offset, size, mimeOf(file));
    return 'http://127.0.0.1:${s.port}/$_key/$id/${Uri.encodeComponent(file)}';
  }

  Future<HttpServer> _start() async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    s.idleTimeout = const Duration(seconds: 60);
    s.listen(_serve, onError: (_) {});
    return s;
  }

  Future<void> close() async {
    final s = _server;
    _server = null;
    _routes.clear();
    await s?.close(force: true);
  }

  static String mimeOf(String file) {
    final e = file.contains('.') ? file.split('.').last.toLowerCase() : '';
    return switch (e) {
      'mp4' || 'm4v' => 'video/mp4',
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'mkv' => 'video/x-matroska',
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      'ogg' || 'opus' => 'audio/ogg',
      'flac' => 'audio/flac',
      'm4a' || 'aac' => 'audio/mp4',
      _ => 'application/octet-stream',
    };
  }

  /// The bytes a `Range` header asks for, as (first, last) inside [size] bytes; null if it can't be met, and the
  /// whole file if there is none.
  static (int, int)? rangeOf(String? header, int size) {
    if (size <= 0) return null;
    if (header == null || !header.startsWith('bytes=')) return (0, size - 1);
    final first = header.substring(6).split(',').first.trim();
    final dash = first.indexOf('-');
    if (dash < 0) return null;
    final a = first.substring(0, dash).trim();
    final b = first.substring(dash + 1).trim();
    if (a.isEmpty) {
      // the last n bytes
      final n = int.tryParse(b);
      if (n == null || n <= 0) return null;
      return (n >= size ? 0 : size - n, size - 1);
    }
    final start = int.tryParse(a);
    if (start == null || start >= size) return null;
    final end = b.isEmpty ? size - 1 : int.tryParse(b);
    if (end == null || end < start) return null;
    return (start, end >= size ? size - 1 : end);
  }

  Future<void> _serve(HttpRequest req) async {
    final res = req.response;
    try {
      final parts = req.uri.pathSegments;
      final route = parts.length >= 3 && parts[0] == _key ? _routes[parts[1]] : null;
      if (route == null || (req.method != 'GET' && req.method != 'HEAD')) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final range = rangeOf(req.headers.value(HttpHeaders.rangeHeader), route.size);
      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      res.headers.contentType = ContentType.parse(route.mime);
      if (range == null) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */${route.size}');
        await res.close();
        return;
      }
      final (first, last) = range;
      final partial = req.headers.value(HttpHeaders.rangeHeader) != null;
      res.statusCode = partial ? HttpStatus.partialContent : HttpStatus.ok;
      if (partial) res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $first-$last/${route.size}');
      res.contentLength = last - first + 1;
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }
      res.bufferOutput = false;
      // Read as the player takes it (the stream waits when the connection is full), and stop if it goes away
      await res.addStream(_read(route.path, route.offset + first, last - first + 1));
      await res.close();
    } catch (_) {
      // the player went away in the middle of it
      try {
        await res.close();
      } catch (_) {}
    }
  }

  static Stream<List<int>> _read(String path, int from, int length) async* {
    final f = await File(path).open();
    try {
      await f.setPosition(from);
      for (var left = length; left > 0;) {
        final b = await f.read(left < _chunk ? left : _chunk);
        if (b.isEmpty) break;
        left -= b.length;
        yield b;
      }
    } finally {
      await f.close();
    }
  }

  static const _chunk = 2 * 1024 * 1024;
}

class _Route {
  final String path;
  final int offset;
  final int size;
  final String mime;
  const _Route(this.path, this.offset, this.size, this.mime);
}

/// A copy that wouldn't fit.
class NotEnoughSpace implements Exception {
  final int need;
  final int free;
  const NotEnoughSpace(this.need, this.free);
  @override
  String toString() => 'Not enough free space to copy ${need ~/ (1 << 20)} MB (${free ~/ (1 << 20)} MB free)';
}

/// Free bytes on the volume holding [dir], or null where that can't be told (no `df`).
Future<int?> freeBytes(Directory dir) async {
  if (Platform.isWindows) return _windowsFreeBytes(dir.path);
  try {
    final r = await Process.run('df', ['-Pk', dir.path]);
    if (r.exitCode != 0) return null;
    final lines = (r.stdout as String).trim().split('\n');
    if (lines.length < 2) return null;
    final kb = int.tryParse(lines.last.trim().split(RegExp(r'\s+'))[3]);
    return kb == null ? null : kb * 1024;
  } catch (_) {
    return null;
  }
}

/// Free bytes for the user on the volume holding [path], from Windows' GetDiskFreeSpaceExW (null if it fails).
int? _windowsFreeBytes(String path) {
  final k32 = DynamicLibrary.open('kernel32.dll');
  final fn = k32.lookupFunction<
      Int32 Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
      int Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)>('GetDiskFreeSpaceExW');
  final p = path.toNativeUtf16();
  final free = calloc<Uint64>();
  try {
    return fn(p, free, nullptr, nullptr) == 0 ? null : free.value;
  } catch (_) {
    return null;
  } finally {
    calloc.free(p);
    calloc.free(free);
  }
}

/// Throws [NotEnoughSpace] if [need] bytes (and a margin: the folder may be memory) won't fit in [dir]'s volume.
Future<void> requireSpace(Directory dir, int need, {int margin = 512 << 20}) async {
  final free = await freeBytes(dir);
  if (free != null && free < need + margin) throw NotEnoughSpace(need, free);
}
