#!/usr/bin/env python3
"""Local speech-to-text bridge for the Hermes watch app.

watchOS has no Speech framework and Hermes' OpenAI-style API server has no audio
endpoints (`audio_api: False`), so the watch records a short clip and posts it
here; this process transcribes it with the same local Whisper that Hermes'
`stt.provider: local` uses. Nothing leaves the machine.

    POST /transcribe      body: raw audio (m4a/aac/wav)   → {"text": "..."}
    GET  /health                                           → {"ok": true, "model": "base"}

Auth: same bearer key as gateway.api_server.key (env HERMES_STT_KEY or
~/.hermes/config.yaml → gateway.api_server.key).

Run:  ~/.hermes/hermes-agent/venv/bin/python bridge/stt_server.py --port 8643
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import threading

try:
    import yaml
except ImportError:  # the bridge still works without it; /info then reports nothing
    yaml = None
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL_NAME = os.environ.get("HERMES_STT_MODEL", "base")

_model = None
_model_lock = threading.Lock()


def load_model():
    """Load faster-whisper once, lazily (first request pays the download cost)."""
    global _model
    with _model_lock:
        if _model is None:
            from faster_whisper import WhisperModel

            print(f"[stt] loading faster-whisper model '{MODEL_NAME}' (cpu, int8)…", flush=True)
            _model = WhisperModel(MODEL_NAME, device="cpu", compute_type="int8")
            print("[stt] model ready", flush=True)
        return _model


def expected_key() -> str:
    key = os.environ.get("HERMES_STT_KEY", "").strip()
    if key:
        return key
    # Fall back to the API server key in the Hermes config.
    try:
        import yaml

        with open(os.path.expanduser("~/.hermes/config.yaml")) as handle:
            cfg = yaml.safe_load(handle) or {}
        return str((cfg.get("gateway", {}).get("api_server", {}) or {}).get("key", "")).strip()
    except Exception:
        return ""


def transcribe(audio: bytes, suffix: str = ".m4a") -> str:
    model = load_model()
    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tmp:
        tmp.write(audio)
        path = tmp.name
    try:
        segments, _info = model.transcribe(path, beam_size=1, vad_filter=True)
        return " ".join(segment.text.strip() for segment in segments).strip()
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass


# Novelty voices ship with macOS and sound robotic/growly ("Albert", "Bad News",
# "Bells"...). Never auto-select them; the "muffled voice" bug was Albert winning
# because he sorts first alphabetically.
NOVELTY_VOICES = {
    "Albert", "Bad News", "Bahh", "Bells", "Boing", "Bubbles", "Cellos",
    "Good News", "Jester", "Organ", "Superstar", "Trinoids", "Whisper",
    "Wobble", "Zarvox", "Ralph", "Fred", "Junior", "Kathy", "Grandma",
    "Grandpa", "Rocko", "Shelley", "Sandy",
}

# Warm American female voices, best first — the "companion AI" timbre.
PREFERRED_AMERICAN = ["Ava", "Allison", "Samantha", "Susan", "Zoe", "Nora", "Karen"]


def list_mac_voices() -> list:
    """English voices installed on this Mac, best first (Premium > Enhanced > plain)."""
    try:
        out = subprocess.run(["say", "-v", "?"], capture_output=True, text=True, timeout=10).stdout
    except Exception:
        return []

    voices = []
    for line in out.splitlines():
        if "#" not in line:
            continue
        head = line.split("#", 1)[0].rstrip()
        match = re.match(r"^(.*?)\s{2,}([a-z]{2}_[A-Z]{2})$", head)
        if not match:
            continue
        name, locale = match.group(1).strip(), match.group(2)
        if not locale.startswith("en"):
            continue
        if name in NOVELTY_VOICES or name.startswith("Eddy") or name.startswith("Flo"):
            continue
        quality = 2 if "Premium" in name else 1 if "Enhanced" in name else 0
        voices.append({"name": name, "locale": locale, "quality": quality})

    def rank(voice):
        base = voice["name"].replace(" (Premium)", "").replace(" (Enhanced)", "")
        try:
            preference = PREFERRED_AMERICAN.index(base)
        except ValueError:
            preference = len(PREFERRED_AMERICAN)
        american = 0 if voice["locale"] == "en_US" else 1
        return (-voice["quality"], american, preference, voice["name"])

    voices.sort(key=rank)
    return voices


def pick_voice(requested: str) -> str:
    """Honour an explicit choice, else the best natural American voice installed."""
    voices = list_mac_voices()
    names = {v["name"] for v in voices}
    if requested:
        if requested in names:
            return requested
        # Accept "Samantha" when the installed voice is "Samantha (Enhanced)".
        for name in names:
            if name.replace(" (Premium)", "").replace(" (Enhanced)", "") == requested:
                return name
    if voices:
        return voices[0]["name"]
    return "Samantha"


def hermes_info() -> dict:
    """What the agent is actually running: profile, model, provider.

    The watch cannot choose the model per request — Hermes' API server serves one
    virtual model ("hermes-agent") — so this reports the Mac-side truth instead of
    pretending to offer a choice.
    """
    info = {"profile": "default", "model": "unknown", "provider": "unknown",
            "gateway_model": "hermes-agent"}
    try:
        with open(os.path.expanduser("~/.hermes/config.yaml")) as fh:
            cfg = yaml.safe_load(fh) or {}
    except Exception as exc:  # noqa: BLE001
        info["error"] = str(exc)
        return info

    model_cfg = cfg.get("model")
    if isinstance(model_cfg, dict):
        info["model"] = (model_cfg.get("default") or model_cfg.get("name")
                         or model_cfg.get("model") or "unknown")
        info["provider"] = model_cfg.get("provider") or cfg.get("provider") or "unknown"
    elif isinstance(model_cfg, str):
        info["model"] = model_cfg
        info["provider"] = cfg.get("provider", "unknown")

    api = (cfg.get("gateway", {}) or {}).get("api_server", {}) or {}
    info["gateway_model"] = api.get("model_name") or "hermes-agent"

    profiles_dir = os.path.expanduser("~/.hermes/profiles")
    if os.path.isdir(profiles_dir):
        info["profiles"] = sorted(
            name for name in os.listdir(profiles_dir)
            if os.path.isdir(os.path.join(profiles_dir, name))
        )
    return info


# Piper voice profiles. "warm" is the default: slightly slower, softer noise so
# it reads unhurried rather than clipped.
PIPER_PROFILES = {
    "Piper Warm (Neural)": ["--length-scale", "1.12", "--noise-scale", "0.60",
                            "--noise-w-scale", "0.85", "--sentence-silence", "0.35"],
    "Piper (Neural)": ["--length-scale", "1.0", "--noise-scale", "0.667",
                       "--noise-w-scale", "0.8", "--sentence-silence", "0.2"],
}
DEFAULT_PIPER_PROFILE = "Piper Warm (Neural)"


def piper_paths():
    """Piper (neural, offline) if it was installed by scripts/setup_tts.sh."""
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    python = os.path.join(repo, ".venv-tts310", "bin", "python")
    model = os.path.join(repo, "voices", "en_US-hfc_female-medium.onnx")
    if os.path.exists(python) and os.path.exists(model):
        return python, model
    return None, None


def piper_available() -> bool:
    python, model = piper_paths()
    return bool(python and model)


def synthesise(text: str, voice: str) -> tuple:
    """Text → audio bytes.

    Piper (neural ONNX, offline on this Mac) when installed — natural American
    female, no cloud. Falls back to `say` with whichever system voices exist.
    """
    python, model = piper_paths()
    profile = voice if voice in PIPER_PROFILES else DEFAULT_PIPER_PROFILE
    use_piper = piper_available() and (not voice or voice.startswith("Piper"))

    if use_piper:
        with tempfile.TemporaryDirectory() as tmpdir:
            wav = os.path.join(tmpdir, "speech.wav")
            proc = subprocess.run(
                [python, "-m", "piper", "--model", model, "--output_file", wav]
                + PIPER_PROFILES[profile],
                input=text.encode(), capture_output=True, timeout=180,
            )
            if proc.returncode == 0 and os.path.exists(wav):
                with open(wav, "rb") as handle:
                    data = handle.read()
                if len(data) > 500:
                    print(f"[tts] piper {len(text)} chars → {len(data)} bytes", flush=True)
                    return data, "audio/wav"
            print(f"[tts] piper failed ({proc.returncode}): "
                  f"{proc.stderr.decode()[-200:] if proc.stderr else ''} — falling back to say", flush=True)

    chosen = pick_voice("" if voice.startswith("Piper") else voice)
    with tempfile.TemporaryDirectory() as tmpdir:
        aiff = os.path.join(tmpdir, "speech.aiff")
        m4a = os.path.join(tmpdir, "speech.m4a")

        subprocess.run(
            ["say", "-v", chosen, "-o", aiff, text],
            check=True, capture_output=True, timeout=120,
        )
        # 48 kbit/s is the practical ceiling for mono 22.05 kHz AAC; asking for
        # more makes afconvert fail outright ('!dat').
        subprocess.run(
            ["afconvert", "-f", "m4af", "-d", "aac", "-b", "48000", aiff, m4a],
            check=True, capture_output=True, timeout=120,
        )
        with open(m4a, "rb") as handle:
            return handle.read(), "audio/mp4"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # keep the log readable
        print(f"[bridge] {fmt % args}", flush=True)

    def _json(self, payload, status=200):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authorised(self) -> bool:
        key = expected_key()
        if not key:
            return True  # no key configured: local convenience mode
        header = self.headers.get("Authorization", "")
        if header == f"Bearer {key}":
            return True
        self._json({"error": "unauthorized"}, 401)
        return False

    def do_GET(self):
        # /health stays open so a launcher can check the process is alive, but
        # everything that reveals configuration or voices needs the key.
        if self.path != "/health" and not self._authorised():
            return
        if self.path == "/health":
            self._json({"ok": True, "model": MODEL_NAME})
        elif self.path == "/info":
            self._json(hermes_info())
        elif self.path == "/voices":
            voices = []
            if piper_available():
                voices.append({"name": "Piper Warm (Neural)", "locale": "en_US", "quality": 3})
                voices.append({"name": "Piper (Neural)", "locale": "en_US", "quality": 3})
            voices.extend(list_mac_voices())
            self._json({"voices": voices})
        else:
            self._json({"error": "not found"}, 404)

    def do_POST(self):
        if self.path == "/speak":
            if not self._authorised():
                return
            return self._speak()
        if self.path != "/transcribe":
            self._json({"error": "not found"}, 404)
            return
        if not self._authorised():
            return

        length = int(self.headers.get("Content-Length", 0))
        if length <= 0:
            self._json({"error": "empty body"}, 400)
            return
        audio = self.rfile.read(length)
        content_type = (self.headers.get("Content-Type") or "").lower()
        suffix = ".wav" if "wav" in content_type else ".m4a"

        try:
            text = transcribe(audio, suffix)
        except Exception as exc:  # noqa: BLE001 — report, never crash the server
            print(f"[stt] transcription failed: {exc!r}", flush=True)
            self._json({"error": f"transcription failed: {exc}"}, 500)
            return

        print(f"[stt] {len(audio)} bytes → {text!r}", flush=True)
        self._json({"text": text})

    def _speak(self):
        """Text in, AAC audio out — synthesised on the Mac with `say`."""
        length = int(self.headers.get("Content-Length", 0))
        try:
            payload = json.loads(self.rfile.read(length) or b"{}")
        except json.JSONDecodeError:
            self._json({"error": "invalid json"}, 400)
            return

        text = str(payload.get("text", "")).strip()
        voice = str(payload.get("voice", "")).strip()
        if not text:
            self._json({"error": "missing text"}, 400)
            return

        try:
            audio, mime = synthesise(text, voice)
        except Exception as exc:  # noqa: BLE001
            print(f"[tts] synthesis failed: {exc!r}", flush=True)
            self._json({"error": f"synthesis failed: {exc}"}, 500)
            return

        print(f"[tts] {len(text)} chars voice={voice or 'auto'} → {len(audio)} bytes", flush=True)
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(audio)))
        self.end_headers()
        self.wfile.write(audio)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8643)
    parser.add_argument("--host", default="0.0.0.0")
    args = parser.parse_args()

    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print(f"[stt] listening on http://{args.host}:{args.port} (model {MODEL_NAME})", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
