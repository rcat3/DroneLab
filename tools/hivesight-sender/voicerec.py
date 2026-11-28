"""Records the Guide's processed voice to an Opus file while a recording is made."""
from __future__ import annotations

import logging

import gi

gi.require_version("Gst", "1.0")
from gi.repository import Gst  # noqa: E402

log = logging.getLogger("hivesight")
RATE = 48000


class VoiceRecorder:
    """Blocks of stereo float32 (what goes to the Vessels) in, an Ogg Opus file out
    (about 20 MB an hour)."""

    def __init__(self, path: str, kbps: int = 48):
        self.path = path
        self.frames = 0
        self.pipeline = Gst.parse_launch(
            "appsrc name=src format=time caps=audio/x-raw,format=F32LE,rate=48000,channels=2,layout=interleaved ! "
            f"audioconvert ! audioresample ! opusenc bitrate={kbps * 1000} ! oggmux ! "
            f'filesink location="{path}"')
        self.src = self.pipeline.get_by_name("src")
        self.pipeline.set_state(Gst.State.PLAYING)

    def push(self, data: bytes) -> None:
        buf = Gst.Buffer.new_wrapped(data)
        n = len(data) // 8
        buf.pts = self.frames * Gst.SECOND // RATE
        buf.duration = n * Gst.SECOND // RATE
        self.frames += n
        self.src.emit("push-buffer", buf)

    def finish(self, timeout: float = 5.0) -> bool:
        """Ends the file properly. False if nothing was recorded."""
        self.src.emit("end-of-stream")
        bus = self.pipeline.get_bus()
        bus.timed_pop_filtered(int(timeout * Gst.SECOND), Gst.MessageType.EOS | Gst.MessageType.ERROR)
        self.pipeline.set_state(Gst.State.NULL)
        return self.frames > 0
