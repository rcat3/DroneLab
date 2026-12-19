import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'windows_file_dialog.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../comm/remote_model.dart';
import 'theme.dart';
import 'widgets.dart';

/// Remote → Screen → Screenshots on the SD card: the screenshots the unit
/// took (PWR held and BOOT pressed), to look at in the place the live shot
/// was, save to the phone, or delete.
class ScreenshotsPage extends StatefulWidget {
  final RemoteModel model;
  const ScreenshotsPage({super.key, required this.model});

  @override
  State<ScreenshotsPage> createState() => _ScreenshotsPageState();
}

class _ScreenshotsPageState extends State<ScreenshotsPage> {
  RemoteModel get model => widget.model;

  String? _chosen;
  ui.Image? _image;
  bool _loading = false;
  String? _busy;            // the one being downloaded
  double _progress = 0;
  bool _stop = false;
  bool _listed = false;
  Timer? _poll;
  final _cache = <String, ui.Image>{};      // previews seen, for going back to them

  @override
  void initState() {
    super.initState();
    model.addListener(_changed);
    model.refreshShots().whenComplete(() {
      if (mounted) setState(() => _listed = true);
    });
    // New screenshots show up by themselves; not while a file or preview is on its way
    _poll = Timer.periodic(const Duration(seconds: 4), (_) {
      if (_busy == null && !_loading) model.refreshShots();
    });
  }

  @override
  void dispose() {
    _stop = true;
    _poll?.cancel();
    model.removeListener(_changed);
    for (final i in _cache.values) {
      i.dispose();
    }
    super.dispose();
  }

  /// After the frame that stops showing it, or the picture's drawn once more disposed.
  void _disposeLater(ui.Image? i) {
    if (i != null) WidgetsBinding.instance.addPostFrameCallback((_) => i.dispose());
  }

  void _changed() {
    if (!mounted) return;
    // A name that's gone from the card may come back as another picture
    final gone = [for (final n in _cache.keys) if (!model.shots.contains(n)) n];
    if (gone.isNotEmpty && model.shotsCard) {
      for (final n in gone) {
        final i = _cache.remove(n);
        if (_chosen == n) _image = null;
        _disposeLater(i);
      }
    }
    setState(() {});
  }

  Future<void> _choose(String name) async {
    final seen = _cache[name];
    if (seen != null) {
      setState(() {
        _chosen = name;
        _image = seen;
        _loading = false;
      });
      return;
    }
    setState(() {
      _chosen = name;
      _image = null;
      _loading = true;
    });
    var img = await model.shotPreview(name);
    if (!mounted) {
      img?.dispose();
      return;
    }
    // One more go: the unit may have been busy with something else
    if (img == null && _chosen == name) img = await model.shotPreview(name);
    if (!mounted || _chosen != name) {
      img?.dispose();
      return;
    }
    if (img != null) _cache[name] = img;
    setState(() {
      _image = img;
      _loading = false;
    });
  }

  void _say(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  bool get _desktop => Platform.isLinux || Platform.isWindows || Platform.isMacOS;

  Future<void> _download(String name) async {
    if (_busy != null) return;
    setState(() {
      _busy = name;
      _progress = 0;
      _stop = false;
    });
    try {
      final bytes = await model.downloadShot(
        name,
        progress: (v) {
          if (mounted) setState(() => _progress = v);
        },
        cancelled: () => _stop,
      );
      if (!mounted) return;
      if (bytes == null) {
        _say(_stop ? 'Stopped, nothing saved.' : "It didn't all come from the unit.");
        return;
      }
      if (_desktop) {
        final where = await saveLocationSafe(
          suggestedName: name,
          groups: const [XTypeGroup(label: 'PNG picture', extensions: ['png'])],
        );
        if (where == null) return;
        final path = where.toLowerCase().endsWith('.png') ? where : '$where.png';
        await File(path).writeAsBytes(bytes);
        _say('Saved ${path.split(Platform.pathSeparator).last}');
      } else {
        // The phone's share panel has Save to files, Drive and so on
        final dir = await getTemporaryDirectory();
        final file = File('${dir.path}/$name');
        await file.writeAsBytes(bytes);
        await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'image/png')], title: name));
      }
    } catch (e) {
      if (mounted) _say("Couldn't save it: $e");
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _delete(String name) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this screenshot?'),
        content: Text('"$name" goes from the unit\'s SD card. It is not kept anywhere else.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (yes != true) return;
    final why = await model.deleteShot(name);
    if (!mounted) return;
    if (why != null) _say(why);
    if (_chosen == name && !model.shots.contains(name)) {
      setState(() {
        _chosen = null;
        _image = null;
      });
    }
    if (!model.shots.contains(name)) {
      _disposeLater(_cache.remove(name));
    }
  }

  @override
  Widget build(BuildContext context) {
    final side = (MediaQuery.sizeOf(context).height * 0.26).clamp(130.0, 220.0);
    final shots = model.shots;
    return Scaffold(
      appBar: AppBar(title: const Text('Screenshots')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 8),
          child: SizedBox(width: side, child: _Preview(image: _image, loading: _loading, hint: _chosen == null)),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
            children: [
              if (!model.up)
                const Panel(children: [PanelRow(title: 'Waiting for the unit')])
              else if (!_listed)
                const Panel(children: [PanelRow(title: 'Looking at the card…')])
              else if (!model.shotsCard)
                const Panel(children: [PanelRow(title: 'No SD card in the unit')])
              else if (shots.isEmpty)
                const Panel(children: [
                  PanelRow(
                    title: 'No screenshots yet',
                    subtitle: 'Hold PWR and press BOOT on the unit to take one.',
                  ),
                ])
              else
                Panel(children: [
                  for (final name in shots)
                    Container(
                      color: name == _chosen ? Kc.raised : null,
                      child: PanelRow(
                        title: name.replaceAll('.png', ''),
                        subtitle: 'PNG',
                        leading: Icon(Icons.image_outlined, color: name == _chosen ? Kc.green : Kc.dim),
                        onTap: () => _choose(name),
                        trailing: [
                          if (_busy == name)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              child: SizedBox(
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(value: _progress, strokeWidth: 2),
                              ),
                            )
                          else
                            IconButton(
                              tooltip: _desktop ? 'Save to this computer' : 'Save to the phone',
                              icon: const Icon(Icons.download_outlined, color: Kc.green),
                              onPressed: _busy == null ? () => _download(name) : null,
                            ),
                          IconButton(
                            tooltip: 'Delete',
                            icon: const Icon(Icons.delete_outline, color: Kc.softRed),
                            onPressed: _busy == null ? () => _delete(name) : null,
                          ),
                        ],
                      ),
                    ),
                ]),
            ],
          ),
        ),
      ]),
    );
  }
}

/// Where the live shot was: the chosen screenshot, round if the unit's screen is.
class _Preview extends StatelessWidget {
  final ui.Image? image;
  final bool loading;
  final bool hint;
  const _Preview({required this.image, required this.loading, required this.hint});

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: image == null ? 1 : image!.width / image!.height,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.black,
          border: Border.all(color: Kc.line),
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: loading
            ? const Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)))
            : image == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(hint ? 'Pick a screenshot' : "Couldn't read it",
                          textAlign: TextAlign.center, style: const TextStyle(color: Kc.muted)),
                    ),
                  )
                : RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
      ),
    );
  }
}
