"""Speech for recordings from a Piper server over the Wyoming protocol, and the file it is made into.

Wyoming (the Home Assistant voice protocol) is a stream of events on a TCP socket: a JSON header line
({"type", "data_length", "payload_length"}), then that many bytes of JSON data, then that many bytes of payload.
Piper answers `describe` with `info` (its voices) and `synthesize` with `audio-start`, `audio-chunk`s of PCM and
`audio-stop`. Nothing here needs the `wyoming` package.

`make_speech` splits the text into sentences (and `[pause 2s]` marks), has each spoken, joins them with gaps,
and writes an Ogg Opus file with the time each sentence starts and ends, so words cues can be timed to the voice.
"""
from __future__ import annotations

import json
import re
import socket
import subprocess
import tempfile
import time
import wave
from pathlib import Path
from typing import Any, Callable

from recording import RecordingError

MAX_TEXT = 6000
MAX_SENTENCES = 150
MAX_SECONDS = 1800
PAUSE = re.compile(r"\[\s*pause\s+([0-9]*\.?[0-9]+)\s*s?\s*\]", re.I)
SENTENCE = re.compile(r"(?<=[.!?…])[\"')\]]*\s+|\n+")
QUALITY = {"x_low": 0, "low": 1, "medium": 2, "high": 3}


class SpeechError(RecordingError):
    pass


def parse_url(url: str) -> tuple[str, int]:
    """host:port, tcp://host:port or wyoming://host:port (port 10200 if left out)."""
    m = re.fullmatch(r"(?:[a-z]+://)?([^:/\s]+)(?::(\d+))?/?", url.strip())
    if not m:
        raise SpeechError(f"{url!r} isn't a Wyoming address (host:port)")
    return m.group(1), int(m.group(2) or 10200)


class Wyoming:
    """One connection to a Wyoming server, used for a job and closed."""

    def __init__(self, host: str, port: int, timeout: float = 60.0):
        self.host, self.port, self.timeout = host, port, timeout
        self.sock: socket.socket | None = None
        self.f = None

    def __enter__(self):
        try:
            self.sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
        except OSError as e:
            raise SpeechError(f"can't reach the speech server at {self.host}:{self.port} ({e})") from None
        self.f = self.sock.makefile("rb")
        return self

    def __exit__(self, *exc):
        if self.sock:
            self.sock.close()

    def send(self, typ: str, data: dict | None = None):
        body = json.dumps(data).encode() if data else b""
        head: dict[str, Any] = {"type": typ}
        if body:
            head["data_length"] = len(body)
        self.sock.sendall(json.dumps(head).encode() + b"\n" + body)

    def read(self) -> tuple[str, dict, bytes]:
        try:
            line = self.f.readline()
            if not line:
                raise SpeechError("the speech server closed the connection")
            head = json.loads(line)
            data = dict(head.get("data") or {})
            if head.get("data_length"):
                data.update(json.loads(self.f.read(head["data_length"])))
            payload = self.f.read(head["payload_length"]) if head.get("payload_length") else b""
        except (OSError, ValueError) as e:
            raise SpeechError(f"the speech server stopped answering ({e})") from None
        return head["type"], data, payload

    def voices(self) -> list[dict]:
        self.send("describe")
        while True:
            typ, data, _ = self.read()
            if typ == "info":
                break
        out = []
        for prog in data.get("tts") or []:
            for v in prog.get("voices") or []:
                q = next((QUALITY[k] for k in QUALITY if v["name"].endswith("-" + k)), 2)
                out.append({"name": v["name"], "languages": v.get("languages") or [], "quality": q,
                            "speakers": [s["name"] for s in v.get("speakers") or []],
                            "description": v.get("description", "")})
        return out

    def synthesize(self, text: str, voice: str | None, speaker: str | None) -> tuple[int, bytes]:
        """(sample rate, 16-bit mono PCM) for [text]."""
        v: dict[str, str] = {}
        if voice:
            v["name"] = voice
        if speaker:
            v["speaker"] = speaker
        self.send("synthesize", {"text": text, **({"voice": v} if v else {})})
        rate, width, chans, pcm = 22050, 2, 1, bytearray()
        while True:
            typ, data, payload = self.read()
            if typ == "audio-start":
                rate, width, chans = int(data.get("rate", 22050)), int(data.get("width", 2)), int(data.get("channels", 1))
            elif typ == "audio-chunk":
                pcm += payload
            elif typ == "audio-stop":
                break
            elif typ == "error":
                raise SpeechError(f"the speech server refused {voice or 'its default voice'}: {data.get('text', data)} "
                                  "(a voice can fail on the server; try another)")
        if width != 2 or chans != 1:
            raise SpeechError(f"the speech server sent {width * 8}-bit, {chans}-channel audio; only 16-bit mono is handled")
        return rate, bytes(pcm)


# ---------------------------------------------------------------- voices
class Voices:
    """The server's voices, asked once and kept a few minutes."""

    def __init__(self, host: str, port: int, default: str | None):
        self.host, self.port, self.default = host, port, default or None
        self._at = 0.0
        self._list: list[dict] = []

    def all(self) -> list[dict]:
        if not self._list or time.time() - self._at > 300:
            with Wyoming(self.host, self.port, 15) as w:
                self._list = w.voices()
            self._at = time.time()
        return self._list

    def listing(self, language: str | None = None) -> dict:
        vs = self.all()
        if language:
            vs = [v for v in vs if any(lang.lower().startswith(language.lower().replace("-", "_")) for lang in v["languages"])]
        return {"default": self.default or "(the server's own default)",
                "voices": [{"name": v["name"], "language": ",".join(v["languages"]),
                            **({"speakers": v["speakers"] if len(v["speakers"]) <= 12 else
                                f"{len(v['speakers'])} speakers, e.g. {', '.join(v['speakers'][:6])}"} if v["speakers"] else {})}
                           for v in sorted(vs, key=lambda v: v["name"])]}

    def resolve(self, voice: str | None, speaker: str | None) -> tuple[str | None, str | None]:
        """The voice's exact name (a short name like "ryan" is matched, the best quality first) and a speaker that exists."""
        voice = voice or self.default
        if not voice:
            return None, speaker
        vs = self.all()
        by = {v["name"]: v for v in vs}
        if voice not in by:
            near = sorted((v for v in vs if voice.lower() in v["name"].lower()), key=lambda v: (-v["quality"], v["name"]))
            if not near:
                raise SpeechError(f"no voice called {voice!r} (list_voices shows them)")
            if len({v["name"].rsplit("-", 1)[0] for v in near}) > 1:
                raise SpeechError(f"{voice!r} is more than one voice: {', '.join(v['name'] for v in near[:8])}")
            voice = near[0]["name"]
        v = by[voice]
        if speaker is not None and v["speakers"] and speaker not in v["speakers"]:
            raise SpeechError(f"{voice} has no speaker {speaker!r} (it has {', '.join(v['speakers'][:12])}"
                              f"{'...' if len(v['speakers']) > 12 else ''})")
        if speaker is not None and not v["speakers"]:
            raise SpeechError(f"{voice} has just one speaker")
        return voice, speaker


# ---------------------------------------------------------------- text and audio
def split_script(text: str) -> list[tuple[str, float]]:
    """[(sentence, extra pause before it in seconds)]: sentences, with `[pause 2s]` marks turned into pauses."""
    out: list[tuple[str, float]] = []
    pending = 0.0
    pos = 0
    pieces: list[tuple[str, float | None]] = []
    for m in PAUSE.finditer(text):
        pieces.append((text[pos:m.start()], None))
        pieces.append(("", float(m.group(1))))
        pos = m.end()
    pieces.append((text[pos:], None))
    for chunk, pause in pieces:
        if pause is not None:
            pending += pause
            continue
        for s in SENTENCE.split(chunk.strip()):
            s = s.strip()
            if s:
                out.append((s, pending))
                pending = 0.0
    return out


def _pcm_seconds(pcm: bytes, rate: int) -> float:
    return len(pcm) / 2 / rate


def _stretch(pcm: bytes, rate: int, speed: float) -> bytes:
    """[pcm] played at [speed] times (0.5 to 2), pitch kept, through ffmpeg."""
    p = subprocess.run(["ffmpeg", "-v", "error", "-f", "s16le", "-ar", str(rate), "-ac", "1", "-i", "-",
                        "-af", f"atempo={speed:.4f}", "-f", "s16le", "-ar", str(rate), "-ac", "1", "-"],
                       input=pcm, capture_output=True, timeout=60)
    if p.returncode or not p.stdout:
        raise SpeechError(f"ffmpeg couldn't change the speed: {p.stderr.decode(errors='replace')[:200]}")
    return p.stdout


def to_opus(wav: Path, out: Path, kbps: int = 48) -> None:
    p = subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(wav), "-af", "volume=-2dB", "-c:a", "libopus", "-b:a", f"{kbps}k", "-ac", "1", str(out)],
                       capture_output=True, timeout=300)
    if p.returncode:
        raise SpeechError(f"ffmpeg couldn't write {out.name}: {p.stderr.decode(errors='replace')[:200]}")


def speak(text: str, voices: Voices, out: Path, voice: str | None = None, speaker: str | None = None, speed: float = 1.0,
          gap_s: float = 0.4, progress: Callable[[int, int], None] | None = None) -> dict:
    """Speaks [text] into [out] (.ogg). Returns {duration_s, timings: [{text, start_s, end_s}], voice, speaker}."""
    if not text or not text.strip():
        raise SpeechError("nothing to say")
    if len(text) > MAX_TEXT:
        raise SpeechError(f"up to {MAX_TEXT} characters at a time; make several and put them one after another")
    if not 0.5 <= speed <= 2.0:
        raise SpeechError("speed is 0.5 to 2 (1 is normal, 0.85 is slow)")
    if not 0 <= gap_s <= 10:
        raise SpeechError("gap_s is 0 to 10 seconds")
    script = split_script(text)
    if not script:
        raise SpeechError("nothing to say")
    if len(script) > MAX_SENTENCES:
        raise SpeechError(f"that is {len(script)} sentences; up to {MAX_SENTENCES} at a time")
    voice, speaker = voices.resolve(voice, speaker)
    pcm = bytearray()
    timings = []
    rate = 22050
    with Wyoming(voices.host, voices.port, 60) as w:
        for i, (sentence, extra) in enumerate(script):
            rate, raw = w.synthesize(sentence, voice, speaker)
            if not raw:
                raise SpeechError(f"the speech server made no sound for {sentence[:40]!r}")
            if speed != 1.0:
                raw = _stretch(raw, rate, speed)
            if pcm:
                pcm += bytes(int(rate * (gap_s + extra)) * 2)
            elif extra:
                pcm += bytes(int(rate * extra) * 2)
            start = _pcm_seconds(pcm, rate)
            pcm += raw
            timings.append({"text": sentence, "start_s": round(start, 2), "end_s": round(_pcm_seconds(pcm, rate), 2)})
            if _pcm_seconds(pcm, rate) > MAX_SECONDS:
                raise SpeechError(f"over {MAX_SECONDS // 60} minutes of speech; make it in parts")
            if progress:
                progress(i + 1, len(script))
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="speech") as tmp:
        wav = Path(tmp) / "s.wav"
        with wave.open(str(wav), "wb") as f:
            f.setnchannels(1)
            f.setsampwidth(2)
            f.setframerate(rate)
            f.writeframes(bytes(pcm))
        part = out.with_name(out.stem + ".part" + out.suffix)
        to_opus(wav, part)
        part.replace(out)
    return {"duration_s": round(_pcm_seconds(pcm, rate), 2), "timings": timings, "voice": voice or "(server default)",
            "speaker": speaker}
