# The app's own toys: how they're put together

With no display unit, the app runs toys itself over Bluetooth (Android and Linux), so
[HiveSight](../hivesight/README.md) and [HiveMind Control](../app/control.md) work without one.  The unit's
toys (`core/app/toys.c` and its drivers) are unchanged, and the unit takes priority when both are there.  This
page is for changing the app's side, in `app/lib/toys/`.

## The parts

- `toy_driver.dart`: what a maker's driver is (`ToyDriver`: which names and services are theirs, and a
  `ToySession` to identify a model and send levels), as `core/app/toy_driver.h` has it for the unit.  A driver
  needs no timers: the host calls it each tick.
- `lovense_driver.dart`, `wevibe_driver.dart`, `magic_motion_driver.dart`, `kiiroo_driver.dart`: the drivers,
  ported one for one from the unit's C, with the same model tables.  The last three share `level_session.dart`
  (one command carrying every output's level, sent when any changes, at most every 100 ms).
- `toy_engine.dart`: the channel engine, V1 to V6, as `toys.c` has it: levels 0 to 20, patterns, speed, the
  mapping of outputs to channels, and waiting for a custom pattern's parts.
- `phone_toys.dart`: `PhoneToys` finds, connects, remembers and runs them, over `ToyRadio` (`BleToyRadio` on
  `universal_ble`; tests use a fake).

Protocol facts (services, commands, model lists) are from the [Buttplug](https://github.com/buttplugio/buttplug)
project's device configuration (BSD-3), credited in each driver's header.

## How commands reach them

- **HiveSight**: `comm/hivesight_vessel_toys.dart` picks the host (the unit if it's connected and new enough, else
  the phone if it has toys connected) and sends a Guide's commands to it, under the Vibe permission and *Ignore toys*.
- **HiveMind Control**: with no unit, `CommController._phoneCommand` decides a command from the server as
  `others_receive` in `core/app/others.c` does (`HiveRules.decide`: muted, off, ignored, allowed), keeps one only
  once and drops an old one played back, runs it on the phone's toys, and says it as any other heard command
  (the log, requests, the conversation).  Only Vibe: display and sounds are the unit's, and direct mode needs
  the unit to hear it.
- **What's offered** (`Capabilities`): the phone advertises Vibe, with the channels its toys follow, while it
  has toys connected and Vibe isn't off.  The Vibe byte's top bit, `Capabilities.noReact`, says its toys can't
  react (they follow the wearer's voice or movement, which only a unit senses); the Control page greys out
  REACT for them, and the engine ignores a reaction sent anyway.

## Which of them runs a toy

One at a time.  When the unit connects, the phone lets its toys go (`PhoneToys.unitUp`, still remembered).
Disconnecting the unit with toys connected asks whether it keeps them or gives them to the phone
(`disconnectUnit`): giving posts `/api/releasetoys`, which makes the unit let them go and hold off its own
reconnecting for ten minutes, and the phone looks for them at once.

## Remembering and coming back

A toy connected by hand is remembered by its **key**: twelve hex digits, the Bluetooth address with its low byte
first, as the unit prints it (`Toy.key`).  Mapping (`rules.toys`) uses the same key, so what's set for a toy
holds whichever runs it.  On iOS there's no address, only a UUID, so the key can't match the unit's; nothing here
runs on iOS yet.

- The phone keeps them in `phoneToysRemembered`; the unit in the `toys_auto` store block.  The app tells the
  phone which toys are on the unit (`rememberFromUnit`) and a disconnect by hand forgets them in both.
- While a remembered toy is missing, the phone looks for 4 s every 15 s, the unit for 3 s every 15 s.  It costs
  battery, so *Reconnect toys automatically* (`/api/autotoys` on the unit) turns it off for both.
- A scan is global in `universal_ble` and shared with the board's own, so looks are short windows, only when
  `radioFree` says the board isn't being found or connected.
- A toy not seen lately, and not on its way, is shown as *Not seen*.

## Stopping

A pattern keeps changing levels, so a stop can be refused by the Bluetooth stack while a write is going.  A
driver records a level as sent only when the write was accepted, and the next poll sends it again.  The Guide's
STOP is also sent twice, with the second cancelled by any command that follows (`GuideToys`).  The unit's drivers
do the same.

The phone has **no lease**: the unit stops its toys itself if the app's gone quiet (message 0x1E), but if the
app dies the phone's links drop and what a toy then does is up to it.

## Linux

BlueZ needs the workarounds the board's connect has (`comm/board_transport.dart`, `linux_pairing.dart`): connecting
while scanning, waiting for it to have the services, and letting go through BlueZ.  `main.dart` gives them to
`PhoneToys.useBluez`.  A running virtual unit takes priority like a real one, so close it to use the computer's
Bluetooth.

## Not done

Reactions on the phone; direct mode and the unit's display and sounds without a unit; Kiiroo's strokers (they take
positions, not levels); iOS and Windows.  We-Vibe and Kiiroo are untested on a toy; Magic Motion is tested with the Candy, on a unit and on the phone.
