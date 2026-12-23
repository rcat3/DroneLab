/// A recording's `toys` cue: an others.h Vibe command (base64), read and made. The editor shows
/// one as channels and levels; a recording made live may hold custom pattern parts too, which are
/// kept as they are.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'board_protocol.dart';
import 'hivesight_timeline.dart';
import 'patterns.dart';

/// [estim] is a command for the E-stim box (0x50 stop, 0x51 set): read for its words only, it is kept as it is.
enum ToyKind { stop, set, part, estim, other }

class ToyCue {
  final ToyKind kind;

  /// For [ToyKind.set]: the channels (a bit for each, V1 first), their levels (0 to 20, six of them),
  /// the pattern's speed in percent, and the pattern: none, a built-in one by name, or a custom one.
  final int mask;
  final List<int> levels;
  final int speed;
  final int react;
  final String? builtIn;
  final bool custom;

  /// For a custom pattern: its 8-byte hash (the parts come as their own cues, see [ToyParts]).
  final List<int>? hash;

  const ToyCue.stop() : this._(ToyKind.stop, 0, const [0, 0, 0, 0, 0, 0], 100, 0, null, false, null);
  const ToyCue._(this.kind, this.mask, this.levels, this.speed, this.react, this.builtIn, this.custom, this.hash);
  /// An E-stim command: [mask] is 1 for a set (levels 0 and 1 are the box's A and B, 0 to 100), 0 for a stop.
  ToyCue._estim(int mask, int a, int b) : this._(ToyKind.estim, mask, [a, b, 0, 0, 0, 0], 100, 0, null, false, null);
  const ToyCue.opaque(ToyKind k) : this._(k, 0, const [0, 0, 0, 0, 0, 0], 100, 0, null, false, null);

  /// A set; with [hash] it plays that custom pattern (and [builtIn] is ignored).
  factory ToyCue.set(int mask, List<int> levels, {int speed = 100, int react = 0, String? builtIn, List<int>? hash}) =>
      ToyCue._(
        ToyKind.set,
        mask & OthersCommand.allChannels,
        [
          for (var c = 0; c < OthersCommand.vibeChannels; c++)
            (c < levels.length ? levels[c] : 0).clamp(0, OthersCommand.levelTop),
        ],
        speed.clamp(25, 300),
        react,
        hash == null ? builtIn : null,
        hash != null,
        hash,
      );

  /// Reads a cue's `v`. Whatever can't be read is [ToyKind.other] (and kept as it was).
  factory ToyCue.parse(String v) {
    final Uint8List b;
    try {
      b = base64Decode(v);
    } on FormatException {
      return const ToyCue.opaque(ToyKind.other);
    }
    if (b.isEmpty) return const ToyCue.opaque(ToyKind.other);
    if (b[0] == OthersCommand.vibeStop) return const ToyCue.stop();
    if (b[0] == OthersCommand.vibePart) return const ToyCue.opaque(ToyKind.part);
    if (b[0] == OthersCommand.estimStop || b[0] == OthersCommand.estimSet) {
      if (b[0] == OthersCommand.estimStop) return ToyCue._estim(0, 0, 0);
      return b.length >= 3 ? ToyCue._estim(1, b[1], b[2]) : const ToyCue.opaque(ToyKind.other);
    }
    if (b[0] != OthersCommand.vibeSet || b.length < 2) return const ToyCue.opaque(ToyKind.other);
    final mask = b[1] & OthersCommand.allChannels;
    var at = 2;
    final levels = List.filled(OthersCommand.vibeChannels, 0);
    for (var c = 0; c < OthersCommand.vibeChannels; c++) {
      if (mask & (1 << c) != 0) {
        if (at >= b.length) return const ToyCue.opaque(ToyKind.other);
        levels[c] = b[at++];
      }
    }
    if (at + 3 > b.length) return const ToyCue.opaque(ToyKind.other);
    final speed = b[at] | (b[at + 1] << 8);
    final react = b[at + 2];
    final pattern = at + 3 < b.length ? b[at + 3] : OthersCommand.patternNone;
    String? name;
    List<int>? hash;
    if (pattern == OthersCommand.patternBuiltIn) {
      name = utf8.decode(b.sublist(at + 4), allowMalformed: true);
    } else if (pattern == OthersCommand.patternCustom) {
      if (at + 4 + VibePattern.hashLength > b.length) return const ToyCue.opaque(ToyKind.other);
      hash = b.sublist(at + 4, at + 4 + VibePattern.hashLength);
    }
    return ToyCue._(ToyKind.set, mask, levels, speed, react, name, hash != null, hash);
  }

  String? get hashHex => hash == null ? null : VibePattern.hex(hash!);

  /// The cue's `v`.
  String encode() => base64Encode(switch (kind) {
    ToyKind.stop => OthersCommand.stopAll().what,
    _ => OthersCommand.setVibe(mask, levels, speed: speed, react: react, builtIn: builtIn, hash: hash).what,
  });

  /// In words, for the cue list: "Toys: V1 4, V2 4", "Toys: Wave on V1 at 6", "Toys stop".
  String get summary {
    switch (kind) {
      case ToyKind.stop:
        return 'Toys stop';
      case ToyKind.part:
        return 'Toys: a custom pattern sent';
      case ToyKind.estim:
        return mask == 0 ? 'E-stim stops' : 'E-stim: A ${levels[0]}%, B ${levels[1]}%';
      case ToyKind.other:
        return 'Toys';
      case ToyKind.set:
        final on = [
          for (var c = 0; c < OthersCommand.vibeChannels; c++)
            if (mask & (1 << c) != 0) c,
        ];
        if (custom) {
          final name = PatternLibrary.instance?.byHash(hashHex!)?.pattern.name;
          return 'Toys: ${name ?? 'a custom pattern'} on ${on.map((c) => 'V${c + 1} at ${levels[c]}').join(', ')}';
        }
        if (builtIn != null) return 'Toys: $builtIn on ${on.map((c) => 'V${c + 1} at ${levels[c]}').join(', ')}';
        return 'Toys: ${on.map((c) => levels[c] == 0 ? 'V${c + 1} off' : 'V${c + 1} ${levels[c]}').join(', ')}';
    }
  }
}

/// A custom pattern in a recording is a toys cue that sets it by hash, and before it the cues that carry
/// its definition (others.h 0x45 parts), as a recording made live has them. The player sends the parts
/// again after a jump, so they only have to be somewhere before the set.
class ToyParts {
  /// The hash (hex) a part cue is for, or null if [e] isn't one.
  static String? partOf(Map<String, dynamic> e) {
    if (e['type'] != 'toys' || e['v'] is! String) return null;
    try {
      final b = base64Decode(e['v'] as String);
      if (b.length < 1 + VibePattern.hashLength || b[0] != OthersCommand.vibePart) return null;
      return VibePattern.hex(b.sublist(1, 1 + VibePattern.hashLength));
    } on FormatException {
      return null;
    }
  }

  /// The part cues for [p], to go at [t].
  static List<Map<String, dynamic>> cuesFor(VibePattern p, double t) {
    final def = p.encode();
    return [
      for (final c in OthersCommand.patternParts(def, VibePattern.hashOf(def)))
        {'t': t, 'type': 'toys', 'v': base64Encode(c.what)},
    ];
  }

  /// Puts the parts for [p] in [doc] before [set] (a cue in it) unless they're there already.
  static void add(TimelineDoc doc, Map<String, dynamic> set, VibePattern p) {
    if (doc.events.any((e) => partOf(e) == p.hashHex)) return;
    final at = doc.events.indexOf(set);
    doc.events.insertAll(at < 0 ? 0 : at, cuesFor(p, TimelineDoc.timeOf(set)));
  }

  /// Parts nothing sets are dropped, and parts come before the first cue that sets them (if a cue was
  /// moved ahead of them, they move with it).
  static void tidy(TimelineDoc doc) {
    final firstSet = <String, Map<String, dynamic>>{};
    for (final e in doc.events) {
      if (e['type'] != 'toys') continue;
      final c = ToyCue.parse('${e['v']}');
      if (c.kind == ToyKind.set && c.custom) firstSet.putIfAbsent(c.hashHex!, () => e);
    }
    final late = <String, List<Map<String, dynamic>>>{};
    doc.events.removeWhere((e) {
      final h = partOf(e);
      return h != null && !firstSet.containsKey(h);
    });
    // Whatever comes after its set (or at the same time but later in the list) moves up to just before it.
    for (final e in [...doc.events]) {
      final h = partOf(e);
      if (h == null) continue;
      final set = firstSet[h]!;
      if (doc.events.indexOf(e) > doc.events.indexOf(set)) late.putIfAbsent(h, () => []).add(e);
    }
    for (final entry in late.entries) {
      final set = firstSet[entry.key]!;
      for (final e in entry.value) {
        doc.events.remove(e);
      }
      final at = doc.events.indexOf(set);
      for (final e in entry.value) {
        e['t'] = TimelineDoc.timeOf(set);
      }
      doc.events.insertAll(at, entry.value);
    }
  }
}
