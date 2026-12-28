/// The effects a recording can have on the timeline: a spiral, binaural beats, a light pulse and so on. Each is a clip
/// that lasts a while, with settings of its own and a fade in and out. A recording itself only holds `set` and `ramp`
/// cues, so these are made into those when it is kept ([ClipDoc.toTimeline]): the settings are set when the clip
/// starts (glided in over its fade in), and put back to what they usually are when it ends (glided out over its fade
/// out). The tables here say what each setting is called, how far it goes and what it is when nothing's applied.
library;

/// What a setting's control is.
enum ParamKind { number, whole, flag, choice }

class EffectParam {
  /// The setting's path in a recording, such as `spiral.speed`.
  final String key;
  final String label;
  final ParamKind kind;
  final double min, max;

  /// What it is when no effect is applied (what it goes back to when the clip ends), and what a new clip starts with.
  final Object def, start;

  /// For a choice: value and words.
  final List<(String, String)> choices;
  final String unit;

  /// Whether it glides in and out with the clip's fades (the others are just set and put back).
  final bool fades;

  /// Set to [start] and never shown (the switch an effect turns on while it lasts).
  final bool hidden;
  const EffectParam(
    this.key,
    this.label, {
    this.kind = ParamKind.number,
    this.min = 0,
    this.max = 1,
    required this.def,
    Object? start,
    this.choices = const [],
    this.unit = '',
    this.fades = false,
    this.hidden = false,
  }) : start = start ?? def;
}

class EffectDef {
  final String id, label, blurb;

  /// A line of warning or explanation shown with its settings.
  final String? note;
  final List<EffectParam> params;
  const EffectDef(this.id, this.label, this.blurb, this.params, {this.note});

  EffectParam? param(String key) {
    for (final p in params) {
      if (p.key == key) return p;
    }
    return null;
  }

  /// The settings a new clip starts with.
  Map<String, Object> get starts => {for (final p in params) p.key: p.start};

  /// Whether any of its settings glide, so that a fade in and out mean something.
  bool get fades => params.any((p) => p.fades);
}

const effectDefs = <EffectDef>[
  EffectDef('spiral', 'Spiral', 'A hypnotic spiral over the picture', [
    EffectParam('spiral.amount', 'Strength', def: 0.0, start: 0.6, fades: true),
    EffectParam('spiral.speed', 'Speed', max: 2, def: 0.25),
    EffectParam('spiral.arms', 'Arms', kind: ParamKind.whole, min: 1, max: 12, def: 3),
    EffectParam('spiral.twist', 'Twist', max: 20, def: 6.0),
    EffectParam('spiral.sharp', 'Sharpness', def: 0.5),
    EffectParam('spiral.hue', 'Colour', def: 0.0),
    EffectParam('spiral.sat', 'Colour strength', def: 0.0),
    EffectParam('spiral.zoom_hz', 'Breathing in and out', max: 5, def: 0.0, unit: 'Hz'),
  ]),
  EffectDef('beats', 'Binaural beats', 'Two tones, a little apart, one in each ear', [
    EffectParam('beats.on', 'On', kind: ParamKind.flag, def: false, start: true, hidden: true),
    EffectParam(
      'beats.source',
      'Made of',
      kind: ParamKind.choice,
      def: 'tone',
      choices: [('tone', 'Tones'), ('pink', 'Pink noise'), ('white', 'White noise')],
    ),
    EffectParam('beats.carrier_hz', 'Pitch', min: 50, max: 1000, def: 200.0, unit: 'Hz'),
    EffectParam('beats.beat_hz', 'Beat', min: 0.5, max: 40, def: 6.0, unit: 'Hz'),
    EffectParam('beats.glide_s', 'Glide to a new beat over', max: 30, def: 4.0, unit: 's'),
    EffectParam('beats.noise_bw', 'Width of the noise', min: 100, max: 5000, def: 1500.0, unit: 'Hz'),
    EffectParam('mix.beats_vol', 'Volume', def: 0.25, fades: true),
  ]),
  EffectDef('noise', 'Background noise', 'Engine hum or coloured noise, with or without beats', [
    EffectParam('mix.noise_vol', 'Level', def: 0.0, start: 0.25, fades: true),
    EffectParam(
      'beats.bg_color',
      'Sound',
      kind: ParamKind.choice,
      def: 'pink',
      start: 'engine',
      choices: [('engine', 'Engine hum'), ('brown', 'Brown'), ('pink', 'Pink'), ('white', 'White')],
    ),
    EffectParam(
      'beats.bg_tone',
      'Tone',
      kind: ParamKind.choice,
      def: 'full',
      choices: [('full', 'Full'), ('soft', 'Soft'), ('dull', 'Dull'), ('deep', 'Deep')],
    ),
  ]),
  EffectDef('photic', 'Light pulse', 'The view pulses with colour', [
    EffectParam('photic.on', 'On', kind: ParamKind.flag, def: false, start: true, hidden: true),
    EffectParam('photic.amount', 'Strength', def: 0.3, fades: true),
    EffectParam('photic.sync', 'Follow the beat', kind: ParamKind.flag, def: true),
    EffectParam('photic.hz', 'Rate (if not following)', min: 1, max: 30, def: 10.0, unit: 'Hz'),
    EffectParam('photic.depth', 'Depth', def: 0.5),
    EffectParam('photic.hue', 'Colour', def: 0.6),
    EffectParam('photic.sat', 'Colour strength', def: 0.8),
    EffectParam('photic.hue_cycle_s', 'Colour cycle', max: 60, def: 0.0, unit: 's'),
    EffectParam('photic.alternate', 'Alternate the eyes', kind: ParamKind.flag, def: false),
  ], note: 'Only shown to a Vessel who allows the light pulse.'),
  EffectDef('screen', 'Screen look', 'Brightness, colour and tint of the whole view', [
    EffectParam('fx.brightness', 'Brightness', min: -1, max: 1, def: 0.0, fades: true),
    EffectParam('fx.contrast', 'Contrast', max: 3, def: 1.0, fades: true),
    EffectParam('fx.saturation', 'Colour', max: 3, def: 1.0, fades: true),
    EffectParam('fx.tint_r', 'Red', max: 1.5, def: 1.0, fades: true),
    EffectParam('fx.tint_g', 'Green', max: 1.5, def: 1.0, fades: true),
    EffectParam('fx.tint_b', 'Blue', max: 1.5, def: 1.0, fades: true),
    EffectParam('fx.vignette', 'Dark edges', def: 0.35, fades: true),
    EffectParam('fx.invert', 'Invert the colours', kind: ParamKind.flag, def: false),
  ]),
  EffectDef('dim', 'Dim or black out', 'The view goes dark and the sound fades with it (fade in is how long it takes to get there)', [
    EffectParam('fx.fade', 'Brightness left', def: 1.0, start: 0.0, fades: true),
    // everything that is heard (voice, music, beats, typing) follows: set it to 100 % for the picture alone
    EffectParam('mix.master', 'Sound left', def: 1.0, start: 0.0, fades: true),
  ]),
  EffectDef('levels', 'Volume and pan', 'The levels of the voice, the music and the sound as a whole', [
    EffectParam('mix.master', 'Everything', def: 1.0, fades: true),
    EffectParam('mix.voice_vol', 'Voice', def: 0.9, fades: true),
    EffectParam('mix.media_vol', 'Music and video sound', def: 1.0, fades: true),
    EffectParam('mix.voice_pan', 'Voice, left to right', min: -1, max: 1, def: 0.0, fades: true),
    EffectParam('mix.autopan_hz', 'Sweep from ear to ear', max: 10, def: 0.0, unit: 'Hz'),
  ]),
  EffectDef('zoom', 'Zoom and pan a picture', 'A still picture closer, or off to one side', [
    EffectParam('image.zoom', 'Zoom', min: 0.2, max: 4, def: 1.0, start: 1.5, fades: true),
    EffectParam('image.x', 'Left / right', min: -1, max: 1, def: 0.0, fades: true),
    EffectParam('image.y', 'Up / down', min: -1, max: 1, def: 0.0, fades: true),
  ]),
];

EffectDef? effectDef(String id) {
  for (final d in effectDefs) {
    if (d.id == id) return d;
  }
  return null;
}
