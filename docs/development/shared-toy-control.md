# Shared control of toys: several senders, one set of toys

**Status: phases 0, 1 and 2 built and phase 2 tested by the user on a flashed 1.75" and phone (branch `shared-toy-control`, pushed, no PR yet); phase 3 (direct mode) built 2026-12-12 and tuned on hardware by the user 2026-12-13 (see *As tuned*; unpushed); phase 4 (channels) built and tested by the user 2026-12-13 (channel STOP no longer pre-empts a turn); 4b (designated commanders and a block flag, cloud channels only; broadcasts no longer carry commands; an unknown channel takes no commands) built 2026-12-13 and tried by the user on the phone against the test server (it works; the unit's `others.c` broadcast drop is not yet flashed or tried); 5 (user documentation) written 2026-12-13, uncommitted README copy pending the user's look; no release, version bump or tag yet.**  Decided in conversation 2026-12-12; all questions settled except those under *Open*.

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
- **Batteries** (0x5D, added later): the wearer's phone tells each watcher the battery of the devices in the classes they may control (`toys/share_battery.dart`), whoever arbitrates.  Sent when the page opens, on a change, and every minute in case it was lost.  A unit only passes it up, over direct comms, so that needs firmware that knows the op.
- **Arbiter**: `toys/arbiter.dart`, pure, clock passed in; shared cases in `test/share_cases.json`, run by `share_cases_test.dart`, for the unit's C port to run in phase 2.
- **Messages** (new ops 0x58 to 0x5A, signed to one person, `OthersCommand.version` unchanged): `toys/share_messages.dart`.  WATCH is the subscribe, the keepalive (every 30 s) and the leave; it carries the revision the sender has, and a different one gets a snapshot.  STATE and ACCESS go out together per class, at most about one a second per watcher with a trailing send; the sender of a change gets only an echo that advances its revision.
- **Receiver**: `toys/share_host.dart`, run from `CommController` for E-stim and for Vibe while no unit is connected.  Every applied command, the wearer's own included, updates the state.  The wearer's STOP ends every turn.
- **Page**: `toys/share_view.dart` and `ui/control_page.dart`: the turn note (you / free / who is in control / stopped), controls greyed while locked, incoming state applied without sending, held back while the sender is at the controls.
- **Settings and the log**: Permissions → Features → *Taking turns*; the command log sheet's *End their turn*.
- **Not done**: a STOP from others still stops only the class it names (the Toys page's STOP sends both); Display and Sounds rules are stored and shown but only the unit can enforce them (phase 2); direct mode (phase 3); the unit's STOP lock-out (phase 2).

## Phase 2 as built (the unit as arbiter)

- **The same logic in C**: `core/app/turns.c` (pure: arbiter, host and wire; no HAL, the clock passed in), a port of `arbiter.dart` and `share_host.dart`.  `app/test/share_cases.json` (arbiter) and `share_host_cases.json` (the watchers, revisions, pushes, bytes and bodies) are run by both: Dart by `share_cases_test.dart` and `share_host_cases_test.dart`, C by `platforms/host/tests/turns_test.py` (builds `turns.c` with the system `cc` and drives it through ctypes; it's in the Tests workflow's unit job).  Change a rule in one place and the other fails.
- **Where**: `others.c` admits every command the rules already allow (`turns_admit`) before `run()`, records what was done (`turns_host_apply`), and answers a sender's WATCH (0x58, relayed by the phone as a command from the server, over the server only, a replay table in RAM so a keepalive never writes flash).  Display and Sounds are admitted too, so the unit enforces their turns; they have no state, so the senders watching only get who holds turns.
- **Messages** (comm version 29, `comm.h`): 0x21 *share* (unit to phone: a sender's key and the 0x59 or 0x5A to send them; the phone signs and sends it over the server), 0x22 *stop* (phone to unit: 1 the wearer's STOP and whether it locks, 2 allow, 3 end this sender's turns; unit to phone: 1 or 0, the wearer's STOP is on or off), 0x23 *turns* (both ways, with one rule for all: who holds turns on that side, in pieces of four, said when it changes and every 30 s while there are any).  (0x20 is the remote button.)
- **Rules**: section 0x05 *sharing* of the rules document, 25 bytes: flags (bit 0 one rule for all, bit 1 STOP from others), the rule for all, then the four classes' own (id and rule).  A rule is a mode (0 open, 1 until they leave, 2 timed), the seconds (2 bytes) and the senders allowed.  `RULES_VERSION` stays 1, since an older firmware skips a section it doesn't know; a change to these rules ends every turn on the unit, as on the phone.
- **The wearer's STOP on the unit**: `others_stop_by_wearer()` (the Toys screen's STOP, the Sound Visualizer's, the app's `/api/stop`, and the phone's 0x22) stops every toy, ends every turn and locks commands out; only a STOP from others still passes.  `others_allow()` clears it.  The unit's STOP button reads **ALLOW** while it's locked, and tapping it allows.  Wherever the STOP came from, the other side follows: the unit's STOP stops what the phone runs (E-stim too) and shows TAP TO ALLOW there, the phone's STOP locks the unit.  A STOP with a unit connected always locks the unit (it is the emergency stop; the phone-only rule, locking only if something was playing, stays for the phone).
- **Who decides with a unit connected**: the unit for Vibe, Display and Sounds; the phone for E-stim only.  The phone relays a sender's WATCH to the unit (a leave goes to both) and passes the unit's STATE and ACCESS on.  Without a unit, or with an older firmware, the phone arbitrates Vibe as in phase 1.  *End their turn* in the command log goes to the unit too (the phone can't see who holds a turn there, so the button shows whenever a unit is connected).
- **One rule for all, across the two**: each side keeps the classes it runs, so each tells the other who holds turns (0x23) and counts them against the senders allowed, once each.  If both give away the last slot within about a second, **the unit wins**: the phone ends its own newest turns past the limit (`Arbiter.yields`) and stops what they set.  A list that isn't kept up expires after 90 s.  With per-class rules, or one rule and no unit, there is nothing to settle.
- **A STOP from others stops every toy class** (decided 2026-12-12): a Vibe STOP the unit did (told to the phone as heard) stops the box; an E-stim STOP from a sender stops the Vibe toys, the unit's and the phone's.  It takes no turn, costs none and locks nothing.

Not done in phase 2: the one-line turn note on the pages that send Display and Sounds (decided, later), direct mode (phase 3), channels (phase 4), the phone's glue (`CommController`) has no automated test beyond the message tests: the unit's side is exercised end to end by `unit_smoke_test.py` over the virtual unit's socket.

- **Denied and the request button**: a watch for a class the sender isn't allowed is answered with ACCESS standing *denied* (no state, no revision), by whoever answers for the class (the phone for E-stim, and for Vibe with no unit; the unit for Vibe, Display and Sounds).  The page greys out and shows an *Ask for permission* button; it sends op 0x5B (`ShareRequest`, the class id), which the wearer's phone (never the unit) lists as a permission request.  Opening a page doesn't ask by itself.  The button turns into "Asked ... Waiting for an answer" until the next ACCESS that isn't denied.
- **Display and Sounds sheets**: the sheets watch the wearer while open (`ShareView` now watches all four classes), show the same `TurnNote` as the Toys page (`ui/turn_note.dart`: in control, free, locked by X, stopped, or denied with the Ask button), and grey out and absorb taps (`LockedOut`) while locked.  The phone accepts a request for any of the four classes.
- **Command lines in conversations**: Vibe and E-stim commands (heard or sent) no longer add a line each.  A session is noted in the conversation when it starts (first command that was done) and when it ends (the sender leaves the controls, or 2 minutes of quiet; our own sessions only by the quiet), each with a link to the command log (`_controlActivity` in comm_controller.dart).  Refused commands appear only in the log.  Display and Sound commands keep their lines.
- **Floating STOP for the unit's toys**: the unit's STOP message (0x22) has a second flag bit, a toy is set to do something, so the phone's floating STOP shows for them.

## Phase 3 as built (direct mode)

- **Finding**: phase 0's "the unit hands everything up" held only for Vibe, Display, Sounds and texts.  `kind_of()` dropped E-stim (0x50/0x51) and the sharing messages 0x59 to 0x5B, and a watch was only taken from the server, so E-stim never worked over direct.  Turns for Vibe, Display and Sounds were already enforced for direct commands (`turns_admit` doesn't look at the route).
- **The unit** (`others.c` `share_command`, comm version 30): E-stim and 0x58 to 0x5B heard over direct are passed up to the phone as heard kinds `COMM_HEARD_ESTIM` (8) and `COMM_HEARD_SHARE` (9); nothing else is decided there.  A watch heard direct is also answered by the unit for Vibe, Display and Sounds, as one from the server.  All of these are deduped in RAM by sender and counter (the `share_seen` table), so none writes the senders' list to flash.  A server watch relayed by the phone is not passed back up.
- **The phone** (`comm_controller.dart`): `_onBoardHeard` takes the two kinds apart from the rest; E-stim goes through `_estimTake` (the same inbox, rules and turns as from the server, now with the direct flag), a sharing message through `_onShare` (a watch is answered by the phone for E-stim; the unit has answered the rest, so it isn't relayed down again; the sender is remembered in `_shareHandles` for the unit's replies).
- **Routes**: `_shareToPerson` (replies, a sender's watches and requests) uses the server if the person is on it, and otherwise the direct board, signed for them alone.  One way, not both: they come often.  The wearer's phone must be connected to its unit, or nothing is signed and a direct sender sees no answer (the unit still enforces turns).
- **Room**: a direct command holds 117 bytes of what (`OthersCommand.whatMax`), so `fitting()` (share_messages.dart) cuts an access to the holders that fit, and doesn't send a state that doesn't (the access that goes with it still says where the sender stands).  A Vibe state is at most 100 bytes of body, so it fits.
- **One rule for all**: unchanged.  Holders are kept by key, so a direct sender's E-stim turn is counted and mirrored like any other, and the unit still wins a race.  Direct E-stim has a longer path (radio, unit, BLE) so the window is a little wider.
- **E-stim offered over direct** (found in the first hardware try): a sender's page greys out E-stim unless the wearer's capabilities include it, and the phone said that over the server only; the unit's direct hello knew Vibe, Display and Sounds only.  The phone now tells its unit (comm.h 0x24, `unitEstimMessage`: 1 or 0, on change and every 30 s) and the unit adds E-stim, by asking only, to its hello's caps for 90 s after the last (`others_from_phone_estim`, `others_capabilities`).
- **Losing sharing messages over direct** (second hardware try: no status or synced state on the senders, packets lost now and then; the cause is not confirmed, these are the likely ones, fixed together):
  - Both the unit (`share_seen`) and the phone (`_shareSeen`) took a sharing message only if its counter was newer than the last from that sender, so a message whose first copy was lost and whose repeat came after the next one was dropped for good.  Now each takes a message once by sender and counter, whatever the order; old state is dropped by its revision, an E-stim command by the phone inbox's own counter.
  - A snapshot is up to eight messages (a state and an access for each of four classes) and a unit holds only eight in its checking queue, each needing a signature check.  Direct replies now go one every 150 ms (`_directShares`), a newer one of the same kind and class for the same person taking the place of one waiting.
  - A sender watching over direct says so every 10 s (`ShareWatch.watchEveryDirect`) instead of 30, so a lost push is made up sooner; the server stays at 30 s.
  - Acknowledgement watches and a resend were tried (a page that heard something said so, the wearer sent again if it didn't) and removed: see *As tuned*.
  - **Stale values after STOP** (fourth try: the levels went to 0, back to the old value for a second or two, then 0): a snapshot is taken whatever its revision (a wearer's app that restarted starts its revisions over), so a state sent again by the above, or held up on the way, put the old levels back until the next watch fetched the new ones.  A page now ignores a snapshot older than the state it has if that state came in the last 10 s (`ShareView.staleSnapshotMs`).
  - **0x5C, a state and an access in one message** (over direct only; one command, 300 ms of the unit's radio, instead of two): op, class, revision (4), the state's flags (bit 0 snapshot, bit 1 echo), the access's standing, the number of holders and each (length, name), then the state's body unless it's an echo (`ShareBoth` in share_messages.dart).  The wearer's phone makes it when a state and an access of one revision for one person are waiting together (`_shareToPerson`), cutting the holders to fit; the receiving phone splits it (`_onShare`).  The unit only passes it up (`kind_of`).  A pair that doesn't fit, or whose parts weren't queued together (the unit's own replies come one at a time), goes as two messages as before.  Replaces a waiting or unanswered state, access or pair of the same class.
  - **As tuned** (ten hardware tries, 2026-12-13): a change at one direct sender shows on the other's page in about 0.6 to 1 s, 1 to 2 s at worst.  Direct mode is limited by its radio (a unit carries one command per 300 ms, three copies of each, plus the signature check, and every message takes a hop each way), so this is where it stops; the server is faster.  What is kept: exact (sender, counter) dedupe; replies one per 300 ms (`directShareEvery`) but sent at once if the radio has been idle that long; a state and its access as one 0x5C (a lone one from the unit waits 60 ms for its partner); pushes to a direct watcher at most every 500 ms (`directPushEvery`), checked every 150 ms; a watch every 10 s; the stale-snapshot guard; a page holds someone else's change for 500 ms after its own command (`_holdFor`, was 1.5 s).  What was tried and dropped: acknowledgement watches and the resend (they filled the sender's one-command-per-300 ms queue ahead of its own commands, a Stop took 340 to 660 ms to arrive; nothing went missing without them).  Logged for the next look: `direct: 0x.. took N ms` on every direct command, `push to X: waited N ms` on the wearer, `page: change ... held` on a page.  Measured: radio hop 120 to 450 ms either way (no asymmetry between senders), pushes leave the wearer in 0 ms, a command to the wearer 340 to 660 ms.
  - A reply that can't be sent says why in the log (`share: no way to reach ...`).
- **A crash on the wearer's own Toys page** (since 9d5c49f, any class): `_turnNote` used `widget.target!`, null for the phone's own toys; the page built blank grey.  Fixed.
- **Tests**: `share_direct_fit_test.dart`; the C side through the existing `turns_test.py` and `unit_smoke_test.py` (no two-unit direct test on the host build).

## Phase 4 as built (channels)

- **A channel page** (`ui/control_page.dart`, `ui/channel_note.dart`, `toys/channel_state.dart`): the Toys page for a server channel, a direct group or Everyone has no watch and no turn note.  `CommController.channelStates` keeps, per channel and class (Vibe, E-stim), the toy commands the phone heard sent to it, by anyone not muted and whether or not our own toys took them, and the ones it sent itself, merged as a wearer's state is (`ShareHost.vibeBody` / `estimBody`).  It is kept while the app runs, not only while a page is open, and not saved.  A page applies what others sent without sending anything, held while you are at the controls like a wearer's push; its own sends are not applied back.  Nothing heard yet: *Not known yet. Nothing has been sent to this channel since the app started.*  After: *Last commanded by X, 2 min ago. This is what was sent to the channel, not what each person's toys did.*  On the E-stim tab: *People's E-stim ignores commands sent to a whole channel unless they've turned that on.*  No revisions, holders or acknowledgements: a channel has no wearer to ask.
- **Direct**: the unit hands up every valid Vibe and E-stim command in its group (phase 0 and 3), so a unit connected to the phone fills the same store; a phone with no unit hears no direct channel traffic and says *not known yet*.
- **E-stim ignores broadcasts and channel commands to begin with** (`RuleClass.defaultIgnore`): opt in under Permissions → E-stim.  A device that already stored an E-stim rule keeps its saved flags (no migration).
- **The open direct channel is a channel, not everyone** (`others.c` `permitted`, `HiveRules.decide`, `Permissions.heard`): *Ignore broadcasts* is now broadcasts only, *Ignore channel commands* covers the open direct channel too.  (The unit used to apply the channel flag to it anyway and the phone's E-stim inbox already counted it as a channel; the log counted it as everyone.)
- **Turns**: a command to a whole channel **takes no turn**.  It plays if the sender holds one or a turn is free, and is refused if others hold them all (`Arbiter.admit(channel: true)`, `turns_admit(.., channel)`, new `channelcmd` step in `share_cases.json`, run by both sides).  A channel can't be used to get past someone's turn, nor to lock others out.  **A STOP to a channel is the same** (`channelstop` in the shared cases): it goes through while a turn is free or when the sender holds one, and is refused when others hold them all, whatever *STOP from others* says; a STOP to one person still goes through when the wearer allows it.  A channel page's STOP sends both the Vibe and the E-stim STOP, and a STOP of either class zeroes both in the channel's state.  Wearers set their own rules, so one channel command can play for some members and be dropped by others (allowed or not, ignoring, a held turn); nothing tells the sender.  "Wild west" by design, until commanders are designated.
- **Message layouts**: none changed.  Firmware: `others.c` only (comm version unchanged).

## Phase 4b as built: designated commanders and a block flag (2026-12-13; cloud server only)

A channel can name **commanders**, and then only they may send channel-wide commands there; or it can **block all channel-wide commands**.  Each cloud server channel, root included, has its own settings and nothing is inherited.  Direct groups are not touched, and commands to one person are unaffected.

- **Three states**: nobody listed and not blocked is **open**, as phase 4 left it (the default); **commanders listed**: only they; **blocked**: nobody, commanders included (the flag wins over the list).
- **Marker lines in the channel description** (`comm/channel_rules.dart`, parsed and rewritten there; tests in `channel_rules_test.dart`):

      DroneLab: commander 1a2b3c4d5e6f7a8b Alice
      DroneLab: no channel commands

  The id is the app's usual 16 hex digits (first 8 bytes of the key); the name after it is only a label.  Editing keeps the rest of the description and replaces every `DroneLab:` line (paragraphs if the description has markup or is empty, lines if it's plain).  The parser strips HTML and also reads lines a server that drops markup has run together.
- **Who sets it**: only those with Write on the channel in the server's ACL (its admins; `PermissionQuery`, `MumbleClient.canWrite`).  Being a commander gives no say in the list: only Write holders add or remove commanders, and the server refuses anyone else's edit.  The editor is in **Channel details** (server channels), shown to Write holders; everyone else sees a read-only *Who can command it* line.  Commanders are picked from the people in the channel who have a key (and ourselves).
- **Fetched, not polled**: the server sends a channel's description with its state, or a hash when it's long, and then `RequestBlob` (field 3) fetches it; the server pushes a new state when it changes, so there's no expiry time.  A channel with no description is **open**.  One that is still being fetched (a long description, for the few seconds after connecting or after a change), or that has a `DroneLab:` line the app can't read, is **unknown** and takes **no commands** (the safer way; the log says *this channel's settings aren't known yet*, the note says so, and a Write holder's edit replaces the unreadable lines).
- **Enforcement on receipt**: `_onPluginData` calls `_channelTakes` for a channel-scope command whose op is a toy, display, sound or STOP command (`OthersCommand.isChannelCommand`; texts, calls, reactions and invitations are not).  Dropped before the unit or phone toys see it: no permission request, nothing in the channel state, and one log line per sender and reason in 10 s: *Not done: only this channel's commanders can send to it* or *Not done: this channel takes no commands sent to it* (via Cloud, To the channel).  A STOP from a non-commander is dropped too.
- **The senders' side**: `ChannelRulesNote` (channel page, Display and Sounds sheets): *In charge here: Alice, Bob (you)*, *Only Alice and Bob can command this channel* or *This channel takes no commands sent to it*, nothing for an open channel.  Sending is greyed out and disabled (the Toys page's controls and STOP, the sheets, the channel in the sound picker) when `commandsBlocked`, and `sendCommandTo` sends nothing to it.
- **Broadcasts carry no commands any more** (decided with 4b): a command signed for everyone is dropped by the app (`_onPluginData`, `EstimInbox`) and the unit (`others.c`, any kind but texts; the reaction to a broadcast text still goes), Broadcast is gone from the sound picker, and *Ignore broadcasts* is gone (rules bit 0x02 is unused).  **Firmware: `others.c` and `others_page.c`**, comm version unchanged.
- **Channel details also show** how many of the others offer each kind of control (an icon and a number for Vibe, E-stim, Display, Sounds, ourselves included), and each person (and our own row)'s row has the icons of what they offer in place of the signal bars.
- **Lessons from the first try**: a registered Mumble name has no password, and a password in the settings is checked before the certificate, so it kept a registered user out; the app now retries once without it (`password_plan.dart`).  A registered user is named by the server whatever name the client asks for.  To make someone a Write holder on the test server: register them from a desktop Mumble as SuperUser, then add them to the `admin` group of the root channel (DroneLab Comms).
- **Tests**: the decision and the marker text (`channel_rules_test`), and the controller's glue for the drop (`channel_commands_glue_test`: commanders, block, unreadable, other channels, STOP, texts, one person, broadcasts, one log line per sender).  Not tested: the permission query (who has Write) and the editor's write to the server.  `docs/app/permissions.md` described *Ignore broadcasts*: fixed in phase 5.

## Phase 5 as written (user docs)

- `docs/app/permissions.md`: Features (no *Ignore broadcasts*, E-stim ignores channel commands to begin with, broadcasts carry no commands), *Taking turns* (modes, how many senders, one rule for all, anyone's STOP, the wearer's STOP and ALLOW, channel commands take no turn), the command log's actions; `permissions_features.png` retaken on the Linux app.
- `docs/app/control.md`: *Taking turns*, *Watching someone's toys*, *Commands to a channel* (last commanded, commanders, block, unknown = no commands), E-stim over direct, STOP.
- `docs/app/text.md`: *Channel details* (who can command, offering control, the commander editor for those with Write).
- `docs/features/comms.md`: making someone a channel admin on a test or own Mumble server.  `toys.md`, `terminal.md`: broadcasts.
- Not done: the README's toy-control blurb still says "or the whole hive at once" (broadcasts carry no commands now); the new copy waits for the user's OK.  No screenshots of the turn notes, channel pages or the commander editor.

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

**Phase 2, the unit** (flash the unit and install the app; the host checks already pass: `python3 platforms/host/tests/turns_test.py`, `python3 platforms/host/tests/unit_smoke_test.py`)
- Ask for permission: sender A has no permission for Vibe or E-stim; its page greys out and shows the button.  Opening the page lists nothing on the wearer's phone.  Tap the button: a request appears on the wearer's Permissions Requests tab, and the button says it's waiting.  Allow it: the controls come alive and the button is gone.
- Rules reach the unit: change a rule in Permissions → Features → Taking turns, and the Permissions screen's sync says up to date; reboot the unit, reconnect, and the rule is still in force.
- Vibe on the unit, two senders: A sends, B's page shows A's levels, says *A is in control* and greys out; B's commands do nothing and the log says not applied.  Timed (Vibe set to 60 s): after A stops, B is free after the time.  Until they leave: A closes the page and B is free at once.  Senders allowed = 2: a third is locked out.
- Display and Sounds turns (set one of them to Timed, one sender): A shows words (or plays a sound), B's words or sound don't show or play, and the log says not applied; once the time is up B can.  The Display and Sounds sheets show the same turn note and grey out while B is locked out; with no permission for Sounds, the sheet shows the Ask button.
- The unit's STOP: with A holding a turn and something playing, tap STOP on the unit's Toys screen: the toys stop, the button reads **ALLOW**, the phone shows TAP TO ALLOW and E-stim stops too; A and B's commands do nothing (their pages say *Stopped by …*) except a STOP; tap ALLOW on the unit: both are free, and the phone's lock clears.  The Sound Visualizer's STOP does the same.
- The phone's STOP with a unit connected: the unit's button turns to ALLOW; tap TAP TO ALLOW on the phone and the unit clears too.
- Others' STOP: B (no turn) taps STOP on their Toys page: Vibe and E-stim both stop, A keeps the turn.  An E-stim STOP from a sender stops the unit's toys too.  Switch *STOP from others* off: B's STOP does nothing.
- Same rule for everything, with the unit connected: A takes a turn on Vibe: B is locked out of E-stim too (and the other way round: A takes E-stim, B is locked out of Vibe).  Race: A and B both start something, one on Vibe and one on E-stim, at the same moment (one sender allowed): afterwards only one holds the turn, and it is the one whose command reached the unit (the phone's E-stim turn ends and stops if it lost).  Both pages end up agreeing.
- End their turn: in the command log, a sender holding a Vibe turn on the unit: *End their turn* frees it and stops their toys.
- Unit away: switch the unit off in the middle of a turn: the phone takes over Vibe (turns start over, pages recover within about 30 s); switch it on again and it takes it back.
- Watching traffic: two watchers and a sender dragging a level, pushes about one a second each (the unit's log and the Mumble server).

- Conversations: a sender's Vibe or E-stim commands show as one line *started a HiveMind Control session* and, after they leave or 2 minutes of quiet, *ended the HiveMind Control session*, with a link to the command log; no line per command.
- Floating STOP: with the phone connected to the unit, setting any toy level (slider or pattern) shows the red STOP on every screen without its own STOP.

**Phase 3, direct mode** (flash a unit for the wearer and one for the sender, install the app on both phones; turn direct on on both units, same group, sender's phone off the server, e.g. its server disconnected)
- Watch: the sender opens the wearer's Toys page: after a moment it shows *Free* / who is in control, and the wearer's toy levels once something is set.  Closing the page ends the watch (a holder under *Until they leave* is freed).
- Vibe over direct, turns: set Vibe to Timed 60 s or Until they leave; two direct senders, or one direct and one server: only the first is in control, the other page greys out and names them; the second's commands do nothing and the log says so.
- Display and Sounds turns over direct, the same.
- The wearer's own Toys page (Vibe and E-stim) opens and shows its controls.
- E-stim over direct: the sender's E-STIM tab is enabled once the wearer's box is ready and E-stim isn't Off (the unit says so in its hello, a few seconds after the phone connects); allow the sender E-stim; the page lights up, a set plays on the box, STOP stops it.  Not allowed: the page greys out with the Ask button, and Ask lists a request on the wearer's phone.  The turn rules (Timed, one sender) hold as on the server.
- Others' STOP from a direct sender stops Vibe and E-stim and takes no turn.
- One rule for everything: a direct sender holding E-stim locks a server sender out of Vibe, and the other way round.
- Wearer's phone away (unit alone): turns still hold on the unit for Vibe, Display and Sounds, but the sender's page gets no answer.
- Many holders: three or more senders with long names holding turns: the access still arrives, with the first names only.
- Loss at range with voice (optional, only if wanted; the acknowledgement watch is off, so a lost push is made up by the 10 s watch): put the wearer's phone and unit across the room from a sender, run a voice call, and make a dozen changes (Vibe slider, Stop, E-stim set).  Note any control that stays wrong for several seconds.  If it does, add a quiet ack: one watch from the sender after about 1.5 s with nothing new heard (never during a burst, so it can't queue ahead of its own commands); or the wearer repeating its last push once a second after the last change.  Direct commands go behind voice (one per 100 ms, three copies, nothing confirms them), so replies will be slower than in the side-by-side runs.
- Traffic: with two direct watchers and a sender dragging a level, pushes stay about two a second each at most and the radio isn't swamped (voice over direct meanwhile still works).

**Phase 4, channels** (flash the unit for the `others.c` change; the host checks pass: `turns_test.py`, `unit_smoke_test.py`, and the Dart tests `channel_state_test`, `channel_note_test`, `estim_inbox_test`, `share_cases_test`)
- Cloud: three phones in one Mumble channel.  Open the Toys page for the channel on A: *Not known yet*.  B sets Vibe levels (and then a pattern): A's page moves to B's levels and says *Last commanded by B*; A's own sends say *you* and don't move the sliders back.  B sends a STOP: A's levels go to 0.  Leave the page and come back: it shows what was last sent.
- The same for the E-stim tab (once someone opts in): the note says E-stim is ignored unless turned on.
- E-stim defaults: on a fresh profile, Permissions → E-stim shows both *Ignore broadcasts* and *Ignore channel commands* on; a channel set from B doesn't play on A's box; switch *Ignore channel commands* off, allow B, and it does.
- Open direct channel: a unit on the open channel hears C's Vibe command: *Ignore broadcasts* on and *Ignore channel commands* off takes it; the other way round ignores it, and the log says "To the channel".
- Direct group (keyed): with the unit connected, the page fills from what the group sends; with no unit, it says *not known yet*.
- Turns: wearer W has Vibe on Timed, one sender, and A holds the turn with a 1:1 command.  B's channel command doesn't play on W's toys and the log says not in control; A's own channel command does.  With the turn free, B's channel command plays and **doesn't** show B as holding it (A's page says *Free*); A's next 1:1 command takes the turn.
- Channel STOP: A holds the E-stim (or Vibe) turn on W (Timed or Until they leave, one sender).  B taps STOP on the channel page: nothing stops on W and the log says not in control; A's own STOP on the channel stops it.  With the turn free (or Open), B's channel STOP stops W's toys, takes no turn, and every channel page then shows Vibe and E-stim at 0 by B.
- Display and Sounds: unchanged (no channel state).

**Phase 4b, commanders and the block flag** (flash the unit for `others.c`; the host checks pass: `channel_rules_test`, `permissions_test`, `estim_inbox_test`, `turns_test.py`, `unit_smoke_test.py`).  Needs a Mumble server where one account has Write on the channel (the SuperUser or an admin) and two or three DroneLab phones in it.
- Open by default: a channel with no markers behaves as before; the channel page and the sheets say nothing extra.
- Editor: as the admin, open the channel's details: *Commands to this channel* shows the switch and *Add a commander*; as a plain member the same panel is only *Who can command it*.  Add yourself and B: the description (in a Mumble client) has the `DroneLab:` lines, and everyone's channel page says *In charge here: …* (or *Only … can command this channel* with the controls greyed out and STOP disabled for C).
- Only Write holders can name them: a commander who isn't an admin has no editor.  If an admin's server refuses the change, the panel shows the server's message.
- Dropped: C (not a commander) can't send Vibe, E-stim, words, a picture or a sound to the channel (the controls are disabled); a hand-made command from C is dropped on A's phone and the log says *only this channel's commanders can send to it*, with no permission request and nothing in the channel's "last commanded".  C's STOP is dropped too.  A one-person command from C is unaffected.
- Block: switch on *Block commands to this channel*: even the commanders are greyed out, the note says it takes no commands, and the log says so.  Switch it off: the commanders work again.  Remove the last commander: the channel is open again.
- Unreadable: put a broken line (`DroneLab: commander xyz`) in the description: every phone's note says the settings aren't known yet and nothing can be sent; an admin's edit in the details panel replaces it.
- Description edited by hand (an admin's Mumble client) with the marker changed: every phone follows within a moment.  A long description (over the server's text limit) still works once fetched.
- A channel move: go to another channel; its own settings apply, nothing is inherited.
- Broadcast: Broadcast isn't in the sound picker; Text → Broadcast still sends texts and their reactions; a Vibe/E-stim command signed for everyone (e.g. from an old build) does nothing on the app or the unit.  Permissions → Features no longer has *Ignore broadcasts*.
- Counts: in channel details, *Offering control* shows a number for each kind that matches what the people's cards say, and each person's row shows their icons.

## Phase 0 findings

- **The unit has no STOP lock-out.**  `toys_stop_all()` only zeroes the channels and the next allowed command resumes straight away; only the phone's `stopByWearer` locks.  Phase 2 needs a new lock flag in C, checked before `run()` in `others.c` `receive()`, and a way to tell the phone about it.
- **Direct mode hands everything up.**  The unit passes every signature-valid command up to the phone through `comm_heard_to_phone()`, whatever its scope and whether or not it was applied.  These come only from senders in its own direct group and in radio range.  So phase 4 can merge direct channel commands.
- **Remove-slot** was left out of the log sheet in phase 0; it is added in phase 1, once slots exist.

## Open

- Phase 5 leftovers: the README blurb, optional screenshots (turn note on a locked-out page, a channel page's *Last commanded by*, the commander editor in Channel details), then the release (comm v30, app and firmware together, 0.10.7 or later) and the PR; the unit needs the `others.c` / `others_page.c` flash for the broadcast drop.
- Direct mode (phase 3) is built and tuned on hardware (about 0.6 to 1 s sender to sender); the test plan above is what to repeat after changes.  Not decided: E-stim over a *channel* heard direct (rules count an open direct channel as a channel, not everyone, so it stays ignored by default); that is phase 4.
- The sender's own control sessions end only by quiet, not when they close the controls.
- No automated test for the rest of the `CommController` glue (watch relay, session notes, request handling); the channel drop has one.

- Watchers are told the names of the holders only, not of other watchers (decided).
- Direct-mode channels: answered by phase 0 (the unit hands them up); nothing left open there.
