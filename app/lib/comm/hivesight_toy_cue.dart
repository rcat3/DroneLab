/// A recording's `toys` cue: an others.h Vibe command (base64), read and made. The editor shows
/// one as channels and levels; a recording made live may hold custom pattern parts too, which are
/// kept as they are.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'board_protocol.dart';

enum ToyKind { stop, set, part, other }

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

  const ToyCue.stop() : this._(ToyKind.stop, 0, const [0, 0, 0, 0, 0, 0], 100, 0, null, false);
  const ToyCue._(this.kind, this.mask, this.levels, this.speed, this.react, this.builtIn, this.custom);
  const ToyCue.opaque(ToyKind k) : this._(k, 0, const [0, 0, 0, 0, 0, 0], 100, 0, null, false);

  factory ToyCue.set(int mask, List<int> levels, {int speed = 100, int react = 0, String? builtIn}) => ToyCue._(
    ToyKind.set,
    mask & OthersCommand.allChannels,
    [
      for (var c = 0; c < OthersCommand.vibeChannels; c++)
        (c < levels.length ? levels[c] : 0).clamp(0, OthersCommand.levelTop),
    ],
    speed.clamp(25, 300),
    react,
    builtIn,
    false,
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
    if (pattern == OthersCommand.patternBuiltIn) {
      name = utf8.decode(b.sublist(at + 4), allowMalformed: true);
    }
    return ToyCue._(ToyKind.set, mask, levels, speed, react, name, pattern == OthersCommand.patternCustom);
  }

  /// The cue's `v`.
  String encode() => base64Encode(switch (kind) {
    ToyKind.stop => OthersCommand.stopAll().what,
    _ => OthersCommand.setVibe(mask, levels, speed: speed, react: react, builtIn: builtIn).what,
  });

  /// In words, for the cue list: "Toys: V1 4, V2 4", "Toys: Wave on V1 at 6", "Toys stop".
  String get summary {
    switch (kind) {
      case ToyKind.stop:
        return 'Toys stop';
      case ToyKind.part:
        return 'Toys: a custom pattern sent';
      case ToyKind.other:
        return 'Toys';
      case ToyKind.set:
        final on = [
          for (var c = 0; c < OthersCommand.vibeChannels; c++)
            if (mask & (1 << c) != 0) c,
        ];
        if (custom) return 'Toys: a custom pattern on ${on.map((c) => 'V${c + 1}').join(', ')}';
        if (builtIn != null) return 'Toys: $builtIn on ${on.map((c) => 'V${c + 1} at ${levels[c]}').join(', ')}';
        return 'Toys: ${on.map((c) => levels[c] == 0 ? 'V${c + 1} off' : 'V${c + 1} ${levels[c]}').join(', ')}';
    }
  }
}
