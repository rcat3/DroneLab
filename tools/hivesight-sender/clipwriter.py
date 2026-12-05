"""Writes the camera, while it's on the picture, to an MP4 for a recording: the
frames the switcher is given (the program format, both eyes side by side) are
encoded as they come. A clip is made for each time the camera is taken."""
from __future__ import annotations

import logging
import threading
import time

import gi

gi.require_version("Gst", "1.0")
from gi.repository import Gst  # noqa: E402

import switcher  # noqa: E402

log = logging.getLogger("hivesight")


class ClipWriter:
    def __init__(self, path: str, kbps: int = 6000):
        self.path = path
        self.frames = 0
        self._t0 = time.monotonic()
        self._thread: threading.Thread | None = None
        w, h, fps = switcher.W, switcher.H, switcher.FPS
        # A 360 session's frame has the camera's two eyes along its top (the rest is the sphere): keep just those
        crop = f"videocrop bottom={h - switcher.EYE_H} ! " if switcher.PROGRAM_360 else ""
        self.pipeline = Gst.parse_launch(
            f"appsrc name=src format=time is-live=true do-timestamp=false caps=video/x-raw,format=I420,width={w},"
            f"height={h},framerate={fps}/1 ! {crop}x264enc tune=zerolatency speed-preset=veryfast bitrate={kbps} "
            f"key-int-max={fps * 2} ! h264parse ! mp4mux ! filesink location=\"{path}\"")
        self.src = self.pipeline.get_by_name("src")
        self.pipeline.set_state(Gst.State.PLAYING)

    def push(self, buf: Gst.Buffer) -> None:
        if self._thread is not None:
            return
        b = buf.copy_deep()
        b.pts = b.dts = int((time.monotonic() - self._t0) * Gst.SECOND)
        b.duration = Gst.SECOND // switcher.FPS
        self.frames += 1
        self.src.emit("push-buffer", b)

    def finish_async(self) -> None:
        """Ends the file properly, in a thread (it takes a moment): the camera's on its way off."""
        if self._thread is None:
            self._thread = threading.Thread(target=self._finish, name="clip-finish", daemon=True)
            self._thread.start()

    def wait(self) -> None:
        self.finish_async()
        self._thread.join(10)

    def _finish(self) -> None:
        self.src.emit("end-of-stream")
        self.pipeline.get_bus().timed_pop_filtered(5 * Gst.SECOND, Gst.MessageType.EOS | Gst.MessageType.ERROR)
        self.pipeline.set_state(Gst.State.NULL)
