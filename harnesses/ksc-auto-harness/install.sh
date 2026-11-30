#!/usr/bin/env bash
set -euo pipefail

AGENT_HOME="${1:-${AAALAB_AGENT_HOME:-${CODEX_HOME:-$HOME/.codex}}}"
PACK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE="$PACK_ROOT/skills/ksc-auto"
TARGET_SKILLS="$AGENT_HOME/skills"

[[ -d "$SOURCE" ]] || { echo "Missing source skill: $SOURCE" >&2; exit 1; }

mkdir -p "$TARGET_SKILLS"
rm -rf "$TARGET_SKILLS/ksc-auto"
cp -R "$SOURCE" "$TARGET_SKILLS/"
echo "Installed ksc-auto -> $TARGET_SKILLS/ksc-auto"
echo "Restart your agent runtime so its skill registry reloads."
