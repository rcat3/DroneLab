import 'package:flutter/material.dart';

import '../comm/board_link.dart';
import '../comm/board_protocol.dart';
import '../comm/comm_controller.dart';
import '../comm/remote_model.dart';
import '../comm/capabilities.dart';
import 'control_page.dart';
import 'people.dart';
import 'record_page.dart';
import 'remote_screen_tab.dart';
import 'remote_sound_tab.dart';
import 'remote_terminal_tab.dart';
import 'remote_toys_tab.dart';
import 'setup_page.dart';
import 'theme.dart';
import 'widgets.dart';

/// The remote: the unit's own controls, in the app, over Bluetooth, as the
/// unit's WiFi hotspot remote has them in a web page. Screen, Sound, Toys and
/// Terminal; the unit's settings are in Setup, under Display Unit.
///
/// It needs the unit's firmware to have the app's remote ([commVersionRemoteApp]).
class RemotePage extends StatefulWidget {
  final CommController comm;
  const RemotePage({super.key, required this.comm});

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> with SingleTickerProviderStateMixin {
  late final RemoteModel _model;
  late final TabController _tabs;

  BoardLink get _board => widget.comm.board;

  @override
  void initState() {
    super.initState();
    _model = RemoteModel(_board, saver: widget.comm.unitStorage);
    _tabs = TabController(length: 4, vsync: this)..addListener(_where);
    appTab.addListener(_where);
    _board.addListener(_onBoard);
    _where();
  }

  @override
  void dispose() {
    appTab.removeListener(_where);
    _board.removeListener(_onBoard);
    _tabs.dispose();
    _model.dispose();
    super.dispose();
  }

  void _onBoard() => setState(() {});

  /// The remote only asks the unit for things while it's on screen, and the
  /// snapshot only while Screen is.
  void _where() {
    final on = appTab.value == tabRemote;
    _model.active = on;
    final screen = on && _tabs.index == 0;
    if (screen && !_model.screenShown) _model.refreshScreen();
    _model.screenShown = screen;
  }

  @override
  Widget build(BuildContext context) {
    final connected = _board.state == BoardState.connected && _board.status != null;
    final tooOld = connected && _board.status!.version < commVersionRemoteApp;
    return Scaffold(
      // The Home scaffold around this page already makes room for the keyboard;
      // doing it twice left the tab with no height
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: const Row(children: [
          Icon(Icons.phone_android, color: Kc.green, size: 22),
          SizedBox(width: 10),
          Text('DroneLab Remote'),
        ]),
        actions: [
          IconButton(
            tooltip: 'Setup',
            icon: const Icon(Icons.settings),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => SetupPage(comm: widget.comm))),
          ),
        ],
        bottom: connected && !tooOld
            ? TabBar(
                controller: _tabs,
                tabs: const [Tab(text: 'Screen'), Tab(text: 'Sound'), Tab(text: 'Toys'), Tab(text: 'Terminal')],
              )
            : null,
      ),
      body: !connected
          ? _PhoneOnly(comm: widget.comm)
          : tooOld
              ? const _Note("The unit's firmware is too old for the remote in the app. Update the unit, "
                  "or use its WiFi remote (Settings, Phone Remote).")
              : ListenableBuilder(
                  listenable: _model,
                  builder: (context, _) => !_model.hasState
                      ? const Center(child: CircularProgressIndicator())
                      : TabBarView(
                          controller: _tabs,
                          // Sliders and the arrows take horizontal drags: tabs change by tapping them
                          physics: const NeverScrollableScrollPhysics(),
                          children: [
                            RemoteScreenTab(model: _model),
                            RemoteSoundTab(model: _model, comm: widget.comm),
                            RemoteToysTab(model: _model, comm: widget.comm, tabs: _tabs, index: 2),
                            RemoteTerminalTab(model: _model),
                          ],
                        ),
                ),
    );
  }
}

/// No unit: the phone's own toys can still be run from here, and the rest waits for a unit.
class _PhoneOnly extends StatelessWidget {
  final CommController comm;
  const _PhoneOnly({required this.comm});

  @override
  Widget build(BuildContext context) {
    final estim = comm.phoneEstim;
    return ListenableBuilder(
      listenable: Listenable.merge([comm.phoneToys, ?estim]),
      builder: (context, _) {
        final toys = comm.phoneToys.connected.length;
        void open(int kind) => Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => ToysPage(comm: comm, kind: kind)));
        return ListView(padding: const EdgeInsets.all(16), children: [
          const SectionHeader('This phone\'s toys'),
          Panel(children: [
            PanelRow(
              leading: Icon(Icons.vibration, color: toys > 0 ? Kc.pink : Kc.muted),
              title: 'Vibe',
              subtitle: toys > 0 ? '$toys connected' : 'None connected: look for them in Setup → Toys',
              trailing: [TextButton(onPressed: () => open(Capabilities.vibe), child: const Text('Control'))],
            ),
            if (estim != null)
              PanelRow(
                leading: Icon(Icons.bolt, color: estim.ready ? Kc.pink : Kc.muted),
                title: 'E-stim',
                subtitle: estim.ready ? 'Ready' : 'Connect the box and set your limits in Setup → E-stim',
                trailing: [TextButton(onPressed: () => open(Capabilities.estim), child: const Text('Control'))],
              ),
          ]),
          const SectionHeader('Sound'),
          Panel(children: [
            PanelRow(
              leading: const Icon(Icons.fiber_manual_record_outlined, color: Kc.pink),
              title: 'Recording',
              subtitle: "Record audio with the phone's mic, or a unit's once it is connected",
              trailing: [
                TextButton(
                  onPressed: () => Navigator.of(context)
                      .push(MaterialPageRoute(builder: (_) => RecordPage(comm: comm))),
                  child: const Text('Open'),
                ),
              ],
            ),
          ]),
          const SizedBox(height: 16),
          const Text(
            'The screen, sounds and terminal need the unit: tap the status strip at the top to connect to it. '
            'The remote runs the unit over Bluetooth, so the phone keeps its internet.',
            style: TextStyle(color: Kc.muted, fontSize: 13),
          ),
        ]);
      },
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  const _Note(this.text);

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(padding: const EdgeInsets.all(32), child: Text(text, textAlign: TextAlign.center)),
      );
}
