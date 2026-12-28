/// Small helpers the timeline editor's parts share.
library;

import '../../comm/hivesight_clips.dart' show Clip, ClipKind;
import '../../comm/hivesight_effects.dart';
import '../../comm/hivesight_toy_cue.dart';

/// What a media file is, by its name: 'image', 'video' or 'sound' (null: not one the Vessel plays).
String? mediaKindOf(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  if (const ['png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp'].contains(ext)) return 'image';
  if (const ['mp4', 'm4v', 'mov', 'mkv', 'webm', '3gp'].contains(ext)) return 'video';
  if (const ['ogg', 'opus', 'mp3', 'm4a', 'aac', 'wav', 'flac'].contains(ext)) return 'sound';
  return null;
}

/// Words for [e], one line.
String cueSummary(Map<String, dynamic> e) {
  String fmt(Object? v) => v is num ? (v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2)) : '$v';
  return switch (e['type']) {
    'set' => '${e['path']} = ${fmt(e['value'])}',
    'ramp' => '${e['path']} to ${fmt(e['to'])} over ${fmt(e['s'])} s',
    'words' => 'Words: "${e['text']}"',
    'words_append' => 'More words: "${e['text']}"',
    'words_clear' => 'Clear the words',
    'picture' => switch ((e['source'] as Map?)?['kind']) {
      'color' => 'Colour',
      'black' => 'Black',
      final k => '${k == 'file' ? 'Video' : 'Picture'} ${(e['source'] as Map?)?['file'] ?? ''}'.trim() + (e['motion'] is Map ? ' (moves)' : ''),
    },
    'video' =>
      e['paused'] == null
          ? 'Video: jump to ${fmt(e['seek'])} s'
          : (e['paused'] == true ? 'Video: pause' : 'Video: play'),
    'audio' => 'Start ${e['track']}: ${e['file']}',
    'audio_stop' => 'Stop ${e['track']}',
    'audio_ctl' =>
      (e['paused'] == null
          ? 'Jump ${e['track']} to ${fmt(e['seek'])} s'
          : '${e['paused'] == true ? 'Pause' : 'Resume'} ${e['track']}'),
    'effect' => effectSummary(e),
    'toys' => ToyCue.parse('${e['v']}').summary,
    'end' => 'The end',
    final t => '$t',
  };
}

String formatBytes(int b) => b < 1 << 20
    ? '${(b / 1024).ceil()} KB'
    : b < 1 << 30
    ? '${(b / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(b / (1 << 30)).toStringAsFixed(2)} GB';

String clock(double s) => '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';

/// A time somebody typed ("1:05.5", "65.5", "1:02:03") as seconds, or null if it isn't one.
double? parseClock(String text) {
  final parts = text.trim().split(':');
  if (parts.isEmpty || parts.length > 3 || parts.any((p) => p.isEmpty)) return null;
  var total = 0.0;
  for (final p in parts) {
    final v = double.tryParse(p);
    if (v == null || v < 0) return null;
    total = total * 60 + v;
  }
  return total;
}

/// An effect in a few words: "Spiral (60 %)", "Binaural beats 6 Hz".
String effectSummary(Map<String, dynamic> e) {
  final def = effectDef('${e['effect']}');
  if (def == null) return 'Effect ${e['effect']}';
  final params = (e['params'] as Map?) ?? const {};
  double v(String key) => ((params[key] ?? def.param(key)?.start) as num?)?.toDouble() ?? 0;
  String pct(double x) => '${(x * 100).round()} %';
  return switch (def.id) {
    'spiral' => '${def.label} (${pct(v('spiral.amount'))})',
    'beats' => '${def.label} ${v('beats.beat_hz').toStringAsFixed(1)} Hz',
    'noise' => '${def.param('beats.bg_color')!.choices.firstWhere((c) => c.$1 == (params['beats.bg_color'] ?? 'engine'), orElse: () => ('', def.label)).$2} (${pct(v('mix.noise_vol'))})',
    'photic' => '${def.label} (${pct(v('photic.amount'))})',
    'dim' => 'Dim to ${pct(v('fx.fade'))}',
    'zoom' => 'Zoom ×${v('image.zoom').toStringAsFixed(1)}',
    _ => def.label,
  };
}

/// A recording's title without any "(edited)" the editor put on the end (however many times): what a copy is named from.
String titleWithoutEdited(String title) =>
    title.replaceAll(RegExp(r'(\s*\(edited\))+\s*$', caseSensitive: false), '').trim();

/// Words for a clip, one line: [cueSummary] of its cue, but a words clip that has lines typed on to it later says all of them.
String clipSummary(Clip c) {
  final base = cueSummary(c.cue);
  // a Dim that goes to black and comes back, or goes and stays, is what it is for: a fade in, a fade out, a dip
  if (c.kind == ClipKind.effect && c.cue['effect'] == 'dim') {
    final left = (((c.cue['params'] as Map?)?['fx.fade']) as num?)?.toDouble() ?? 0;
    String s(double v) => v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    if (left < 0.001) {
      if (c.inFade > 0 && c.fadeOut > 0) return 'Dip to black (${s(c.inFade)} s in, ${s(c.fadeOut)} s out)';
      if (c.fadeOut > 0) return 'Fade in from black (${s(c.fadeOut)} s)';
      if (c.inFade > 0) return 'Fade out to black (${s(c.inFade)} s)';
      return 'Black';
    }
  }
  if (c.kind != ClipKind.words) return base;
  final more = [
    for (final s in c.subs)
      if (s['type'] == 'words_append') '${s['text']}',
  ];
  if (more.isEmpty) return base;
  return 'Words: "${['${c.cue['text']}', ...more].join(' / ')}"';
}
