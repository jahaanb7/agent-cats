#!/bin/zsh
# Renders the promo reels (voiceover, music, sound effects) into dist/. Needs ffmpeg.
# Usage: Tools/make-reel.sh [original|news|pov|all]. Natural voice: run Tools/setup-voice.sh once (local Kokoro TTS).
# REEL_VOICE=af_bella picks another Kokoro voice; REEL_VO_DIR=folder uses your own recordings (0.wav … 7.wav).
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -I Tools/make_reel.py "$@"
