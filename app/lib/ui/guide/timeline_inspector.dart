import 'dart:convert';

import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';

import '../../comm/hivesight_clips.dart';
import '../../comm/hivesight_toy_cue.dart';
import '../../comm/patterns.dart' show PatternLibrary, builtInPatterns;
import '../../comm/board_protocol.dart' show OthersCommand;
import '../theme.dart';
import 'timeline_util.dart';

/// The fields of one clip: when it starts, how long it lasts and each of its settings, changed as typed.
class Inspector extends StatelessWidget {
  final ClipDoc doc;
  final Clip clip;
  final Set<String> media;
  final void Function(void Function()) onEdit;
  const Inspector({super.key, required this.doc, required this.clip, required this.media, required this.onEdit});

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
        for (final k in e.keys.where((k) => !const {'type', 'layer'}.contains(k) && !(k == 's' && e['type'] == 'ramp')))
          ..._fieldsFor(e, k),
      ],
    );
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
    if (k == 'track' && v is String) {
      return [
        _choice('Track', v, const ['music', 'voice'], (x) => onEdit(() => e[k] = x)),
      ];
    }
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
