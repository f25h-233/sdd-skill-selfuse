#!/usr/bin/env bash
# Install the SDD (Spec-Driven Development) skill for Claude Code (macOS / Linux)
# Usage: ./install.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}/SDD"

mkdir -p "$DEST"
cp "$SCRIPT_DIR/SKILL.md" "$DEST/"
cp -r "$SCRIPT_DIR/scripts" "$DEST/"

echo "✅ Installed to $DEST"
echo "Restart Claude Code, then type /SDD to start Spec-Driven Development."
