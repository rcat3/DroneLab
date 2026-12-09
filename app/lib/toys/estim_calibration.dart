/// What a wearer feels, per channel: the strength where a sensation starts
/// ([min]) and the highest they accept ([max]), both in the Coyote's 0..200
/// strength steps. Senders send a level in % of that range, never a strength.
///
/// The map is continuous: 0 is off, the first [fade] of the range climbs from 0
/// to [min] (a fade-in, so turning it on is never a jump and a faint level
/// still reaches the wearer), the rest runs from [min] to [max]. The max is the
/// only safety limit; [min] only makes faint levels reach everyone.
library;

class EstimCalibration {
  final int min, max;

  /// Share of the 0..1 level spent fading in below [min].
  final double fade;

  const EstimCalibration({this.min = 0, this.max = 0, this.fade = 0.1});

  /// Not calibrated: nothing may be played.
  bool get isSet => max > 0;

  /// The strength (0..200) for [level] 0..1, never above [max].
  int strengthFor(double level) {
    if (!isSet || level <= 0) return 0;
    final hi = max.clamp(0, 200), lo = min.clamp(0, hi);
    if (level >= 1) return hi;
    final f = lo == 0 ? 0.0 : fade.clamp(0.0, 0.5);
    if (level <= f) return (lo * level / f).round();
    return (lo + (hi - lo) * (level - f) / (1 - f)).round().clamp(0, hi);
  }
}
