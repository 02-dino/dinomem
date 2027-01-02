#!/usr/bin/env bash
# dinomem generic adapter verifier. Read-only.
set -u
REPO="dinomem"
TARGET="$PWD"; SKILLS_DIR=""; INSTRUCTIONS="AGENTS.md"; SKIP_REMOTE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --target) TARGET="${2:-}"; shift 2 ;;
    --skills-dir) SKILLS_DIR="${2:-}"; shift 2 ;;
    --instructions) INSTRUCTIONS="${2:-}"; shift 2 ;;
    --skip-remote-check) SKIP_REMOTE=1; shift ;;
    -h|--help) echo "Usage: bash adapters/generic/verify.sh [--target DIR] [--skills-dir DIR] [--instructions FILE] [--skip-remote-check]"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -d "$TARGET" ] && TARGET="$(cd "$TARGET" && pwd)"
[ -n "$SKILLS_DIR" ] || SKILLS_DIR="$TARGET/skills"
case "$SKILLS_DIR" in /*) : ;; *) SKILLS_DIR="$TARGET/$SKILLS_DIR" ;; esac
case "$INSTRUCTIONS" in /*) INSTR="$INSTRUCTIONS" ;; *) INSTR="$TARGET/$INSTRUCTIONS" ;; esac
CONFIG="$SKILLS_DIR/$REPO-generic/config.json"
FAIL=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAIL=1; }

for s in memory-pinning dinomem-memory ruminate-bootstrap process-hygiene; do
  [ -f "$SKILLS_DIR/$s/SKILL.md" ] && pass "skill $s installed" || fail "skill $s missing"
done
[ -f "$SKILLS_DIR/$REPO-generic/schedules.md" ] && pass "schedules doc present" || fail "schedules doc missing"

MODE=""; WS=""; MEM_SHA=""; HARNESS=""
if [ -f "$CONFIG" ]; then
  if read -r MODE WS MEM_SHA HARNESS <<EOF
$(python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(c.get("mode",""), c.get("workspace",""), c.get("memory_md_sha256_at_install") or "-", c.get("harness",""))' "$CONFIG" 2>/dev/null)
EOF
  then pass "config valid ($MODE $WS)"; else fail "config unreadable"; fi
  [ "$HARNESS" = generic ] && pass "config harness=generic" || fail "config harness=$HARNESS (want generic)"
else
  fail "config missing: $CONFIG"
fi

BEGIN="<!-- BEGIN $REPO-generic-adapter -->"
if [ -f "$INSTR" ]; then
  N="$(grep -c -F "$BEGIN" "$INSTR" || true)"
  [ "$N" = 1 ] && pass "instruction block present exactly once" || fail "instruction block count=$N"
else
  fail "instruction file missing: $INSTR"
fi

if [ "$MODE" = local ] && [ -n "$WS" ]; then
  [ -d "$WS" ] && pass "local workspace reachable" || fail "local workspace missing: $WS"
elif [ "$MODE" = remote ] && [ -n "$WS" ]; then
  if [ "$SKIP_REMOTE" = 1 ]; then
    echo "SKIP remote workspace check"
  else
    HOST="${WS%%:*}"; RPATH="${WS#*:}"
    if ssh -o BatchMode=yes -o ConnectTimeout=10 ${DINOMEM_SSH_OPTS:-} "$HOST" "test -d '$RPATH'" 2>/dev/null; then
      pass "remote workspace reachable"
    else
      fail "remote workspace unreachable: $WS"
    fi
  fi
fi

if [ -n "$MEM_SHA" ] && [ "$MEM_SHA" != "-" ] && [ -f "$TARGET/MEMORY.md" ]; then
  NOW="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TARGET/MEMORY.md")"
  [ "$NOW" = "$MEM_SHA" ] && pass "MEMORY.md unchanged since install" || echo "NOTE MEMORY.md changed since install (adapter never writes it; likely normal memory upkeep)"
fi
[ "$FAIL" = 0 ] && echo "VERIFY: OK" || echo "VERIFY: FAILED"
exit "$FAIL"
