#!/usr/bin/env bash
# generic_adapter_test.sh -- generic adapter install/verify/
# idempotency/uninstall, plus --harness dispatch incl. auto-never-generic.
# Fully sandboxed in mktemp.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; failn=0
t() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; failn=$((failn+1)); fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
TG="$T/project"; WS="$T/workspace"
mkdir -p "$TG" "$WS/memory"
printf '# Memory\ncurated\n' > "$TG/MEMORY.md"
printf '# Project instructions\nkeep me\n' > "$TG/CLAUDE.md"
MEM_BEFORE="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TG/MEMORY.md")"
GA="$R/adapters/generic"
ARGS="--target $TG --skills-dir $TG/.claude/skills --instructions CLAUDE.md"

t "dry-run writes nothing" 'bash "$GA/install.sh" --workspace "$WS" $ARGS --dry-run >/dev/null && [ ! -e "$TG/.claude" ] && ! grep -q "dinomem-generic" "$TG/CLAUDE.md"'
t "install succeeds" 'bash "$GA/install.sh" --workspace "$WS" $ARGS >/dev/null'
t "skills+config installed" '[ -f "$TG/.claude/skills/dinomem-memory/SKILL.md" ] && [ -f "$TG/.claude/skills/ruminate-bootstrap/SKILL.md" ] && [ -f "$TG/.claude/skills/memory-pinning/SKILL.md" ] && [ -f "$TG/.claude/skills/dinomem-generic/config.json" ] && [ -f "$TG/.claude/skills/dinomem-generic/schedules.md" ]'
t "config harness generic" 'python3 -c "import json,sys; c=json.load(open(sys.argv[1])); assert c[\"harness\"]==\"generic\" and c[\"mode\"]==\"local\"" "$TG/.claude/skills/dinomem-generic/config.json"'
t "instruction block + original kept + backup" 'grep -q "BEGIN dinomem-generic-adapter" "$TG/CLAUDE.md" && grep -q "keep me" "$TG/CLAUDE.md" && ls "$TG"/CLAUDE.md.bak.* >/dev/null 2>&1'
t "verify passes" 'bash "$GA/verify.sh" $ARGS >/dev/null'
t "re-install idempotent" 'bash "$GA/install.sh" --workspace "$WS" $ARGS >/dev/null && [ "$(grep -c "BEGIN dinomem-generic-adapter" "$TG/CLAUDE.md")" = 1 ]'
t "MEMORY.md untouched" '[ "$(python3 -c "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],\"rb\").read()).hexdigest())" "$TG/MEMORY.md")" = "$MEM_BEFORE" ]'
t "config change needs --force" '! bash "$GA/install.sh" --workspace "$T" $ARGS >/dev/null 2>&1'
t "config change with --force" 'bash "$GA/install.sh" --workspace "$T" $ARGS --force >/dev/null && bash "$GA/install.sh" --workspace "$WS" $ARGS --force >/dev/null'
t "instructions MEMORY.md refused" '! bash "$GA/install.sh" --workspace "$WS" --target "$TG" --instructions MEMORY.md >/dev/null 2>&1'
t "remote form validated" '! bash "$GA/install.sh" --remote not-a-remote $ARGS --dry-run >/dev/null 2>&1'
t "uninstall dry-run keeps files" 'bash "$GA/uninstall.sh" $ARGS --dry-run >/dev/null && grep -q "BEGIN dinomem-generic-adapter" "$TG/CLAUDE.md"'
t "uninstall cleans up" 'bash "$GA/uninstall.sh" $ARGS >/dev/null && ! grep -q "BEGIN dinomem-generic-adapter" "$TG/CLAUDE.md" && grep -q "keep me" "$TG/CLAUDE.md" && [ ! -e "$TG/.claude/skills/dinomem-generic" ] && [ ! -e "$TG/.claude/skills/dinomem-memory" ]'
t "MEMORY.md still untouched" '[ "$(python3 -c "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],\"rb\").read()).hexdigest())" "$TG/MEMORY.md")" = "$MEM_BEFORE" ]'

# Defaults: --target only, AGENTS.md + skills/ under it.
TG2="$T/defaults"; mkdir -p "$TG2"
t "defaults install+verify" 'bash "$GA/install.sh" --workspace "$WS" --target "$TG2" >/dev/null && bash "$GA/verify.sh" --target "$TG2" >/dev/null && [ -f "$TG2/AGENTS.md" ] && [ -f "$TG2/skills/dinomem-generic/config.json" ]'

# Harness dispatch: generic delegation, auto never selects generic.
t "dispatch --harness generic delegates" 'bash "$R/scripts/install.sh" --harness generic --workspace "$WS" --target "$TG" --dry-run | grep -q "generic adapter"'
BIN="$T/bin"; mkdir -p "$BIN"
for c in bash cat dirname python3 grep mkdir cp rm ls; do ln -sf "$(command -v $c)" "$BIN/$c"; done
AUTO_N="$T/auto-none"; mkdir -p "$AUTO_N"
t "dispatch auto neither fails closed (never generic)" '! HOME="$AUTO_N" OPENCLAW_WORKSPACE= MUSE_HOME= PATH="$BIN" bash "$R/scripts/install.sh" --harness auto --workspace "$WS" --target "$TG" --dry-run >/dev/null 2>&1'
AUTO_B="$T/auto-both"; mkdir -p "$AUTO_B/workspace/custom-skills" "$AUTO_B/.openclaw"
t "dispatch auto ambiguous fails closed (never generic)" '! HOME="$AUTO_B" OPENCLAW_WORKSPACE= MUSE_HOME= PATH="$BIN" bash "$R/scripts/install.sh" --harness auto --workspace "$WS" --target "$TG" --dry-run >/dev/null 2>&1'
t "dispatch invalid harness rejected" '! bash "$R/scripts/install.sh" --harness bogus >/dev/null 2>&1'

echo "passed=$pass failed=$failn"
[ "$failn" -eq 0 ]
