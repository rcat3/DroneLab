import 'dart:async';

import 'package:flutter/material.dart';
import 'desktop_window.dart';
import 'package:flutter/services.dart';

import '../comm/comm_controller.dart';
import '../comm/hivesight_guide.dart';
import 'guide/guide_column.dart';
import 'guide/guide_layout.dart';
import 'guide/guide_quick.dart';
import 'guide/guide_top_bar.dart';
import 'guide/save_recording.dart';
import 'theme.dart';

/// HiveSight's Guide page, on a computer: a top bar that's always there
/// (the session, BLACKOUT, the mic, STOP TOYS, layouts), the preview and
/// quick controls fixed on the left, and the rest in columns of panels, each
/// with a picker for what it shows. Experimental: developer options only.
class HiveSightGuidePage extends StatefulWidget {
  final CommController comm;
  const HiveSightGuidePage({super.key, required this.comm});

  @override
  State<HiveSightGuidePage> createState() => _HiveSightGuidePageState();
}

class _HiveSightGuidePageState extends State<HiveSightGuidePage> {
  late final HiveSightGuide g = HiveSightGuide.of(widget.comm);
  StreamSubscription<String>? _notices;
  StreamSubscription<String>? _offer360;
  StreamSubscription<String>? _presence;
  final _focus = FocusNode();
  bool _ptt = false; // push-to-talk mode: the mic's live only while held

  /// What size the window was before the Guide made room for itself (null: it wasn't changed).
  Size? _windowBefore;

  /// The windows narrower than this get one column under the preview.
  static const _wide = 900.0;

  /// About how wide a panel column is.
  static const _columnWidth = 400.0;

  @override
  void initState() {
    super.initState();
    _notices = g.notices.stream.listen((t) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
    });
    _offer360 = g.offer360.stream.listen((file) async {
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('A 360° picture or video'),
          content: Text(
            '$file looks like a 360° picture or video. A 360° session lets the Vessels look round it by turning their '
            'heads; flat and 3D ones still play in it. The sender restarts, and your Vessels reconnect by themselves in '
            'a few seconds. Pick it again afterwards.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Play it flat')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Start a 360° session')),
          ],
        ),
      );
      if (go == true) await g.setOptions(g.options.copyWith(program360: true));
    });
    _presence = g.presence.stream.listen((t) {
      if (!mounted) return;
      // Brief and out of the way: a small floating note at the bottom left
      final m = ScaffoldMessenger.of(context);
      m.removeCurrentSnackBar();
      m.showSnackBar(SnackBar(
        content: Text(t),
        duration: const Duration(milliseconds: 2500),
        behavior: SnackBarBehavior.floating,
        width: 280,
        dismissDirection: DismissDirection.none,
      ));
    });
    g.addListener(_offerPrep);
    g.addListener(_offerSave);
    g.words.load();
    g.presetStore.load();
    GuideUi.instance.load();
    if (g.cameras.isEmpty) g.listDevices();
    if (g.state == SenderState.stopped) g.start();
    // The Guide wants room: a phone-sized window is too small for it
    DesktopWindow.grow(const Size(1600, 950)).then((was) {
      if (!mounted) {
        if (was != null) DesktopWindow.resize(was);
      } else {
        _windowBefore = was;
      }
    });
  }

  @override
  void dispose() {
    g.removeListener(_offerPrep);
    g.removeListener(_offerSave);
    _notices?.cancel();
    _offer360?.cancel();
    _presence?.cancel();
    _focus.dispose();
    final was = _windowBefore;
    if (was != null) DesktopWindow.resize(was);
    super.dispose();
  }

  bool _prepOpen = false;

  /// A recording's been stopped and the sender is getting it ready (checking its files, cutting its
  /// videos): say so, with how far it has got, until the save box can come up.
  void _offerPrep() {
    if (!mounted) return;
    if (g.preparing != null && !_prepOpen) {
      _prepOpen = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        useRootNavigator: true,
        builder: (_) => PopScope(
          canPop: false,
          child: ListenableBuilder(
            listenable: g,
            builder: (_, _) {
              final p = g.preparing;
              return AlertDialog(
                title: const Text('Getting the recording ready'),
                content: SizedBox(
                  width: 360,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LinearProgressIndicator(value: p?.fraction),
                      const SizedBox(height: 8),
                      Text(p?.text ?? '', style: const TextStyle(color: Kc.muted)),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ).whenComplete(() => _prepOpen = false);
    } else if (g.preparing == null && _prepOpen) {
      Navigator.of(context, rootNavigator: true).pop();
    }
  }

  bool _saving = false;

  /// A recording's just been stopped: name it and keep it.
  void _offerSave() {
    if (_saving || g.recorded == null || !mounted) return;
    _saving = true;
    final messenger = ScaffoldMessenger.of(context);
    saveRecorded(context, g, messenger).whenComplete(() => _saving = false);
  }

  void _talk(bool on) {
    if (_ptt) g.set('voice.mute', !on);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e.logicalKey == LogicalKeyboardKey.space && _ptt) {
      if (e is KeyDownEvent) _talk(true);
      if (e is KeyUpEvent) _talk(false);
      return KeyEventResult.handled;
    }
    // Ctrl+Z undoes, Ctrl+Shift+Z (or Ctrl+Y) redoes: a text field takes its own first
    if (e is KeyDownEvent && HardwareKeyboard.instance.isControlPressed) {
      final shift = HardwareKeyboard.instance.isShiftPressed;
      if (e.logicalKey == LogicalKeyboardKey.keyZ) {
        shift ? g.redo() : g.undo();
        return KeyEventResult.handled;
      }
      if (e.logicalKey == LogicalKeyboardKey.keyY) {
        g.redo();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: g,
    builder: (context, _) => Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 64,
          titleSpacing: 0,
          title: Padding(
            padding: const EdgeInsets.only(right: 16),
            child: DefaultTextStyle(
              style: const TextStyle(fontSize: 14, color: Kc.text),
              child: GuideTopBar(
                g,
                ptt: _ptt,
                compact: MediaQuery.sizeOf(context).width < 1400,
                onTalk: _talk,
                onPttMode: (on) {
                  setState(() => _ptt = on);
                  g.set('voice.mute', on);
                  _focus.requestFocus();
                },
              ),
            ),
          ),
        ),
        body: LayoutBuilder(
          builder: (context, box) {
            final live = g.linked;
            if (box.maxWidth < _wide) {
              // One column: the preview stays in view, the rest scrolls under it
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: Kc.line)),
                    ),
                    child: GuidePreview(g, enabled: live, maxHeight: box.maxHeight * 0.3),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          GuideQuick(g, enabled: live),
                          const SizedBox(height: 16),
                          GuideColumn(g, 0, scrolls: false),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            }
            final side = (box.maxWidth * 0.32).clamp(420.0, 640.0);
            final rest = box.maxWidth - side;
            final cols = ((rest - 16) / _columnWidth).floor().clamp(1, GuideUi.maxColumns);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: side,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 4, 0),
                        child: GuidePreview(g, enabled: live, maxHeight: box.maxHeight * 0.42),
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(16, 10, 4, 24),
                          child: GuideQuick(g, enabled: live),
                        ),
                      ),
                    ],
                  ),
                ),
                for (var i = 0; i < cols; i++)
                  Expanded(
                    child: Container(
                      margin: EdgeInsets.fromLTRB(12, 8, i == cols - 1 ? 16 : 0, 0),
                      child: GuideColumn(g, i),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
