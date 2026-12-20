/// RTP out, for the Dart sender: L16 stereo audio (RFC 3551, 48 kHz, big-endian), as the Linux sender's
/// rtpL16pay makes it, to each Vessel's phone over UDP.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Where one stream goes: every Vessel's address and port for it, from one socket.
///
/// A picture is dozens of packets at once, more than the system's send buffer holds: `send` then returns 0 and the
/// packet would be lost, so what can't go yet waits in a queue until the socket says it can take more.
class UdpFan {
  RawDatagramSocket? _socket;
  final Set<({InternetAddress host, int port})> _to = {};
  final Queue<({Uint8List packet, InternetAddress host, int port})> _queue = Queue();

  /// Sent, how many times the socket was full, and dropped because the queue got too long (the network can't keep up).
  int sent = 0, deferred = 0, dropped = 0;

  /// Longer than this (about two seconds of video) and the oldest packets go.
  static const maxQueue = 3000;

  /// Bytes a second the packets may go at, or 0 for as fast as the socket takes them. A picture is dozens of packets at
  /// once: paced, they leave a few at a time over a few milliseconds, which a Wi-Fi link takes better than a burst.
  int paceBytesPerSecond = 0;
  double _credit = 0;
  final Stopwatch _clock = Stopwatch()..start();
  int _lastUs = 0;
  Timer? _timer;

  Future<void> open() async {
    if (_socket != null) return;
    final s = _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      // SO_SNDBUF: 4 MB (the option's number differs by system)
      final opt = Platform.isLinux || Platform.isAndroid ? 7 : 0x1001;
      s.setRawOption(RawSocketOption.fromInt(RawSocketOption.levelSocket, opt, 4 * 1024 * 1024));
    } catch (_) {}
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
    _timer?.cancel();
    _timer = null;
    final s = _socket;
    if (s == null) return;
    final now = _clock.elapsedMicroseconds;
    final pace = paceBytesPerSecond;
    if (pace > 0) {
      // Credit builds up at the pace, to at most 15 ms of it (a burst of that size is let through)
      _credit = math.min(pace * 0.015, _credit + pace * (now - _lastUs) / 1e6);
    }
    _lastUs = now;
    while (_queue.isNotEmpty) {
      if (pace > 0 && _credit <= 0) break;
      final q = _queue.first;
      if (s.send(q.packet, q.host, q.port) == 0) {
        deferred++;
        break;
      }
      _queue.removeFirst();
      _credit -= q.packet.length;
      sent++;
    }
    // What's left goes on in a moment (a timer, not the socket's write event, which comes again at once and spins)
    if (_queue.isNotEmpty) _timer = Timer(const Duration(milliseconds: 2), _pump);
  }

  /// Every destination, with ports.
  Iterable<({InternetAddress host, int port})> get destinations => _to;

  void close() {
    _timer?.cancel();
    _timer = null;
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
