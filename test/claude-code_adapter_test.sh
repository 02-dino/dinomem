#!/usr/bin/env bash
# claude-code_adapter_test.sh -- claude-code adapter install/verify/
# idempotency/uninstall, plus --harness dispatch and auto fingerprint.
# Fully sandboxed in mktemp.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; failn=0
t() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; failn=$((failn+1)); fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
TG="$T/project"; TG2="$T/project2"; WS="$T/workspace"
mkdir -p "$TG" "$TG2" "$WS/memory"
printf '# Memory\ncurated\n' > "$TG/MEMORY.md"
printf '# Pin\nzebra project decision\n' > "$WS/memory/_pin_zebra.md"
printf '# Note\nstatus: pending\n' > "$WS/memory/_note_zebra.md"
MEM_BEFORE="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TG/MEMORY.md")"
A="$R/adapters/claude-code"
SK="$TG/.claude/skills"; INSTR="$TG/CLAUDE.md"

t "dry-run writes nothing" 'bash "$A/install.sh" --workspace "$WS" --target "$TG" --dry-run >/dev/null && [ ! -e "$SK" ] && [ ! -e "$INSTR" ]'
t "install succeeds" 'bash "$A/install.sh" --workspace "$WS" --target "$TG" >/dev/null'
t "skills+config+schedules installed" '[ -f "$SK/dinomem-memory/SKILL.md" ] && [ -f "$SK/ruminate-bootstrap/SKILL.md" ] && [ -f "$SK/memory-pinning/SKILL.md" ] && [ -f "$SK/dinomem-claude-code/config.json" ] && [ -f "$SK/dinomem-claude-code/schedules.md" ]'
t "config harness" 'python3 -c "import json,sys; c=json.load(open(sys.argv[1])); assert c[\"harness\"]==\"claude-code\" and c[\"mode\"]==\"local\" and \"tier\" not in c" "$SK/dinomem-claude-code/config.json"'
t "instruction block present" 'grep -q "BEGIN dinomem-claude-code-adapter" "$INSTR"'
t "verify passes" 'bash "$A/verify.sh" --target "$TG" >/dev/null'
t "re-install idempotent" 'bash "$A/install.sh" --workspace "$WS" --target "$TG" >/dev/null && [ "$(grep -c "BEGIN dinomem-claude-code-adapter" "$INSTR")" = 1 ]'
t "MEMORY.md untouched" '[ "$(python3 -c "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],\"rb\").read()).hexdigest())" "$TG/MEMORY.md")" = "$MEM_BEFORE" ]'
t "config change needs --force" '! bash "$A/install.sh" --workspace "$T" --target "$TG" >/dev/null 2>&1'
t "config change with --force backs up config" 'bash "$A/install.sh" --workspace "$T" --target "$TG" --force >/dev/null && ls "$SK"/dinomem-claude-code/config.json.bak.* >/dev/null 2>&1 && bash "$A/install.sh" --workspace "$WS" --target "$TG" --force >/dev/null'
t "instructions MEMORY.md refused" '! bash "$A/install.sh" --workspace "$WS" --target "$TG" --instructions MEMORY.md >/dev/null 2>&1'
t "remote form validated" '! bash "$A/install.sh" --remote not-a-remote --target "$TG" --dry-run >/dev/null 2>&1'
t "remote dry-run ok" 'bash "$A/install.sh" --remote user@host:/srv/workspace --target "$TG" --dry-run >/dev/null'

t "uninstall dry-run keeps files" 'bash "$A/uninstall.sh" --target "$TG" --dry-run >/dev/null && grep -q "BEGIN dinomem-claude-code-adapter" "$INSTR"'
t "uninstall cleans up" 'bash "$A/uninstall.sh" --target "$TG" >/dev/null && [ ! -e "$SK/dinomem-claude-code" ] && [ ! -e "$SK/dinomem-memory" ] && { [ ! -e "$INSTR" ] || ! grep -q "BEGIN dinomem-claude-code-adapter" "$INSTR"; }'
t "MEMORY.md still untouched" '[ "$(python3 -c "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],\"rb\").read()).hexdigest())" "$TG/MEMORY.md")" = "$MEM_BEFORE" ]'

# Dispatch: explicit delegation + auto fingerprint (sole detection).
t "dispatch --harness claude-code delegates" 'bash "$R/scripts/install.sh" --harness claude-code --workspace "$WS" --target "$TG" --dry-run | grep -q "Claude Code adapter"'
BIN="$T/bin"; mkdir -p "$BIN"
for c in bash cat dirname python3 grep mkdir cp rm ls; do ln -sf "$(command -v $c)" "$BIN/$c"; done
AUTO="$T/auto-home"; mkdir -p "$AUTO"
mkdir -p "$AUTO/.claude"
t "dispatch auto detects claude-code" 'cd "$AUTO" && HOME="$AUTO" OPENCLAW_WORKSPACE= MUSE_HOME= HERMES_HOME= PATH="$BIN" bash "$R/scripts/install.sh" --harness auto --workspace "$WS" --target "$TG" --dry-run | grep -q "Claude Code adapter"'
AUTO2="$T/auto-ambig"; mkdir -p "$AUTO2/.claude" "$AUTO2/.codex"
t "dispatch auto ambiguous fails closed" 'cd "$AUTO2" && ! HOME="$AUTO2" OPENCLAW_WORKSPACE= MUSE_HOME= HERMES_HOME= PATH="$BIN" bash "$R/scripts/install.sh" --harness auto --workspace "$WS" --target "$TG" --dry-run >/dev/null 2>&1'
AUTO3="$T/auto-none"; mkdir -p "$AUTO3"
t "dispatch auto neither fails closed (never generic)" 'cd "$AUTO3" && ! HOME="$AUTO3" OPENCLAW_WORKSPACE= MUSE_HOME= HERMES_HOME= PATH="$BIN" bash "$R/scripts/install.sh" --harness auto --workspace "$WS" --target "$TG" --dry-run >/dev/null 2>&1'

echo "passed=$pass failed=$failn"
[ "$failn" -eq 0 ]
