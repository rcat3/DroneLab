# E-stim: presets, engine and the Coyote 3

The app's e-stim code is in `app/lib/toys/`.  It has layers, so a second box (the MK-312BT) can be added
without touching the first ones.  The box is hooked into the command path and the rules, with its screens: Setup → E-stim, the Control page's
E-STIM tab, and E-stim in Permissions.  This page is for changing the code that exists.

## The parts

- `estim_presets.json` and `estim_generator.dart`: the shared presets and the generator that plays one.  The
  JSON is plain data (usable from Dart now and C later): a preset is a list of stages that loop, each with a
  frequency, level and gate lane per channel.  The generator makes **shape only**: per 25 ms step a pulse
  wire value (10 to 240: the pulse **period** in ms, so 100 Hz at the fastest) and an intensity (0 to 100: the pulse width),
  four steps per 100 ms frame.  It is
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
- `virtual_coyote.dart`: a pretend Coyote for desktop.  Its window is the app run a second time
  (`--virtual-coyote PORT`, `ui/virtual_estim_window.dart`), fed over loopback by `virtual_coyote_window.dart`.  It takes the same bytes as the real one (`CoyoteLink`), so only the Bluetooth transport is left out.  It
  is never remembered as the wearer's box, and limits are forgotten when changing between it and a real one.

## How commands reach it

- **Commands** (`OthersCommand`, 0x50 to 0x5F): `0x50` stop; `0x51` set: level A and level B (0 to 100, a share of
  what the wearer accepts, never a strength), the preset by its **MK-312 mode number** (0 keeps the one playing;
  an unknown one is ignored), and the effect (0 to 255, 128 at rest).
- **Units know nothing of e-stim, so the phone always takes these**, whether or not a unit is connected
  (`CommController._estimCommand`, beside `_phoneCommand`): they are checked against the rules, played on the
  box, and said in the conversation like any other command (`Heard.estim`).  Over direct comms the unit hears
  them and ignores them: e-stim is by server only for now.
- **Rules**: the E-stim class (`RuleClass.estim`) starts on Ask, like the others, and **never goes to Anyone**: `HiveRules` takes
  Anyone as Ask for it, so only people the wearer has allowed can play it.  Turning it Off stops the box and forgets
  the calibration.
- **Capabilities**: the phone offers E-stim (by asking only) while the box is connected, calibrated and the class
  isn't Off, on top of the unit's own or the phone toys'.
- **Developer hook** (adb or the dev socket, never a text from someone else): `/estim` for the status, `find`,
  `cal minA maxA minB maxB [ramp per s]`, `stop`, `off`.  This is how the calibration is set until its screen exists.

## In a HiveSight session

A Guide, or a recording, plays the box through the Vessel's phone with the same rules as a preset sent in HiveMind.

- **Path.** The Guide's `GuideToys` sends 0x50/0x51 in the ordinary `toys` message, and the Vessel's
  `VesselToys(estim: true)` (`comm/hivesight_vessel_toys.dart`) routes by the first byte: Vibe to the unit or the
  phone's toys, 0x5x to `PhoneEstim`. `estimPermission` gives (allowed, why): `ignored` (Ignore toys or "Join
  without toys"), `off`, `not allowed` (`rules.allows` by the Guide's key, Anyone being Ask), `no box`,
  `calibrating`, `not calibrated`, `stopped`. It goes back to the Guide in `toys_state.estim`. Every path ends in
  `PhoneEstim.apply`/`stop`, so the calibration, maximum, ramp and lock-out apply.
- **Lease.** The box stops if no 0x51 with a level arrives for `estimLeaseSeconds` (6). The Guide re-sends the
  current set every 2 s while a level is above zero; a recording's `Player` does the same. The box also stops on
  session end, the Guide leaving, the link dropping and permission lost.
- **Session toy lock.** While `CommController.inVesselView` is set (`setVesselView`), commands from HiveMind for
  Vibe, E-stim, Display and Sounds, STOPs included, are refused and say so in the conversation, and no
  capabilities are advertised. The unit is told with hold value 2 in `0x1F` (comm 31, `commVersionToyLock`).
- **Stops are per class.** 0x40 stops only Vibe and 0x50 only the box (at once; a zero set lets down on the ramp).
  STOP TOYS sends both.
- **The wearer's STOP in a view** (`stopEverything`) stops everything, pauses a playing recording, and sets
  `viewStopped`, so `toysStopped` (`stopLocked || viewStopped`) holds even when nothing was playing. `allowCommands`
  clears it, and a view opening or closing resets it. A display unit takes the view's Vibe commands as its own
  ("own" commands, which skip the unit's wearer lock), so the phone has to refuse them itself: `viewStopped` is what
  closes that gap.
- **Join dialog.** `JoinToys.of` and `_askToys` (`ui/hivesight_button.dart`) say what the Guide could use and why
  not. "Join without toys" sets `toysOff` for the session only.

## The screens

- **Setup → E-stim** (`ui/estim_setup_page.dart`): look for the box, then set the wearer's limits.  A confirmation
  about where pads may go comes first.  A steady wave (the `calibrate` preset, which has no MK-312 number, so no
  command can name it) plays on both channels from strength 0, rising only at the ramp limit and never past a
  ceiling of 100 (200 if the wearer allows it).  For each channel the wearer marks where they first feel it
  ("I feel it", the minimum) and their limit (the maximum).  A channel with no limit stays off.  Leaving the
  page ends the test with nothing kept.  Limits last for the session: turning E-stim off, or the class Off in
  Permissions, forgets them, and the next time asks again.
- **Control page, E-STIM tab** (`ui/control_page.dart`): step buttons for each channel's level (−5 −1 +1 +5; a share of the wearer's range, 0 to
  100), the preset chips (those with an MK-312 mode number) and the effect's step buttons (−10 −1 +1 +10).  Sent on each press, no more
  often than every 300 ms, and again 1.5 s after.  STOP is one button for both tabs: it sends the Vibe stop, and 0x50 when the person advertises E-stim. On the phone's
  own toys it is `CommController.stopEverything()`.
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
- The effect byte on the wire is the dial's way round (more is faster); `EstimCommand` turns it over (256 minus the byte) into the register value the presets are fitted to, where more is slower.  Toggle at register 0 alternates about every 35 ms (measured), so its gates have a floor, not zero.
- The multi-adjust knob is the preset's **effect** (0 to 1, resting at 128/255), measured at 0, 64, 128, 192 and
  255.  Its value over 128 multiplies the gate times (Toggle, Combo), the pulse period (Rhythm, Orgasm, Intense)
  and the sweep times (Waves, Climb, Stroke's level triangle).  Those are straight lines through zero, except
  near 0, which is rougher (Waves A's cycle is 47 s there, Climb's sweeps are about a tenth, Stroke's level is
  nearly still), so they are stored as the measured points (`"pts"`).  Rhythm's gate follows its own points:
  0.5 s on and 0.56 s off at 128, 1.35 s and 0.23 s at 192, 1.92 s and 0.18 s at 255, and no gate at 0.  Intense's
  gate (channel B, about 0.25 s on and 0.27 s off) does not depend on it.
- Combo's A is a 12 s sweep and its B a 6 s one, both in pulse period over 39 to 320 Hz, under the 4.2 s gate.
- Random 2's A is the same 12 s sweep, but its B and level differ from run to run, so they are only
  approximate; Torment is described by the ranges of its bursts and silences.

The goldens (`app/test/estim_cases.json`) pin what the generator makes now, so a change shows up as a diff;
re-pin with `UPDATE_GOLDEN=1 flutter test test/estim_generator_test.dart`.  The captures and the scripts that
made them are outside the repo.

## The Coyote 3: protocol facts

Checked against DG-LAB's open protocol notes and against a box on the bench with nothing on its outputs.

- Out of **pairing mode** it advertises without a name, with a manufacturer payload that is not stable (the id
  was 0x98dc on one day and 0xb49c on another, the trailing bytes change within a session), so nothing in it can be
  matched.  In pairing mode (both wheels pulled down until the shoulder lights flash yellow and blue; firmware 10 and
  later bond) it advertises the name `47L121000`, which is how a phone that has never used it finds it (tried on a
  tablet).  A remembered address finds it without pairing mode.  It does not advertise while a phone app is connected.
- Service 0x180C: write 0x150A, notify 0x150B; battery 0x180A / 0x1500, one byte,
  percent (the app reads it on connecting and every 30 s).
- **B0**, 20 bytes, every 100 ms: `0xB0`, `seq<<4 | modeA<<2 | modeB` (0 none, 1 up, 2 down, 3 set), strength A
  and B (0 to 200), four wire frequencies and four intensities for A, the same for B.  An invalid value in a
  channel's four (an intensity over 100) discards that channel's pulses: that is how pulses are dropped.
  The frequency byte is the pulse **period in ms** (scope-measured: wire 10, 20, 50, 100 gave pulses exactly 10, 20, 50,
  100 ms apart), so the fastest the box pulses is 100 Hz.  A rate in Hz becomes a period (`1000 / Hz`), then the wire
  value: 10 to 100 ms as is, 101 to 600 ms `(p-100)/5+100`, 601 to 1000 ms `(p-600)/10+200` (`estimFreqToWire`).
  Before 2026-12-10 the generator passed Hz straight in, so a preset's fast end played as a slow pulse.  The presets
  reach 333 Hz (the MK-312's): above 100 Hz they play at 100 Hz with each pulse widened by `Hz / 100` (up to the
  widest) to keep the charge per second (`estimIntensity`).
- **What the pulse is** (scope, into 10k): the intensity is the pulse width (about 7 + 1.5 us a step: 8 us at 1, 82 at 50,
  157 at 100), the strength is the amplitude (about 3 + 0.46 V a step: 12.5 V at 20), 0 intensity is silence.  The
  MK-312's main phase is 50 to 85 us.  Open circuit the same pulse shows as 500 us (the output capacitor charging).
- **B1** (notify): `0xB1`, the sequence number, the strengths it is at.  A change with a nonzero sequence number
  is answered, and "increase by 0" with a sequence number reads the strengths back.
- **BF**: `0xBF`, a soft limit per channel, and four balance bytes: the frequency balance for A and B, then the intensity balance (pulse width) for A and B.  They persist in the box through power cycles.  The app sends 0 and 0 unless the wearer changed them (Setup → E-stim → Feel); DG-LAB's own 160 turns each pulse slower than about 17 Hz into a pair 1 ms apart (255: four; scope-measured), which the MK-312 does not do.  The width balance only widens slow pulses a little (82 to 95 us at 10 Hz).  An absolute set above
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

Run with `flutter test`.  A fake box (`app/test/estim_fakes.dart`) behaves as the bench tests found: a set above
its soft limit puts the channel at 0, and numbered changes are answered.

- `estim_generator_test.dart`: shapes fitted to the captures, the effect, calibration, goldens.
- `estim_engine_test.dart`: byte layouts, arming, ramp, maximum, STOP, link drop.
- `phone_estim_test.dart`: the phone's box, finding and remembering it, the calibration test.
- `estim_inbox_test.dart`: whose commands play (Off to start, Allowed only, never Anyone), once each and in order,
  the ignore options, a dropped link keeping the limits, and what is advertised.
- `estim_ui_test.dart`: the Setup page's calibration flow and the Control page's E-STIM tab.

## Still to do

The MK-312BT as a second `EstimBox`, and showing more than an address for each Coyote when several are in range.
Neither the Bluetooth transport nor the screens have been tried on a real box and phone yet, only with fakes.

## STOP, locking and the floating button

- `PhoneEstim.stopByWearer()` is the wearer's STOP (screens, the floating button, the unit's remote, a picked controller key): it stops the box and sets `locked`. `rejects()` refuses an `estimSet` while locked, in `apply` and in `EstimInbox.take` (so the conversation says it was refused); `allow()` clears it. `_played` (something has played since the app started or the last allow) decides whether a STOP locks; the unit's STOP held for 5 s calls `allow()` (`CommController.estimAllowHold`), and a press made while choosing a button is ignored. A stop from someone else (`0x50` over the server) stops without locking.
- `ui/estim_stop_overlay.dart`: `EstimStopOverlay` (in `MaterialApp.builder`) floats a draggable STOP while `CommController.stopActive` (any toy playing: `PhoneToys.active` or `PhoneEstim.active`) or `stopLocked` ("TAP TO ALLOW"). `HasStopButton` wraps a screen's own STOP; while that screen is in front, the floating one hides.
- The engine cuts the strength to 0 on a preset change and ramps `fade` from 0 to 1 over `fadeInMs` (2.5 s) times the level; the calibration wave has no fade.
- `0x20` (both ways, COMM_VERSION 28): the app asks the unit to pair (1), cancel (2) or forget (3) its remote, and the unit says its `talk_button_state_t` and name on each change and when a phone connects (`RemoteButton`, `ui/remote_button_page.dart`). The unit polls its own pairing from `comm_poll` for this. The mic message's last 4 bytes are the key that talks (0: any); `key_stops()` in comm.c decides: the named STOP key, or with none named every key but the talk key.
- The unit tells the remote's keys apart by a hash of the HID report (`rcat_hal_ble_button_key`, FNV-1a, never 0); it sends it after the flags in `0x18` while a key is down, and the phone's `0x18` carries the key that is STOP (0: any) and a learn flag (no key talks). The phone learns it from the next press (Setup → E-stim → Choose).
- The unit's remote: COMM_VERSION 28. The app sets `0x18` flag `0x08` in the mic message while the option is on; the unit then doesn't talk with its button and reports it down in `0x18` (to the phone) flag `0x02`. The phone needs a unit connected.
- A controller button: Android `ButtonIntent.STOP` (Kotlin `Controls`, none by default, set in *Controller buttons*). `MainActivity` and `HiveSightActivity` take its key and call `Controls.onStop`, which sends `estimStop` on the `dronelab/controls` channel to `main.dart`.

- One wearer STOP: `CommController.stopEverything()` (`PhoneToys.stopByWearer()` + `PhoneEstim.stopByWearer()`, each locking only if something played) and `allowCommands()`; both bump `stopEpoch`, which the Control page watches to put its own levels (and `EstimSender`) back to 0 without sending. `stopPressed(down)` is the unit-remote and controller path: down stops, held `estimAllowHold` allows. The Android `estimStop` call carries down/up.
