#!/bin/zsh
# Builds the Instagram profile picture and intro post into marketing/instagram/.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN=$(mktemp /tmp/agentcats-insta.XXXXXX); trap 'rm -f "$BIN"' EXIT
swiftc -o "$BIN" Sources/App/LogoArt.swift Sources/App/PixelFont.swift Tools/Insta/main.swift
"$BIN"
