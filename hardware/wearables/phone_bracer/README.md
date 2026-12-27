# Phone Bracer

A forearm mount for the phone, for suits with no pockets.  The phone rides along your forearm, where you can see and use it, and a compartment on the thumb side holds a Bluetooth remote as a [talk button](../../../docs/features/comms.md#the-talk-button).  Wear it on the arm you don't write with.

**Status:** a first draft.  Nothing has been printed yet, so none of the fits, clicks or springs have been checked.

## Parts

| Part | What it is |
|---|---|
| `bracer` | The curved plate on top of your forearm, with a rail (the land) along it and the talk button's compartment on its side |
| `mount` | Slides along the land and is screwed where you want it.  The socket of a quarter-turn twist lock |
| `plug` | The other half of the lock, screwed to the back of the cradle |
| `cradle` | Holds the phone by its corners, with printed springs, so it goes in and out without tools |
| `ptt_lid` | Closes the talk button's compartment, with two flaps that press the remote's two buttons |
| `ptt_marks` | A raised hexagon for the talk flap, a cross for the STOP flap, and a ridge to go between them |
| `fit_test` | Two short slices of the bracer, to check the fit on your arm first |

## What you need

- 1 x M3 x 12 screw, for the mount.  Its head sits in a counterbore 6.2 mm across and 3.4 mm deep.
- 3 x M3 x 8 countersunk screws, for the plug.
- 2 x straps, 25 mm wide, such as hook-and-loop, long enough to go round your forearm and overlap.
- An *AB Shutter3* Bluetooth remote, for the talk button (optional).
- Glue, such as superglue, for the lid's marks.
- PETG.  PLA softens in a hot car or against a warm arm.

The screws cut their own threads in 2.6 mm holes.

## Set it up for your arm and phone

The settings are at the top of [`phone_bracer.scad`](phone_bracer.scad).

**Your arm**, measured over whatever you'll wear under the bracer:

| Setting | What to measure | Default |
|---|---|---|
| `arm` | Which forearm it goes on, `"left"` or `"right"` | `"left"` |
| `wrist_circ` | Around the wrist, over the wrist bone | 175 mm |
| `forearm_circ` | Around the forearm, 150 mm (`forearm_dist`) towards the elbow from the wrist bone | 260 mm |

If it rocks or pinches although the two measurements are right, your arm is rounder or flatter there than assumed: adjust `wrist_aspect` or `forearm_aspect`, the arm's width over its depth.

**Your phone:** set `phone` to a name in [`phones.scad`](phones.scad).  The presets come from the makers' published sizes, with estimated camera bumps, so measure your phone before printing a cradle.  For a phone that isn't listed, set `phone = "custom"` and fill in `custom_phone`.  If a case stays on the phone, add its extra length, width and thickness in `case_add`, unless the preset already includes it.  The default is a Galaxy S23 in an OtterBox Defender.

Set `ptt = false` to leave out the talk button's compartment.

## Printing

Run `./render.sh` in this folder to render the parts to `stl/` (it needs [OpenSCAD](https://openscad.org/)), or name the ones you want, such as `./render.sh mount plug`.  The parts come out turned the right way up to print, and are meant to need no supports.

| Part | How it prints |
|---|---|
| `bracer` | Standing on its wrist end, 160 mm tall |
| `mount` | On its top face |
| `plug` | On its lugs |
| `cradle` | Flat on its back |
| `ptt_lid` | Upside down, on its top face.  If the slots round the flaps fuse, run a knife through them |
| `ptt_marks` | Flat, pegs up |

Print in this order, to find problems while they're cheap:

1. `./render.sh fit_test` - strap or hold the slices on your arm, and correct the measurements if they don't sit flat.
2. `./render.sh mount plug` - check that the lock turns and clicks.  If it binds or rattles, adjust `ledge_clr`, `cav_clr`, `lug_clr` or `detent`.
3. The rest.

## Putting it together

1. **Plug to cradle:** lay the plug's flat face on the back of the cradle, with its four lugs pointing to the cradle's two ends and two sides.  Put the three countersunk screws in from the phone's side.  The screw holes also line up in two other positions, and the lock won't close properly in those.
2. **Mount to bracer:** slide the mount onto the land, and screw it through into one of the holes along the land.  Either end of the mount can take the screw, which gives you more positions.  On a right arm the holes are on the other side of the land, so turn the mount end for end.
3. **Straps:** loop one through the pair of slotted tabs at each end.

## The talk and STOP buttons

1. Glue the marks into the lid: the hexagon on the flap over the big button, the cross on the one over the small button, and the ridge in the channel between them.  To talk with the small button instead, set `ptt_talk = 1` and the hexagon and cross swap.
2. Switch the remote on, and pair it with your display unit, not the phone: see [The talk button](../../../docs/features/comms.md#the-talk-button).
3. In the app, on the same **Remote button** page, switch on *STOP for E-stim*, then use the two **Choose** buttons to give the hexagon's button the talking and the cross's the STOP.
4. Lay it in the compartment face up, with its power switch towards the outer edge, at the window in the wall.  Its strap loop then points to the elbow on a left arm, and to the wrist on a right arm.
5. Slide the lid on from the elbow end until it clicks.

Feel for the ridge: the hexagon talks, and the cross stops.  STOP stops every toy, vibes as well as E-stim; hold it for 5 seconds to allow commands again.  Try both buttons before you rely on them.  To change the battery, slide the lid off towards the elbow by its grooves.

## Using it

- **Phone in:** its top, with the camera, goes at the wrist end.  Slide its bottom end under the corners at the elbow end, pushing that jaw back, then lay the top down by the two fixed corners and let the jaw push it into them.
- **Phone on the arm:** hold the cradle turned 45 degrees anticlockwise from where you want it, push it onto the mount, and turn it clockwise until it clicks.  It locks along the arm for landscape, or across it for portrait.
- **Phone off the arm:** turn the cradle back 45 degrees anticlockwise and lift.
- **Phone out:** push it towards the jaw and lift the top end.

## License

This is an original design by Rubber Cat, licensed under the [Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International License](https://creativecommons.org/licenses/by-nc-sa/4.0/), with the same permission to have it printed for your own use as the other hardware: see [Licenses](../../README.md#licenses).
