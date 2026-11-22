#!/bin/zsh
# One-time setup for the reel's natural voiceover: a local Kokoro TTS model (~350 MB) in ~/.cache/agentcats-tts.
# Needs uv (brew install uv). make-reel.sh falls back to macOS `say` if this hasn't been run.
set -euo pipefail
HOME_DIR="${AGENTCATS_TTS_HOME:-$HOME/.cache/agentcats-tts}"
mkdir -p "$HOME_DIR" && cd "$HOME_DIR"
[[ -x .venv/bin/python ]] || uv venv -q --python 3.12 .venv
uv pip install -q --python .venv/bin/python kokoro-onnx soundfile
BASE=https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0
[[ -s kokoro-v1.0.onnx ]] || curl -fL -o kokoro-v1.0.onnx "$BASE/kokoro-v1.0.onnx"
[[ -s voices-v1.0.bin ]] || curl -fL -o voices-v1.0.bin "$BASE/voices-v1.0.bin"
echo "voice ready in $HOME_DIR"
