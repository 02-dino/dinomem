#!/usr/bin/env bash
# resolve-config.sh — find the openclaw.json that governs a workspace.
#
# CONTRACT: resolve-config.sh <workspace-dir>
#   stdout: absolute path of the governing openclaw.json, or NOTHING (exit 1)
#   when none can be identified. Never guesses across profiles.
#
# WHY a separate script: install.sh needs this both in the --all-workspaces
# dry-run preview and in the real single-repo install; one resolver keeps the
# two from drifting, and a test can call it directly against a fake box.
#
# Topology supported (measured 2026-11-29 on a 14-profile box):
#   single gateway : $OPENCLAW_DIR/openclaw.json, OPENCLAW_DIR = parent of the
#                    workspace (~/.openclaw/workspace -> ~/.openclaw/openclaw.json)
#   multi-profile  : one ~/.openclaw-<id>/openclaw.json per profile, workspaces
#                    still live under ~/.openclaw/workspace-<id>; a profile may
#                    hold 2 agents (agents.list[].workspace says which)
#
# Candidates, in order: $OPENCLAW_DIR/openclaw.json, then $OPENCLAW_DIR-*/openclaw.json.
# Passes (first hit wins; a pass with >1 DIFFERENT hits is ambiguous -> nothing):
#   1. agents.list[].workspace == workspace           (explicit, strongest)
#   2. agents.list[].id == <id> of workspace-<id>, entry has NO workspace field
#      (OpenClaw's implicit per-agent default ~/.openclaw/workspace-<id>)
#   3. agents.defaults.workspace == workspace         (single-agent file)
#   4. no sibling profiles exist and $OPENCLAW_DIR/openclaw.json does
#      -> the single-gateway default
# Paths compare after ~ expansion and trailing-slash strip.
set -uo pipefail
WS="${1:-}"
[ -n "$WS" ] || { echo "usage: resolve-config.sh <workspace-dir>" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || exit 1
WS="$(cd "$WS" 2>/dev/null && pwd || echo "${WS%/}")"
OPENCLAW_DIR="$(dirname "$WS")"
BASE="$(basename "$WS")"
AGENT_ID=""
case "$BASE" in workspace-?*) AGENT_ID="${BASE#workspace-}" ;; esac

CANDS=()
[ -f "$OPENCLAW_DIR/openclaw.json" ] && CANDS+=("$OPENCLAW_DIR/openclaw.json")
SIBLINGS=0
for c in "$OPENCLAW_DIR"-*/openclaw.json; do
  [ -f "$c" ] || continue
  CANDS+=("$c"); SIBLINGS=1
done
[ "${#CANDS[@]}" -gt 0 ] || exit 1

# $1 = pass number; prints matching candidate paths (one per line).
_pass() {
  local c
  for c in "${CANDS[@]}"; do
    jq -e --arg ws "$WS" --arg id "$AGENT_ID" --arg home "$HOME" --argjson p "$1" '
      def norm: if type == "string" then sub("^~"; $home) | sub("/+$"; "") else null end;
      if   $p == 1 then any(.agents.list[]?; (.workspace | norm) == $ws)
      elif $p == 2 then $id != "" and any(.agents.list[]?; .id == $id and ((.workspace // null) == null))
      else ((.agents.defaults.workspace // null) | norm) == $ws end
    ' "$c" >/dev/null 2>&1 && printf '%s\n' "$c"
  done
}
for p in 1 2 3; do
  hits="$(_pass "$p" | sort -u)"
  n="$(printf '%s' "$hits" | grep -c . || true)"
  [ "$n" = 1 ] && { printf '%s\n' "$hits"; exit 0; }
  [ "$n" -gt 1 ] && { echo "resolve-config: ambiguous ($n configs claim $WS)" >&2; exit 1; }
done
if [ "$SIBLINGS" = 0 ] && [ -f "$OPENCLAW_DIR/openclaw.json" ]; then
  printf '%s\n' "$OPENCLAW_DIR/openclaw.json"; exit 0
fi
exit 1
