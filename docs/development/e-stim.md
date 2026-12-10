# E-stim: presets, engine and the Coyote 3

The app's e-stim code is in `app/lib/toys/`.  It has layers, so a second box (the MK-312BT) can be added
without touching the first ones.  The box is hooked into the command path and the rules, with its screens: Setup → E-stim, the Control page's
E-STIM tab, and E-stim in Permissions.  This page is for changing the code that exists.

## The parts

- `estim_presets.json` and `estim_generator.dart`: the shared presets and the generator that plays one.  The
  JSON is plain data (usable from Dart now and C later): a preset is a list of stages that loop, each with a
  frequency, level and gate lane per channel.  The generator makes **shape only**: per 25 ms step a pulse
  frequency (10 to 240 on the wire) and an intensity (0 to 100), four steps per 100 ms frame.  It is
  deterministic from the preset, the effect value and a seed.  The format is described at the top of the Dart file.
- `estim_calibration.dart`: what a wearer feels per channel, a minimum (a sensation starts) and a maximum.
  A level from 0 to 1 maps to a strength: off at 0, a fade-in to the minimum, then minimum to maximum.  The
  maximum is the only safety limit.
- `estim_engine.dart`: `EstimEngine` owns the strength.  It keeps it within the wearer's maximum, lets it rise
  only at a ramp limit (down is at once), streams a frame every 100 ms, silences a box that reports more than
  the maximum, and treats a lost link as a fresh start.  A box is an `EstimBox`; the engine has no timers, the
  host calls `tick`.
- `coyote_driver.dart`: the Coyote 3 as an `EstimBox` (`CoyoteBox` over a `CoyoteLink` that writes without
  response), and the byte layouts of its commands.
- `phone_estim.dart`: `PhoneEstim` finds the box (`BleEstimRadio`, by its manufacturer id or remembered address),
  connects, arms it, runs the engine every 25 ms and plays commands.  Nothing plays until the wearer has
  calibrated in this session (`calibrate`); `disable` forgets it.
- `estim_command.dart`: parses the set command.

## How commands reach it

- **Commands** (`OthersCommand`, 0x50 to 0x5F): `0x50` stop; `0x51` set: level A and level B (0 to 100, a share of
  what the wearer accepts, never a strength), the preset by its **MK-312 mode number** (0 keeps the one playing;
  an unknown one is ignored), and the effect (0 to 255, 128 at rest).
- **Units know nothing of e-stim, so the phone always takes these**, whether or not a unit is connected
  (`CommController._estimCommand`, beside `_phoneCommand`): they are checked against the rules, played on the
  box, and said in the conversation like any other command (`Heard.estim`).  Over direct comms the unit hears
  them and ignores them: e-stim is by server only for now.
- **Rules**: the E-stim class (`RuleClass.estim`) starts Off and **never goes to Anyone**: `HiveRules` takes
  Anyone as Ask for it, so only people the wearer has allowed can play it.  Turning it Off stops the box and forgets
  the calibration.
- **Capabilities**: the phone offers E-stim (by asking only) while the box is connected, calibrated and the class
  isn't Off, on top of the unit's own or the phone toys'.
- **Developer hook** (adb or the dev socket, never a text from someone else): `/estim` for the status, `find`,
  `cal minA maxA minB maxB [ramp per s]`, `stop`, `off`.  This is how the calibration is set until its screen exists.

## The screens

- **Setup → E-stim** (`ui/estim_setup_page.dart`): look for the box, then set the wearer's limits.  A confirmation
  about where pads may go comes first.  A steady wave (the `calibrate` preset, which has no MK-312 number, so no
  command can name it) plays on both channels from strength 0, rising only at the ramp limit and never past a
  ceiling of 100 (200 if the wearer allows it).  For each channel the wearer marks where they first feel it
  ("I feel it", the minimum) and their limit (the maximum).  A channel with no limit stays off.  Leaving the
  page ends the test with nothing kept.  Limits last for the session: turning E-stim off, or the class Off in
  Permissions, forgets them, and the next time asks again.
- **Control page, E-STIM tab** (`ui/control_page.dart`): two level sliders (a share of the wearer's range, 0 to
  100), the preset chips (those with an MK-312 mode number) and the effect slider.  Sent while dragged, no more
  often than every 300 ms, and again 1.5 s after.  STOP on the E-stim tab sends 0x50; STOP on the Vibe tab also
  sends it when the person advertises E-stim.
- **Permissions**: E-stim is a kind like the others, except that it has no ANYONE choice.

## The presets come from the MK-312BT

The modes (Waves, Stroke, Climb, Combo, Intense, Rhythm, Toggle, Orgasm; Random 1, Random 2 and Torment) are
the MK-312BT's, so a group sees one list whichever box a wearer has.  Their numbers were measured, not guessed:
an MK-312BT driven over its serial link (knobs off, levels and the multi-adjust written by the host) and
captured on a Rigol MSO5204, at level 70, open circuit, nothing on a person.  What was learned:

- A pulse is a triplet (a small phase, then about 120 us later the main phase of 50 to 85 us, then a spike).
  Frequency is the pulse rate, "level" in the presets is the pulse charge (peak volts times main-phase width)
  as a share of Intense's at the same setting, so it covers both things the box varies.
- Sweeps move linearly in pulse **period**, not frequency (`"freq_scale": "period"`).
- A mode fades in over about 2.5 s from its start.
- Waves A's cycle is 130.5 s; Climb is three sweeps of 130.5, 65.5 and 33 s, then it repeats.  100 s windows
  can't show either.
- The multi-adjust knob is the preset's **effect** (0 to 1, resting at 128/255).  It is linear through zero: its
  value over 128 multiplies the gate times (Toggle, Combo), the sweep times (Waves, Climb) and the pulse
  period (Rhythm, Orgasm, Intense).  Values near 0 are rougher than linear.
- Not fitted exactly: Stroke's, Rhythm's and Intense's response to the effect, Combo's frequency, and the
  random modes (they are described by ranges and timings, not one trace).

The goldens (`app/test/estim_cases.json`) pin what the generator makes now, so a change shows up as a diff;
re-pin with `UPDATE_GOLDEN=1 flutter test test/estim_generator_test.dart`.  The captures and the scripts that
made them are outside the repo.

## The Coyote 3: protocol facts

Checked against DG-LAB's open protocol notes and against a box on the bench with nothing on its outputs.

- It **advertises without a name**.  Find it by its address (the user picks and the app remembers it) or by its
  manufacturer data id 14663.  It does not advertise while a phone app is connected.  The name `47L121000` shows
  only once connected.
- Service 0x180C: write 0x150A, notify 0x150B; battery 0x180A / 0x1500.
- **B0**, 20 bytes, every 100 ms: `0xB0`, `seq<<4 | modeA<<2 | modeB` (0 none, 1 up, 2 down, 3 set), strength A
  and B (0 to 200), four wire frequencies and four intensities for A, the same for B.  An invalid value in a
  channel's four (an intensity over 100) discards that channel's pulses: that is how pulses are dropped.
  App frequencies 10 to 1000 map to the wire as: 10 to 100 as is, 101 to 600 `(f-100)/5+100`, 601 to 1000
  `(f-600)/10+200` (`estimFreqToWire`).
- **B1** (notify): `0xB1`, the sequence number, the strengths it is at.  A change with a nonzero sequence number
  is answered, and "increase by 0" with a sequence number reads the strengths back.
- **BF**: `0xBF`, a soft limit per channel, and four balance bytes (160 is the middle).  An absolute set above
  the limit puts that channel at **0**, it does not clamp; increments clamp.  The limit stays in the box until
  it is changed, so it is always a deliberate value.
- With no load, no channel lights.  The logo flashes while pulses play.
- **Stopping the stream stops the pulses, but not the strength**: it stays armed.  After a link drop the box
  forgets its strengths (found after a clean disconnect; a drop by timeout, such as walking out of range, is
  not tested).

## The safety rules the code follows

1. The host never relies on the box to limit anything.  The strength sent is within the wearer's maximum, which
   is also written to the box as its soft limit as a backstop.
2. On every connect: limits first, then a set of 0 that the box has to answer, before any level or pulse.  A
   lost answer is asked again, with the limits.
3. Strength rises at the ramp limit and falls at once.  A new strength change waits for the last one's
   acknowledgement.
4. If the box says it is above the wearer's maximum, both channels are silenced.
5. STOP is strength 0 and no pulses, sent at once and again for a few frames; levels stay 0 until new ones come.
6. An uncalibrated channel plays nothing.  Senders send a share of the wearer's range, never a strength.

## Tests

`app/test/estim_generator_test.dart` (shapes fitted to the captures, effect, calibration, goldens) and
`app/test/estim_engine_test.dart` (byte layouts, arming, ramp, maximum, STOP, link drop) run with
`flutter test`.  The engine tests use a fake box that behaves as the bench tests found.

## Still to do

The user docs, and the MK-312BT as a second `EstimBox`.  Neither the Bluetooth transport nor the screens have
been tried on a real box and phone yet, only with fakes and the analyzer.
