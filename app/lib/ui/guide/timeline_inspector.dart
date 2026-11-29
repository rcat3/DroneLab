import 'dart:convert';

import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';

import '../../comm/hivesight_clips.dart';
import '../../comm/hivesight_preview_state.dart' show previewDefaults;
import '../../comm/hivesight_toy_cue.dart';
import '../../comm/hivesight_words.dart' show wordsFonts, wordsModes;
import '../../comm/patterns.dart' show PatternLibrary, builtInPatterns;
import '../../comm/board_protocol.dart' show OthersCommand;
import '../theme.dart';
import 'color_picker.dart';
import 'timeline_util.dart';

/// The fields of one clip: when it starts, how long it lasts and each of its settings, changed as typed.
class Inspector extends StatelessWidget {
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

  static const _names = {
    ClipKind.look: 'A setting',
    ClipKind.visual: 'Picture or video',
    ClipKind.words: 'Words',
    ClipKind.music: 'Music',
    ClipKind.voice: 'Voice',
    ClipKind.toys: 'Toys',
  };

  @override
  Widget build(BuildContext context) {
    final e = clip.cue;
    final point = clip.kind == ClipKind.look && e['type'] == 'set';
    final noEnd = clip.kind == ClipKind.voice; // the format can't stop a voice: it plays its file
    final fades = clip.kind == ClipKind.words || clip.kind == ClipKind.music || clip.kind == ClipKind.toys;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(_names[clip.kind]!, style: const TextStyle(color: Kc.muted, fontSize: 12)),
        Text(cueSummary(e), style: const TextStyle(fontSize: 16), maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 8),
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
        if (fades && clip.length != null)
          _field(
            clip.kind == ClipKind.toys ? 'Fade out over (seconds, 0 is a cut)' : 'Fades out over (seconds)',
            '${clip.fadeOut}',
            (v) {
              final n = double.tryParse(v);
              if (n != null && n >= 0 && n != clip.fadeOut) onEdit(() => clip.fadeOut = n);
            },
          ),
        ..._kindFields(e),
        ..._rest(e),
      ],
    );
  }

  /// The keys a kind of clip has proper controls for (the rest are shown as plain fields).
  Set<String> get _handled => switch (clip.kind) {
    ClipKind.words => {
      'type', 'layer', 'text', 'font', 'size', 'color', 'opacity', 'fade', 'x', 'y', 'depth', 'bold', 'italic', //
      'underline', 'outline', 'mode', 'speed', 'typing', 'type_speed',
    },
    ClipKind.music || ClipKind.voice => {'type', 'track', 'file', 'gain', 'from_s', 'fade_s'},
    ClipKind.look => {'type', 'path', 'value', 'to', 's'},
    _ => {'type', 'layer', 's'},
  };

  /// What isn't covered by the controls above: words keep these under "More", the others show them as they are.
  List<Widget> _rest(Map<String, dynamic> e) {
    final keys = [
      for (final k in e.keys)
        if (!_handled.contains(k) && !(k == 's' && e['type'] == 'ramp')) k,
    ];
    if (keys.isEmpty) return const [];
    final fields = [for (final k in keys) ..._fieldsFor(e, k)];
    if (clip.kind != ClipKind.words) return fields;
    return [
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('More', style: TextStyle(color: Kc.muted)),
        children: fields,
      ),
    ];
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

  List<Widget> _kindFields(Map<String, dynamic> e) => switch (clip.kind) {
    ClipKind.words => _words(e),
    ClipKind.music || ClipKind.voice => _audio(e),
    ClipKind.look => _look(e),
    _ => const [],
  };

  double _n(Map<String, dynamic> e, String k, double or) => (e[k] as num?)?.toDouble() ?? or;

  List<Widget> _words(Map<String, dynamic> e) {
    String pct(double v) => '${(v * 100).round()} %';
    String middle(double v) => v == 0 ? 'middle' : v.toStringAsFixed(2);
    String secs(double v) => '${v.toStringAsFixed(1)} s';
    return [
      _field('Words', '${e['text'] ?? ''}', (v) {
        if (v != e['text']) onEdit(() => e['text'] = v);
      }, lines: 3),
      _choice(
        'Font',
        '${e['font'] ?? 'sans'}',
        [for (final f in wordsFonts) f.$1],
        (x) => onEdit(() => e['font'] = x),
        labels: {for (final f in wordsFonts) f.$1: f.$2},
      ),
      _slider('Size', _n(e, 'size', 0.12), 0.02, 0.5, (v) => e['size'] = v, show: pct),
      _colour('Colour', _rgbOf(e['color'], 0xFFFFFF), (c) => e['color'] = '#${c.toRadixString(16).padLeft(6, '0')}'),
      _slider('Opacity', _n(e, 'opacity', 1), 0, 1, (v) => e['opacity'] = v, show: pct),
      Wrap(
        spacing: 8,
        children: [
          for (final (key, label) in const [
            ('bold', 'Bold'),
            ('italic', 'Italic'),
            ('underline', 'Underline'),
            ('outline', 'Outline'),
          ])
            FilterChip(label: Text(label), selected: e[key] == true, onSelected: (v) => onEdit(() => e[key] = v)),
        ],
      ),
      const SizedBox(height: 8),
      _slider('Across', _n(e, 'x', 0), -1, 1, (v) => e['x'] = v, show: middle),
      _slider('Up', _n(e, 'y', 0), -1, 1, (v) => e['y'] = v, show: middle),
      _slider('Depth (far to near)', _n(e, 'depth', 0), 0, 1, (v) => e['depth'] = v),
      _slider('Fades in over', _n(e, 'fade', 1), 0, 10, (v) => e['fade'] = v, show: secs),
      _choice(
        'Moves',
        '${e['mode'] ?? 'still'}',
        [for (final m in wordsModes) m.$1],
        (x) => onEdit(() => e['mode'] = x),
        labels: {for (final m in wordsModes) m.$1: m.$2},
      ),
      if ((e['mode'] ?? 'still') != 'still') _slider('Speed', _n(e, 'speed', 0.5), 0, 2, (v) => e['speed'] = v),
      _toggle('Types itself out', e['typing'] == true, (v) => e['typing'] = v),
      if (e['typing'] == true)
        _slider(
          'Typing speed',
          _n(e, 'type_speed', 25),
          5,
          100,
          (v) => e['type_speed'] = v.roundToDouble(),
          show: (v) => '${v.round()} letters a second',
        ),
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

  List<Widget> _toys(Map<String, dynamic> e, String v) {
    final c = ToyCue.parse(v);
    if (c.kind == ToyKind.stop) return [const Text('Stops every toy.', style: TextStyle(color: Kc.muted))];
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
        _field(
          'Colour (#rrggbb)',
          '#${(((src['rgb'] as num?) ?? 0).toInt() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
          (x) {
            final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(x.trim());
            if (m != null) put({...src, 'rgb': int.parse(m.group(1)!, radix: 16)});
          },
        ),
      if (kind == 'image' || kind == 'file') ...[
        _choice('File', '${src['file']}', {...media, '${src['file']}'}.toList(), (x) => put({...src, 'file': x})),
        _choice(
          'Made for',
          '${src['layout'] ?? 'mono'}',
          const ['mono', 'sbs', 'hsbs', 'tb', 'htb'],
          (x) => put({...src, 'layout': x}),
          labels: const {
            'mono': 'The same in both eyes',
            'sbs': 'Side by side',
            'hsbs': 'Half side by side',
            'tb': 'Top and bottom',
            'htb': 'Half top and bottom',
          },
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
