/// A panel with the camera's own settings: power line frequency (the cure for
/// flicker under mains lights), exposure, brightness, saturation and the rest
/// the camera offers. They're the camera's, so they apply at once, live.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../comm/hivesight_guide.dart';

Future<void> showCameraSettings(BuildContext context, HiveSightGuide g) =>
    showDialog<void>(context: context, builder: (_) => _CameraSettings(g));

/// Where the ones people reach for come first; the rest keep the camera's order.
const _first = ['Power Line Frequency', 'Auto Exposure', 'Exposure Time, Absolute', 'Brightness', 'Contrast', 'Saturation'];

class _CameraSettings extends StatefulWidget {
  final HiveSightGuide g;
  const _CameraSettings(this.g);

  @override
  State<_CameraSettings> createState() => _CameraSettingsState();
}

class _CameraSettingsState extends State<_CameraSettings> {
  late final String _path = widget.g.options.camera;
  List<CameraControl>? _controls;
  bool _loading = true;
  Timer? _send;
  final Map<int, int> _pending = {}; // slider values waiting to be sent
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    _send?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    final c = await widget.g.cameraControls(_path);
    if (!mounted) return;
    setState(() {
      _controls = c;
      _loading = false;
    });
  }

  void _show(List<CameraControl>? c) {
    if (c != null && mounted) setState(() => _controls = c);
  }

  /// Sliders send while held, a few times a second; the rest at once.
  void _set(CameraControl c, int v, {bool now = true}) {
    setState(() {
      _controls = [
        for (final x in _controls!)
          if (x.id == c.id)
            CameraControl(x.id, x.name, x.type, x.min, x.max, x.step, x.defaultValue, v, x.menu, x.readOnly, x.inactive)
          else
            x,
      ];
    });
    _pending[c.id] = v;
    if (now) {
      _flush();
    } else {
      _send ??= Timer(const Duration(milliseconds: 150), _flush);
    }
  }

  Future<void> _flush() async {
    _send?.cancel();
    _send = null;
    if (_busy) {
      _send = Timer(const Duration(milliseconds: 100), _flush);
      return;
    }
    if (_pending.isEmpty) return;
    _busy = true;
    final id = _pending.keys.first, v = _pending.remove(id)!;
    final c = await widget.g.setCameraControl(_path, id, v);
    _busy = false;
    // Read-backs come with every change, but a slider still moving shouldn't jump back
    if (_pending.isEmpty) {
      _show(c);
    } else {
      _flush();
    }
  }

  int _rank(CameraControl c) {
    final i = _first.indexOf(c.name);
    return i < 0 ? _first.length : i;
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.g.cameras.where((c) => c.path == _path).firstOrNull?.name ?? _path;
    final list = [...?_controls]..sort((a, b) => _rank(a).compareTo(_rank(b)));
    return AlertDialog(
      title: Text('Camera settings\n$name', style: Theme.of(context).textTheme.titleMedium),
      content: SizedBox(
        width: 460,
        child: _loading
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : _controls == null || _controls!.isEmpty
            ? const Text("This camera's settings can't be read.")
            : SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [for (final c in list) _row(c)]),
              ),
      ),
      actions: [
        if (_controls != null)
          TextButton(
            onPressed: () async {
              for (final c in _controls!) {
                if (!c.readOnly && c.type != 'button' && c.value != c.defaultValue) {
                  _show(await widget.g.setCameraControl(_path, c.id, c.defaultValue));
                }
              }
              // Defaults in the camera's order can leave a control the auto mode took over; read once more
              final c = await widget.g.cameraControls(_path);
              _show(c);
            },
            child: const Text('Reset to defaults'),
          ),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }

  Widget _row(CameraControl c) {
    final off = c.readOnly || c.inactive;
    final Widget w = switch (c.type) {
      'bool' => Align(
        alignment: Alignment.centerRight,
        child: Switch(value: c.value != 0, onChanged: off ? null : (v) => _set(c, v ? 1 : 0)),
      ),
      'menu' => DropdownButton<int>(
        isExpanded: true,
        value: c.menu.any((m) => m.value == c.value) ? c.value : null,
        items: [for (final m in c.menu) DropdownMenuItem(value: m.value, child: Text(m.label))],
        onChanged: off ? null : (v) => v == null ? null : _set(c, v),
      ),
      'button' => Align(
        alignment: Alignment.centerRight,
        child: OutlinedButton(onPressed: off ? null : () => _set(c, 1), child: const Text('Do')),
      ),
      _ => Row(
        children: [
          Expanded(
            child: Slider(
              value: c.value.clamp(c.min, c.max).toDouble(),
              min: c.min.toDouble(),
              max: c.max.toDouble(),
              divisions: c.max > c.min && (c.max - c.min) ~/ c.step <= 1000 ? (c.max - c.min) ~/ c.step : null,
              onChanged: off ? null : (v) => _set(c, v.round(), now: false),
              onChangeEnd: off ? null : (v) => _set(c, v.round()),
            ),
          ),
          SizedBox(width: 44, child: Text('${c.value}', textAlign: TextAlign.end)),
        ],
      ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 150,
            child: Text(
              c.name,
              style: TextStyle(color: off ? Theme.of(context).disabledColor : null),
            ),
          ),
          Expanded(child: w),
        ],
      ),
    );
  }
}
