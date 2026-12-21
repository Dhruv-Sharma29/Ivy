#!/usr/bin/env bash
# Launches Ivy in demo mode, for screenshots: invented conversations, a finished task and memory in their own folder,
# separate settings, no API key. Your own data, settings and keys are not read or changed.
# Usage: scripts/run-ivy-demo.sh [demo-folder]   (default: ~/Library/Application Support/Ivy Demo)
# To start over with fresh demo content, quit the demo and move the demo folder to the Trash.
set -euo pipefail
cd "$(dirname "$0")/.."

if pgrep -x Ivy >/dev/null; then
    echo "Quit Ivy first (menu bar icon › Quit Ivy): two copies would compete for the voice shortcut." >&2
    exit 1
fi
export IVY_DEMO_DATA="${1:-$HOME/Library/Application Support/Ivy Demo}"
mkdir -p "$IVY_DEMO_DATA"
unset GEMINI_API_KEY
./scripts/run-ivy-app.sh release
echo "Demo data: $IVY_DEMO_DATA"
