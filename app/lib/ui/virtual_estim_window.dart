import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../toys/virtual_coyote.dart';
import '../toys/virtual_coyote_window.dart';
import 'theme.dart';

/// The app run as the virtual Coyote's window (`--virtual-coyote PORT`): it only draws what the app that started it
/// says (toys/virtual_coyote_window.dart). Closing it, or *Switch it off*, ends the connection, which the app takes
/// as the box being switched off; the app ending it closes the window.
Future<void> runVirtualCoyoteWindow(int port) async {
  WidgetsFlutterBinding.ensureInitialized();
  final Socket socket;
  try {
    socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  } on SocketException {
    exit(1);
  }
  final shown = ValueNotifier<VirtualCoyoteSnapshot?>(null);
  socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen(
        (line) => shown.value = VirtualCoyoteSnapshot.decode(line),
        onDone: () => exit(0),
        onError: (_) => exit(0),
      );
  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'DroneLab: Virtual Coyote',
    theme: Kc.theme(),
    home: VirtualCoyoteView(state: shown, onSwitchOff: () => exit(0)),
  ));
}

class VirtualCoyoteView extends StatelessWidget {
  final ValueNotifier<VirtualCoyoteSnapshot?> state;
  final VoidCallback onSwitchOff;
  const VirtualCoyoteView({super.key, required this.state, required this.onSwitchOff});

  Widget _channel(String name, VirtualCoyoteChannel c, bool streaming) {
    final now = streaming && c.trace.isNotEmpty ? c.trace.last : null;
    final on = now != null && now.strength > 0 && now.width > 0;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('$name   strength ${c.strength} of ${c.limit}'),
          Text(on ? '${virtualCoyoteHz(now.wire).round()} Hz · width ${now.width} %' : 'No pulses',
              style: const TextStyle(color: Kc.muted, fontSize: 13)),
          const SizedBox(height: 4),
          Expanded(child: CustomPaint(painter: _TracePainter(c.trace, c.limit))),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: ValueListenableBuilder(
            valueListenable: state,
            builder: (context, s, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: Text('VIRTUAL COYOTE', style: Kc.term(16, color: Kc.green))),
                if (s != null) Text('Battery ${s.battery}%', style: const TextStyle(color: Kc.muted, fontSize: 13)),
              ]),
              const SizedBox(height: 8),
              if (s != null) ...[_channel('A', s.a, s.streaming), _channel('B', s.b, s.streaming)] else const Spacer(),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: onSwitchOff, child: const Text('Switch it off')),
              ),
            ]),
          ),
        ),
      );
}

/// The last 5 seconds: each step's strength (as a share of the soft limit) times its pulse width.
class _TracePainter extends CustomPainter {
  final List<VirtualPulse> trace;
  final int limit;
  const _TracePainter(this.trace, this.limit);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Kc.panel);
    if (limit <= 0) return;
    final bar = Paint()..color = Kc.pink;
    final step = size.width / VirtualCoyote.history;
    final start = VirtualCoyote.history - trace.length;
    for (var i = 0; i < trace.length; i++) {
      final p = trace[i];
      final h = size.height * (p.strength / limit).clamp(0.0, 1.0) * p.width / 100;
      if (h > 0) canvas.drawRect(Rect.fromLTWH((start + i) * step, size.height - h, step, h), bar);
    }
  }

  @override
  bool shouldRepaint(_TracePainter old) => old.trace != trace || old.limit != limit;
}
