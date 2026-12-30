#!/usr/bin/env bash
# dinomem Codex (OpenAI) adapter uninstaller (first-class native adapter).
# Codex reads the `AGENTS.md` chain (global `~/.codex/AGENTS.md`, then repo root to cwd) and discovers skills in `.agents/skills/` (repo) / `~/.agents/skills/` (personal). The legacy `~/.codex/skills/` location is deprecated but still scanned by current Codex; point `--skills-dir ~/.codex/skills` there only if your Codex version requires it.
set -euo pipefail
HARNESS_ID="codex"
HARNESS_LABEL="Codex (OpenAI)"
ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_TARGET="$PWD"
DEFAULT_SKILLS_REL=".agents/skills"
DEFAULT_INSTRUCTIONS="AGENTS.md"
DEDICATED_INSTRUCTIONS=0
EXTRA_FILES=""
VERIFY_KIND=""
SHADOW_FILE_REL=""
# shellcheck source=../_shared/lib.sh
. "$ADAPTER_DIR/../_shared/lib.sh"
dinomem_adapter_uninstall "$@"
