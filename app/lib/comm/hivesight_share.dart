/// Sharing a recording by a QR code. A code holds the link to a .hivesight file: one hosted anywhere
/// (https), or one this phone is serving over the Wi-Fi for the moment ([RecordingShare]). The
/// Vessel that scans it reads the start and end of the file over the link (a zip keeps its list of
/// files at the end) to show what it is, then downloads it if the person says so. Whatever the
/// link, the recording is checked as any import is: the signature and every hash.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'hivesight_recording.dart';

/// A link a code can carry, as far as the app goes by it.
class RecordingLink {
  final Uri url;
  const RecordingLink(this.url);

  /// https anywhere; plain http only to an address on the local network (what [RecordingShare] serves).
  static RecordingLink? parse(String text) {
    final t = text.trim();
    if (t.isEmpty || t.length > 2000 || t.contains(RegExp(r'\s'))) return null;
    final u = Uri.tryParse(t);
    if (u == null || !u.hasAuthority || u.host.isEmpty || u.userInfo.isNotEmpty) return null;
    if (u.scheme == 'https') return RecordingLink(u);
    if (u.scheme == 'http' && isLocalAddress(u.host)) return RecordingLink(u);
    return null;
  }

  /// Why a link isn't one, in words for the person.
  static String problem(String text) {
    final u = Uri.tryParse(text.trim());
    if (u != null && u.scheme == 'http') return 'A plain http link only works on your own network. Use an https link.';
    return "That isn't a link to a recording";
  }

  /// The file's name, for saying where it's from.
  String get name => url.pathSegments.isEmpty ? url.host : url.pathSegments.last;
}

/// Whether [host] is a private IPv4 address (10.x, 172.16-31.x, 192.168.x), or this computer.
bool isLocalAddress(String host) {
  final p = host.split('.');
  if (p.length != 4) return false;
  final n = [for (final x in p) int.tryParse(x)];
  if (n.any((x) => x == null || x < 0 || x > 255)) return false;
  final a = n[0]!, b = n[1]!;
  return a == 10 || a == 127 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
}

/// Reads a recording over a link, a piece at a time (HTTP range requests).
class HttpBytes implements ByteSource {
  final Uri url;
  final HttpClient _client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  int? _length;
  HttpBytes(this.url);

  Future<HttpClientResponse> _get(String range) async {
    try {
      final req = await _client.getUrl(url);
      req.headers.set(HttpHeaders.rangeHeader, range);
      return await req.close().timeout(const Duration(seconds: 30));
    } on SocketException {
      throw const RecordingException("Can't reach that link", unreachable: true);
    } on HandshakeException {
      throw const RecordingException("That link's security certificate isn't good");
    } on TimeoutException {
      throw const RecordingException("That link didn't answer", unreachable: true);
    } on HttpException {
      throw const RecordingException("That link can't be read");
    }
  }

  @override
  Future<int> length() async {
    if (_length != null) return _length!;
    final r = await _get('bytes=0-0');
    await r.drain<void>();
    if (r.statusCode == 404 || r.statusCode == 410) throw const RecordingException('Nothing is at that link now');
    if (r.statusCode != 206) {
      throw const RecordingException(
        "That link can't send part of a file, so it can't be looked at before downloading",
      );
    }
    final total = RegExp(r'/(\d+)$').firstMatch(r.headers.value(HttpHeaders.contentRangeHeader) ?? '')?.group(1);
    if (total == null) throw const RecordingException("That link doesn't say how big the file is");
    return _length = int.parse(total);
  }

  @override
  Future<Uint8List> read(int position, int count) async {
    if (count <= 0) return Uint8List(0);
    final r = await _get('bytes=$position-${position + count - 1}');
    if (r.statusCode != 206) {
      await r.drain<void>();
      throw const RecordingException("That link can't send part of a file");
    }
    final out = BytesBuilder(copy: false);
    await for (final c in r.timeout(const Duration(seconds: 30))) {
      out.add(c);
      if (out.length > count) throw const RecordingException('That link sent more than was asked');
    }
    if (out.length != count) throw const RecordingException('That link sent less than was asked');
    return out.toBytes();
  }

  @override
  Future<void> close() async => _client.close(force: true);
}

/// What the link's file is, checked as far as the manifest (its signature, the timeline's hash),
/// without downloading the rest.
Future<Recording> previewRecording(RecordingLink link) async {
  final src = HttpBytes(link.url);
  try {
    return await Recording.fromSource(src, link.url.toString(), lookUpAll: false);
  } finally {
    await src.close();
  }
}

/// A download in progress: [cancel] ends it.
class Download {
  final RecordingLink link;
  final HttpClient _client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  bool _cancelled = false;
  int received = 0;
  int total = 0;

  /// All of it has come, and every file in it is being checked (this can take a while for a big one).
  bool checking = false;

  /// While checking: how many bytes of the files have been, and how many there are.
  int checked = 0, checkTotal = 0;
  final Stopwatch _clock = Stopwatch();
  // (milliseconds, bytes received) as it went, the last few seconds of it
  final List<(int, int)> _samples = [];

  /// How fast it's coming, in bytes a second, over the last few seconds; 0 until it can tell.
  double get bytesPerSecond {
    if (_samples.length < 2) return 0;
    final (t0, b0) = _samples.first;
    final (t1, b1) = _samples.last;
    return t1 <= t0 ? 0 : (b1 - b0) * 1000 / (t1 - t0);
  }

  /// How long the rest should take at the speed it's coming; null if it can't tell.
  Duration? get timeLeft {
    final speed = bytesPerSecond;
    if (total <= 0 || speed < 1) return null;
    return Duration(seconds: ((total - received) / speed).ceil());
  }

  Download(this.link);

  void cancel() {
    _cancelled = true;
    _client.close(force: true);
  }

  /// Fetches the file, calling [progress] now and then, and keeps it as a recording (checked in full).
  Future<Recording> run(void Function() progress) async {
    final part = File('${(await Recording.folder()).path}/download-${Random().nextInt(1 << 30)}.part');
    try {
      final req = await _client.getUrl(link.url);
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw RecordingException(
          res.statusCode == 404 ? 'Nothing is at that link now' : "That link can't be downloaded (${res.statusCode})",
        );
      }
      total = res.contentLength < 0 ? 0 : res.contentLength;
      final sink = part.openWrite();
      try {
        // addStream holds the network back when the disk is behind, so nothing piles up in memory
        final clock = _clock..start();
        var lastTold = -1000;
        await sink.addStream(
          res.map((c) {
            received += c.length;
            // told a few times a second, not for every piece
            if (clock.elapsedMilliseconds - lastTold >= 200) {
              lastTold = clock.elapsedMilliseconds;
              _samples.add((lastTold, received));
              while (_samples.length > 2 && lastTold - _samples.first.$1 > 4000) {
                _samples.removeAt(0);
              }
              progress();
            }
            return c;
          }),
        );
      } finally {
        // After a cancel the stream has failed and the sink is left half-bound: closing it can throw too
        try {
          await sink.close();
        } catch (_) {}
      }
      if (_cancelled) throw const RecordingException('Cancelled');
      if (total != 0 && received != total) throw const RecordingException('The download was cut short');
      checking = true;
      progress();
      var lastChecked = -1000;
      return await Recording.importDownloaded(
        part.path,
        onProgress: (done, all) {
          checked = done;
          checkTotal = all;
          if (_clock.elapsedMilliseconds - lastChecked >= 200 || done >= all) {
            lastChecked = _clock.elapsedMilliseconds;
            progress();
          }
        },
      );
    } on SocketException {
      throw RecordingException(_cancelled ? 'Cancelled' : "The download couldn't be finished", unreachable: true);
    } on HttpException {
      throw RecordingException(_cancelled ? 'Cancelled' : "The download couldn't be finished");
    } on HandshakeException {
      throw const RecordingException("That link's security certificate isn't good");
    } on TimeoutException {
      throw const RecordingException("That link didn't answer", unreachable: true);
    } on RecordingException {
      rethrow;
    } catch (e) {
      // Whatever else went wrong (a cancel can surface as any of several errors), the dialog must end
      throw RecordingException(_cancelled ? 'Cancelled' : "The download couldn't be finished");
    } finally {
      _client.close(force: true);
      if (part.existsSync()) part.deleteSync();
    }
  }
}

/// Serves one recording over the local network, at a link nobody could guess, while the code is
/// showing. Range requests are answered (that's how the other phone looks before it downloads).
class RecordingShare {
  final Recording recording;
  final HttpServer _server;
  final String _token;

  /// Bytes sent so far.
  int sent = 0;

  /// Called when [sent] changes.
  void Function()? onSent;

  RecordingShare._(this.recording, this._server, this._token);

  static Future<RecordingShare> start(Recording r) async {
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    final rnd = Random.secure();
    final token = [for (var i = 0; i < 16; i++) rnd.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
    final s = RecordingShare._(r, server, token);
    server.listen(s._handle, onError: (_) {});
    return s;
  }

  int get port => _server.port;

  String get _path => '/r/$_token/share.hivesight';

  /// The link on [host].
  String link(String host) => 'http://$host:$port$_path';

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      if (req.uri.path != _path || (req.method != 'GET' && req.method != 'HEAD')) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      final file = File(recording.path);
      final size = await file.length();
      res.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..contentType = ContentType('application', 'octet-stream');
      var from = 0, to = size - 1;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range.trim());
        if (m == null || (m[1]!.isEmpty && m[2]!.isEmpty)) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          return;
        }
        if (m[1]!.isEmpty) {
          from = max(0, size - int.parse(m[2]!)); // the last n bytes
        } else {
          from = int.parse(m[1]!);
          if (m[2]!.isNotEmpty) to = min(size - 1, int.parse(m[2]!));
        }
        if (from >= size || from > to) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
          return;
        }
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$to/$size');
      }
      res.contentLength = to - from + 1;
      if (req.method == 'HEAD') return;
      // addStream waits for the network as it goes: no flush of every chunk, and the file is never piled up in memory
      await res.addStream(
        file.openRead(from, to + 1).map((c) {
          sent += c.length;
          onSent?.call();
          return c;
        }),
      );
    } catch (_) {
      // the other phone went away
    } finally {
      await res.close().catchError((_) {});
    }
  }
}
