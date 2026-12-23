/// What an e-stim command asks (OthersCommand.estimSet): the sender's levels
/// as a share of the wearer's range, the preset by its MK-312 mode number, and
/// the effect value. The wearer's maximum and ramp limit are the app's, never
/// in a command.
library;

import 'dart:typed_data';

import '../comm/board_protocol.dart';

class EstimCommand {
  /// 0..1 of the wearer's range, per channel.
  final double levelA, levelB;

  /// The preset's MK-312 mode number, or 0 to keep the one playing.
  final int preset;

  /// 0..1 as the multi-adjust register the presets are fitted to (128 at rest): the box's register runs the
  /// other way from its dial, so a bigger register is slower.  The byte on the wire is the dial's way
  /// round, more being faster, and is turned over here.
  final double effect;
  const EstimCommand(this.levelA, this.levelB, this.preset, this.effect);

  /// From the bytes of a 0x51 set; null if they aren't one.
  static EstimCommand? parse(Uint8List what) {
    if (what.length < 5 || what[0] != OthersCommand.estimSet) return null;
    if (what[1] > 100 || what[2] > 100) return null;
    return EstimCommand(what[1] / 100, what[2] / 100, what[3],
        (256 - what[4]).clamp(0, 255) / 255);
  }
}

/// Whether [what] is an e-stim command: a stop or a set.
bool isEstimCommand(Uint8List what) =>
    what.isNotEmpty && (what[0] == OthersCommand.estimStop || what[0] == OthersCommand.estimSet);
