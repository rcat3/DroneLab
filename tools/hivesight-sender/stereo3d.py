"""Marks an MP4's video as stereo (an `st3d` box in its sample entry), which is what YouTube and 3D players look for to offer
side-by-side or top-bottom video in 3D. ffmpeg 4.4 can't write the box from a filter, so it is added here.

The file is changed in place. It must have its `moov` box before `mdat` (ffmpeg's `-movflags +faststart`) or after: chunk
offsets are moved up by the box's size only when the movie box comes first."""
from __future__ import annotations

import struct
from pathlib import Path

MODES = {"mono": 0, "tb": 1, "sbs": 2}
CONTAINERS = {b"moov", b"trak", b"mdia", b"minf", b"stbl"}
VIDEO_ENTRIES = {b"avc1", b"avc3", b"hvc1", b"hev1", b"vp09", b"av01"}


def _boxes(data: bytearray, start: int, end: int):
    """(offset, size, type, header length) of the boxes between [start] and [end]."""
    pos = start
    while pos + 8 <= end:
        size, kind = struct.unpack_from(">I4s", data, pos)
        head = 8
        if size == 1:
            size, = struct.unpack_from(">Q", data, pos + 8)
            head = 16
        elif size == 0:
            size = end - pos
        if size < head:
            break
        yield pos, size, kind, head
        pos += size


def _resize(data: bytearray, off: int, head: int, delta: int):
    if head == 16:
        struct.pack_into(">Q", data, off + 8, struct.unpack_from(">Q", data, off + 8)[0] + delta)
    else:
        struct.pack_into(">I", data, off, struct.unpack_from(">I", data, off)[0] + delta)


def _sv3d(span: int = 360) -> bytes:
    """The box that says the picture is equirectangular (spherical video v2): a header, then the projection
    (a pose of zero, and the whole sphere; for span 180 the front half: a quarter of the width cropped off each side)."""
    svhd = struct.pack(">I4sIB", 13, b"svhd", 0, 0)
    prhd = struct.pack(">I4sIiii", 24, b"prhd", 0, 0, 0, 0)
    side = 0 if span >= 360 else int((360 - span) / 2 / 360 * 2**32)
    equi = struct.pack(">I4sIIIII", 28, b"equi", 0, 0, 0, side, side)
    proj = struct.pack(">I4s", 8 + len(prhd) + len(equi), b"proj") + prhd + equi
    return struct.pack(">I4s", 8 + len(svhd) + len(proj), b"sv3d") + svhd + proj


def tag_stereo(path: str | Path, layout: str, equirect: bool = False, span: int = 360) -> bool:
    """Adds the box to the first video track of [path]. [layout] is "sbs" (left-right), "tb" (top-bottom) or "mono".
    With [equirect] the picture (each eye of it) is also marked as a 360 one, which players that know spherical video
    (YouTube, VR players) then show as a sphere. Returns whether it did (False if the file has no such track or
    already has the box). [span] 180 marks it as the front half of the sphere only (VR180)."""
    path = Path(path)
    data = bytearray(path.read_bytes())
    top = {k: (o, s, h) for o, s, k, h in _boxes(data, 0, len(data))}
    if b"moov" not in top:
        return False
    moov_off, moov_size, moov_head = top[b"moov"]
    chain = []          # (offset, head) of the boxes that contain the sample entry, outermost first
    tracks = []         # chunk offset tables, to be moved

    def walk(start, end, trail):
        found = None
        for o, s, k, h in _boxes(data, start, end):
            if k in CONTAINERS:
                f = walk(o + h, o + s, trail + [(o, h)])
                found = found or f
            elif k in (b"stco", b"co64"):
                tracks.append((o, h, k))
            elif k == b"stsd" and found is None:
                # a full box: version/flags, entry count, then the entries
                for eo, es, ek, eh in _boxes(data, o + h + 8, o + s):
                    if ek in VIDEO_ENTRIES:
                        found = (trail + [(o, h)], eo, es, eh)
                        break
        return found

    hit = walk(moov_off + moov_head, moov_off + moov_size, [(moov_off, moov_head)])
    if hit is None:
        return False
    trail, eo, es, eh = hit
    # already marked?
    for o, s, k, h in _boxes(data, eo + eh + 78, eo + es):
        if k in (b"st3d", b"sv3d"):
            return False
    box = struct.pack(">I4sIB", 13, b"st3d", 0, MODES[layout])
    if equirect:
        box += _sv3d(span)
    at = eo + es
    for o, h in trail + [(eo, eh)]:
        _resize(data, o, h, len(box))
    data[at:at] = box
    mdat_off = top.get(b"mdat", (None,))[0]
    if mdat_off is not None and moov_off < mdat_off:
        for o, h, k in tracks:
            if o > at:
                o += len(box)               # the table itself moved
            fmt, width = (">I", 4) if k == b"stco" else (">Q", 8)
            count, = struct.unpack_from(">I", data, o + h + 4)
            base = o + h + 8
            for i in range(count):
                v, = struct.unpack_from(fmt, data, base + i * width)
                struct.pack_into(fmt, data, base + i * width, v + len(box))
    path.write_bytes(data)
    return True
