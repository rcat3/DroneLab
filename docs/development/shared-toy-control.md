# Shared control of toys: several senders, one set of toys

**Status: phases 0 and 1 built on the phone (unit-tested only, nothing pushed); phase 2 (the unit) is next; 3 to 5 not started.**  Decided in conversation 2026-12-12; all questions settled except those under *Open*.

## The problem

A sender's Toys page (`app/lib/ui/control_page.dart`) keeps only what *that sender* sent (`_levels`, the groups' patterns, speed, reactions).  Nothing tells it what other senders did.  With two people sending to one wearer, the toys do what came last, and each page shows something else.  Over a private 1:1 the senders can't overhear each other, so only the receiver, which applies every command, knows the truth.

## The receiver is the arbiter

The phone (or unit) that runs the toys keeps:

- **State**: levels per channel, each group's pattern/speed/reaction, E-stim A/B/preset/effect, with a **revision** that goes up on every change.  A page drops any state older than the one it has.
- **Watchers**: senders with the control page open.  A page subscribes when it opens and gets a snapshot back; it unsubscribes when it closes.  A keepalive about every 30 s, with an expiry, covers a lost *leave* and a crashed phone.
- **Controllers**: the senders holding a slot (exclusive modes only).

### Sharing state

After a command is applied, the receiver pushes the new state to every watcher except the one that sent it.  To keep traffic down:

- only open pages get pushes;
- pushes are coalesced, at most about one a second per watcher, with a trailing send;
- a page ignores incoming state for a slider being dragged, and applying incoming state never sends a command (no feedback loop).

### Exclusivity

The wearer sets a rule **for each class**: Vibe, E-stim, Display and Sounds (and machines when they come).  Classes run separately to start with, so one person can run the vibes while another has the E-stim, and a group can share a display.  The wearer can also **link** classes, any set of them or all: linked classes share one rule and one set of slots, so whoever holds control of one holds all of them, and everyone else is locked out of every class in the link.  That gives someone complete exclusive control of everything.

A rule is:

| Mode | A sender holds a slot until |
|---|---|
| **Open** | (no slots: anyone sends) |
| **Until they leave** | they leave the control page (or their keepalive expires) |
| **Timed** | N seconds after their last command; the next command from anyone then takes the slot |

plus **Senders allowed**: how many slots (1, 2, 3 …).  Others are ignored while the slots are full.  The state each watcher gets says *yours / locked / free*, and who holds the slots, so a locked-out page greys itself out, says *Alice is in control*, and comes back when a slot frees.

**Defaults**: Vibe, Display and Sounds are Open.  E-stim is Timed, 60 s, one sender.  Nothing is linked.

**Linking**: a linked set has one rule (mode, seconds, senders allowed) and one pool of slots.  A command for any class in the set takes or refreshes a slot for its sender; *Until they leave* counts a sender as present while any page of a class in the set is open.  A class that is not linked keeps its own rule and its own slots.  Linking E-stim with an Open class makes the set use the one rule you pick for it, so the UI asks for it when you link.  Display and Sounds have no state to mirror, so for them a slot only decides who may send.

**STOP from others** is a setting, **on by default**: a STOP from anyone allowed to command the wearer stops every toy class under control, even from a sender who is locked out.  It **does not release slots and does not lock commands out**: senders use STOP routinely, and a routine stop must not cost anyone their place.  Off, a STOP from a non-holder is ignored like the rest.

The **wearer's own STOP** is the emergency one: it stops everything, locks commands out until they tap *TAP TO ALLOW* or hold STOP (as now), and **clears all slots**, so everyone starts over once it's allowed.  Only the wearer's own STOP does this (screen, floating button, the unit's button, a controller).

### Groups

Best effort.  A channel's page shows **what was last commanded to the channel**, by anyone: each member's phone already receives every channel command (they arrive as plugin data to the whole channel, signed for it), so the page just merges what it hears, per channel, as a receiver would.  It is what was *sent*, not what each unit did: a unit may ignore it (exclusivity, channel commands ignored, not allowed, locked by STOP), so the page promises neither state nor exclusivity, and shows no holders.  The controller keeps this per channel while the app runs, not only while the page is open, and shows *not known yet* rather than 0 when nothing's been heard.  **E-stim ignores channel commands by default**, which is an opt-in (the existing *Ignore channel commands* flag on the E-stim class, defaulting on for E-stim).

## The command log: act on the sender

Every entry in the log (`CommandLogPage`, `permissions_page.dart`) gets quick actions, so someone being obnoxious can be dealt with in two taps:

- **Mute** / unmute them (the existing mute, by key);
- **Change what they may control**: Vibe, E-stim, Display, Sounds, each Nobody-for-them / allowed, as in the Features tab's per-person switches;
- **Remove their slot** now (exclusive modes), which also stops what they set.

`LogEntry` has only the name today (`who`), so it needs the sender's key (the `heard()` call already has it) to act on; stored as hex like `rules.people`.  An old log without keys just doesn't get the buttons.

## Pieces

1. State + revision + snapshot/subscribe/keepalive/push messages (new comm version; no old-version support needed).
2. Page: apply incoming state, locked/free/holder display, drag guard.
3. Receiver settings (a rule per class, links between classes, STOP from others), stored with the rules so they hold when the phone is away; synced to the unit.
4. Arbiter in both runners: the unit firmware (C, `core/app/others.*`) and the phone's toy engine (Dart, `toys/phone_toys.dart`), and the E-stim path (phone only, over the server).
5. Command log: keys on entries, actions per entry.
6. Docs: `docs/app/control.md`, `permissions.md`, `features/toys.md`.

## Execution

One branch, `shared-toy-control`, in phases that each work on their own.  The arbiter is the same logic twice (the unit in C, the phone in Dart), so it is written as small pure pieces with **shared test cases** (a JSON file both sides run, like `estim_cases.json` and `story_cases.json`): slots, timed expiry, until-they-leave, links, sender caps, STOP rules, revision ordering.

0. **Checks and the log actions.** *(Done, 926da38; remove-slot moves to phase 1.)*  Find out whether the unit's own STOP locks commands out and whether a unit hands other senders' direct channel commands up to the phone (the two open facts).  Then the command log: sender key on `LogEntry`, mute / permissions / remove-slot actions.  Useful alone, no protocol change; remove-slot waits for phase 1.
1. **The phone as arbiter, E-stim first.**  E-stim is phone-only and the one that matters most for safety, so the Dart arbiter, the settings (a rule per class, links, STOP from others), subscribe/keepalive/snapshot/push, and the page changes are built and tested there, with PhoneToys behind the same arbiter (a phone running toys with no unit).  Tested on the desktop app: one profile as the wearer with a virtual unit and two more (`--profile 2`, `3`) as senders, over the test Mumble server.
2. **The unit as arbiter.**  The same rules in `core/app/others.c`, run by the shared cases on the host build; state pushes to the phone, which relays them to senders over the server.  With a unit connected the phone no longer decides alone, so its settings go to the unit with the rules, as the mapping does.  Flash the units; the user tests.
3. **Direct mode.**  A state reply and a keepalive over the radio, for senders reaching a unit without the server.  Needs its own message and bandwidth care, so it comes after the server path works.
4. **Channels.**  Merge what's heard per channel (cloud first; direct if phase 0 says the unit passes it up), with the *not known yet* and E-stim-ignored notices.
5. **Docs and release.**  `control.md`, `permissions.md`, `toys.md`, the development note; the app and firmware released together, since the comm version changes.

Phases 1 and 2 are the bulk of the work; 3 and 4 can wait for real use.

## Phase 1 as built (the phone as arbiter)

- **Rules**: a rule per class, or **one rule for everything** (a switch, not a pick-and-mix of links: that replaced the link sets above), kept in `HiveRules.sharing` (`comm/sharing_rules.dart`); not yet given to the unit.
- **Arbiter**: `toys/arbiter.dart`, pure, clock passed in; shared cases in `test/share_cases.json`, run by `share_cases_test.dart`, for the unit's C port to run in phase 2.
- **Messages** (new ops 0x58 to 0x5A, signed to one person, `OthersCommand.version` unchanged): `toys/share_messages.dart`.  WATCH is the subscribe, the keepalive (every 30 s) and the leave; it carries the revision the sender has, and a different one gets a snapshot.  STATE and ACCESS go out together per class, at most about one a second per watcher with a trailing send; the sender of a change gets only an echo that advances its revision.
- **Receiver**: `toys/share_host.dart`, run from `CommController` for E-stim and for Vibe while no unit is connected.  Every applied command, the wearer's own included, updates the state.  The wearer's STOP ends every turn.
- **Page**: `toys/share_view.dart` and `ui/control_page.dart`: the turn note (you / free / who is in control / stopped), controls greyed while locked, incoming state applied without sending, held back while the sender is at the controls.
- **Settings and the log**: Permissions → Features → *Taking turns*; the command log sheet's *End their turn*.
- **Not done**: a STOP from others still stops only the class it names (the Toys page's STOP sends both); Display and Sounds rules are stored and shown but only the unit can enforce them (phase 2); direct mode (phase 3); the unit's STOP lock-out (phase 2).

## Test plan (for the user, once everything is built)

Kept up to date as phases land.  Desktop app: one profile as the wearer, `--profile 2` and `--profile 3` as senders, over the test Mumble server; a real phone and a flashed unit for the hardware items.

**Phase 1, phone as arbiter (E-stim, and Vibe with no unit)**
- Both senders allowed E-stim.  Sender A sends: B's page shows A's levels, preset and effect, says *A is in control*, and its controls are greyed out.  A's own page says *You're in control* and never jumps while A is dragging or tapping.
- B sends anyway (if a command can get through): nothing plays, and the log says it wasn't applied.
- Timed (60 s): after A's last command plus 60 s, B's page changes to *Free* and B can take it.  A command from A refreshes the time.
- Until they leave: A closes the page, B is free at once.  Kill A's app: B is free after about 90 s.
- How many at once = 2: A and B both send, a third sender is locked out.
- Same rule for everything: switch it on; A holding a turn on E-stim locks B out of Vibe too.  Switch it off: each class goes back to its own rule, and turns start over.
- STOP from anyone allowed: B (no turn) taps STOP, E-stim stops, A keeps the turn.  Switch it off: B's STOP is ignored.
- The wearer's own STOP: every turn ends, both pages say *Stopped by …*, nothing plays until the wearer taps TAP TO ALLOW or holds STOP; then both are *Free*.
- Command log: tap A's entry while A holds a turn: *End their turn* frees the slot and stops what A set.  Mute and the allowed-to-control switches still work.
- Open pages: opening a second page for the same wearer, backgrounding the app, a lost server connection and coming back: the page catches up within about 30 s (next keepalive) or at once on reopening.
- Traffic: with two watchers and a sender dragging a level, pushes should be no more than about one a second each (watch the Mumble server's log or the command log).
- Vibe on the phone (no unit): the same turn behaviour with the phone's own toys, and with a unit connected the phone does not arbitrate Vibe (phase 2).

**Phase 2, the unit (to add when built)**: the same list against a flashed unit; the unit's STOP lock-out; Display and Sounds turns; the rules reaching the unit after a reconnect.

**Phase 3, direct mode; phase 4, channels (to add when built)**: a sender reaching the unit with no server; a channel page showing what was last commanded, *not known yet* before anything is heard, and E-stim ignoring channel commands by default.

## Phase 0 findings

- **The unit has no STOP lock-out.**  `toys_stop_all()` only zeroes the channels and the next allowed command resumes straight away; only the phone's `stopByWearer` locks.  Phase 2 needs a new lock flag in C, checked before `run()` in `others.c` `receive()`, and a way to tell the phone about it.
- **Direct mode hands everything up.**  The unit passes every signature-valid command up to the phone through `comm_heard_to_phone()`, whatever its scope and whether or not it was applied.  These come only from senders in its own direct group and in radio range.  So phase 4 can merge direct channel commands.
- **Remove-slot** was left out of the log sheet in phase 0; it is added in phase 1, once slots exist.

## Open

- Watchers are told the names of the holders only, not of other watchers (decided).
- Direct-mode channels: answered by phase 0 (the unit hands them up); nothing left open there.
