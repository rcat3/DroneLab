/// The sender's settings tree, apart from the network: setting one value or
/// many, and what a voice preset comes to. A port of tools/hivesight-sender/
/// settings.py (the Linux sender's), over the same tree: its defaults come
/// from assets/hivesight/sender_defaults.json, which export_defaults.py
/// writes from the Python's, so the two can't drift apart unseen.
library;

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// The tree's defaults and the voice presets.
class SenderDefaults {
  final Map<String, dynamic> tree;
  final Map<String, Map<String, dynamic>> presets;
  final Set<String> voiceMicKeys;
  final List<String> sceneSections;

  /// The Python sender's commands with their fields and scopes (what the Guide API checks cues against).
  final List<Map<String, dynamic>> commands;
  const SenderDefaults(this.tree, this.presets, this.voiceMicKeys, this.sceneSections, [this.commands = const []]);

  static SenderDefaults parse(String json) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    return SenderDefaults(
      Map<String, dynamic>.from(j['defaults'] as Map),
      {for (final e in (j['presets'] as Map).entries) e.key as String: Map<String, dynamic>.from(e.value as Map)},
      {for (final k in j['voice_mic_keys'] as List) k as String},
      [for (final s in j['scene_sections'] as List) s as String],
      [for (final c in j['commands'] as List? ?? const []) Map<String, dynamic>.from(c as Map)],
    );
  }

  static Future<SenderDefaults> load() async => parse(await rootBundle.loadString('assets/hivesight/sender_defaults.json'));

  /// A copy of the tree to change.
  Map<String, dynamic> freshTree() => deepCopy(tree) as Map<String, dynamic>;

  Map<String, dynamic> get voice => tree['voice'] as Map<String, dynamic>;

  /// What each preset comes to (see [presetValues]).
  Map<String, Map<String, dynamic>> get resolvedPresets => {
    for (final e in presets.entries) e.key: presetValues(e.value, voice, voiceMicKeys),
  };
}

Object? deepCopy(Object? v) => v is Map
    ? <String, dynamic>{for (final e in v.entries) '${e.key}': deepCopy(e.value)}
    : v is List
    ? [for (final x in v) deepCopy(x)]
    : v;

/// The value at [path] ("section.key"), or throws.
Object? getPath(Map<String, dynamic> tree, String path) {
  Object? node = tree;
  for (final k in path.split('.')) {
    if (node is! Map || !node.containsKey(k)) throw ArgumentError('no setting $path');
    node = node[k];
  }
  return node;
}

/// Set [path] to [value], made the type of what's there so a slider's "0.5" string can't sneak in;
/// returns what was set. Throws for a setting that isn't there.
Object setPath(Map<String, dynamic> tree, String path, Object? value) {
  final parts = path.split('.');
  Object? node = tree;
  for (final k in parts.take(parts.length - 1)) {
    if (node is! Map || node[k] is! Map) throw ArgumentError('no setting $path');
    node = node[k];
  }
  final leaf = parts.last;
  if (node is! Map || !node.containsKey(leaf)) throw ArgumentError('no setting $path');
  final old = node[leaf];
  Object v = value ?? '';
  if (old is bool) {
    v = value is bool ? value : (value is num ? value != 0 : (value is String && value.isNotEmpty));
  } else if (old is double) {
    v = _number(value).toDouble();
  } else if (old is int) {
    v = _number(value).round();
  }
  node[leaf] = v;
  return v;
}

num _number(Object? v) {
  if (v is bool) throw ArgumentError('a flag where a number goes');
  if (v is num) return v;
  if (v is String) return num.parse(v);
  throw ArgumentError('not a number');
}

/// Every path in [values] set, skipping any that's unknown or the wrong type: the values as set, and the
/// paths skipped.
({Map<String, Object> done, List<String> skipped}) setMany(Map<String, dynamic> tree, Object? values) {
  final done = <String, Object>{}, skipped = <String>[];
  if (values is! Map) return (done: done, skipped: skipped);
  for (final e in values.entries) {
    try {
      done['${e.key}'] = setPath(tree, '${e.key}', e.value);
    } catch (_) {
      skipped.add('${e.key}');
    }
  }
  return (done: done, skipped: skipped);
}

/// What a voice preset comes to: every effect it doesn't mention at its default (so one preset's ring
/// or chorus doesn't carry into the next), its own on top. The mic's own settings aren't part of it.
Map<String, dynamic> presetValues(Map<String, dynamic> preset, Map<String, dynamic> defaultVoice, Set<String> micKeys) {
  final out = <String, dynamic>{
    for (final e in defaultVoice.entries)
      if (!micKeys.contains(e.key)) e.key: e.value,
  };
  for (final e in preset.entries) {
    if (defaultVoice.containsKey(e.key) && !micKeys.contains(e.key)) out[e.key] = e.value;
  }
  return out;
}
