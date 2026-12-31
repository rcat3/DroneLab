# Permissions

Others in the hive can control parts of your unit: put words on its [Terminal](../features/terminal.md), play a [sound](../features/sound.md#sounds-from-others) from its speaker, run your [Vibe toys](../features/toys.md), or play your [E-stim](control.md#setup-e-stim) box.  **Permissions** is where you choose who can, see who's asking, and look back at every command that came.  The choices are kept in the app, which gives them to your unit: your unit goes by the last it was given, so they work whether or not your phone's with you.

Open it from *Setup*, or from the [links sheet](connecting.md#the-links-sheet) that pulls down from the status strip.  When someone's asking, a yellow raised hand with a count shows on the [status strip](README.md#the-status-strip), on the links sheet and in Setup.

Back to [the app](README.md).

## Features

<img src="../images/app/permissions_features.png" width="300" alt="The Features tab for Vibe: Nobody, Allowed or Anyone, Ignore channel commands, Taking turns with One rule for all toys, When several people send and Anyone you allow can STOP, and each person with a switch">

Pick a feature from the chips at the top, *VIBE*, *E-STIM*, *DISPLAY*, *SOUNDS* and *HIVESIGHT*, and any more to come, to see one at a time.  A feature set to *NOBODY* has its icon grayed.

**Who can control it**:

- **NOBODY**: everyone's commands are ignored.  Who you've allowed is kept for when you turn it back on.
- **ALLOWED**, to start with: only the people switched on below.  Commands from anyone else aren't carried out, and come in as [requests](#requests).
- **ANYONE**: everyone's commands are carried out.  The switches for each person make no difference while it's set.

One more switch ignores some commands whoever they're from, allowed or not:

- **Ignore channel commands**: commands sent to a whole channel, server or direct, rather than just to you.  The open direct channel counts as a channel, as anyone nearby can hear it.

With it on, only commands sent to you alone get through.  Commands are never carried out when they're sent to *everyone* (a broadcast): a broadcast carries texts and their reactions only, so one person can't set off everyone's toys at once.  Who may command a *channel* is for the channel to say: see [Commands to a channel](control.md#commands-to-a-channel).

**E-stim is different**: there is no *ANYONE* for it, and only the people you've switched on can play it.  It also starts with *Ignore channel commands* on, so a command sent to a whole channel never plays your box until you switch that off.  Turning it to *NOBODY* stops the box at once and forgets your limits, so setting them again is part of turning it back on.  Someone who isn't allowed asks first, as for the others.  Read the [E-stim safety notes](e-stim-safety.md) before you allow anyone: they cover what it means to let others play your box.

**People** is everyone on your list: anyone who's sent you a command, or been allowed something.  Switch someone on to let them control the feature.

### Taking turns

When two people send to you at once, your toys would do whatever came last, and each of them would see something different.  **Taking turns**, at the bottom of each of *VIBE*, *E-STIM*, *DISPLAY* and *SOUNDS*, is how you decide who is in control:

- **Everyone at once**: everyone you allow can send whenever they like, and the last command wins.  To start with, this is how *Vibe*, *Display* and *Sounds* work.
- **One at a time, until they leave**: the first to send has control until they close the controls.  Others wait.
- **One at a time, for a set time**: the first to send has control until they've sent nothing for the number of seconds you set (it's counted from their last command, so carrying on keeps the turn).  To start with, *E-stim* is this, for 60 seconds.

**How many senders at once?** lets more than one hold control: with 2, two people share your toys and a third waits.  **One rule for all toys** makes a single rule cover every kind, so whoever is in control of one is in control of all of them, and everyone else is locked out of all of them.  That gives one person complete control.  The rule you set is the same on your unit and on your phone, so it holds whichever of them is running your toys.

Everyone waiting sees who is in control, on their own controls, which grey out until it's their turn or the turn is free: *Alice is in control*.  Anyone with the controls open also sees what the person in control has set, and sees it change as they change it (see [Watching someone's toys](control.md#watching-someones-toys)).  Someone who isn't allowed yet sees an **Ask for permission** button, which makes a [request](#requests) for you.

**Anyone you allow can STOP** is on to start with: a STOP from anyone you've allowed stops every kind of toy, even from someone who isn't in control, because stopping must always work.  It doesn't end anyone's turn.  Off, only the person in control can STOP and a STOP from anyone else is ignored.

**Your own STOP** is the emergency stop.  Pressed on screen, the floating one or your unit's button, it stops every toy you have, ends everyone's turn and locks commands out until you allow them: **TAP TO ALLOW** in the app, or **ALLOW**, which your unit's STOP button reads while it's locked.  Only a STOP from someone else you've allowed still gets through.  Whichever of your phone and unit you press it on, the other follows.

How the turns are kept, and what was tried, is in [the development note](../development/shared-toy-control.md).

A command to a whole channel takes no turn: it plays if you're not in the middle of someone's turn, and is dropped if others hold every turn, so a channel can't be used to get past someone's turn. 

## People

Everyone on your list, with icons for what each is allowed.  Tap someone to choose everything they can control at once.  The remove button takes them off the list and allows them nothing: if they send you a command again, it comes in as a new request.

People are known by their identity, not their name: their app signs each command with a key only it has.  So it's one entry whether they reach you over the server or direct, and nobody can pass as someone you've allowed by taking their name.  Someone using a name another person had first is marked ⚠.

## HiveSight

*HIVESIGHT* is about who may **guide you** in [HiveSight](../hivesight/README.md), not about commands to your unit, so it's kept on the phone.  Its *NOBODY*, *ALLOWED* and *ANYONE* mean the same as the others: *ALLOWED* lets in only the Guides, and the authors of recordings, you've switched on, and the first time one invites you, or you play their recording, the app asks.  Two switches below it hold whatever you've allowed:

- **Ignore light pulses**: never show the flashing light pulse in a session or a recording, whoever guides you.
- **Ignore toys**: never let a Guide or a recording use your toys (Vibe or E-stim), even if you've allowed them on *VIBE* or *E-STIM*.

While a HiveSight view is open, your toys answer only your Guide: commands from other people over HiveMind are not played, and are refused in the conversation, until the view closes.  A Guide can only run your E-stim box if you've put them on your *E-STIM* list.  Your own STOP stops everything and keeps the Guide out until you allow commands again.

<img src="../images/app/permissions_hivesight.png" width="300" alt="The HIVESIGHT feature: Nobody, Allowed or Anyone, Ignore light pulses and Ignore toys, and each person with a switch">

## Requests

<img src="../images/app/permissions_requests.png" width="300" alt="A request from RCat-Linux2: wants to control the Terminal, what they last tried, and Decline or Accept">

A request appears when someone who isn't allowed sends you a command for a feature set to *ALLOWED*.  Their command isn't carried out, and they aren't told either way: they just send, and it works once you've allowed them.  Several commands from one person make one request, with each feature they tried and their latest command.

- **Accept** asks what to allow them.  The feature they asked for is already checked; check others to allow those too, or **Allow all**.  A feature you've set to *NOBODY* can be checked: it takes effect when you turn it back on.
- **Decline** leaves everything as it was, and moves them to [Declined](#declined).

<img src="../images/app/permissions_accept.png" width="300" alt="Allow Hal to control: Vibe checked, Terminal not, and Allow all or Allow">

A request is only made while the app's linked to your unit: with your phone away, commands from people you haven't allowed simply aren't carried out.

The request also shows in the [text conversation](text.md) the command came by (the channel's, or that person's), as a card above the text box with **Accept**, **Decline** and **Details**.  Only you see it.  A raised hand marks the conversation and the **Text** tab until you answer.

When one comes in:

- **Attention tone**: four short notes in your headphones, unlike the text tone or the ring.  In *Setup*, under *Headphones*, with a play button to hear it.  It's on to start with.
- **Permission requests** notification: in *Setup*, under *Notifications*.  Tap it to open Permissions.  It's on to start with.  A lock screen set to hide sensitive content doesn't show who's asking.

Your unit plays no sound for requests.

## Declined

<img src="../images/app/permissions_declined.png" width="300" alt="Declined: RCat-Linux2, declined for the Terminal, with remove and Allow">

Their commands for what you declined don't make new requests; the [log](#command-log) still notes them.

- **×** takes them off this list, so their next command asks again.
- **Allow** lets you allow them now, without waiting for a new request.

## Command log

<img src="../images/app/permissions_log.png" width="300" alt="The command log: each command with its time, who sent it and what, whether it was done, and how it came; requests declined and allowed">

The log button at the top of Permissions lists every command that came to you, newest first, with the time:

- **Who and what**: *RCat-Linux2 put "Report to the hive" on your display*, or *set your toys on V1 to 4*.
- **What came of it**: *Done* (green); *Not done: they asked for permission* or *their request is waiting* (yellow); or *Not done* and why (red): the feature's off, you ignore commands sent to a channel, the channel doesn't take commands, it isn't their turn, you declined them before, or you muted them.
- **How it came**: *Cloud* (the server) or *Direct*, and whether it was sent *To you only*, *To the channel* or *To everyone*.

Accepting, declining and allowing are noted too, in pink.  It keeps the last 500 entries; the button at its top clears it.  A command that came both ways is listed for each.

**Tap an entry** to deal with the person who sent it, in two taps, without leaving the log:

- **Mute** them: their commands, texts and voice are ignored, and the switch turns it back.
- **End their turn**, while they hold one: others can send, and what they set is stopped.
- **Allowed to control**: a switch for each of *Vibe*, *E-stim*, *Display* and *Sounds*, as on their [card](#people), to change what they may do from now on.

An entry from before the log kept who sent it has no actions.

## What others see

Each unit tells the others what its wearer lets others control: over the server through its app, and over direct mode in the unit's own hello.  It says each feature that's *ALLOWED* or *ANYONE*, and leaves out those set to *NOBODY*, *Vibe* while no toy is connected, *Sounds* on a unit without a speaker, and *E-stim* until your Coyote box is connected and your limits are set.  For Vibe, it also says which channels your toys follow, so their apps gray out the rest.  It says nothing about who in particular you've allowed.

<img src="../images/app/person_capabilities.png" width="300" alt="What RCat-Linux2 lets others control: under Toys, Vibe, and under Display unit, Terminal, both only people they allow">

On someone's card ([Voice](voice.md#whos-there)), *Lets others control* shows an icon for each.  Tap it for the whole list: *Anyone can control it*, *Only people they allow*, or *Not available*.  See [HiveMind Control](control.md#sending) for how it's used.

## Your phone and your unit

Your permissions, who you've muted, and how your toys are [set up](control.md#setup-pairing-and-mapping) are kept in the app, and sent to your unit whenever they change and each time it connects.  The unit keeps the last it was given and goes by them on its own, so commands still work while your phone's away.  The line at the top of Permissions says whether your unit has them: *Your unit has these*, *Sending these to your unit*, or *Kept on your phone* while it isn't connected.

On the unit itself, each feature's *Others* page (the Toys feature's *Hive Commands*, the Terminal's *Hive Display*, the Sound feature's *Hive Sounds*) shows its setting and who's allowed, but you change them here.  The one thing you can do on the unit is **Turn off**: it stops that feature taking anyone's commands straight away, without your phone.  The app picks that up as soon as it's connected, and you switch it back on here.

A new phone, or the app installed again, takes on the unit's permissions the first time it connects, rather than starting afresh.
