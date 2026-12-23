"""A V4L2 camera's controls (exposure, brightness, power-line frequency...),
read and set with plain ioctls, so nothing like v4l2-ctl has to be installed.
Controls belong to the device, not to whoever has it open: they can be changed
while the sender is streaming from it."""
import fcntl
import os
import struct

_IOC_WRITE, _IOC_READ = 1, 2


def _ioc(d, t, nr, size):
    return (d << 30) | (size << 16) | (ord(t) << 8) | nr


_QUERYCTRL = _ioc(_IOC_READ | _IOC_WRITE, "V", 36, 68)
_QUERYMENU = _ioc(_IOC_READ | _IOC_WRITE, "V", 37, 44)
_G_CTRL = _ioc(_IOC_READ | _IOC_WRITE, "V", 27, 8)
_S_CTRL = _ioc(_IOC_READ | _IOC_WRITE, "V", 28, 8)
_NEXT = 0x80000000
_INTEGER, _BOOLEAN, _MENU, _BUTTON, _INTEGER_MENU = 1, 2, 3, 4, 9
_CTRL_CLASS_USER, _CTRL_CLASS_CAMERA = 0x00980000, 0x009A0000
_DISABLED, _GRABBED, _READ_ONLY, _INACTIVE = 1, 2, 4, 0x10
_QUERYCTRL_FMT = "=II32siiiiIII"  # id type name[32] min max step default flags reserved[2]


def _name(raw):
    return raw.split(b"\0", 1)[0].decode("utf-8", "replace")


def list_controls(path):
    """[{id, name, type, min, max, step, default, value, menu?, readonly, inactive}], in the camera's order."""
    out = []
    fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)
    try:
        cid = 0
        while True:
            buf = bytearray(struct.pack(_QUERYCTRL_FMT, cid | _NEXT, 0, b"", 0, 0, 0, 0, 0, 0, 0))
            try:
                fcntl.ioctl(fd, _QUERYCTRL, buf)
            except OSError:
                break
            cid, typ, name, lo, hi, step, default, flags, _, _ = struct.unpack(_QUERYCTRL_FMT, buf)
            if flags & _DISABLED or typ not in (_INTEGER, _BOOLEAN, _MENU, _BUTTON, _INTEGER_MENU):
                continue
            c = {"id": cid, "name": _name(name), "type": {_INTEGER: "int", _BOOLEAN: "bool", _MENU: "menu",
                                                          _BUTTON: "button", _INTEGER_MENU: "menu"}[typ],
                 "min": lo, "max": hi, "step": step or 1, "default": default,
                 "readonly": bool(flags & _READ_ONLY), "inactive": bool(flags & (_INACTIVE | _GRABBED))}
            if typ in (_MENU, _INTEGER_MENU):
                c["menu"] = []
                for i in range(lo, hi + 1):
                    mb = bytearray(struct.pack("=II32sI", cid, i, b"", 0))
                    try:
                        fcntl.ioctl(fd, _QUERYMENU, mb)
                    except OSError:
                        continue
                    # An integer menu's entry is a number in the bytes where a menu's has its name
                    label = _name(bytes(mb[8:40])) if typ == _MENU else str(struct.unpack("=q", bytes(mb[8:16]))[0])
                    c["menu"].append({"value": i, "label": label})
            if typ != _BUTTON:
                gb = bytearray(struct.pack("=Ii", cid, 0))
                try:
                    fcntl.ioctl(fd, _G_CTRL, gb)
                    c["value"] = struct.unpack("=Ii", gb)[1]
                except OSError:
                    c["value"] = default
            out.append(c)
    finally:
        os.close(fd)
    return out


def set_control(path, cid, value):
    fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)
    try:
        fcntl.ioctl(fd, _S_CTRL, bytearray(struct.pack("=Ii", int(cid), int(value))))
    finally:
        os.close(fd)
