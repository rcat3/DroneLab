"""The sound of a recording, mixed offline into one stereo track for a video file.

Follows what the Vessel's AudioEngine does with a recording playing locally: the voice track (with its pan or auto-pan),
the music and the sound of a film on the picture, the binaural beats (two tones, or noise with one ear's copy shifted up
by the beat) and pink noise, each with the gain the timeline's settings give it, glided at a 20 Hz control rate. Left
out: the sound of words being typed, and the toys, which have no sound.

Needs numpy and scipy, and ffmpeg to decode the files.
"""
from __future__ import annotations

import math
import subprocess
import tempfile
from pathlib import Path
from typing import Callable

import numpy as np
from scipy import signal

import preview

RATE = 48000
STEP = 0.05                      # seconds between the settings being looked at
BLOCK = int(RATE * STEP)         # 2400 samples


def decode(path: Path, into: Path) -> np.memmap | None:
    """A file's sound as stereo float32 at 48 kHz, kept in a file so a long one needn't fit in memory."""
    r = subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(path), "-vn", "-ac", "2", "-ar", str(RATE), "-f", "f32le", str(into)],
                       capture_output=True)
    if r.returncode != 0 or not into.is_file() or into.stat().st_size < 8:
        return None
    return np.memmap(into, np.float32, "r").reshape(-1, 2)


def _soft_clip(x):
    a = np.abs(x)
    return np.where(a < 0.9, x, np.sign(x) * (0.9 + 0.1 * np.tanh((a - 0.9) / 0.1)))


class _Pink:
    """Paul Kellet's pink filter, as the engine has it, kept across blocks."""
    A = ([0.99886], [0.99332], [0.96900], [0.86650], [0.55000], [-0.7616])
    G = (0.0555179, 0.0750759, 0.1538520, 0.3104856, 0.5329522, -0.0168980)

    def __init__(self, seed: int):
        self.rng = np.random.default_rng(seed)
        self.zi = [np.zeros(1) for _ in self.A]
        self.prev_w = 0.0

    def next(self, n: int):
        w = self.rng.uniform(-1, 1, n)
        acc = w * 0.5362
        for i, (a, g) in enumerate(zip(self.A, self.G)):
            y, self.zi[i] = signal.lfilter([g], [1.0, -a[0]], w, zi=self.zi[i])
            acc += y
        acc[1:] += w[:-1] * 0.115926
        acc[0] += self.prev_w * 0.115926
        self.prev_w = w[-1]
        return acc * 0.11


class _NoiseBeats:
    """Noise kept to a band, left as it is, and right moved up by the beat (single sideband through a Hilbert FIR)."""
    TAPS = 127

    def __init__(self, seed: int):
        self.rng = np.random.default_rng(seed)
        self.pink = _Pink(seed + 1)
        m = np.arange(self.TAPS) - self.TAPS // 2
        h = np.zeros(self.TAPS)
        odd = m % 2 != 0
        h[odd] = 2 / (np.pi * m[odd]) * (0.54 + 0.46 * np.cos(np.pi * m[odd] / (self.TAPS // 2)))
        self.h = h                # h[k] weights the sample k - mid ahead of the newest, as the engine's loop does
        self.tail = np.zeros(self.TAPS - 1)
        self.band = (-1.0, -1.0)
        self.sos = None
        self.zi = None
        self.phase = 0.0
        self.power = 0.05

    def _set_band(self, carrier: float, width: float):
        w = min(8000.0, max(50.0, width))
        if abs(carrier - self.band[0]) < 0.5 and abs(w - self.band[1]) < 1.0:
            return
        self.band = (carrier, w)
        lo = max(20.0, carrier - w / 2)
        hi = min(RATE * 0.45, max(lo * 1.5, carrier + w / 2))
        self.sos = np.vstack([signal.butter(2, lo, "highpass", fs=RATE, output="sos"),
                              signal.butter(2, hi, "lowpass", fs=RATE, output="sos")])
        self.zi = np.zeros((self.sos.shape[0], 2))

    def next(self, n: int, pink: bool, carrier: float, width: float, beat: float):
        self._set_band(carrier, width)
        nz = self.pink.next(n) if pink else self.rng.uniform(-1, 1, n) * 0.5
        x, self.zi = signal.sosfilt(self.sos, nz, zi=self.zi)
        buf = np.concatenate([self.tail, x])
        self.tail = buf[-(self.TAPS - 1):]
        # sample j of this block has the engine's history hist[latest - k] = buf[(TAPS-1) + j - k]
        mid = self.TAPS // 2
        q = np.convolve(buf, self.h)[self.TAPS - 1: self.TAPS - 1 + n]
        in_phase = buf[self.TAPS - 1 - mid: self.TAPS - 1 - mid + n]
        self.power += (float(np.mean(in_phase * in_phase)) - self.power) * min(1.0, n / RATE)
        norm = min(40.0, 0.354 / math.sqrt(self.power + 1e-9))
        ph = self.phase + 2 * math.pi * beat / RATE * np.arange(1, n + 1)
        self.phase = float(ph[-1] % (2 * math.pi))
        return in_phase * norm, (in_phase * np.cos(ph) - q * np.sin(ph)) * norm


class Mixer:
    def __init__(self, timeline: dict, media: dict[str, Path], work: Path, length: float):
        self.tl = timeline
        self.media = media
        self.work = work
        self.length = length
        self.files: dict[str, np.memmap | None] = {}

    def _pcm(self, key: str, path: Path | None):
        if key not in self.files:
            self.files[key] = decode(path, self.work / f"snd{len(self.files)}.f32") if path and path.is_file() else None
        return self.files[key]

    @staticmethod
    def _slice(pcm, start: int, n: int, loop: bool):
        """[n] samples of [pcm] from sample [start], zeros outside it (or wrapped, for a loop)."""
        out = np.zeros((n, 2), np.float32)
        total = len(pcm)
        if total == 0:
            return out
        if loop:
            idx = (start + np.arange(n)) % total
            return np.asarray(pcm[idx])
        a, b = max(0, start), min(total, start + n)
        if b > a:
            out[a - start: b - start] = pcm[a:b]
        return out

    def render(self, progress: Callable[[float], None] | None = None) -> np.ndarray:
        steps = int(math.ceil(self.length / STEP)) + 1
        total = steps * BLOCK
        out = np.zeros((total, 2), np.float32)
        states = [preview.state_at(self.tl, k * STEP) for k in range(steps + 1)]
        carrier = float(states[0]["values"]["beats.carrier_hz"])
        beat = float(states[0]["values"]["beats.beat_hz"])
        gains = {"beats": 0.0, "noise": 0.0}
        ph_l = ph_r = ph_pan = 0.0
        pink = [_Pink(11), _Pink(12)]
        nbeats = _NoiseBeats(21)
        dt = STEP
        gs = 1.0 - math.exp(-dt / 0.05)
        ramp_up = np.linspace(0, 1, BLOCK, endpoint=False, dtype=np.float32)[:, None]
        for k in range(steps):
            st, nx = states[k], states[k + 1]
            v, n_v = st["values"], nx["values"]
            seg = np.zeros((BLOCK, 2), np.float32)
            master = float(v["mix.master"])

            # the voice's pan (equal power on a stereo voice), then the sounds
            ap = float(v["mix.autopan_hz"])
            if ap > 0:
                ph_pan = (ph_pan + 2 * math.pi * ap * dt) % (2 * math.pi)
                pan = math.sin(ph_pan)
            else:
                pan = max(-1.0, min(1.0, float(v["mix.voice_pan"])))
            ang = (pan + 1.0) * math.pi / 4
            pan_l, pan_r = math.cos(ang) * 1.4142, math.sin(ang) * 1.4142
            by_id = {s["id"]: s for s in nx["sounds"]}
            for s in st["sounds"]:
                if s["held"]:
                    continue
                path = self.media.get(s["file"])
                pcm = self._pcm(s["file"], path)
                if pcm is None or s["gain"] <= 0 and by_id.get(s["id"], s)["gain"] <= 0:
                    continue
                chunk = self._slice(pcm, int(round(s["pos"] * RATE)), BLOCK, False)
                g1 = by_id.get(s["id"], s)["gain"]
                g = (s["gain"] + (g1 - s["gain"]) * ramp_up)
                if s["track"] == "voice":
                    chunk = chunk * np.array([pan_l, pan_r], np.float32)
                seg += chunk * g
            pic = st["picture"]
            if pic and pic["source"]["kind"] == "file" and not pic["held"]:
                src = pic["source"]
                pcm = self._pcm(src["file"], self.media.get(src["file"]))
                if pcm is not None:
                    at = pic["video_at"]
                    g = float(v["mix.media_vol"]) * master
                    g1 = float(n_v["mix.media_vol"]) * float(n_v["mix.master"])
                    seg += self._slice(pcm, int(round(at * RATE)), BLOCK, bool(src.get("loop"))) * (g + (g1 - g) * ramp_up)

            # the synthesised sounds
            glide = max(0.0, float(v["beats.glide_s"]))
            a = 1.0 if glide < 1e-3 else 1.0 - math.exp(-dt / (glide / 3.0))
            carrier += (float(v["beats.carrier_hz"]) - carrier) * a
            beat += (float(v["beats.beat_hz"]) - beat) * a
            gains["beats"] += ((float(v["mix.beats_vol"]) if v["beats.on"] else 0.0) * master - gains["beats"]) * gs
            gains["noise"] += (float(v["mix.noise_vol"]) * master - gains["noise"]) * gs
            if gains["beats"] > 1e-4 or v["beats.on"]:
                if v["beats.source"] in ("pink", "white"):
                    l, r = nbeats.next(BLOCK, v["beats.source"] == "pink", carrier, float(v["beats.noise_bw"]), beat)
                else:
                    ar = np.arange(1, BLOCK + 1)
                    pl = ph_l + 2 * math.pi * (carrier - beat / 2) / RATE * ar
                    pr = ph_r + 2 * math.pi * (carrier + beat / 2) / RATE * ar
                    ph_l, ph_r = float(pl[-1] % (2 * math.pi)), float(pr[-1] % (2 * math.pi))
                    l, r = 0.5 * np.sin(pl), 0.5 * np.sin(pr)
                seg[:, 0] += (gains["beats"] * l).astype(np.float32)
                seg[:, 1] += (gains["beats"] * r).astype(np.float32)
            if gains["noise"] > 1e-4:
                seg[:, 0] += (gains["noise"] * pink[0].next(BLOCK)).astype(np.float32)
                seg[:, 1] += (gains["noise"] * pink[1].next(BLOCK)).astype(np.float32)
            out[k * BLOCK:(k + 1) * BLOCK] = _soft_clip(seg)
            if progress and k % 200 == 0:
                progress(k / steps)
        return out[: int(math.ceil(self.length * RATE))]


def write_wav(path: Path, pcm: np.ndarray):
    import wave
    data = (np.clip(pcm, -1, 1) * 32767).astype("<i2")
    with wave.open(str(path), "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(data.tobytes())
