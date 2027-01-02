#!/usr/bin/env bash
# auto_apply_test.sh -- autonomy defaults: routine proposals auto-apply,
# gated surfaces wait, opt-out and no-overwrite/dedupe/cap gates hold.
# Fully sandboxed in mktemp; no LLM, no network.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; failn=0
t() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; failn=$((failn+1)); fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
WS="$T/workspace"; mkdir -p "$WS/memory" "$WS/kb/improvement_pending" "$WS/skills/old-skill" "$WS/tools"
printf -- '---\nname: old-skill\n---\nbody\n' > "$WS/skills/old-skill/SKILL.md"
printf 'existing user content\n' > "$WS/memory/_pin_keep.md"
mk() { python3 - "$WS" "$1" "$2" "$3" <<'PY'
import json, sys, pathlib
ws, pid, surface, action = sys.argv[1], sys.argv[2], sys.argv[3], json.loads(sys.argv[4])
pathlib.Path(ws, "kb/improvement_pending", pid + ".json").write_text(json.dumps(
    {"id": pid, "status": "pending", "created_at": 1, "surface": surface,
     "title": pid, "argument": "why", "action": action}))
PY
}
mk mem1 memory '{"path":"memory/_pin_auto.md","content":"auto fact\n"}'
mk arch1 skill '{"archive":"old-skill"}'
mk cron1 cron '{"argv":["add","--name","x"]}'
mk struct1 structural '{"check":"tools/x.sh"}'
mk clash1 memory '{"path":"memory/_pin_keep.md","content":"overwrite attempt\n"}'

t "auto-apply applies memory + archive, gates cron/structural, refuses overwrite" \
  'DINOMEM_WORKSPACE="$WS" python3 "$R/tools/route.py" auto-apply > "$T/out" 2>&1; grep -q "auto-applied: 2" "$T/out" && [ -f "$WS/memory/_pin_auto.md" ] && [ -d "$WS/skills/.archive/old-skill" ] && grep -q "gated.*cron1" "$T/out" && grep -q "gated.*struct1" "$T/out" && grep -q "failed.*clash1" "$T/out" && grep -qx "existing user content" "$WS/memory/_pin_keep.md"'
t "audit fields recorded" \
  'grep -q "\"applied_by\": \"auto\"" "$WS/kb/improvement_pending/mem1.json" && ls "$WS/kb/route_log/"*.jsonl >/dev/null'
t "gated stay pending" \
  'DINOMEM_WORKSPACE="$WS" python3 "$R/tools/route.py" pending > "$T/pend" 2>&1; grep -q cron1 "$T/pend" && grep -q struct1 "$T/pend" && ! grep -q mem1 "$T/pend"'

# opt-out: fresh proposal stays pending with DINOMEM_AUTO_APPLY=0
mk mem2 memory '{"path":"memory/_pin_optout.md","content":"held\n"}'
t "DINOMEM_AUTO_APPLY=0 is proposal-only" \
  'DINOMEM_AUTO_APPLY=0 DINOMEM_WORKSPACE="$WS" python3 "$R/tools/route.py" auto-apply > "$T/out0" && grep -q disabled "$T/out0" && [ ! -f "$WS/memory/_pin_optout.md" ]'

# dedupe: identical existing content applies as no-write
printf 'same\n' > "$WS/memory/_pin_same.md"
mk mem3 memory '{"path":"memory/_pin_same.md","content":"same\n"}'
t "dedupe identical memory" \
  'DINOMEM_WORKSPACE="$WS" python3 "$R/tools/route.py" auto-apply --json > "$T/outj" && grep -q dedupe "$T/outj"'

# cap: --max 1 applies one, rest gated by cap
mk cap1 memory '{"path":"memory/_pin_cap1.md","content":"c1\n"}'
mk cap2 memory '{"path":"memory/_pin_cap2.md","content":"c2\n"}'
t "per-run cap holds" \
  'DINOMEM_WORKSPACE="$WS" python3 "$R/tools/route.py" auto-apply --max 1 > "$T/outc" 2>&1; grep -q "auto-applied: 1" "$T/outc" && grep -q "per-run cap" "$T/outc"'

echo "auto_apply: $pass passed, $failn failed"
[ "$failn" -eq 0 ]
