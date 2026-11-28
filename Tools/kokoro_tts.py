#!/usr/bin/env python3
"""Speaks reel lines with Kokoro, a local neural voice (far more natural than `say`).

Run with the venv that Tools/setup-voice.sh creates:
  kokoro_tts.py <jobs.json>      jobs.json: {"voice": "af_heart", "speed": 1.05, "lines": [[text, out.wav], ...]}
"""
import json, os, sys
from pathlib import Path

import soundfile as sf
from kokoro_onnx import Kokoro

HOME = Path(os.environ.get("AGENTCATS_TTS_HOME", Path.home() / ".cache" / "agentcats-tts"))
job = json.loads(Path(sys.argv[1]).read_text())
k = Kokoro(str(HOME / "kokoro-v1.0.onnx"), str(HOME / "voices-v1.0.bin"))
for text, out in job["lines"]:
    samples, sr = k.create(text, voice=job["voice"], speed=job.get("speed", 1.0), lang="en-us")
    sf.write(out, samples, sr)
