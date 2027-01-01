# E-stim

*The DroneLab app, with a DG-LAB Coyote 3 box.  No display unit needed.*

E-stim sends small electrical pulses through pads on your skin.  With DroneLab, your phone runs a **DG-LAB Coyote 3** box over Bluetooth, and the drones you allow can play it: by their own phones, from a conversation with you, wherever they are.  It is part of [HiveMind Control](../app/control.md), beside your [toys](toys.md), and it works with or without a display unit, since the phone does everything.

**Read the [E-stim safety notes](../app/e-stim-safety.md) first.**  The app shows them and asks you to agree before it lets you set anything up, and they cover who shouldn't use e-stim, where the pads never go, and what it means to let someone else play your box.  You use it entirely at your own risk.

| ![Safety notes first](../images/app/estim_safety_first.png) | ![Look for the box](../images/app/estim_setup_box.png) | ![Connected, with Feel](../images/app/estim_setup_connected.png) | ![Find your limits](../images/app/estim_find_limits.png) | ![E-stim in Permissions](../images/app/estim_permissions.png) |
|:-:|:-:|:-:|:-:|:-:|
| Safety notes first | Look for the box | Connected | Find your limits | Permissions |

## What it can do

- **Two channels, A and B**, each from 0 to 100 % of **your** range.
- **Eleven presets**, the shapes that play: *Waves*, *Stroke*, *Climb*, *Combo*, *Intense*, *Rhythm*, *Toggle*, *Orgasm*, *Random 1*, *Random 2* and *Torment*.  They're the names and shapes of the MK-312BT box's modes, copied from measurements of one, so a group sees the same list whichever box someone has.  A Coyote won't feel identical to an MK-312BT: it pulses at 100 Hz at the most (the MK-312 goes to 333), so faster parts of a preset are played at 100 Hz with wider pulses to keep the same strength, and *Toggle* in particular is still being compared.  The presets play on the wearer's phone, so they play the same whoever is sending them.
- **Effect**, the preset's speed, like the MK-312's multi-adjust dial, set with step buttons (**−10 −1 +1 +10**): more is faster, and it rests at 128.
- **Feel**, two numbers the Coyote keeps (*Low-rate throb* and *Pulse width*), for smoother or thumpier slow settings.
- **STOP**, always in reach, which sets both channels to 0 and stops the pulses at once.  While any of your toys is playing, a red **STOP** floats over every screen of the app (drag it out of the way), unless the screen already has one.  Changing the preset cuts the old one at once and brings the new one in over a couple of seconds, as the MK-312 does.
- **A STOP of your own**: a button you can press without the screen.  Either the Bluetooth remote paired with your unit as its [talk button](comms.md#the-talk-button), or a gamepad or keyboard-mode remote paired with your phone (Android), the one used for [HiveSight](../hivesight/stories.md#asking-the-viewer).  The remote is paired and its buttons chosen under Setup → Display Unit → General Setup → *Remote button*; the controller's under Setup → E-stim.
- **STOP stops every toy**, vibes included, wherever it is (the Control page's STOP, the floating one, the unit's remote, a controller) and holds commands off for all of them.
- **STOP and allow are heard**: a STOP plays three falling notes and allowing plays four rising ones, through the headphones if they're on and the phone's speaker if not (not during a HiveSight session), so you know it took even when the phone is out of sight or can't buzz, as a tablet can't.
- **After a STOP, nothing gets in**: commands from other people are refused until you tap to allow them again, on the floating button (it turns into *TAP TO ALLOW*) or on the STOP bar.  Someone sending a STOP doesn't lock you out, and a STOP before anything has played locks nothing.  Holding STOP down for 5 seconds allows commands again, with no need to get the phone out (it buzzes once, if the phone can): on the unit's remote, and on a controller button chosen as STOP.  Allowing starts again from 0: the levels on the Control page are put back to 0, so the next change doesn't jump to where it was.  Someone controlling you from their own phone may still show the old levels, so the first command after you allow comes up gradually from 0 over a couple of seconds, for vibes and E-stim alike.

## Finding the box

A Coyote 3 only shows itself to a phone it hasn't met while it is in **pairing mode**.  Turn it on, close the DG-LAB app, and pull down (don't press) the wheels on both sides at once until the lights on its shoulders flash yellow and blue.  Then tap **Look for it** in Setup → E-stim.  Once your phone has used it, it remembers the box and finds it again without pairing mode.  If it says it couldn't find the box, check it's in pairing mode and that nothing else, such as the DG-LAB app, is connected to it.

**No box?** The app on a computer has a virtual one: **Use it**, beside *Virtual Coyote* in Setup → E-stim.  It takes limits and commands as a real box does, and a window of its own shows what it would be putting out.

## Your limits come first

Nobody can play your box until you've connected it and set your own limits, each time you turn E-stim on.  For each channel you find where you first feel it, then the most you would want.  Everything anyone sends is a **share of that range**, and 100 % is the limit you chose, which nothing can go past.  Nobody sends a strength, so nobody can send more than you allow.  Strength only climbs at the rate you set, never in a jump, and falls at once.

The steps, with the buttons, are in [Setup: E-stim](../app/control.md#setup-e-stim).

## Letting others play it

E-stim is the strictest kind of control:

- It has **no Anyone**.  Only the people you've switched on in [Permissions](../app/permissions.md) can play it, and someone who isn't allowed has to ask you first.
- Turning it to *Nobody* stops the box at once and forgets your limits.
- Others only see E-stim among what you let them control while your box is connected and your limits are set.
- Every command, and who sent it, is in Permissions' log.
- If the box and phone lose touch, the box drops to 0 and starts from 0 again when it's back.  Don't rely on that to protect you: keep a way to stop that you can reach, and never leave it playing with nobody watching.

## Playing someone else's

If the box isn't connected, or it's connected but your limits aren't set, the E-stim page on the Control page says so at the top, with a button that goes straight to Setup → E-stim (**CONNECT** or **SET LIMITS**).

From a conversation with them, tap the HiveMind Control button, then **E-stim**: buttons for each channel (**−5 −1 +1 +5**), the preset, the effect, and **STOP**.  See [HiveMind Control](../app/control.md#e-stim).  It goes over the server only, so it doesn't work over direct mode, and it needs them to have the app running with their box connected.

## What's tested

- **Tested:** the Coyote 3, by us, on a real box, from the phone.
- **Not supported:** other boxes.  The MK-312BT's modes are the model for the presets, but the app can't drive one yet.
- **Not tested:** other people's boxes, and playing a box across a poor connection.  Please [tell us](https://github.com/rcat3/DroneLab/issues) how yours goes.

None of this is made, supported or endorsed by DG-LAB.  Firmware updates on a box could change how it responds.

For how it's put together, see [E-stim: presets, engine and the Coyote 3](../development/e-stim.md).
