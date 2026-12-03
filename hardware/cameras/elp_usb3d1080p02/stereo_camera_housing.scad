// Housing for the ELP stereo camera: a tripod-mounted case for the camera
// alone, on its USB cable. It has room neither for a battery nor a computer
// yet; those are meant to go behind it later.
//
// It's two halves, split along the plane through both lens axes (y = 0, with
// the connector's edge, +y, in the upper half). The lenses are wider at the
// front than the tubes round them, so the camera can't go in through the
// tubes: it's laid in the lower half, the upper half goes over it, and four M2
// screws hold the halves together.
//
// The parts:
//  - lower: the bottom half, with the tripod block under it.
//  - upper: the top half, with the tower for the cable's plug.
//
// Each half has its part of: a plate on the camera's front face, with square
// windows for the lens holders, which locate the camera; a short tube round
// each lens, which stops stray light and protects it, and ends 13 mm above the
// board, below where the lens widens, so it can't cut into the picture; a
// pocket for the board; and the back wall, with pins through the board's
// mounting holes and pads under them, which hold the board against the plate.
// The whole front of the board is covered: the windows are only as deep as the
// holders' square bases, with a roof over their corners, and the connector sits
// under a raised strip.
//
// The connector is on the top edge, facing up, so the cable's plug stands up
// out of the case. A tower in the upper half boxes the plug in on its top-edge,
// front and side faces, with the back open so the cable can leave that way. Put
// the plug on the camera first. Above the plug the cable is held with a cable
// tie through two slots in the tower's front wall, so a pull on the cable
// doesn't reach the connector.
//
// The camera's pads: pins through its mounting holes would block it going in
// sideways, so the board is held between the plate and four pads under its
// corners, and located by the pocket.
//
// Under the case is a block with a hole for a 1/4"-20 brass heat-set insert,
// for the tripod screw. It also fits a handle.
//
// Print each half on its split face (the files are already turned that way),
// so the tripod block points up and the insert hole is vertical. You'll need
// four M2 x 14 screws, a 1/4"-20 heat-set insert (8 mm across and 8 mm long,
// knurled) and a small cable tie. Press the insert in with a soldering iron:
// the hole is deeper than the insert, so the iron's tip can go through it.
//
// Render a part with, for example:
//   openscad -D 'part="lower"' -o lower.stl stereo_camera_housing.scad
// Part "check" checks the camera and its plug clear the housing, both in place
// and on the way in, and should come out empty. Part "front_check" checks
// nothing of the front of the board shows but the lens bores, and should too.

part = "preview";           // "preview", "lower", "upper", "check" or "front_check"

include <../../common/shapes.scad>
include <camera.scad>

/* [Housing] */
clr = 0.25;                 // gap round the PCB
wall = 2.4;                 // top and bottom walls
end_wall = 5.5;             // end walls, thicker for the screws
window_depth = holder_sq_h + 0.3;   // the lens holders' square windows, as deep as their square bases
roof = 1.2;                 // plate left over the windows' corners, so nothing shows through them
plate_t = window_depth + roof;      // the front plate
back_pocket = 3.2;          // behind the PCB, for the components
back_t = 2.6;               // the back wall
relief = 1.2;               // shallow recess in the plate's back, for small parts on the board's front
hood_wall = 1.6;
hood_d = holder_round_d + 0.6;      // the bore round each lens, the same all the way up
tube_h = 13.0;              // the tubes end here: the lens is wider above (17.6 mm)
window_clr = 0.4;           // round the square lens holders
pad_slack = 0.1;            // pads stop this short of the PCB, so tolerance can't stop the halves closing

/* [Joining the halves] */
screw_z = [-3.7, 1.2];      // M2 screws, at the four corners, going up through the lower half into the upper
screw_hole = 2.2;
screw_head = 4.4;
screw_head_depth = 5.5;     // heads sit this deep, so the screws are 14 mm
screw_pilot = 1.7;          // self-tapping M2, in the upper half
screw_pilot_depth = 9.0;

/* [Cable] */
plug_w = 13.4;              // assumed: the cable's USB-C plug, across the board
plug_h = 8.0;               // assumed: and its thickness, front to back
plug_len = 20.0;            // assumed: and its length, from the connector's front. Measure your cable's
plug_clr = 0.3;             // round the plug
tower_wall = 2.0;           // the tower's side walls and front wall
tie_w = 3.8;                // slots for a cable tie, along the cable
tie_t = 1.8;                // and across it
tie_x = 4.0;                // each side of the cable

/* [Tripod] */
insert_od = 8.0;            // 1/4"-20 heat-set insert
insert_len = 8.0;
insert_hole = 7.6;          // the hole it melts into, a little under its diameter
iron_room = 6.0;            // extra depth above the insert, for the soldering iron's tip, which pokes
                            // through it
foot_ceil = 2.5;            // plastic above the insert
foot_zc = 3.0;              // the tripod screw's z

pocket = [cam_size[0] + 2 * clr, cam_size[1] + 2 * clr];
outer = [pocket[0] + 2 * end_wall, pocket[1] + 2 * wall];
z_back = -(cam_t + back_pocket);        // where the pocket's back is
insert_depth = insert_len + 1.0 + iron_room;
foot_h = insert_depth + foot_ceil;
foot_r = insert_od / 2 + 3.0;
hole_pos = [for (sx = [-1, 1], sy = [-1, 1])
                [sx * (cam_size[0] / 2 - hole_inset), sy * (cam_size[1] / 2 - hole_inset)]];
end_x = pocket[0] / 2 + end_wall / 2;   // where the screws are

plug_front = cam_size[1] / 2 + conn_over;           // the connector's front: where the plug starts
plug_z = [conn_h / 2 - plug_h / 2, conn_h / 2 + plug_h / 2];
chan_w = plug_w + 2 * plug_clr;                     // the plug's channel
chan_top = plug_z[1] + plug_clr;
tower_w = chan_w + 2 * tower_wall;
tie_y = plug_front + plug_len + 3.5;                // the cable tie, just above the plug
tower_top = tie_y + tie_w / 2 + 3.0;
tower_front = chan_top + tower_wall;

// The whole case, before it's split
module shell()
{
    difference() {
        union() {
            // the plate, the walls and the back wall
            translate([0, 0, z_back - back_t]) linear_extrude(plate_t - z_back + back_t) rounded_rect(outer, 3);
            for (s = [-1, 1])
                translate([s * lens_sep / 2, 0, plate_t - 0.01])
                    cylinder(d = hood_d + 2 * hood_wall, h = tube_h - plate_t + 0.01, $fn = 96);
            // the raised strip over the connector and the tower the plug stands in
            translate([-tower_w / 2, -1.5, z_back - back_t])
                cube([tower_w, tower_top + 1.5, tower_front - z_back + back_t]);
            // tripod block under the case
            translate([-foot_r, -outer[1] / 2 - foot_h, z_back - back_t])
                cube([2 * foot_r, foot_h + 1, foot_zc + foot_r - z_back + back_t]);
        }
        // the pocket the camera sits in
        translate([-pocket[0] / 2, -pocket[1] / 2, z_back]) cube([pocket[0], pocket[1], -z_back + 0.01]);
        // the lens holders' windows and the bores
        for (s = [-1, 1])
            translate([s * lens_sep / 2, 0, 0]) {
                translate([0, 0, -0.01]) linear_extrude(window_depth + 0.01)
                    square(holder_base + 2 * window_clr, center = true);
                translate([0, 0, window_depth - 0.01]) cylinder(d = hood_d, h = tube_h, $fn = 96);
            }
        // room for small parts between the lenses
        translate([-22, -6.75, -0.01]) cube([44, 13.5, relief + 0.01]);
        // the connector's recess, roofed by the raised strip
        translate([-conn_w / 2 - 0.4, -1, -0.01])
            cube([conn_w + 0.8, pocket[1] / 2 + 1.5, conn_h + 0.4 + 0.01]);
        // the plug's channel, from the split plane up past the board's edge, through the top
        // wall and up the tower, so the plug can go up it as the upper half comes down; and
        // above the plug the back is open, so the cable can leave that way
        translate([-chan_w / 2, -1, plug_z[0] - plug_clr])
            cube([chan_w, tower_top + 2, chan_top - plug_z[0] + plug_clr]);
        translate([-chan_w / 2, plug_front + plug_len + 0.5, z_back - back_t - 1])
            cube([chan_w, tower_top - plug_front - plug_len + 1, chan_top - z_back + back_t + 1]);
        // the cable tie's slots, through the tower's front wall
        for (s = [-1, 1])
            translate([s * tie_x - tie_t / 2, tie_y - tie_w / 2, chan_top - 0.5])
                cube([tie_t, tie_w, tower_wall + 1.5]);
        // the tripod screw's insert
        bottom = -outer[1] / 2 - foot_h;
        translate([0, bottom + insert_depth, foot_zc]) rotate([90, 0, 0]) linear_extrude(insert_depth + 1)
            circle(d = insert_hole, $fn = 64);
    }
    // pads under the board's corners, that hold it against the plate. There are no pins
    // through its mounting holes: the board goes in sideways
    for (p = hole_pos) translate([p[0], p[1], z_back - 0.01])
        cylinder(d = 4.0, h = -cam_t - z_back - pad_slack + 0.01, $fn = 32);
}

// A cylinder going down (-y) from y = 0 by h, at x, z
module down(x, z, d, h, y = 0)
{
    translate([x, y, z]) rotate([90, 0, 0]) cylinder(d = d, h = h, $fn = 32);
}

module lower()
{
    difference() {
        intersection() {
            shell();
            translate([-60, -40, -20]) cube([120, 40, 80]);
        }
        for (s = [-1, 1]) {
            for (z = screw_z) {
                down(s * end_x, z, screw_hole, outer[1] / 2 + 1);
                down(s * end_x, z, screw_head, screw_head_depth + 0.1, -outer[1] / 2 + screw_head_depth);
            }
        }
    }
}

module upper()
{
    difference() {
        intersection() {
            shell();
            translate([-60, 0, -20]) cube([120, 60, 80]);
        }
        for (s = [-1, 1]) {
            for (z = screw_z)
                translate([s * end_x, -0.01, z]) rotate([-90, 0, 0]) cylinder(d = screw_pilot, h = screw_pilot_depth, $fn = 24);
        }
    }
}

// The cable's plug
module plug_model()
{
    translate([-plug_w / 2, plug_front - 0.01, plug_z[0]]) cube([plug_w, plug_len, plug_h]);
}

module camera_and_plug(grow = 0)
{
    camera_model(grow);
    plug_model();
}

if (part == "lower") rotate([-90, 0, 0]) lower();       // split face down
else if (part == "upper") rotate([90, 0, 0]) upper();
else if (part == "front_check") {
    // looking at the front of the board from straight on: nothing of it should show but the two lens bores
    difference() {
        square(cam_size, center = true);
        projection() intersection() { shell(); translate([-60, -40, 0.001]) cube([120, 80, 60]); }
        for (s = [-1, 1]) translate([s * lens_sep / 2, 0]) circle(d = hood_d, $fn = 96);
    }
} else if (part == "check") {
    // the camera and its plug, shrunk a hair, against the halves. In place first, then on
    // the way in: the camera goes down into the lower half, and the upper half comes down
    // over it, which is the camera coming up into the upper half. Nothing should be left.
    union() {
        intersection() { camera_and_plug(-0.03); union() { lower(); upper(); } }
        intersection() {
            union() { for (t = [0 : 2 : 45]) translate([0, t, 0]) camera_and_plug(-0.03); }
            lower();
        }
        intersection() {
            union() { for (t = [-45 : 2 : 0]) translate([0, t, 0]) camera_and_plug(-0.03); }
            upper();
        }
    }
} else {
    // preview: cut open down the middle, with the camera in colour
    intersection() {
        union() {
            color("DimGray") lower();
            color("SlateGray") upper();
            color("SeaGreen", 0.9) camera_model();
            color("Orange", 0.9) plug_model();
        }
        translate([-60, -40, -20]) cube([60, 100, 80]);
    }
}
