#!/usr/bin/env bash
# dinomem Cursor adapter uninstaller (first-class native adapter).
# Cursor project rules live in `.cursor/rules/*.mdc` with YAML frontmatter; `alwaysApply: true` puts the rule in every Agent chat. Cursor also discovers Agent Skills in `.cursor/skills/<name>/SKILL.md`.
set -euo pipefail
HARNESS_ID="cursor"
HARNESS_LABEL="Cursor"
ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_TARGET="$PWD"
DEFAULT_SKILLS_REL=".cursor/skills"
DEFAULT_INSTRUCTIONS=".cursor/rules/dinomem.mdc"
DEDICATED_INSTRUCTIONS=1
EXTRA_FILES=""
VERIFY_KIND="cursor-rule"
SHADOW_FILE_REL=""
# shellcheck source=../_shared/lib.sh
. "$ADAPTER_DIR/../_shared/lib.sh"
dinomem_adapter_uninstall "$@"
