/// RTP out, for the Dart sender: L16 stereo audio (RFC 3551, 48 kHz, big-endian), as the Linux sender's
/// rtpL16pay makes it, to each Vessel's phone over UDP.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Where one stream goes: every Vessel's address and port for it, from one socket.
class UdpFan {
  RawDatagramSocket? _socket;
  final Set<({InternetAddress host, int port})> _to = {};

  Future<void> open() async => _socket ??= await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);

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
    final s = _socket;
    if (s == null) return;
    for (final d in _to) {
      s.send(packet, d.host, d.port);
    }
  }

  /// Every destination, with ports.
  Iterable<({InternetAddress host, int port})> get destinations => _to;

  void close() {
    _socket?.close();
    _socket = null;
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
