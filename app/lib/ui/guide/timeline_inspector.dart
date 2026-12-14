import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';

import '../../comm/hivesight_clips.dart';
import '../../comm/hivesight_effects.dart';
import '../../comm/hivesight_preview_state.dart' show previewDefaults;
import '../../comm/hivesight_toy_cue.dart';
import '../../comm/hivesight_words.dart';
import '../../comm/patterns.dart' show PatternLibrary, builtInPatterns;
import '../../comm/board_protocol.dart' show OthersCommand;
import '../../toys/estim_generator.dart' show EstimLibrary, EstimPreset;
import '../theme.dart';
import 'color_picker.dart';
import 'timeline_util.dart';
import 'words_variables.dart';

/// The settings of one clip, in panels (chips across the top): what it is, how it looks, when it starts and how long it
/// lasts. Changes are made as they are typed or dragged.
class Inspector extends StatefulWidget {
  final ClipDoc doc;
  final Clip clip;
  final Set<String> media;
  final void Function(void Function()) onEdit;

  /// For a slider being dragged: it starts (one step to undo is begun), goes on (the change is made, no step of
  /// its own) and ends (the step is kept if anything changed).
  final VoidCallback liveStart, liveEnd;
  final void Function(void Function()) live;
  const Inspector({
    super.key,
    required this.doc,
    required this.clip,
    required this.media,
    required this.onEdit,
    required this.live,
    required this.liveStart,
    required this.liveEnd,
  });

  /// Forgets which panel was open for each kind of clip (every new clip opens on its first).
  @visibleForTesting
  static void forgetPanels() => _InspectorState._remembered.clear();

  @override
  State<Inspector> createState() => _InspectorState();
}

class _Panel {
  final String label;
  final List<Widget> Function() build;
  const _Panel(this.label, this.build);
}

class _InspectorState extends State<Inspector> {
  /// The E-stim presets that have an MK-312 mode number, once read (they are the same for everyone).
  static List<EstimPreset>? _estimPresets;

  @override
  void initState() {
    super.initState();
    if (widget.clip.kind == ClipKind.estim && _estimPresets == null) {
      rootBundle.loadString('lib/toys/estim_presets.json').then((s) {
        _estimPresets = [for (final p in EstimLibrary.parse(s).presets) if (p.mk312Mode != null) p];
        if (mounted) setState(() {});
      }).catchError((_) {});
    }
  }

  ClipDoc get doc => widget.doc;
  Clip get clip => widget.clip;
  Set<String> get media => widget.media;
  void Function(void Function()) get onEdit => widget.onEdit;
  void Function(void Function()) get live => widget.live;
  VoidCallback get liveStart => widget.liveStart;
  VoidCallback get liveEnd => widget.liveEnd;

  /// Which panel was open for each kind of clip last (a new clip of that kind opens on it).
  static final _remembered = <ClipKind, int>{};
  late int _panel = _remembered[widget.clip.kind] ?? 0;

  static const _names = {
    ClipKind.look: 'A single setting',
    ClipKind.visual: 'Picture or video',
    ClipKind.words: 'Words',
    ClipKind.effect: 'Effect',
    ClipKind.music: 'Music',
    ClipKind.voice: 'Voice',
    ClipKind.toys: 'Toys',
    ClipKind.estim: 'E-stim',
  };

  /// The panels for this kind of clip. The last is always the timing.
  List<_Panel> _panels(Map<String, dynamic> e) {
    final timing = _Panel('Timing', () => _timing(e));
    return switch (clip.kind) {
      ClipKind.words => [
        _Panel('Text', () => _wordsText(e)),
        _Panel(_added().isEmpty ? 'More lines' : 'More lines (${_added().length})', () => _wordsMore(e)),
        _Panel('Look', () => _wordsLook(e)),
        _Panel('Position', () => _wordsSpace(e)),
        _Panel('Motion', () => _wordsMotion(e)),
        _Panel('Effects', () => _wordsEffects(e)),
        _Panel('Typing', () => _wordsTyping(e)),
        if (_rest(e).isNotEmpty) _Panel('More', () => _rest(e)),
        timing,
      ],
      ClipKind.effect => [_Panel('Settings', () => _effect(e)), timing],
      ClipKind.music || ClipKind.voice => [_Panel('Sound', () => _audio(e)), timing],
      ClipKind.visual => [
        _Panel('Picture', () => _rest(e)),
        if (_isStill(e)) _Panel('Camera move', () => _camera(e)),
        timing,
      ],
      ClipKind.look => [_Panel('Setting', () => _look(e)), timing],
      ClipKind.toys => [_Panel('Toys', () => _rest(e)), timing],
      ClipKind.estim => [_Panel('E-stim', () => _estim(e)), timing],
    };
  }

  @override
  Widget build(BuildContext context) {
    final e = clip.cue;
    final panels = _panels(e);
    final shown = _panel.clamp(0, panels.length - 1);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(_names[clip.kind]!, style: const TextStyle(color: Kc.muted, fontSize: 12)),
        Text(clipSummary(clip), style: const TextStyle(fontSize: 16), maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 8),
        // a clip that is words puts its words first; every kind has a panel for when it starts and how long it lasts
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (var i = 0; i < panels.length; i++)
              ChoiceChip(
                label: Text(panels[i].label),
                selected: i == shown,
                onSelected: (_) => setState(() => _panel = _remembered[clip.kind] = i),
              ),
          ],
        ),
        const SizedBox(height: 12),
        ...panels[shown].build(),
      ],
    );
  }

  /// When the clip starts, how long it lasts, and its fades.
  List<Widget> _timing(Map<String, dynamic> e) {
    final point = clip.kind == ClipKind.look && e['type'] == 'set';
    final noEnd = clip.kind == ClipKind.voice; // the format can't stop a voice: it plays its file
    final len = clip.length;
    final top = math.max(1.0, math.min(len ?? 30.0, 30.0));
    String secs(double v) => v == 0 ? 'none' : '${v.toStringAsFixed(1)} s';
    final inFade = clip.kind == ClipKind.visual ? null : clip.fadeIn;
    final effectFades = clip.kind != ClipKind.effect || (effectDef('${e['effect']}')?.fades ?? false);
    return [
      _field('Start (seconds)', '${clip.start}', (v) {
        final t = double.tryParse(v);
        if (t != null && t >= 0 && t != clip.start) onEdit(() => clip.start = t);
      }),
      if (!point && !noEnd) ...[
        if (clip.kind != ClipKind.look)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Runs to the end of the recording'),
            value: clip.length == null,
            onChanged: (v) => onEdit(() => clip.length = v ? null : 5.0),
          ),
        if (clip.length != null)
          _field('Lasts (seconds)', '${clip.length}', (v) {
            final n = double.tryParse(v);
            if (n != null && n > 0 && n != clip.length) onEdit(() => clip.length = n);
          }),
      ],
      if (inFade != null && effectFades)
        _slider(
          clip.kind == ClipKind.toys ? 'Fades in over (stepped, 0 is at once)' : 'Fades in over',
          inFade,
          0,
          top,
          (v) => clip.setFadeIn(v),
          show: secs,
        ),
      if (clip.canFadeOut && effectFades)
        _slider(
          clip.kind == ClipKind.toys ? 'Fades out over (stepped, 0 is a cut)' : 'Fades out over',
          clip.fadeOut,
          0,
          top,
          (v) => clip.fadeOut = v,
          show: secs,
        ),
    ];
  }

  /// The keys a kind of clip has proper controls for (the rest are shown as plain fields).
  Set<String> get _handled => switch (clip.kind) {
    ClipKind.words => {'type', 'layer', 'text', ..._wordsKeys},
    ClipKind.effect => {'type', 'effect', 'params'},
    ClipKind.music || ClipKind.voice => {'type', 'track', 'file', 'gain', 'from_s', 'fade_s'},
    ClipKind.look => {'type', 'path', 'value', 'to', 's'},
    ClipKind.visual => {'type', 'layer', 's', 'motion'},
    _ => {'type', 'layer', 's'},
  };

  bool _isStill(Map<String, dynamic> e) => (e['source'] as Map?)?['kind'] == 'image';

  /// How the picture moves while it shows: where it starts and where it ends, zoom and place. Written into the picture's cue
  /// (`motion`), and made into settings when the recording is kept (hivesight_clips.dart `_motion`).
  List<Widget> _camera(Map<String, dynamic> e) {
    final m = e['motion'] as Map?;
    double get(String end, String k, double rest) => (((m?[end]) as Map?)?[k] as num?)?.toDouble() ?? rest;
    void set(String end, String k, double v) {
      final next = {
        'from': Map<String, dynamic>.from((m?['from'] as Map?) ?? const {}),
        'to': Map<String, dynamic>.from((m?['to'] as Map?) ?? const {}),
      };
      (next[end] as Map)[k] = v;
      e['motion'] = next;
    }

    const presets = <(String, Map<String, Map<String, double>>?)>[
      ('Still', null),
      ('Push in', {'to': {'zoom': 1.25}}),
      ('Pull out', {'from': {'zoom': 1.25}}),
      ('Slide left', {'from': {'zoom': 1.2, 'x': 0.7}, 'to': {'zoom': 1.2, 'x': -0.7}}),
      ('Slide right', {'from': {'zoom': 1.2, 'x': -0.7}, 'to': {'zoom': 1.2, 'x': 0.7}}),
      ('Slide up', {'from': {'zoom': 1.2, 'y': 0.6}, 'to': {'zoom': 1.2, 'y': -0.6}}),
      ('Slide down', {'from': {'zoom': 1.2, 'y': -0.6}, 'to': {'zoom': 1.2, 'y': 0.6}}),
    ];
    String z(double v) => '${v.toStringAsFixed(2)}x';
    // where the picture is moved to: x -1 is as far left as it can go, +1 right; y -1 up, +1 down
    String px(double v) => v == 0 ? 'centre' : (v < 0 ? '${(-v * 100).round()}% left' : '${(v * 100).round()}% right');
    String py(double v) => v == 0 ? 'centre' : (v < 0 ? '${(-v * 100).round()}% up' : '${(v * 100).round()}% down');
    return [
      const Text(
        'The picture starts framed one way and ends framed another, over as long as it shows, at an even pace. Left / right and '
        'up / down move the picture itself, and only have room to move when it is zoomed in. Going out under a dissolve it '
        'keeps the framing it ended with. For anything else (a hold then a move, easing, a move on a video) use the Zoom and '
        'pan effect.',
        style: TextStyle(color: Kc.muted, fontSize: 12),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final (label, mv) in presets)
            ActionChip(
              label: Text(label),
              onPressed: () => onEdit(() {
                if (mv == null) {
                  e.remove('motion');
                } else {
                  e['motion'] = {'from': {...?mv['from']}, 'to': {...?mv['to']}};
                }
              }),
            ),
        ],
      ),
      const SizedBox(height: 8),
      const Text('Start', style: TextStyle(fontWeight: FontWeight.w600)),
      _slider('Zoom', get('from', 'zoom', 1), 0.2, 4, (v) => set('from', 'zoom', v), show: z),
      _slider('Picture left / right', get('from', 'x', 0), -1, 1, (v) => set('from', 'x', v), show: px),
      _slider('Picture up / down', get('from', 'y', 0), -1, 1, (v) => set('from', 'y', v), show: py),
      const SizedBox(height: 8),
      const Text('End', style: TextStyle(fontWeight: FontWeight.w600)),
      _slider('Zoom', get('to', 'zoom', 1), 0.2, 4, (v) => set('to', 'zoom', v), show: z),
      _slider('Picture left / right', get('to', 'x', 0), -1, 1, (v) => set('to', 'x', v), show: px),
      _slider('Picture up / down', get('to', 'y', 0), -1, 1, (v) => set('to', 'y', v), show: py),
    ];
  }

  /// Everything a words cue can say about how it looks and moves (what the Guide's words panel can set).
  static final _wordsKeys = WordsLook().toJson().keys.toSet();

  /// What isn't covered by the controls of the panels: shown as plain fields.
  List<Widget> _rest(Map<String, dynamic> e) {
    final keys = [
      for (final k in e.keys)
        if (!_handled.contains(k) && !(k == 's' && e['type'] == 'ramp')) k,
    ];
    return [for (final k in keys) ..._fieldsFor(e, k)];
  }

  // ------------------------------------------------------------------ the controls
  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    void Function(double) set, {
    int? divisions,
    String Function(double)? show,
  }) {
    final v = value.clamp(min, max).toDouble();
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(label, style: const TextStyle(color: Kc.muted, fontSize: 12)),
              const Spacer(),
              Text(show?.call(v) ?? v.toStringAsFixed(2), style: const TextStyle(color: Kc.muted, fontSize: 12)),
            ],
          ),
          Slider(
            value: v,
            min: min,
            max: max,
            divisions: divisions,
            onChangeStart: (_) => liveStart(),
            onChanged: (x) => live(() => set(double.parse(x.toStringAsFixed(3)))),
            onChangeEnd: (_) => liveEnd(),
          ),
        ],
      ),
    );
  }

  Widget _toggle(String label, bool value, void Function(bool) set) => SwitchListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    value: value,
    onChanged: (v) => onEdit(() => set(v)),
  );

  /// A colour as a swatch to click.
  Widget _colour(String label, int rgb, void Function(int) set) => Builder(
    builder: (context) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Text(label, style: const TextStyle(color: Kc.muted)),
          const SizedBox(width: 12),
          InkWell(
            onTap: () async {
              final c = await pickColor(context, rgb);
              if (c != null) onEdit(() => set(c));
            },
            child: Container(
              width: 72,
              height: 28,
              decoration: BoxDecoration(
                color: Color(0xFF000000 | rgb),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: Kc.line),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text('#${rgb.toRadixString(16).padLeft(6, '0')}', style: const TextStyle(color: Kc.dim)),
        ],
      ),
    ),
  );

  static int _rgbOf(Object? v, int or) =>
      v is num ? v.toInt() & 0xFFFFFF : int.tryParse('$v'.replaceAll('#', ''), radix: 16) ?? or;

  double _n(Map<String, dynamic> e, String k, double or) => (e[k] as num?)?.toDouble() ?? or;

  // ------------------------------------------------------------------ words
  /// Changes how the words look with [change] (a preset, say) and puts all of it back on the cue.
  void _applyLook(void Function(WordsLook) change) => onEdit(() {
    final l = WordsLook.fromJson(clip.cue);
    change(l);
    clip.cue.addAll(l.toJson());
  });

  Widget _chips(String label, List<(String, String)> options, String value, void Function(String) set) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(color: Kc.muted, fontSize: 12)),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final o in options)
              ChoiceChip(label: Text(o.$2), selected: o.$1 == value, onSelected: (_) => onEdit(() => set(o.$1))),
          ],
        ),
      ],
    ),
  );

  List<Widget> _wordsText(Map<String, dynamic> e) => [
    WordsTextBox(
      key: ObjectKey(e),
      text: '${e['text'] ?? ''}',
      lines: 6,
      changed: (v) {
        if (v != e['text']) onEdit(() => e['text'] = v);
      },
    ),
    const Text('Quick styles', style: TextStyle(color: Kc.muted, fontSize: 12)),
    const SizedBox(height: 4),
    Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final (label, f) in <(String, void Function(WordsLook))>[
          ('Plain', (x) => x.plain()),
          ('Whisper', (x) => x.whisper()),
          ('Shout', (x) => x.shout()),
        ])
          ActionChip(label: Text(label), onPressed: () => _applyLook(f)),
      ],
    ),
    const SizedBox(height: 8),
    FilledButton.tonalIcon(
      onPressed: () => _applyLook((l) {
        l.terminal();
        if (l.typeSound == 'off') l.typeSound = 'tick'; // typed text with a sound, to start with
      }),
      icon: const Icon(Icons.terminal),
      label: const Text('Make it terminal text'),
    ),
    const Padding(
      padding: EdgeInsets.only(top: 6),
      child: Text(
        'Terminal text is green on black in a monospace font, with a glow, scanlines and a blinking cursor, and types '
        'itself out with a soft tick for each letter. Each part can be changed in the panels above.',
        style: TextStyle(color: Kc.dim, fontSize: 12),
      ),
    ),
  ];

  /// The lines typed on to a words clip after it starts (its `words_append` cues), in time order.
  List<Map<String, dynamic>> _added() => [
    for (final s in clip.subs)
      if (s['type'] == 'words_append') s,
  ];

  /// Lines that are typed on after the words appear, one at its own time, as a terminal prints them. They are cues of their own in
  /// the recording (`words_append`), shown on the clip as ticks.
  List<Widget> _wordsMore(Map<String, dynamic> e) {
    final lines = _added();
    String sec(num v) => v.toDouble().toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
    final end = clip.length;
    return [
      const Text(
        'Lines typed on after the words appear, each at its own time, like a terminal printing. The first line is in the Text panel.',
        style: TextStyle(color: Kc.muted, fontSize: 12),
      ),
      const SizedBox(height: 8),
      FilledButton.tonalIcon(
        onPressed: () => onEdit(() {
          final last = lines.isEmpty ? 0.0 : (lines.last['t'] as num).toDouble();
          final next = end == null ? last + 2 : math.min(last + 2, math.max(end - 0.5, 0.0));
          clip.subs
            ..add({
              'type': 'words_append',
              'layer': e['layer'] ?? 0,
              'text': 'More words',
              'pause': 0.0,
              'newline': true,
              't': double.parse(next.toStringAsFixed(3)),
            })
            ..sort((a, b) => (a['t'] as num).compareTo(b['t'] as num));
        }),
        icon: const Icon(Icons.add),
        label: const Text('Add a line'),
      ),
      const SizedBox(height: 8),
      for (final s in lines)
        Card(
          key: ObjectKey(s),
          margin: const EdgeInsets.only(bottom: 8),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'At ${sec((s['t'] as num))} s into the clip (${clock(clip.start + (s['t'] as num).toDouble())})',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Remove this line',
                      icon: const Icon(Icons.delete_outline, size: 20),
                      onPressed: () => onEdit(() => clip.subs.remove(s)),
                    ),
                  ],
                ),
                WordsTextBox(
                  key: ObjectKey(s),
                  text: '${s['text'] ?? ''}',
                  lines: 3,
                  changed: (v) {
                    if (v != s['text']) onEdit(() => s['text'] = v);
                  },
                ),
                _field('Comes at (seconds into the clip)', sec(s['t'] as num), (v) {
                  final n = double.tryParse(v);
                  if (n != null && n >= 0 && n != s['t']) {
                    onEdit(() {
                      s['t'] = double.parse(n.toStringAsFixed(3));
                      clip.subs.sort((a, b) => (a['t'] as num).compareTo(b['t'] as num));
                    });
                  }
                }),
                _field('Wait before typing it (seconds)', sec(((s['pause'] as num?) ?? 2)), (v) {
                  final n = double.tryParse(v);
                  if (n != null && n >= 0) onEdit(() => s['pause'] = n);
                }),
                _toggle('On a new line', s['newline'] != false, (v) => s['newline'] = v),
              ],
            ),
          ),
        ),
    ];
  }

  List<Widget> _wordsLook(Map<String, dynamic> e) {
    final l = WordsLook.fromJson(e);
    String pct(double v) => '${(v * 100).round()} %';
    return [
      _chips('Font', wordsFonts, l.font, (v) => e['font'] = v),
      _slider('Size', l.size, 0.02, 0.4, (v) => e['size'] = v, show: pct),
      _colour('Colour', l.color, (c) => e['color'] = '#${c.toRadixString(16).padLeft(6, '0')}'),
      _slider('Opacity', l.opacity, 0, 1, (v) => e['opacity'] = v, show: pct),
      Wrap(
        spacing: 8,
        children: [
          for (final (key, label, on) in [
            ('bold', 'Bold', l.bold),
            ('italic', 'Italic', l.italic),
            ('underline', 'Underline', l.underline),
            ('outline', 'Outline', l.outline),
          ])
            FilterChip(label: Text(label), selected: on, onSelected: (v) => onEdit(() => e[key] = v)),
        ],
      ),
    ];
  }

  List<Widget> _wordsSpace(Map<String, dynamic> e) {
    final l = WordsLook.fromJson(e);
    String middle(double v) => v == 0 ? 'middle' : v.toStringAsFixed(2);
    String deg(double v) => '${v.round()}°';
    return [
      _slider('Left / right', l.x, -1, 1, (v) => e['x'] = v, show: middle),
      _slider('Down / up', l.y, -1, 1, (v) => e['y'] = v, show: middle),
      _slider('Depth (0 is as far as the lenses go, 1 is nearest)', l.depth, 0, 1, (v) => e['depth'] = v),
      _slider('Turn', l.yaw, -180, 180, (v) => e['yaw'] = v.roundToDouble(), show: deg),
      _slider('Tilt', l.pitch, -180, 180, (v) => e['pitch'] = v.roundToDouble(), show: deg),
      _slider('Roll', l.roll, -180, 180, (v) => e['roll'] = v.roundToDouble(), show: deg),
    ];
  }

  List<Widget> _wordsMotion(Map<String, dynamic> e) {
    final l = WordsLook.fromJson(e);
    return [
      _chips('How the words move', wordsModes, l.mode, (v) => e['mode'] = v),
      if (l.mode != 'still') _slider('Speed', l.speed, 0, 4, (v) => e['speed'] = v),
      if (l.mode == 'pulse')
        const Text(
          'Pulsing with the beat shows only with the light pulse allowed.',
          style: TextStyle(color: Kc.dim, fontSize: 12),
        ),
    ];
  }

  List<Widget> _wordsEffects(Map<String, dynamic> e) {
    final l = WordsLook.fromJson(e);
    return [
      _chips('Distortion', wordsDistortions, l.distort, (v) => _applyLook((x) => x.setDistortion(v))),
      if (l.distort != 'none') ...[
        _slider('Amount', l.distAmount, 0, 1, (v) => e['dist_amount'] = v),
        _slider('Size of the effect', l.distFreq, 0, 1, (v) => e['dist_freq'] = v),
        _slider('Speed of the effect', l.distSpeed, 0, 4, (v) => e['dist_speed'] = v),
      ],
      const SizedBox(height: 8),
      _toggle('Terminal glow (glow and scanlines)', l.crt, (v) => e['crt'] = v),
    ];
  }

  List<Widget> _wordsTyping(Map<String, dynamic> e) {
    final l = WordsLook.fromJson(e);
    return [
      _toggle('Types itself out, letter by letter', l.typing, (v) => e['typing'] = v),
      if (l.typing) ...[
        _slider(
          'Typing speed',
          l.typeSpeed,
          2,
          120,
          (v) => e['type_speed'] = v.roundToDouble(),
          show: (v) => '${v.round()} letters a second',
        ),
        _chips(
          'Sound of the typing',
          const [
            ('off', 'None'),
            ('tick', 'Data tick'),
            ('scan', 'Scan'),
            ('pulse', 'Pulse'),
            ('fm', 'Cyber'),
            ('blip', 'Blips'),
            ('click', 'Soft clicks'),
          ],
          l.typeSound,
          (v) => e['type_sound'] = v,
        ),
      ],
      _toggle('Blinking cursor', l.cursor, (v) => e['cursor'] = v),
    ];
  }

  // ------------------------------------------------------------------ effects
  List<Widget> _effect(Map<String, dynamic> e) {
    final def = effectDef('${e['effect']}');
    if (def == null) return [Text('An effect this editor does not know: ${e['effect']}')];
    final params = (e['params'] ??= <String, dynamic>{}) as Map<String, dynamic>;
    void set(String key, Object v) => params[key] = v;
    String shown(EffectParam p, double v) =>
        p.kind == ParamKind.whole ? '${v.round()}' : '${v.toStringAsFixed(2)}${p.unit.isEmpty ? '' : ' ${p.unit}'}';
    return [
      Text(def.blurb, style: const TextStyle(color: Kc.muted)),
      if (def.note != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(def.note!, style: const TextStyle(color: Kc.warn, fontSize: 12)),
        ),
      const SizedBox(height: 8),
      for (final p in def.params)
        if (!p.hidden)
          switch (p.kind) {
            ParamKind.flag => _toggle(p.label, (params[p.key] ?? p.start) == true, (v) => set(p.key, v)),
            ParamKind.choice => _choice(
              p.label,
              '${params[p.key] ?? p.start}',
              [for (final c in p.choices) c.$1],
              (x) => onEdit(() => set(p.key, x)),
              labels: {for (final c in p.choices) c.$1: c.$2},
            ),
            ParamKind.whole => _slider(
              p.label,
              ((params[p.key] ?? p.start) as num).toDouble(),
              p.min,
              p.max,
              (v) => set(p.key, v.roundToDouble()),
              divisions: (p.max - p.min).round(),
              show: (v) => shown(p, v),
            ),
            ParamKind.number => _slider(
              p.label,
              ((params[p.key] ?? p.start) as num).toDouble(),
              p.min,
              p.max,
              (v) => set(p.key, v),
              show: (v) => shown(p, v),
            ),
          },
    ];
  }

  List<Widget> _audio(Map<String, dynamic> e) => [
    Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        clip.kind == ClipKind.voice ? 'On the voice track' : 'On the music track',
        style: const TextStyle(color: Kc.muted),
      ),
    ),
    _choice('File', '${e['file']}', {...media, '${e['file']}'}.toList(), (x) => onEdit(() => e['file'] = x)),
    _slider('Volume', _n(e, 'gain', 1), 0, 2, (v) => e['gain'] = v, show: (v) => '${(v * 100).round()} %'),
    _slider(
      'Fades in over',
      _n(e, 'fade_s', 0),
      0,
      10,
      (v) => e['fade_s'] = v,
      show: (v) => '${v.toStringAsFixed(1)} s',
    ),
    _field('Starts this far into the file (seconds)', '${e['from_s'] ?? 0}', (v) {
      final n = double.tryParse(v);
      if (n != null && n >= 0 && n != e['from_s']) onEdit(() => e['from_s'] = n);
    }),
  ];

  /// What a setting can be set to: its range, or null for on or off (or a colour, for color.rgb).
  static const _settingRanges = <String, (double, double)?>{
    'mix.master': (0, 1),
    'mix.voice_vol': (0, 1),
    'mix.voice_pan': (-1, 1),
    'mix.autopan_hz': (0, 10),
    'mix.beats_vol': (0, 1),
    'mix.noise_vol': (0, 1),
    'mix.media_vol': (0, 1),
    'beats.on': null,
    'beats.carrier_hz': (50, 1000),
    'beats.beat_hz': (0.5, 40),
    'beats.glide_s': (0, 30),
    'fx.fade': (0, 1),
    'fx.screen': (0, 1),
    'fx.brightness': (-1, 1),
    'fx.contrast': (0, 3),
    'fx.saturation': (0, 3),
    'fx.vignette': (0, 1),
    'fx.invert': null,
    'fx.mono': null,
    'spiral.amount': (0, 1),
    'spiral.speed': (0, 2),
    'spiral.arms': (1, 12),
    'spiral.twist': (0, 20),
    'spiral.sharp': (0, 1),
    'spiral.hue': (0, 1),
    'spiral.sat': (0, 1),
    'photic.on': null,
    'photic.hz': (1, 30),
    'photic.depth': (0, 1),
    'photic.amount': (0, 1),
    'photic.hue': (0, 1),
    'photic.sat': (0, 1),
    'image.zoom': (0.2, 4),
    'image.x': (-1, 1),
    'image.y': (-1, 1),
    'color.rgb': null,
  };

  List<Widget> _look(Map<String, dynamic> e) {
    final ramp = e['type'] == 'ramp';
    final key = ramp ? 'to' : 'value';
    final path = '${e['path']}';
    final paths = {..._settingRanges.keys, path}.toList()..sort();
    final range = _settingRanges[path];
    final isFlag = _settingRanges.containsKey(path) && range == null && path != 'color.rgb';
    final v = e[key];
    final Widget control;
    if (path == 'color.rgb') {
      control = _colour('Colour', _rgbOf(v, 0), (c) => e[key] = c);
    } else if (isFlag) {
      control = _toggle(ramp ? 'Goes to on' : 'On', v == true || (v is num && v != 0), (x) => e[key] = x);
    } else if (range != null) {
      final whole = path == 'spiral.arms';
      control = _slider(
        ramp ? 'Goes to' : 'Set to',
        v is num ? v.toDouble() : 0,
        range.$1,
        range.$2,
        (x) => e[key] = whole ? x.roundToDouble() : x,
        divisions: whole ? 11 : null,
        show: (x) => whole ? '${x.round()}' : x.toStringAsFixed(2),
      );
    } else {
      control = _field(ramp ? 'Goes to' : 'Set to', '${v ?? ''}', (x) {
        final n = num.tryParse(x);
        if (n != null) onEdit(() => e[key] = n);
      });
    }
    return [
      _choice(
        'Setting',
        path,
        paths,
        (x) => onEdit(() {
          e['path'] = x;
          final r = _settingRanges[x];
          final flag = _settingRanges.containsKey(x) && r == null && x != 'color.rgb';
          e[key] = flag ? true : (previewDefaults[x] ?? r?.$1 ?? 0);
        }),
      ),
      control,
    ];
  }

  List<Widget> _fieldsFor(Map<String, dynamic> e, String k) {
    final v = e[k];
    if (k == 'source' && v is Map) return _source(e, Map<String, dynamic>.from(v));
    if (k == 'transition' && v is Map) {
      final tr = Map<String, dynamic>.from(v);
      final over = doc.transitionAt(clip);
      return [
        _choice(
          over == null ? 'Change by' : 'Transition',
          '${tr['effect'] ?? 'cut'}',
          over == null ? const ['cut', 'fade', 'dissolve'] : const ['dissolve', 'fade', 'cut'],
          (x) => onEdit(() {
            if (over != null && x == 'cut') {
              doc.removeTransition(clip);
            } else if (over != null) {
              doc.setTransition(clip, effect: x);
            } else {
              e[k] = {...tr, 'effect': x};
            }
          }),
          labels: over == null
              ? const {}
              : const {'dissolve': 'Dissolve', 'fade': 'Fade through black', 'cut': 'None (a cut)'},
        ),
        if (over == null)
          _field('Change takes (seconds)', '${tr['s'] ?? 0}', (x) {
            final n = double.tryParse(x);
            if (n != null && n >= 0 && n <= 60) onEdit(() => e[k] = {...tr, 'effect': tr['effect'], 's': n});
          })
        else
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'Lasts as long as this overlaps the picture before it. Drag the edges of the transition on the timeline, or click it.',
              style: TextStyle(color: Kc.dim, fontSize: 12),
            ),
          ),
      ];
    }
    if (k == 'v' && e['type'] == 'toys' && v is String) return _toys(e, v);
    if (k == 'track' && v is String) return const [];
    if (k == 'file' && v is String) {
      return [
        _choice('File', v, {...media, v}.toList(), (x) => onEdit(() => e[k] = x)),
      ];
    }
    return [
      switch (e[k]) {
        final bool b => SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(k),
          value: b,
          onChanged: (v) => onEdit(() => e[k] = v),
        ),
        final num n => _field(k, '$n', (v) {
          final x = num.tryParse(v);
          if (x != null && x != n) onEdit(() => e[k] = x);
        }),
        final String s => _field(k, s, (v) {
          if (v != s) onEdit(() => e[k] = v);
        }),
        final other => _field(k, jsonEncode(other), (v) {
          try {
            final x = jsonDecode(v);
            if (x is Map || x is List) onEdit(() => e[k] = x);
          } on FormatException {
            // not valid yet: wait
          }
        }, lines: 3),
      },
    ];
  }

  /// An E-stim clip: two levels (a share of what the wearer accepts), the preset and the effect. At its end the box
  /// lets down to zero on the wearer's own ramp.
  List<Widget> _estim(Map<String, dynamic> e) {
    final b = base64Decode('${e['v']}');
    if (b.length < 5 || b[0] != OthersCommand.estimSet) return [Text(ToyCue.parse('${e['v']}').summary)];
    void put(int a, int bb, int preset, int effect) =>
        e['v'] = base64Encode(OthersCommand.setEstim(levelA: a, levelB: bb, preset: preset, effect: effect).what);
    final presets = _estimPresets ?? const <EstimPreset>[];
    final byMode = {for (final p in presets) '${p.mk312Mode}': p.name};
    final mode = '${b[3]}';
    return [
      const Text(
        'Plays on the wearer\'s own E-stim box, as a share of what they accept: 100 is the most they set for themselves, '
        'and it climbs at their own limit. It only plays if they ticked "Use my toys" and have you on their E-stim list; '
        'their own STOP always wins, and pauses the recording. A stop of the Vibe toys leaves it alone; it lets down to zero when the clip ends.',
        style: TextStyle(color: Kc.muted, fontSize: 12),
      ),
      const SizedBox(height: 8),
      _slider('Level A', b[1].toDouble(), 0, 100, (x) => put(x.round(), b[2], b[3], b[4]), divisions: 100, show: (x) => '${x.round()} %'),
      _slider('Level B', b[2].toDouble(), 0, 100, (x) => put(b[1], x.round(), b[3], b[4]), divisions: 100, show: (x) => '${x.round()} %'),
      _choice(
        'Preset',
        mode,
        ['0', ...byMode.keys, if (b[3] != 0 && !byMode.containsKey(mode)) mode],
        (x) => onEdit(() => put(b[1], b[2], int.parse(x), b[4])),
        labels: {'0': 'Keep the one playing', ...byMode, if (!byMode.containsKey(mode)) mode: 'Mode $mode'},
      ),
      _slider('Effect', b[4].toDouble(), 0, 255, (x) => put(b[1], b[2], b[3], x.round()), divisions: 255, show: (x) => '${x.round()}'),
    ];
  }

  List<Widget> _toys(Map<String, dynamic> e, String v) {
    final c = ToyCue.parse(v);
    if (c.kind == ToyKind.stop) return [const Text('Stops the vibrating toys (not the E-stim box).', style: TextStyle(color: Kc.muted))];
    if (c.kind != ToyKind.set) {
      return [Text(c.summary, style: const TextStyle(color: Kc.muted))];
    }
    void put(ToyCue n) => onEdit(() => e['v'] = n.encode());
    ToyCue with_({int? mask, List<int>? levels, int? speed, Object? pattern = _keep}) => ToyCue.set(
      mask ?? c.mask,
      levels ?? c.levels,
      speed: speed ?? c.speed,
      react: c.react,
      builtIn: identical(pattern, _keep) ? c.builtIn : pattern as String?,
      hash: identical(pattern, _keep) ? c.hash : null,
    );
    // The patterns to choose from: the built-in ones, then the library's (favourites first), and the one
    // the cue has if the library doesn't.
    final lib = PatternLibrary.instance;
    final mine = [...?lib?.entries.where((x) => x.favourite), ...?lib?.entries.where((x) => !x.favourite)];
    final labels = {for (final x in mine) 'lib:${x.hash}': x.pattern.name};
    if (c.custom && !labels.containsKey('lib:${c.hashHex}')) {
      labels['lib:${c.hashHex}'] = 'A pattern not in the library (${c.hashHex!.substring(0, 8)})';
    }
    void choose(String x) {
      if (x.startsWith('lib:')) {
        final entry = lib?.byHash(x.substring(4));
        if (entry == null) return;
        onEdit(() {
          e['v'] = ToyCue.set(c.mask, c.levels, speed: c.speed, react: c.react, hash: entry.pattern.hash).encode();
          if (!doc.parts.any((p) => ToyParts.partOf(p) == entry.pattern.hashHex)) {
            doc.parts.addAll([
              for (final c in ToyParts.cuesFor(entry.pattern, 0)) {...c}..remove('t'),
            ]);
          }
        });
      } else {
        put(with_(pattern: x == 'None' ? null : x));
      }
    }

    return [
      const Text('Toy channels (V1 to V6, as the Vessel has their toys mapped)', style: TextStyle(color: Kc.muted)),
      for (var i = 0; i < OthersCommand.vibeChannels; i++)
        Row(
          children: [
            Checkbox(
              value: c.mask & (1 << i) != 0,
              onChanged: (x) => put(with_(mask: x == true ? c.mask | (1 << i) : c.mask & ~(1 << i))),
            ),
            SizedBox(width: 32, child: Text('V${i + 1}')),
            Expanded(
              child: Slider(
                value: c.levels[i].toDouble(),
                max: OthersCommand.levelTop.toDouble(),
                divisions: OthersCommand.levelTop,
                label: '${c.levels[i]}',
                onChanged: c.mask & (1 << i) == 0 ? null : (x) => put(with_(levels: [...c.levels]..[i] = x.round())),
              ),
            ),
            SizedBox(width: 24, child: Text('${c.levels[i]}')),
          ],
        ),
      _choice(
        'Pattern',
        c.custom ? 'lib:${c.hashHex}' : (c.builtIn ?? 'None'),
        ['None', ...builtInPatterns, ...labels.keys],
        choose,
        labels: labels,
      ),
      if (c.builtIn != null || c.custom)
        _field('Pattern speed (25 to 300 %)', '${c.speed}', (x) {
          final n = int.tryParse(x);
          if (n != null && n >= 25 && n <= 300) put(with_(speed: n));
        }),
    ];
  }

  static const _keep = Object();

  List<Widget> _source(Map<String, dynamic> e, Map<String, dynamic> src) {
    void put(Map<String, dynamic> m) => onEdit(() => e['source'] = m);
    final kind = '${src['kind']}';
    return [
      Text(switch (kind) {
        'color' => 'A colour',
        'black' => 'Black',
        'image' => 'A picture',
        _ => 'A video',
      }, style: const TextStyle(color: Kc.muted)),
      if (kind == 'color')
        // a swatch that opens the Guide's colour picker (palette, spectrum, hex and red, green and blue)
        _colour('Colour', _rgbOf(src['rgb'], 0), (c) => e['source'] = {...src, 'rgb': c}),
      if (kind == 'image' || kind == 'file') ...[
        _choice('File', '${src['file']}', {...media, '${src['file']}'}.toList(), (x) => put({...src, 'file': x})),
        _choice(
          'Made for',
          '${src['layout'] ?? 'mono'}',
          const ['mono', 'sbs', 'hsbs', 'tb', 'htb', 'eq', 'eqtb', 'eqsbs', 'eq180', 'eq180tb', 'eq180sbs'],
          (x) => put({
            ...src,
            'layout': x,
            // the 360 settings only mean something on a 360 picture
            if (!x.startsWith('eq')) ...{'heading_yaw': null, 'heading_pitch': null, 'carry_yaw': null, 'carry_pitch': null},
          }..removeWhere((k, v) => v == null)),
          labels: const {
            'mono': 'The same in both eyes',
            'sbs': 'Side by side',
            'hsbs': 'Half side by side',
            'tb': 'Top and bottom',
            'htb': 'Half top and bottom',
            'eq': '360° picture (head tracking)',
            'eqtb': 'Stereo 360°, top and bottom',
            'eqsbs': 'Stereo 360°, side by side',
            'eq180': '180° picture (head tracking)',
            'eq180tb': 'Stereo 180°, top and bottom',
            'eq180sbs': 'Stereo 180°, side by side',
          },
        ),
      ],
      if ((kind == 'image' || kind == 'file') && '${src['layout']}'.startsWith('eq')) ...[
        _slider(
          'Action: left / right',
          ((src['heading_yaw'] as num?) ?? 0).toDouble(),
          -180,
          180,
          (x) => e['source'] = {...(e['source'] as Map).cast<String, dynamic>(), 'heading_yaw': x},
          show: (v) => '${v.round()}°',
        ),
        _slider(
          'Action: up / down',
          ((src['heading_pitch'] as num?) ?? 0).toDouble(),
          -90,
          90,
          (x) => e['source'] = {...(e['source'] as Map).cast<String, dynamic>(), 'heading_pitch': x},
          show: (v) => '${v.round()}°',
        ),
        _toggle(
          'Keep where they were looking, sideways',
          src['carry_yaw'] == true,
          (x) => e['source'] = {...(e['source'] as Map).cast<String, dynamic>(), 'carry_yaw': x},
        ),
        _toggle(
          'Keep where they were looking, up and down',
          src['carry_pitch'] != false,
          (x) => e['source'] = {...(e['source'] as Map).cast<String, dynamic>(), 'carry_pitch': x},
        ),
      ],
      if (kind == 'file') ...[
        _field('Start the video at (seconds in)', '${src['from_s'] ?? 0}', (x) {
          final n = double.tryParse(x);
          if (n != null && n >= 0) put({...src, 'from_s': n});
        }),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Loop'),
          value: src['loop'] == true,
          onChanged: (x) => put({...src, 'loop': x}),
        ),
      ],
    ];
  }

  Widget _choice(
    String label,
    String value,
    List<String> options,
    void Function(String) changed, {
    Map<String, String> labels = const {},
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: DropdownButtonFormField<String>(
      initialValue: options.contains(value) ? value : null,
      decoration: InputDecoration(labelText: label),
      isExpanded: true,
      items: [
        for (final o in options)
          DropdownMenuItem(
            value: o,
            child: Text(labels[o] ?? o.split('/').last, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (x) {
        if (x != null && x != value) changed(x);
      },
    ),
  );

  Widget _field(String label, String value, void Function(String) changed, {int lines = 1}) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: TextFormField(
      initialValue: value,
      decoration: InputDecoration(labelText: label),
      maxLines: lines,
      onChanged: changed,
      inputFormatters: lines == 1 && RegExp(r'^(Start|Lasts|Fade)').hasMatch(label)
          ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))]
          : null,
    ),
  );
}
