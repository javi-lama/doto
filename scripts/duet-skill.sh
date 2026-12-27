#!/bin/zsh
# Packs your rules for planning as a skill to upload to Claude Duet. Run it again after editing them.
# DOTO_MCP names another connector and DOTO_OUT another folder, for tests.
set -e
cd "${0:A:h}/.."
mcp="${DOTO_MCP:-/Applications/doto.app/Contents/MacOS/doto-mcp}"
if [[ ! -x "$mcp" ]]; then
  echo "Run ./scripts/install.sh first." >&2
  exit 1
fi
out="${DOTO_OUT:-dist}"
out="${out:A}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/doto-tasks"
cat > "$work/doto-tasks/SKILL.md" <<'SKILL'
---
name: doto-tasks
description: Use when the user asks for tasks for doto, their to-do app, or to break work into small steps they can tick off.
---
SKILL
"$mcp" --rules >> "$work/doto-tasks/SKILL.md"
mkdir -p "$out"
rm -f "$out/doto-tasks.zip"
(cd "$work" && zip -q -D "$out/doto-tasks.zip" doto-tasks/SKILL.md)
echo "Wrote $out/doto-tasks.zip"
