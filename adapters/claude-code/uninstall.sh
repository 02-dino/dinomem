#!/usr/bin/env bash
# dinomem Claude Code adapter uninstaller (first-class native adapter).
# Claude Code loads `CLAUDE.md` every session and discovers project skills in `.claude/skills/<name>/SKILL.md` (personal skills in `~/.claude/skills/`).
set -euo pipefail
HARNESS_ID="claude-code"
HARNESS_LABEL="Claude Code"
ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_TARGET="$PWD"
DEFAULT_SKILLS_REL=".claude/skills"
DEFAULT_INSTRUCTIONS="CLAUDE.md"
DEDICATED_INSTRUCTIONS=0
EXTRA_FILES=""
VERIFY_KIND=""
SHADOW_FILE_REL=""
# shellcheck source=../_shared/lib.sh
. "$ADAPTER_DIR/../_shared/lib.sh"
dinomem_adapter_uninstall "$@"
