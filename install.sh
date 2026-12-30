#!/usr/bin/env bash
# Install the SDD (Spec-Driven Development) skill for Claude Code (macOS / Linux)
# Usage: ./install.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}/SDD"

mkdir -p "$DEST"
cp "$SCRIPT_DIR/SKILL.md" "$DEST/"
cp -r "$SCRIPT_DIR/scripts" "$DEST/"

# 执行位必须显式补：本仓库全部脚本在 git 里都是 100644（本机 core.fileMode=false，
# git 从不记录 exec 位），clone 出来的脚本在 macOS/Linux 上默认不可执行。
chmod +x "$DEST"/scripts/sdd-workspace \
         "$DEST"/scripts/task-brief \
         "$DEST"/scripts/oracle-brief \
         "$DEST"/scripts/review-package 2>/dev/null || true

echo "✅ Installed to $DEST"
echo "Restart Claude Code, then type /SDD to start Spec-Driven Development."
