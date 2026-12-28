import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:video_player/video_player.dart';

import '../../comm/hivesight_media_server.dart' show MediaServer;
import '../../comm/hivesight_preview_state.dart';
import '../../comm/hivesight_story.dart' show askLayouts, askWindowDefault;
import '../../comm/hivesight_vars.dart' show VarsFacts, fillWordsVariables;
import '../../comm/hivesight_words.dart' show WordsLook;
import '../theme.dart';
import 'eye_box.dart';
import 'story_forms.dart' show storyIconGlyph;
import 'timeline_util.dart';

Color _rgb(Object? v, [Color or = Colors.black]) => v is num ? Color(0xFF000000 | (v.toInt() & 0xFFFFFF)) : or;

Color _hex(Object? v) {
  final m = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch('$v');
  return m == null ? Colors.white : Color(0xFF000000 | int.parse(m.group(1)!, radix: 16));
}

/// A video that is about to come in: where in it it will start.
class PreRoll {
  final String file;
  final double at;
  final bool loop;
  final String layout;
  const PreRoll(this.file, this.at, {this.loop = false, this.layout = 'mono'});
}

/// A choice put to the viewer, as the preview shows it while its window is open: the options laid out flat, as a row, a
/// stack or a two-across grid, moved and scaled as the block says (roughly: the headset's room is not a flat screen). (The headset puts them in the room and picks by gaze; here only what is offered is shown.)
class PreviewAsk {
  final String layout;
  final List<({String label, String? icon})> options;
  final double closesAt;
  final double yaw, pitch, size;
  final String question;
  const PreviewAsk(this.layout, this.options, this.closesAt, {this.yaw = 0, this.pitch = 0, this.size = 1, this.question = ''});
}

/// The choices put to the viewer whose window is open at [t] in a scene with [events] that is [length] seconds long.
/// Every option is shown: what the facts would hide can't be known here.
List<PreviewAsk> askingAt(List<Map<String, dynamic>> events, double t, double length) {
  final out = <PreviewAsk>[];
  for (final e in events) {
    final ask = e['ask'];
    if (e['type'] != 'choice' || ask is! Map) continue;
    final at = ((e['t'] as num?) ?? 0).toDouble();
    final w = ((ask['window'] as num?) ?? askWindowDefault).toDouble();
    final closes = math.min(at + w, length);
    if (t < at || t >= closes) continue;
    final opts = [
      for (final o in (e['options'] as List? ?? const []).take(4))
        if (o is Map) (label: '${o['label'] ?? ''}', icon: o['icon'] as String?),
    ];
    if (opts.isEmpty) continue;
    final layout = '${ask['layout']}';
    double num0(String k, double d) => ask[k] is num ? (ask[k] as num).toDouble() : d;
    out.add(PreviewAsk(
      askLayouts.contains(layout) ? layout : askLayouts.first,
      opts,
      closes,
      yaw: num0('yaw', 0),
      pitch: num0('pitch', 0),
      size: num0('size', 1),
      question: fillWordsVariables('${ask['question'] ?? ''}', VarsFacts.sample(elapsed: t)).trim(),
    ));
  }
  return out;
}

/// One eye of the recording at a moment: what the picture, spiral and words look like.
class PreviewView extends StatelessWidget {
  final PreviewState st;
  final Future<Uint8List> Function(String) bytes;

  /// Whether the preview is running, and where a video's file is (null: videos are only a card).
  final bool playing;
  final Future<String> Function(String)? video;

  /// How loud a video's own sound is (0: muted); the recording's mix and the picture's fade scale it.
  final double volume;

  /// Videos that are about to come in: opened (and held at their first frame) out of sight, so they are ready.
  final List<PreRoll> preload;

  /// Choices put to the viewer that are open now, drawn over the picture.
  final List<PreviewAsk> asks;
  const PreviewView({
    super.key,
    required this.st,
    required this.bytes,
    this.playing = false,
    this.video,
    this.volume = 0,
    this.preload = const [],
    this.asks = const [],
  });

  /// The options of a choice put to the viewer, as flat panels in front of the picture.
  Widget _ask(PreviewAsk a, double fullH) {
    final h = fullH * a.size;
    Widget panel(({String label, String? icon}) o) => Container(
      height: h * 0.16,
      constraints: BoxConstraints(minWidth: h * 0.32),
      padding: EdgeInsets.symmetric(horizontal: h * 0.03),
      decoration: BoxDecoration(
        color: const Color(0xCC101018),
        borderRadius: BorderRadius.circular(h * 0.04),
        border: Border.all(color: Kc.pink.withValues(alpha: 0.7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (o.icon != null) Icon(storyIconGlyph(o.icon!), color: Colors.white, size: h * 0.08),
          if (o.icon != null && o.label.isNotEmpty) SizedBox(width: h * 0.02),
          if (o.label.isNotEmpty)
            Text(o.label, style: TextStyle(color: Colors.white, fontSize: (h * 0.065).clamp(8.0, 40.0))),
        ],
      ),
    );
    final gap = SizedBox(width: h * 0.03, height: h * 0.03);
    final kids = [
      for (var i = 0; i < a.options.length; i++) ...[if (i > 0) gap, panel(a.options[i])],
    ];
    final Widget group;
    if (a.layout == 'stack') {
      group = Column(mainAxisSize: MainAxisSize.min, children: kids);
    } else if (a.layout == 'grid' && a.options.length > 1) {
      final rows = <Widget>[];
      for (var i = 0; i < a.options.length; i += 2) {
        rows.add(Row(mainAxisSize: MainAxisSize.min, children: [
          panel(a.options[i]),
          if (i + 1 < a.options.length) ...[gap, panel(a.options[i + 1])],
        ]));
      }
      group = Column(mainAxisSize: MainAxisSize.min, children: [for (var i = 0; i < rows.length; i++) ...[if (i > 0) gap, rows[i]]]);
    } else {
      group = Row(mainAxisSize: MainAxisSize.min, children: kids);
    }
    final Widget all = a.question.isEmpty
        ? group
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: h * 0.85,
                padding: EdgeInsets.all(h * 0.025),
                decoration: BoxDecoration(color: const Color(0xCC101018), borderRadius: BorderRadius.circular(h * 0.04)),
                child: Text(
                  a.question,
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white, fontSize: (h * 0.055).clamp(8.0, 34.0)),
                ),
              ),
              gap,
              group,
            ],
          );
    return Align(
      alignment: Alignment((a.yaw / 45).clamp(-1.0, 1.0), (0.35 - a.pitch / 30).clamp(-1.0, 1.0)),
      child: FittedBox(fit: BoxFit.scaleDown, child: all),
    );
  }

  /// One phrase as it looks at [t]: its font, colour and style, typed out letter by letter if it types, with a cursor
  /// if it has one (solid while it types, then blinking), and a glow for terminal text. All of it is laid out from
  /// the start, with what is not typed yet (and the cursor when it blinks off) clear, so the words stay where they
  /// are as they appear. Motion and distortion aren't drawn.
  Widget _words(PreviewWords w, double t, double h) {
    final look = WordsLook.fromJson(w.cue);
    final since = math.max(0.0, t - w.at);
    final text = w.text;
    final typed = look.typing ? math.min(text.length, (since * look.typeSpeed).floor()) : text.length;
    final typingNow = look.typing && typed < text.length;
    final color = _hex(w.cue['color']);
    final glow = look.crt || look.outline;
    const hidden = TextStyle(color: Colors.transparent, shadows: [], decoration: TextDecoration.none);
    final cursorOn = typingNow || (since * 2).floor().isEven;
    return Align(
      alignment: Alignment(look.x, -look.y),
      child: Opacity(
        opacity: w.alpha.clamp(0.0, 1.0),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: text.substring(0, typed)),
              if (look.cursor) TextSpan(text: '\u2588', style: cursorOn ? null : hidden),
              TextSpan(text: text.substring(typed), style: hidden),
            ],
          ),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: color,
            fontSize: (look.size * h).clamp(6.0, h),
            fontWeight: look.bold ? FontWeight.bold : FontWeight.normal,
            fontStyle: look.italic ? FontStyle.italic : FontStyle.normal,
            decoration: look.underline ? TextDecoration.underline : TextDecoration.none,
            decorationColor: color,
            fontFamily: switch (look.font) {
              'serif' => 'serif',
              'mono' => 'monospace',
              'cursive' => 'cursive',
              'casual' => 'cursive',
              _ => null,
            },
            letterSpacing: look.font == 'condensed' ? -1.5 : null,
            shadows: glow ? [Shadow(color: color.withValues(alpha: 0.8), blurRadius: look.crt ? 10 : 3)] : null,
          ),
        ),
      ),
    );
  }

  Widget _videoCard(Map<String, dynamic> src, PreviewPicture p) => ColoredBox(
    color: const Color(0xFF14202C),
    child: Center(
      child: Text(
        '${'${src['file']}'.split('/').last}\n${clock(p.videoAt)} in',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Kc.muted),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final h = box.maxHeight;
        final p = st.picture;
        // One picture: a colour, a still or a video. The one going out under a dissolve keeps playing (muted) unless a cue had paused it.
        // A video's pane is known by its file, wherever it is in the stack, so it stays open as the video goes from
        // coming in, to showing, to going out under another (and isn't loaded again each time). The same file twice
        // is told apart by its place.
        final seen = <String, int>{};
        Key keyFor(String file) => ValueKey('$file#${seen[file] = (seen[file] ?? -1) + 1}');
        Widget one(PreviewPicture p, {bool under = false}) {
          final src = p.source;
          Key? key;
          final w = switch (src['kind']) {
            'color' => ColoredBox(
              color: _rgb(!under && st.number('color.rgb') != 0 ? st.number('color.rgb') : src['rgb']),
            ),
            'image' => FutureBuilder<Uint8List>(
              future: bytes('${src['file']}'),
              builder: (_, snap) => snap.hasData
                  ? FramedStill(
                      bytes: snap.data!,
                      layout: '${src['layout'] ?? 'mono'}',
                      // a picture going out keeps the framing it had; the others follow the settings
                      zoom: p.look?['zoom'] ?? st.number('image.zoom', 1),
                      x: p.look?['x'] ?? st.number('image.x', 0),
                      y: p.look?['y'] ?? st.number('image.y', 0),
                    )
                  : const SizedBox.expand(),
            ),
            'file' =>
              video == null
                  ? _videoCard(src, p)
                  : VideoPane(
                      file: video!('${src['file']}'),
                      at: p.videoAt,
                      playing: playing && !p.held,
                      loop: src['loop'] == true,
                      layout: '${src['layout'] ?? 'mono'}',
                      volume: under ? 0 : volume * st.number('mix.master', 1) * st.number('mix.media_vol', 1) * p.alpha,
                      card: _videoCard(src, p),
                    ),
            _ => const SizedBox.expand(),
          };
          // Every kind of picture is known by what it shows, not by its place in the stack: when the one going out leaves
          // at the end of a dissolve, the one that stays must not take over its pane (a still would show the old picture
          // until its own had loaded).
          key = keyFor(src['kind'] == 'file' ? '${src['file']}' : '${src['kind']}:${src['file'] ?? src['rgb'] ?? ''}');
          return Opacity(key: key, opacity: under ? 1 : p.alpha.clamp(0.0, 1.0), child: w);
        }

        final under = st.under;
        final shownFiles = {
          for (final x in [st.picture, under])
            if (x != null && x.source['kind'] == 'file') '${x.source['file']}',
        };
        // Built in the order they stack: what's getting ready (out of sight), what's going out, what's showing
        final ready = [
          for (final r in preload)
            if (video != null && !shownFiles.contains(r.file))
              Opacity(
                key: keyFor(r.file),
                opacity: 0,
                child: VideoPane(
                  file: video!(r.file),
                  at: r.at,
                  playing: false,
                  loop: r.loop,
                  layout: r.layout,
                  card: const SizedBox.expand(),
                ),
              ),
        ];
        final Widget picture = Stack(
          fit: StackFit.expand,
          children: [...ready, if (under != null) one(under, under: true), if (p != null) one(p)],
        );
        final amount = st.number('spiral.amount');
        return ColoredBox(
          color: Colors.black,
          child: Opacity(
            opacity: st.number('fx.fade', 1).clamp(0.0, 1.0),
            child: Stack(
              fit: StackFit.expand,
              children: [
                picture,
                if (amount > 0)
                  CustomPaint(
                    painter: _SpiralPainter(
                      amount.clamp(0.0, 1.0),
                      st.number('spiral.arms', 3).round().clamp(1, 12),
                      st.number('spiral.speed', 0.25),
                      st.t,
                    ),
                  ),
                for (final w in st.words)
                  if (w.alpha > 0) _words(w, st.t, h),
                for (final a in asks) _ask(a, h),
                if (st.ended)
                  const Center(
                    child: Text('End of Recording', style: TextStyle(color: Kc.muted)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SpiralPainter extends CustomPainter {
  final double amount, speed, t;
  final int arms;
  _SpiralPainter(this.amount, this.arms, this.speed, this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide * 0.7;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.shortestSide * 0.03
      ..color = Kc.pink.withValues(alpha: amount * 0.8);
    for (var a = 0; a < arms; a++) {
      final path = Path();
      for (var i = 0; i <= 120; i++) {
        final u = i / 120;
        final ang = a * 2 * math.pi / arms + u * 3 * math.pi - t * speed * 2 * math.pi;
        final o = c + Offset(math.cos(ang), math.sin(ang)) * (u * r);
        i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_SpiralPainter o) => true;
}

var _fvpReady = false;

/// Whether a sound or video that is playing has to be put in place again. Where it should have got to is worked out
/// from where it was last put ([anchorAt], [elapsed] seconds ago, null: never); it is put again if the playhead jumped
/// from that, or the player (which says where it is only a couple of times a second, so a little behind) has really
/// drifted, going round [loop] seconds if it loops.
///
/// A sound that is a steady tone (the binaural beats) is not put in place for the small slips the others are: a seek into a
/// steady tone is heard as a click, and a late beat is not heard at all. [steady] raises what counts as a jump or drifting.
bool needsSeek({
  required double target,
  required double? anchorAt,
  required double elapsed,
  required double reported,
  double? loop,
  bool steady = false,
}) {
  if (anchorAt == null) return true;
  if ((target - (anchorAt + elapsed)).abs() > (steady ? 1.0 : 0.3)) return true;
  var drift = (reported - target).abs();
  if (loop != null && loop > 0) {
    final wrapped = drift % loop;
    drift = math.min(wrapped, loop - wrapped);
  }
  return drift > (steady ? 4.0 : 1.5);
}

/// A video in the preview: copied out of the recording, opened, and held to where the preview is
/// (played while it plays, put at its place when it is held or moved). Muted: sound isn't previewed.
class VideoPane extends StatefulWidget {
  /// Whether videos are opened at all (tests turn it off: they have no video library to load).
  @visibleForTesting
  static bool enabled = true;

  final Future<String> file;
  final double at;
  final bool playing;
  final double volume;

  /// A video that goes round again when it ends.
  final bool loop;

  /// How it's laid out for the two eyes: one eye's half is shown.
  final String layout;

  /// Shown while the video is being got ready, or if it can't be played.
  final Widget card;
  const VideoPane({
    super.key,
    required this.file,
    required this.at,
    required this.playing,
    this.volume = 0,
    this.loop = false,
    this.layout = 'mono',
    required this.card,
  });

  @override
  State<VideoPane> createState() => _VideoPaneState();
}

class _VideoPaneState extends State<VideoPane> {
  _SafePlayer? _p;
  bool _failed = false;
  bool _running = false;
  (double, Stopwatch)? _anchor;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    if (!VideoPane.enabled) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    try {
      if (!_fvpReady && (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
        fvp.registerWith(
          options: {
            'platforms': ['linux', 'windows', 'macos'],
            // Software decoding: the preview is small, and a graphics card's decoder (NVDEC) left threads
            // alive that crashed the driver when the app quit
            'video.decoders': ['FFmpeg'],
          },
        );
        _fvpReady = true;
      }
      final c = _controllerFor(await widget.file);
      await c.initialize();
      await c.setLooping(widget.loop);
      final p = _SafePlayer(c);
      if (!mounted) {
        p.dispose();
        return;
      }
      setState(() => _p = p);
      _sync(force: true);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didUpdateWidget(VideoPane old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync({bool force = false}) {
    final p = _p;
    if (p == null) return;
    final c = p.c;
    p.ears((widget.volume, widget.volume));
    var at = widget.at;
    final len = c.value.duration.inMilliseconds / 1000;
    if (widget.loop && len > 0) at = at % len;
    final want = Duration(milliseconds: (at * 1000).round());
    if (widget.playing) {
      // Where it should have got to is worked out from where it was last put (the player only says where it is a couple
      // of times a second, and a seek is seen and heard): it is put again if the playhead jumped or it has really drifted
      final resync =
          force ||
          !_running ||
          needsSeek(
            target: widget.at,
            anchorAt: _anchor?.$1,
            elapsed: (_anchor?.$2.elapsedMilliseconds ?? 0) / 1000,
            reported: c.value.position.inMilliseconds / 1000,
            loop: widget.loop && len > 0 ? len : null,
          );
      if (resync) {
        p.seek(want, force: true);
        _anchor = (widget.at, Stopwatch()..start());
      }
      if (!_running) p.play();
      _running = true;
    } else {
      if (_running) p.pause();
      _running = false;
      _anchor = null;
      p.seek(want);
    }
  }

  @override
  void dispose() {
    _p?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _p?.c;
    if (_failed) return widget.card;
    if (c == null) return const ColoredBox(color: Colors.black);
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: EyeBox(layout: widget.layout, aspect: c.value.aspectRatio, child: VideoPlayer(c)),
      ),
    );
  }
}

/// The sounds of the moment, played: one player for each, opened when it first comes in and let go
/// when it is over. Held to where the preview is, as the video is.
class SoundBank extends StatefulWidget {
  final List<PreviewSound> sounds;
  final bool playing;
  final Future<String> Function(String) file;
  const SoundBank({super.key, required this.sounds, required this.playing, required this.file});

  @override
  State<SoundBank> createState() => _SoundBankState();
}

class _SoundBankState extends State<SoundBank> {
  final _players = <String, _SafePlayer?>{}; // null: being opened
  final _running = <String>{};
  final _broken = <String>{};

  /// What each player was opened with: the made-up sounds keep their name in the list when they are made again (a
  /// setting changed while playing), and need a new player then.
  final _opened = <String, String>{};

  /// Where each sound was last put and when (by our own clock): how far it should have got is worked out from that,
  /// because the player only says where it is a couple of times a second and a seek into a steady tone is heard.
  final _anchor = <String, (double, Stopwatch)>{};

  @override
  void didUpdateWidget(SoundBank old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  Future<void> _open(PreviewSound s) async {
    if (!VideoPane.enabled) {
      _broken.add(s.id); // (tests have no player library)
      return;
    }
    _players[s.id] = null;
    _opened[s.id] = s.file;
    try {
      if (!_fvpReady && (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
        fvp.registerWith(
          options: {
            'platforms': ['linux', 'windows', 'macos'],
            // Software decoding: the preview is small, and a graphics card's decoder (NVDEC) left threads
            // alive that crashed the driver when the app quit
            'video.decoders': ['FFmpeg'],
          },
        );
        _fvpReady = true;
      }
      final c = _controllerFor(await widget.file(s.file));
      await c.initialize();
      final p = _SafePlayer(c);
      if (!mounted || !_players.containsKey(s.id) || _opened[s.id] != s.file) {
        p.dispose();
        return;
      }
      _players[s.id] = p;
      _sync(forceFor: s.id);
    } catch (_) {
      _players.remove(s.id);
      _broken.add(s.id);
    }
  }

  /// Brings the players into line with the sounds of the moment. [forceFor] is a sound that has only just been opened: it is put
  /// where it should be. Nothing else is moved: a seek into a steady tone (the binaural beats) is heard as a click, and one used to be
  /// forced on all of them each time a new sound finished opening, which is just after each voice clip starts.
  void _sync({String? forceFor}) {
    final ids = {for (final s in widget.sounds) s.id};
    for (final id in _players.keys.where((id) => !ids.contains(id)).toList()) {
      _players.remove(id)?.dispose();
      _running.remove(id);
      _anchor.remove(id);
    }
    for (final s in widget.sounds) {
      if (_opened[s.id] != null && _opened[s.id] != s.file) {
        _players.remove(s.id)?.dispose();
        _running.remove(s.id);
        _anchor.remove(s.id);
        _broken.remove(s.id);
      }
      if (_broken.contains(s.id)) continue;
      if (!_players.containsKey(s.id)) {
        _open(s);
        continue;
      }
      final p = _players[s.id];
      if (p == null) continue;
      // the made-up sounds have their levels in them; a file's are set on the way to each ear
      if (s.track == 'synth') {
        p.volume(s.volume.clamp(0.0, 1.0));
      } else {
        p.ears(s.ears);
      }
      final go = widget.playing && !s.held;
      if (go) {
        final anchor = _anchor[s.id];
        final resync =
            forceFor == s.id ||
            !_running.contains(s.id) ||
            needsSeek(
              target: s.at,
              anchorAt: anchor?.$1,
              elapsed: (anchor?.$2.elapsedMilliseconds ?? 0) / 1000,
              reported: p.c.value.position.inMilliseconds / 1000,
              steady: s.id == 'synth:beats',
            );
        final to = Duration(milliseconds: (s.at * 1000).round());
        final beats = s.id == 'synth:beats';
        if (!_running.contains(s.id)) {
          p.startAt(to, quiet: beats);
          _anchor[s.id] = (s.at, Stopwatch()..start());
        } else if (resync && beats) {
          // moved while it is playing: a new player at the new place, not a seek, which leaves what it had already queued to be
          // heard (the beats at the place they were, which can be full strength, ahead of a fade in)
          _players.remove(s.id)?.dispose();
          _running.remove(s.id);
          _anchor.remove(s.id);
          continue;
        } else if (resync) {
          p.moveTo(to);
          _anchor[s.id] = (s.at, Stopwatch()..start());
        }
        _running.add(s.id);
      } else if (_running.remove(s.id)) {
        p.pause();
      }
    }
  }

  @override
  void dispose() {
    for (final p in _players.values) {
      p?.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// A player used carefully: the video backend is native, and a seek or volume call every frame, or a
/// player let go with a call still pending, can bring it down. So a seek isn't sent while one is on its
/// way or for a place it was just sent to, a level only when it changes, and nothing after it's let go.
class _SafePlayer {
  final VideoPlayerController c;
  bool _gone = false;
  bool _seeking = false;
  bool _muted = false;
  Duration? _last;
  double _level = -1;
  double _want = 1;
  String _ears = '';
  _SafePlayer(this.c);

  /// Sets how loud each ear gets it, with the player's audio filter: the player has no balance, and its own volume
  /// is not in proportion to the number given (on Linux a quarter is heard as a sixty-fourth).
  void ears((double, double) v) {
    final filter =
        'aformat=channel_layouts=stereo,pan=stereo|c0=${v.$1.toStringAsFixed(2)}*c0|c1=${v.$2.toStringAsFixed(2)}*c1';
    if (_gone || filter == _ears) return;
    _ears = filter;
    fvp.FVPControllerExtensions(c).setProperty('audio.avfilter', filter);
  }

  void volume(double v) {
    _want = v;
    if (_gone || _muted || (v - _level).abs() < 0.01) return;
    _level = v;
    c.setVolume(v).catchError((_) {});
  }

  /// Starts it playing at [to]: it is put there first and only then set going, so that the place it was left at (or where a
  /// seek was still on its way from) is not heard for the moment it takes.
  ///
  /// [quiet] holds it silent from before it starts until just after: whatever the player has waiting to come out as it starts is
  /// then not heard (it is for the beats, which a fade brings in from nothing and which must not begin with anything else).
  Future<void> startAt(Duration to, {bool quiet = false}) async {
    if (_gone) return;
    _last = to;
    _seeking = true;
    if (quiet) {
      _muted = true;
      _level = 0;
      await c.setVolume(0).catchError((_) {});
    }
    try {
      await c.seekTo(to);
    } catch (_) {}
    _seeking = false;
    if (_gone) return;
    await c.play().catchError((_) {});
    if (quiet) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      _muted = false;
      if (!_gone) {
        _level = _want;
        c.setVolume(_want).catchError((_) {});
      }
    }
  }

  /// Moves a sound that is playing to [to]. It is held silent while it goes (and a moment after), because it keeps playing from
  /// where it was until the seek lands: for the beats that is where they are at full strength, heard as a burst before they fade in.
  Future<void> moveTo(Duration to) async {
    if (_gone || _seeking) return;
    _last = to;
    _seeking = true;
    _muted = true;
    try {
      await c.setVolume(0);
      await c.seekTo(to);
      await Future<void>.delayed(const Duration(milliseconds: 40));
    } catch (_) {}
    _seeking = false;
    _muted = false;
    if (!_gone) {
      _level = _want;
      c.setVolume(_want).catchError((_) {});
    }
  }

  void seek(Duration to, {bool force = false}) {
    if (_gone || _seeking) return;
    if (!force && _last != null && (to - _last!).inMilliseconds.abs() < 30) return;
    _last = to;
    _seeking = true;
    c.seekTo(to).catchError((_) {}).whenComplete(() => _seeking = false);
  }

  void play() {
    if (!_gone) c.play().catchError((_) {});
  }

  void pause() {
    if (!_gone) c.pause().catchError((_) {});
  }

  /// Lets it go once what was asked of it has had time to finish.
  void dispose() {
    if (_gone) return;
    _gone = true;
    c.pause().catchError((_) {});
    Future<void>.delayed(const Duration(milliseconds: 250), () => c.dispose().catchError((_) {}));
  }
}

/// A player for a file on disk, or for one a [MediaServer] serves from inside a recording.
VideoPlayerController _controllerFor(String location) =>
    MediaServer.isUrl(location) ? VideoPlayerController.networkUrl(Uri.parse(location)) : VideoPlayerController.file(File(location));
