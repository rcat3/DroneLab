"""Exporting a recording as a video file (export.py, exportaudio.py)."""
from __future__ import annotations

import json
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

import export
import recording


def ff(*args):
    return subprocess.run(["ffmpeg", "-v", "error", "-y", *args], capture_output=True)


def audio_of(path: Path) -> np.ndarray:
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-vn", "-ac", "2", "-ar", "48000", "-f", "f32le", "-"],
                         capture_output=True).stdout
    return np.frombuffer(raw, np.float32).reshape(-1, 2)


def frame_of(path: Path, at: float) -> np.ndarray:
    raw = subprocess.run(["ffmpeg", "-v", "error", "-ss", str(at), "-i", str(path), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                         capture_output=True).stdout
    return np.frombuffer(raw, np.uint8).astype(float)


def peak_hz(x: np.ndarray, lo=50, hi=1000) -> float:
    spec = np.abs(np.fft.rfft(x * np.hanning(len(x))))
    f = np.fft.rfftfreq(len(x), 1 / 48000)
    m = (f > lo) & (f < hi)
    return float(f[m][np.argmax(spec[m])])


def run(check):
    key = Ed25519PrivateKey.generate()
    with tempfile.TemporaryDirectory() as td:
        d = Path(td)
        ff("-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30:duration=3", "-f", "lavfi", "-i", "sine=frequency=440:duration=3", "-c:v", "libx264",
           "-pix_fmt", "yuv420p", "-shortest", str(d / "film.mp4"))
        tl = {"start": {"beats": {"on": True, "carrier_hz": 200.0, "beat_hz": 6.0, "glide_s": 0.0}, "mix": {"beats_vol": 0.4}},
              "events": [{"t": 0.0, "type": "picture", "source": {"kind": "file", "file": "media/film.mp4", "layout": "mono", "from_s": 0.0},
                          "transition": {"effect": "cut", "s": 0}},
                         {"t": 2.0, "type": "set", "path": "mix.media_vol", "value": 0.0},
                         {"t": 3.0, "type": "end"}]}
        rec = d / "t.hivesight"
        recording.build(rec, title="t", author=key, author_name="t", timeline=tl, media={"media/film.mp4": d / "film.mp4"})
        out = d / "t.mp4"
        seen = []
        rep = export.export(rec, out, size=(320, 180), fps=10, jobs=2, progress=lambda what, x: seen.append(what))
        info = json.loads(subprocess.run(["ffprobe", "-v", "error", "-count_frames", "-show_entries", "stream=codec_name,nb_read_frames,width,height",
                                          "-of", "json", str(out)], capture_output=True, text=True).stdout)["streams"]
        v = next(s for s in info if s["codec_name"] == "h264")
        check("export: an MP4 with H.264 video of the right size and frame count and AAC sound",
              (v["width"], v["height"]) == (320, 180) and abs(int(v["nb_read_frames"]) - 30) <= 1 and any(s["codec_name"] == "aac" for s in info), info)
        check("export: reports its stages and the file", "Drawing" in seen and seen[-1] == "Done" and rep["bytes"] == out.stat().st_size, seen)
        f0, f2 = frame_of(out, 0.1), frame_of(out, 2.5)
        check("export: a video's frames follow the timeline (they change as it plays)", len(f0) == 320 * 180 * 3 and np.abs(f0 - f2).mean() > 5, "")

        a = audio_of(out)
        first = a[int(0.2 * 48000): int(1.7 * 48000)]
        l, r = first[:, 0], first[:, 1]
        # the film's 440 Hz and the two beat tones 197 and 203 Hz, each ear its own
        spec_l = np.abs(np.fft.rfft(l * np.hanning(len(l))))
        f = np.fft.rfftfreq(len(l), 1 / 48000)
        at = lambda hz, spec: spec[np.argmin(abs(f - hz))]  # noqa: E731
        check("export: binaural beats are two tones, 197 Hz in the left ear and 203 Hz in the right",
              at(197, spec_l) > 8 * at(203, spec_l) and abs(peak_hz(r, 150, 250) - 203) < 1.5, (peak_hz(l, 150, 250), peak_hz(r, 150, 250)))
        check("export: the film's own sound is in, and stops when the media volume goes to 0",
              at(440, spec_l) > 0.2 * at(197, spec_l) and np.abs(a[int(2.3 * 48000): int(2.9 * 48000)]).max() < 0.5
              and np.abs(a[int(2.3 * 48000): int(2.9 * 48000)] - 0).mean() < np.abs(first).mean(), "")
        check("export: the mix is not clipped and not silent", 0.01 < np.abs(a).max() < 1.0, float(np.abs(a).max()))

        # noise beats, and noise: nothing blows up, and the right ear is the left's, moved
        tl2 = {"start": {"beats": {"on": True, "source": "pink", "carrier_hz": 300.0, "beat_hz": 4.0, "glide_s": 0.0}, "mix": {"beats_vol": 0.5, "noise_vol": 0.2}},
               "events": [{"t": 0.0, "type": "picture", "source": {"kind": "color", "rgb": 0x203040}, "transition": {"effect": "cut", "s": 0}},
                          {"t": 2.0, "type": "end"}]}
        rec2 = d / "n.hivesight"
        recording.build(rec2, title="n", author=key, author_name="n", timeline=tl2)
        export.export(rec2, d / "n.mp4", size=(160, 90), fps=10, jobs=1)
        n = audio_of(d / "n.mp4")
        check("export: noise beats and pink noise make sound, finite, in both ears",
              np.isfinite(n).all() and n[:, 0].std() > 0.01 and n[:, 1].std() > 0.01 and np.abs(n).max() <= 1.0, (n.std(0), np.abs(n).max()))
        # the beat on noise: the two ears summed rise and fall at the beat's rate
        s = n[8000:, 0] + n[8000:, 1]
        env = np.convolve(np.abs(s), np.ones(1200) / 1200, "same")
        fs = np.fft.rfftfreq(len(env), 1 / 48000)
        sp = np.abs(np.fft.rfft((env - env.mean()) * np.hanning(len(env))))
        band = (fs > 1.0) & (fs < 20)
        check("export: the noise beat rises and falls at the beat's rate (nothing else is on, noise_vol is 0.2 pink so allow it)",
              abs(float(fs[band][np.argmax(sp[band])]) - 4.0) < 1.0, float(fs[band][np.argmax(sp[band])]))
        check("export: a colour picture fills the frame as the picture does",
              frame_of(d / "n.mp4", 1.0).reshape(90, 160, 3)[45, 80, 2] > 40, "")

        e1 = Path(td) / "r.mp4"
        export.export(rec, e1, size=(320, 180), fps=10, jobs=1, eye="right", end=1.0)
        check("export: --to cuts it short", abs(len(audio_of(e1)) / 48000 - 1.0) < 0.1, len(audio_of(e1)) / 48000)

        # ---- both eyes
        from PIL import Image
        im = Image.new("RGB", (200, 100))
        im.paste((220, 30, 30), (0, 0, 100, 100))
        im.paste((30, 30, 220), (100, 0, 200, 100))
        im.save(d / "pair.png")
        words = {"t": 0.0, "type": "words", "layer": 0, "text": "HELLO", "font": "sans", "size": 0.2, "opacity": 1.0, "fade": 0.0, "mode": "still",
                 "speed": 0.3, "depth": 1.0, "x": 0.0, "y": 0.0, "color": "#ffffff"}
        tl3 = {"events": [{"t": 0.0, "type": "picture", "source": {"kind": "image", "file": "media/pair.png", "layout": "sbs"},
                           "transition": {"effect": "cut", "s": 0}}, words, {"t": 1.0, "type": "end"}]}
        rec3 = d / "s.hivesight"
        recording.build(rec3, title="s", author=key, author_name="s", timeline=tl3, media={"media/pair.png": d / "pair.png"})
        s_out = d / "s.mp4"
        export.export(rec3, s_out, size=(320, 180), fps=10, jobs=1, eye="both", layout="sbs")
        fr = frame_of(s_out, 0.5).reshape(180, 640, 3)
        check("export: both eyes side by side is twice as wide, left eye red and right eye blue (each shows its half of a stereo picture)",
              fr[90, 120, 0] > 150 and fr[90, 120, 2] < 100 and fr[90, 520, 2] > 150 and fr[90, 520, 0] < 100, (fr[90, 120], fr[90, 520]))
        white = (fr.min(axis=2) > 200)
        xl, xr = np.nonzero(white[:, :320])[1].mean(), np.nonzero(white[:, 320:])[1].mean()
        check("export: nearer words sit further right in the left eye than in the right (the Vessel's depth offset)", xl - xr > 8, (xl, xr))
        st3d = subprocess.run(["ffprobe", "-v", "error", "-show_streams", str(s_out)], capture_output=True, text=True).stdout
        check("export: a stereo file is marked side by side for YouTube and 3D players, and still plays through", "side by side" in st3d
              and ff("-i", str(s_out), "-f", "null", "-").returncode == 0, st3d[-300:])
        eq_in, eq_out = d / "eq_in.mp4", d / "eq.mp4"
        ff("-f", "lavfi", "-i", "testsrc=size=640x640:rate=10:duration=1", "-pix_fmt", "yuv420p", str(eq_in))
        import stereo3d
        stereo3d.tag_stereo(eq_in, "tb", equirect=True)
        meta = subprocess.run(["ffprobe", "-v", "error", "-show_streams", str(eq_in)], capture_output=True, text=True).stdout
        check("a 360 file is marked equirectangular and top-bottom, and still plays through",
              "equirectangular" in meta and "top and bottom" in meta and ff("-i", str(eq_in), "-f", "null", "-").returncode == 0, meta[-400:])
        h_out = d / "h.mp4"
        export.export(rec3, h_out, size=(320, 180), fps=10, jobs=1, eye="both", layout="htb")
        hi = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "json", str(h_out)],
                                       capture_output=True, text=True).stdout)["streams"][0]
        check("export: a squeezed top-bottom file is the size of one eye, and marked top-bottom",
              (hi["width"], hi["height"]) == (320, 180) and "top and bottom" in subprocess.run(["ffprobe", "-v", "error", "-show_streams", str(h_out)],
                                                                                               capture_output=True, text=True).stdout, hi)

        # ---- a 360 export: the sphere is the frame, words sit in front
        eqv = d / "eqv.mp4"
        ff("-f", "lavfi", "-i", "testsrc2=size=960x480:rate=10:duration=2", "-pix_fmt", "yuv420p", str(eqv))
        tl4 = {"events": [{"t": 0.0, "type": "picture", "source": {"kind": "file", "file": "media/eqv.mp4", "layout": "eq", "from_s": 0.0},
                           "transition": {"effect": "cut", "s": 0}}, dict(words, text="HELLO", size=0.3), {"t": 1.0, "type": "end"}]}
        rec4 = d / "q.hivesight"
        recording.build(rec4, title="q", author=key, author_name="q", timeline=tl4, media={"media/eqv.mp4": eqv})
        q_out = d / "q.mp4"
        export.export(rec4, q_out, size=(480, 240), fps=10, jobs=1, projection="equirect")
        qi = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "json", str(q_out)],
                                       capture_output=True, text=True).stdout)["streams"][0]
        meta = subprocess.run(["ffprobe", "-v", "error", "-show_streams", str(q_out)], capture_output=True, text=True).stdout
        check("360 export: a 2:1 file marked equirectangular", (qi["width"], qi["height"]) == (480, 240) and "equirectangular" in meta, (qi, meta[-200:]))
        q = frame_of(q_out, 0.5).reshape(240, 480, 3)
        ref = frame_of(eqv, 0.5).reshape(480, 960, 3)
        refs = np.asarray(Image.fromarray(ref.astype(np.uint8)).resize((480, 240), Image.Resampling.LANCZOS), float)
        away = np.abs(q[:, :120] - refs[:, :120]).mean()        # the far left of the sphere: nothing in front of it
        front = np.abs(q[100:140, 200:280] - refs[100:140, 200:280]).mean()
        check("360 export: the picture fills the frame as it is, and words sit in front of it, over the middle", away < 12 and front > away + 3, (away, front))
        st = d / "st.hivesight"
        recording.build(st, title="st", author=key, author_name="s", timeline=tl4, media={"media/eqv.mp4": eqv})
        sb = d / "sb.mp4"
        export.export(st, sb, size=(480, 240), fps=10, jobs=1, projection="equirect", eye="both", layout="tb", end=0.5)
        si = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "json", str(sb)],
                                       capture_output=True, text=True).stdout)["streams"][0]
        check("360 export: both eyes top-bottom is two whole pictures, one above the other", (si["width"], si["height"]) == (480, 480), si)
