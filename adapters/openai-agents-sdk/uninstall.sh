#!/usr/bin/env bash
# dinomem OpenAI Agents SDK (Python) adapter uninstaller (first-class native adapter).
# The OpenAI Agents SDK is a library, not a hosted harness: there is no instruction file or skills directory it auto-loads. This adapter installs an importable `dinomem_openai_agents` package (function tools + run hooks + instruction constant) into your project, plus an `AGENTS.md` block for coding agents working on the app. Wire it explicitly: `Agent(instructions=DINOMEM_INSTRUCTIONS, tools=make_tools(owner=True))` and `Runner.run(..., hooks=DinomemHooks())`.
set -euo pipefail
HARNESS_ID="openai-agents-sdk"
HARNESS_LABEL="OpenAI Agents SDK (Python)"
ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_TARGET="$PWD"
DEFAULT_SKILLS_REL="dinomem_openai_agents"
DEFAULT_INSTRUCTIONS="AGENTS.md"
DEDICATED_INSTRUCTIONS=0
EXTRA_FILES="package/__init__.py:__init__.py package/tools.py:tools.py package/example_agent.py:example_agent.py"
VERIFY_KIND="python-package"
SHADOW_FILE_REL=""
# shellcheck source=../_shared/lib.sh
. "$ADAPTER_DIR/../_shared/lib.sh"
dinomem_adapter_uninstall "$@"
