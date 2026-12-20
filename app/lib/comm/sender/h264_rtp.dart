/// H.264 from an encoder (Annex B: NAL units after 00 00 01 start codes) to RTP (RFC 6184, packetization mode 1)
/// as the phone's receiver wants it, the way the Python sender's `h264parse ! rtph264pay pt=96 mtu=1200` makes it:
/// a NAL that fits goes in one packet, a bigger one in FU-A pieces, the marker bit on the last packet of a picture,
/// the clock 90 kHz.
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

/// Splits an Annex B byte stream into pictures (access units), each a list of NAL units without start codes.
///
/// A NAL unit is whole when the next start code arrives. The last one of a burst would wait for the next
/// picture, a frame of delay, so a burst that goes quiet for [idle] counts as whole too: an encoder writes a
/// picture in one go.
class AnnexBPictures {
  AnnexBPictures(this.onPicture, {this.idle = const Duration(milliseconds: 4)});

  final void Function(List<Uint8List> nals) onPicture;
  final Duration idle;

  final BytesBuilder _buf = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);
  final List<Uint8List> _picture = [];
  bool _pictureHasSlice = false;
  Timer? _timer;

  void add(List<int> chunk) {
    _timer?.cancel();
    final data = _pending.isEmpty ? Uint8List.fromList(chunk) : (_buf..add(_pending)..add(chunk)).takeBytes();
    _buf.clear();
    // Start codes: 00 00 01 (a 4-byte 00 00 00 01 has its extra zero left on the previous NAL, trimmed below)
    final starts = <int>[];
    for (var i = 0; i + 2 < data.length; i++) {
      if (data[i + 2] > 1) {
        i += 2;
      } else if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1) {
        starts.add(i);
        i += 2;
      }
    }
    if (starts.isEmpty) {
      _pending = data.length > (1 << 24) ? Uint8List(0) : data; // garbage with no start code: don't grow for ever
      return;
    }
    for (var k = 0; k + 1 < starts.length; k++) {
      _nal(_trimmed(data, starts[k] + 3, starts[k + 1]));
    }
    _pending = Uint8List.sublistView(data, starts.last);
    _pending = Uint8List.fromList(_pending);
    _timer = Timer(idle, _flushQuiet);
  }

  /// The tail of the last burst, if it's a whole NAL unit, goes on, and the picture it ends is done.
  void _flushQuiet() {
    if (_pending.length > 3) {
      _nal(_trimmed(_pending, 3, _pending.length));
      _pending = Uint8List(0);
    }
    // The parameter sets are written before the first picture's slices: that gap is not the end of anything
    if (_pictureHasSlice) _endPicture();
  }

  Uint8List _trimmed(Uint8List d, int from, int to) {
    while (to > from && d[to - 1] == 0) {
      to--; // zero bytes that belong to the next start code (or padding)
    }
    return Uint8List.fromList(Uint8List.sublistView(d, from, to));
  }

  void _nal(Uint8List nal) {
    if (nal.isEmpty) return;
    final type = nal[0] & 0x1F;
    final vcl = type >= 1 && type <= 5;
    // A new picture starts with an access unit delimiter, a parameter set or SEI after slices, or a slice
    // that starts at the first macroblock
    final starts = type == 9 || type == 7 || type == 8 || type == 6 || (vcl && nal.length > 1 && (nal[1] & 0x80) != 0);
    if (_pictureHasSlice && starts) _endPicture();
    _picture.add(nal);
    if (vcl) _pictureHasSlice = true;
  }

  void _endPicture() {
    if (_picture.isEmpty) return;
    final p = List<Uint8List>.of(_picture);
    _picture.clear();
    _pictureHasSlice = false;
    onPicture(p);
  }

  void close() {
    _timer?.cancel();
    _pending = Uint8List(0);
    _picture.clear();
  }
}

/// A picture's NAL units as RTP packets.
class H264Packetizer {
  H264Packetizer({this.payloadType = 96, this.mtu = 1200}) {
    final r = Random.secure();
    _seq = r.nextInt(1 << 16);
    _ssrc = r.nextInt(1 << 32);
  }

  final int payloadType, mtu;
  late int _seq, _ssrc;

  /// The packets of one picture at [timestamp] (a 90 kHz clock).
  List<Uint8List> packetize(List<Uint8List> nals, int timestamp) {
    final out = <Uint8List>[];
    // Parameter sets and delimiters only when they come with a picture's slices; access unit delimiters are noise
    final useful = [for (final n in nals) if (n.isNotEmpty && (n[0] & 0x1F) != 9) n];
    for (var i = 0; i < useful.length; i++) {
      final last = i == useful.length - 1;
      final nal = useful[i];
      final room = mtu - 12;
      if (nal.length <= room) {
        out.add(_packet(nal, timestamp, last));
      } else {
        final indicator = (nal[0] & 0xE0) | 28;
        final type = nal[0] & 0x1F;
        var at = 1;
        final fuRoom = room - 2;
        while (at < nal.length) {
          final n = min(fuRoom, nal.length - at);
          final start = at == 1, end = at + n >= nal.length;
          final b = BytesBuilder(copy: false)
            ..addByte(indicator)
            ..addByte((start ? 0x80 : 0) | (end ? 0x40 : 0) | type)
            ..add(Uint8List.sublistView(nal, at, at + n));
          out.add(_packet(b.takeBytes(), timestamp, last && end));
          at += n;
        }
      }
    }
    return out;
  }

  Uint8List _packet(Uint8List payload, int ts, bool marker) {
    final p = Uint8List(12 + payload.length);
    final d = ByteData.sublistView(p);
    p[0] = 0x80;
    p[1] = (marker ? 0x80 : 0) | payloadType;
    d.setUint16(2, _seq);
    d.setUint32(4, ts & 0xFFFFFFFF);
    d.setUint32(8, _ssrc);
    p.setRange(12, p.length, payload);
    _seq = (_seq + 1) & 0xFFFF;
    return p;
  }
}

/// RTP packets back to the NAL units they carried, for tests and the preview.
class H264Depacketizer {
  final List<Uint8List> _fu = [];
  final List<Uint8List> picture = [];

  /// Add a packet; returns the picture's NAL units when its last packet (the marker) comes, else null.
  List<Uint8List>? add(Uint8List packet) {
    if (packet.length < 13) return null;
    final marker = (packet[1] & 0x80) != 0;
    final payload = Uint8List.sublistView(packet, 12);
    final type = payload[0] & 0x1F;
    if (type == 28) {
      final start = (payload[1] & 0x80) != 0, end = (payload[1] & 0x40) != 0;
      if (start) {
        _fu.clear();
        _fu.add(Uint8List.fromList([(payload[0] & 0xE0) | (payload[1] & 0x1F)]));
      }
      _fu.add(Uint8List.sublistView(payload, 2));
      if (end) {
        final b = BytesBuilder();
        for (final p in _fu) {
          b.add(p);
        }
        picture.add(b.takeBytes());
        _fu.clear();
      }
    } else {
      picture.add(Uint8List.fromList(payload));
    }
    if (marker) {
      final p = List<Uint8List>.of(picture);
      picture.clear();
      return p;
    }
    return null;
  }
}
