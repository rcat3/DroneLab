# ELP stereo camera (ELP-USB3D1080P02-H110)

The stereo USB camera HiveSight uses for live and recorded 3D pictures: two 1/2.7" sensors and two M12 lenses (113 degrees across) on one 80 x 16.5 mm board, with the lenses 60 mm apart. It shows up as a normal UVC webcam, with the two eyes side by side in one wide frame: 2560 x 720 at 30 frames a second matches what the sender uses.

- `camera.scad` - The board's dimensions, measured with calipers, with the ones that are only assumed marked.
- `stereo_camera_housing.scad` - A tripod-mounted case for the camera on its USB cable, in two halves split along the lens axes: a lower half with a block for a 1/4"-20 brass heat-set insert, and an upper half with a tower for the cable's plug.
- `render.sh` - Renders the two halves to `stl/`, each turned onto its split face for printing.

## Why two halves

The lenses are wider at the front (17.6 mm) than the tubes round them (14.6 mm), so the camera can't go in through the tubes, and the lenses shouldn't be taken off. Instead it's laid in the lower half and the upper half goes over it. The checks below test that way in, not only the final position.

## Building it

You need four M2 x 14 screws, a 1/4"-20 heat-set insert (8 mm across, 8 mm long) and a small cable tie.

1. Print both halves as they come. Each is on its split face, so the insert hole is vertical and nothing needs supports except, possibly, the top of the lens tubes' arches. Use good cooling. Black is best.
2. Press the insert into the block under the lower half with a soldering iron. The hole is deeper than the insert, so the iron's tip can go through it without bottoming out.
3. Put the cable's plug on the camera. The connector is on the top edge, which is the way up the picture comes out upright, left eye on the left.
4. Lay the camera in the lower half, with the plug standing up. Lower the upper half on, with the plug going up into its tower.
5. Put the four screws up through the lower half from underneath, into the upper half.
6. Tie the cable to the tower through the two slots in its front wall, so a pull on the cable doesn't reach the connector.

The four screws are at the corners, two at each short end, one near the front and one near the back. They go up through the lower half, with their heads sunk in counterbores, and into the upper half.

The board is held between the plate and four pads under its corners, and located by its pocket. There are no pins through its mounting holes: it goes in sideways, so they'd block it.

## Checks

Run these with OpenSCAD. Each should say the object is empty.

- `openscad -D 'part="check"' stereo_camera_housing.scad -o /tmp/x.stl` checks that the camera and its plug clear both halves, in place and on the way in.
- `openscad -D 'part="front_check"' stereo_camera_housing.scad -o /tmp/x.dxf` checks that nothing of the front of the board shows from the front but the two lens bores.

## Not checked with a print yet

The numbers that were assumed: where the lens starts to widen towards its 17.6 mm front (taken as 13 mm, which is also where the tubes end), how far the connector reaches into the board (7.5 mm), the cable plug's size (13.4 x 8 mm, 20 mm long: the tower and the tie slots follow its length, so measure yours), the heat-set insert's hole (7.6 mm), and anything small on the front of the board between the lenses, which gets a shallow recess in the plate.

## The picture

The two halves of the frame aren't perfectly lined up: in one test the right eye's picture sat about 20 pixels lower than the left's, with a little roll between them. That's in the camera, not the case, and is corrected in the sender from a checkerboard calibration (`tools/hivesight-sender/calibrate_stereo.py`; see `docs/development/hivesight-switcher.md`).
