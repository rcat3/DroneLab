#!/usr/bin/python3
"""What this computer still needs for the HiveSight sender, as JSON on one line.

The app runs it with the system's Python (/usr/bin/python3) before starting the
sender, to say what's missing in plain words and to offer to install it. Each
check is {"id", "label", "why", "ok", "required", "packages"}; the packages are
Debian/Ubuntu names (install-dependencies.sh installs the whole set).

It needs nothing beyond the standard library, so it works on a bare computer.
"""
from __future__ import annotations

import importlib
import json
import shutil
import sys

# Every package the sender needs, in one place: install-dependencies.sh runs
# `apt-get install` on exactly these.
PACKAGES = [
    "python3-gi", "gir1.2-gstreamer-1.0", "gir1.2-gst-plugins-base-1.0",
    "gstreamer1.0-plugins-base", "gstreamer1.0-plugins-good", "gstreamer1.0-plugins-bad",
    "gstreamer1.0-plugins-ugly", "gstreamer1.0-x", "gstreamer1.0-pulseaudio", "python3-aiohttp",
    "python3-numpy", "python3-cryptography", "python3-pil", "ffmpeg",
]

GST_BINDINGS = ["python3-gi", "gir1.2-gstreamer-1.0", "gir1.2-gst-plugins-base-1.0"]

# (label, why, GStreamer elements: any one will do, packages, required)
GST_CHECKS = [
    ("Video and audio plugins", "playing files, converting video and audio",
     ["uridecodebin", "videoconvert", "audioconvert"],
     ["gstreamer1.0-plugins-base"], True),
    ("Text plugin", "text on the picture, and the built-in test pattern and camera pictures",
     ["textoverlay"], ["gstreamer1.0-x"], True),
    ("Camera, microphone and streaming plugins", "using your camera and microphone and sending to Vessels",
     ["v4l2src", "multiudpsink", "mp4mux", "jpegdec"],
     ["gstreamer1.0-plugins-good"], True),
    ("Microphone (PulseAudio / PipeWire) plugin", "hearing your microphone",
     ["pulsesrc"], ["gstreamer1.0-pulseaudio"], True),
    ("H.264 video parser", "streaming video to Vessels",
     ["h264parse"], ["gstreamer1.0-plugins-bad"], True),
    ("Opus audio encoder", "your voice", ["opusenc"], ["gstreamer1.0-plugins-base"], True),
]
# One of these must work: a hardware encoder, or software x264 / OpenH264.
ENCODERS = ["nvh264enc", "vah264enc", "vaapih264enc", "x264enc", "openh264enc"]


def check(id_, label, why, ok, packages, required=True, detail=""):
    return {"id": id_, "label": label, "why": why, "ok": bool(ok), "required": required,
            "packages": packages, "detail": detail}


def main() -> None:
    out = [check("python", "Python 3", "running the sender", True, [])]
    Gst = None
    try:
        import gi
        gi.require_version("Gst", "1.0")
        gi.require_version("GstPbutils", "1.0")
        from gi.repository import Gst, GstPbutils  # noqa: F401
        Gst.init(None)
        gi_ok = True
    except Exception as e:  # missing module, typelib or version
        gi_ok = False
        out.append(check("gi", "Python bindings for GStreamer", "all of the video and audio",
                         False, GST_BINDINGS, detail=str(e)[:200]))
    if gi_ok:
        out.append(check("gi", "Python bindings for GStreamer", "all of the video and audio", True, GST_BINDINGS))

    for mod, label, why, pkg in (
        ("aiohttp", "Python web library (aiohttp)", "talking to the app and to Vessels", "python3-aiohttp"),
        ("numpy", "Python numeric library (numpy)", "mixing sound and pictures", "python3-numpy"),
        ("cryptography", "Python cryptography library", "signing and checking recordings", "python3-cryptography"),
        ("PIL", "Python imaging library (Pillow)", "pictures and words on screen", "python3-pil"),
    ):
        try:
            importlib.import_module(mod)
            ok, detail = True, ""
        except Exception as e:
            ok, detail = False, str(e)[:200]
        out.append(check(mod, label, why, ok, [pkg], detail=detail))

    for label, why, elements, pkgs, required in GST_CHECKS:
        if gi_ok:
            gone = [e for e in elements if Gst.ElementFactory.find(e) is None]
            ok, detail = not gone, ("missing: " + ", ".join(gone)) if gone else ""
        else:
            ok, detail = False, "needs the Python bindings for GStreamer first"
        out.append(check("gst:" + elements[0], label, why, ok, pkgs, required, detail))

    if gi_ok:
        have = [e for e in ENCODERS if Gst.ElementFactory.find(e) is not None]
        out.append(check("encoder", "H.264 video encoder", "sending your picture to Vessels", bool(have),
                         ["gstreamer1.0-plugins-ugly"], detail="" if have else "none of " + ", ".join(ENCODERS)))
    else:
        out.append(check("encoder", "H.264 video encoder", "sending your picture to Vessels", False,
                         ["gstreamer1.0-plugins-ugly"], detail="needs the Python bindings for GStreamer first"))

    for tool in ("ffmpeg", "ffprobe"):
        out.append(check(tool, f"{tool} program", "reading video files, exporting recordings",
                         shutil.which(tool) is not None, ["ffmpeg"], required=(tool == "ffmpeg")))

    if "--packages" in sys.argv:
        print(" ".join(PACKAGES))
        return
    print(json.dumps({"checks": out, "packages": PACKAGES}))


if __name__ == "__main__":
    main()
