#!/usr/bin/env bash
# dinomem Hermes Agent (Nous Research) adapter uninstaller (first-class native adapter).
# Hermes Agent reads a project/profile context file (`AGENTS.md` in the working/profile directory; `.hermes.md` takes precedence if present) and loads skills from the profile skills dir (`~/.hermes/skills/` by default; project skills in `.agents/skills/` after `hermes skills trust`).
set -euo pipefail
HARNESS_ID="hermes"
HARNESS_LABEL="Hermes Agent (Nous Research)"
ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_TARGET="${HERMES_HOME:-$HOME/.hermes}"
DEFAULT_SKILLS_REL="skills"
DEFAULT_INSTRUCTIONS="AGENTS.md"
DEDICATED_INSTRUCTIONS=0
EXTRA_FILES=""
VERIFY_KIND=""
SHADOW_FILE_REL=".hermes.md"
# shellcheck source=../_shared/lib.sh
. "$ADAPTER_DIR/../_shared/lib.sh"
dinomem_adapter_uninstall "$@"
