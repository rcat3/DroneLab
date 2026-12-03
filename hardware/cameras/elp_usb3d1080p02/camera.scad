// The ELP-USB3D1080P02-H110 stereo USB camera module (two 1/2.7" JX-F35
// sensors, M12 lenses, 113 degree horizontal field of view), shared by the
// housings in this folder.
//
// Coordinates: the front face of the PCB, the one the lenses and the USB-C
// connector are on, is at z = 0. The lenses look towards +z and the PCB
// extends towards -z. x runs along the board, centred, and y across it,
// centred, with +y the side the connector is on: hold the camera with that
// edge up and the picture comes out upright, left eye on the left.
//
// Measured with calipers unless it says "assumed". The things marked assumed
// are worth checking against the real board: the fit-test print will show.

/* [Camera] */
cam_size = [80.2, 16.5];        // the PCB
cam_t = 1.15;                   // its thickness
lens_sep = 60.0;                // lens centre to lens centre; the lenses are centred on the board
hole_d = 2.35;                  // four mounting holes
hole_inset = 1.5;               // their centres from the two nearest board edges
holder_base = 14.4;             // the lens holders are square on the PCB...
holder_sq_h = 3.0;              // ...for about this far, then round
holder_round_d = 14.0;          // the round part's diameter, about 14 mm
holder_h = 11.22;               // the holder's top, where the lens barrel starts
barrel_d = 13.9;
lens_tip = 26.15;               // front of the lens, above the PCB's front face
lens_flare_d = 17.6;            // the lens is wider than that towards the front...
lens_flare_z = 13.0;            // assumed: ...from about here
conn_w = 9.05;                  // USB-C connector, centred on the +y edge
conn_h = 3.25;                  // above the PCB
conn_over = 1.0;                // how far it sticks out past the edge
conn_len = 7.5;                 // assumed: how far it reaches in from the edge
back_h = 2.5;                   // the tallest thing on the back (the F35 chip), below the PCB

// The camera as a solid, for checking the housing round it. grow thickens
// every part of it, to leave a gap.
module camera_model(grow = 0)
{
    // The PCB
    difference() {
        translate([-cam_size[0] / 2 - grow, -cam_size[1] / 2 - grow, -cam_t - grow])
            cube([cam_size[0] + 2 * grow, cam_size[1] + 2 * grow, cam_t + 2 * grow]);
        for (sx = [-1, 1], sy = [-1, 1])
            translate([sx * (cam_size[0] / 2 - hole_inset), sy * (cam_size[1] / 2 - hole_inset), -cam_t - 1])
                cylinder(d = hole_d - 2 * grow, h = cam_t + 2, $fn = 24);
    }
    // The lenses
    for (s = [-1, 1])
        translate([s * lens_sep / 2, 0, 0]) {
            translate([-holder_base / 2 - grow, -holder_base / 2 - grow, 0])
                cube([holder_base + 2 * grow, holder_base + 2 * grow, holder_sq_h]);
            cylinder(d = holder_round_d + 2 * grow, h = holder_h, $fn = 64);
            cylinder(d = barrel_d + 2 * grow, h = lens_tip + grow, $fn = 64);
            translate([0, 0, lens_flare_z - grow]) cylinder(d = lens_flare_d + 2 * grow, h = lens_tip - lens_flare_z + 2 * grow, $fn = 64);
        }
    // The connector
    translate([-conn_w / 2 - grow, cam_size[1] / 2 - conn_len - grow, 0])
        cube([conn_w + 2 * grow, conn_len + conn_over + 2 * grow, conn_h + grow]);
    // The tallest part of the back
    translate([-5 - grow, -4 - grow, -cam_t - back_h - grow])
        cube([10 + 2 * grow, 8 + 2 * grow, back_h + grow]);
}
