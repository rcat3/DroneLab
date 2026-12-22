/// RTP out, for the Dart sender: L16 stereo audio (RFC 3551, 48 kHz, big-endian), as the Linux sender's
/// rtpL16pay makes it, to each Vessel's phone over UDP.
library;

import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'native_frames.dart';

/// Where one stream goes: every Vessel's address and port for it, from one socket.
///
/// A picture is dozens of packets at once, more than the system's send buffer holds: `send` then returns 0 and the
/// packet would be lost, so what can't go yet waits in a queue until the socket says it can take more.
class UdpFan {
  RawDatagramSocket? _socket;
  // Where the library is there, a thread of its own makes the sends (see NativeUdp)
  NativeUdp? _native;
  bool _open = false;
  final Set<({InternetAddress host, int port})> _to = {};
  final Queue<({Uint8List packet, InternetAddress host, int port})> _queue = Queue();

  /// Sent, how many times the socket was full, and dropped because the queue got too long (the network can't keep up).
  int sent = 0, deferred = 0, dropped = 0;

  /// What the system gave as the send buffer, in bytes (0: couldn't be read), and '' or why it couldn't be set.
  int sendBuffer = 0;
  String bufferProblem = '';

  /// Longer than this (about two seconds of video) and the oldest packets go.
  static const maxQueue = 3000;

  Future<void> open() async {
    if (_socket != null || _open) return;
    _native = NativeFrames.instance?.openUdp(4 * 1024 * 1024);
    if (_native != null) {
      _open = true;
      sendBuffer = _native!.sendBuffer;
      return;
    }
    final s = _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      // SO_SNDBUF: 4 MB (the option's number differs by system)
      final opt = Platform.isLinux || Platform.isAndroid ? 7 : 0x1001;
      s.setRawOption(RawSocketOption.fromInt(RawSocketOption.levelSocket, opt, 4 * 1024 * 1024));
    } catch (e) {
      bufferProblem = ' (not set: $e)';
    }
    try {
      final opt = Platform.isLinux || Platform.isAndroid ? 7 : 0x1001;
      final got = RawSocketOption(RawSocketOption.levelSocket, opt, Uint8List(4));
      final v = s.getRawOption(got);
      sendBuffer = ByteData.sublistView(v).getInt32(0, Endian.host);
    } catch (_) {}
    s.listen((e) {
      if (e == RawSocketEvent.write) _pump();
    });
  }

  void add(String host, int port) {
    final a = InternetAddress.tryParse(host);
    if (a != null) _to.add((host: a, port: port));
  }

  void remove(String host, int port) {
    final a = InternetAddress.tryParse(host);
    if (a != null) _to.remove((host: a, port: port));
  }

  void clear() => _to.clear();

  /// [packet] to every destination.
  void send(Uint8List packet) {
    final n = _native;
    if (n != null) {
      for (final d in _to) {
        if (n.send(d.host, d.port, packet)) {
          sent++;
        } else {
          dropped++;
        }
      }
      return;
    }
    if (_socket == null) return;
    for (final d in _to) {
      _queue.add((packet: packet, host: d.host, port: d.port));
    }
    while (_queue.length > maxQueue) {
      _queue.removeFirst();
      dropped++;
    }
    _pump();
  }

  void _pump() {
    final s = _socket;
    if (s == null) return;
    while (_queue.isNotEmpty) {
      final q = _queue.first;
      if (s.send(q.packet, q.host, q.port) == 0) {
        deferred++;
        s.writeEventsEnabled = true; // told when there's room again
        return;
      }
      _queue.removeFirst();
      sent++;
    }
  }

  /// What the sending thread has done (' waiting 3, refused 0'), or '' without it.
  String get threadStats {
    final c = _native?.counts;
    return c == null ? '' : ', ${c.sent} sent by the thread, ${c.waiting} waiting, ${c.failed} refused by the system';
  }

  /// Every destination, with ports.
  Iterable<({InternetAddress host, int port})> get destinations => _to;

  void close() {
    _native?.close();
    _native = null;
    _open = false;
    _socket?.close();
    _socket = null;
    _queue.clear();
    _to.clear();
  }
}

/// One RTP stream of 48 kHz stereo 16-bit audio: its own random SSRC, sequence and timestamp.
class RtpL16Stream {
  final int payloadType;
  final int _ssrc;
  int _seq;
  int _ts;
  static final _rng = math.Random.secure();

  RtpL16Stream(this.payloadType)
    : _ssrc = _rng.nextInt(1 << 32),
      _seq = _rng.nextInt(1 << 16),
      _ts = _rng.nextInt(1 << 32);

  /// The packet for [frames] stereo frames ([samples]: left, right, left, ... as 16-bit values), and the
  /// timestamp goes on by their number.
  Uint8List packet(Int16List samples, {bool marker = false}) {
    final frames = samples.length ~/ 2;
    final out = Uint8List(12 + samples.length * 2);
    final b = ByteData.sublistView(out);
    b.setUint8(0, 0x80);
    b.setUint8(1, (marker ? 0x80 : 0) | payloadType);
    b.setUint16(2, _seq);
    b.setUint32(4, _ts);
    b.setUint32(8, _ssrc);
    for (var i = 0; i < samples.length; i++) {
      b.setInt16(12 + i * 2, samples[i]);
    }
    _seq = (_seq + 1) & 0xFFFF;
    _ts = (_ts + frames) & 0xFFFFFFFF;
    return out;
  }
}
