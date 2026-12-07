#!/usr/bin/env bash
#
# Render the camera housing's parts to STL files for printing, each already
# turned onto its split face:
#
#   ./render.sh                 both halves
#   ./render.sh lower           just the lower half
#
# The files go in the stl/ folder next to this script.

cd "$(dirname "$0")"

SCAD=stereo_camera_housing.scad
ALL_PARTS=(lower upper)

source ../../common/render_parts.sh
