/// The virtual Coyote's own window: the app run a second time (ui/virtual_estim_window.dart), so it doesn't cover
/// the app's screens. It is told what the box is putting out over a loopback socket, a JSON line ten times a second.
/// It opens when the box is connected and closes when it is let go; closing it switches the box off.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'virtual_coyote.dart';

const virtualCoyoteArg = '--virtual-coyote';

/// What the window shows of the box.
class VirtualCoyoteSnapshot {
  final VirtualCoyoteChannel a, b;
  final bool streaming;
  final int battery;
  const VirtualCoyoteSnapshot(this.a, this.b, this.streaming, this.battery);

  static String encode(VirtualCoyote box) {
    Map<String, Object> of(VirtualCoyoteChannel c) => {
          'limit': c.limit,
          'strength': c.strength,
          'trace': [for (final p in c.trace) [p.strength, p.wire, p.width]],
        };
    return jsonEncode({'a': of(box.a), 'b': of(box.b), 'streaming': box.streaming, 'battery': box.battery});
  }

  static VirtualCoyoteSnapshot decode(String line) {
    final m = jsonDecode(line) as Map<String, dynamic>;
    VirtualCoyoteChannel of(Map<String, dynamic> c) => VirtualCoyoteChannel()
      ..limit = c['limit'] as int
      ..strength = c['strength'] as int
      ..trace.addAll([
        for (final p in (c['trace'] as List).cast<List<dynamic>>())
          (strength: p[0] as int, wire: p[1] as int, width: p[2] as int)
      ]);
    return VirtualCoyoteSnapshot(of(m['a'] as Map<String, dynamic>), of(m['b'] as Map<String, dynamic>),
        m['streaming'] as bool, m['battery'] as int);
  }
}

class VirtualCoyoteWindow {
  VirtualCoyoteWindow(this.box, {Future<void> Function(int port)? open}) : _open = open ?? _start {
    box.addListener(_follow);
  }

  static Future<void> _start(int port) async =>
      Process.start(Platform.resolvedExecutable, [virtualCoyoteArg, '$port'], mode: ProcessStartMode.detached);

  final VirtualCoyote box;
  final Future<void> Function(int port) _open;
  ServerSocket? _server;
  Socket? _window;
  Timer? _timer;
  bool _wanted = false;

  void _follow() {
    if (box.connected == _wanted) return;
    _wanted = box.connected;
    _wanted ? unawaited(_show()) : _close();
  }

  Future<void> _show() async {
    try {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      if (!_wanted || _server != null) {
        await server.close();
        return;
      }
      _server = server;
      server.listen((s) {
        if (_window != null || _server != server) {
          s.destroy();
          return;
        }
        _window = s;
        // It says nothing: the connection ending is the window closed
        s.listen((_) {}, onDone: () => _closed(s), onError: (_) => _closed(s));
        s.done.catchError((Object _) {});
        _send();
        _timer = Timer.periodic(const Duration(milliseconds: 100), (_) => _send());
      });
      await _open(server.port);
    } catch (e) {
      debugPrint('virtual Coyote: no window: $e');
    }
  }

  void _send() {
    box.advance();
    _window?.writeln(VirtualCoyoteSnapshot.encode(box));
  }

  void _closed(Socket s) {
    if (_window == s) box.switchOff();
  }

  void _close() {
    _timer?.cancel();
    _timer = null;
    final w = _window;
    _window = null;
    w?.destroy();
    _server?.close();
    _server = null;
  }
}
