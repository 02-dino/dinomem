#!/usr/bin/env bash
# dinomem generic adapter installer (see docs/HARNESS.md).
# For any shell-capable agent harness that reads an instruction file
# (AGENTS.md / CLAUDE.md / ...) and a skills directory. Installs neutral
# wrapper skills + config + a marker-bounded instruction block pointing at
# an existing dinomem workspace (local path or SSH remote).
# It does NOT install Docker/TEI, patch any harness config, register
# crons/timers, or touch MEMORY.md. Idempotent: safe to re-run.
# Generic is explicit-only: --harness auto never selects it.
set -euo pipefail

REPO="dinomem"
ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$ADAPTER_DIR/../.." && pwd)"
VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo unknown)"
WORKSPACE=""; REMOTE=""; TARGET="$PWD"; SKILLS_DIR=""; INSTRUCTIONS="AGENTS.md"
DRY_RUN=0; FORCE=0

usage() {
  cat <<EOF
Usage: bash adapters/generic/install.sh (--workspace PATH | --remote user@host:PATH)
         [--target DIR] [--skills-dir DIR] [--instructions FILE]
         [--dry-run] [--force]

  --workspace PATH   Local dinomem workspace (the directory containing memory/)
  --remote TARGET    SSH remote workspace, form user@host:/absolute/path
  --target DIR       Harness home/project dir (default: current directory).
                     Default skills dir and relative --instructions resolve here.
  --skills-dir DIR   Where wrapper skills go (default: <target>/skills).
                     Point at your harness's skills dir, e.g. .claude/skills.
  --instructions FILE
                     Instruction file to receive the marker block
                     (default: AGENTS.md in --target; CLAUDE.md etc. work).
                     Relative paths resolve against --target. MEMORY.md is
                     refused: the generic adapter never writes MEMORY.md.
  --dry-run          Print the plan, write nothing
  --force            Allow changing an existing config to a different workspace
EOF
}
while [ $# -gt 0 ]; do
  case "$1" in
    --workspace) WORKSPACE="${2:-}"; shift 2 ;;
    --remote) REMOTE="${2:-}"; shift 2 ;;
    --target) TARGET="${2:-}"; shift 2 ;;
    --skills-dir) SKILLS_DIR="${2:-}"; shift 2 ;;
    --instructions) INSTRUCTIONS="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done
if [ -n "$WORKSPACE" ] && [ -n "$REMOTE" ]; then
  echo "pass only one of --workspace / --remote" >&2; exit 2
fi
if [ -z "$WORKSPACE" ] && [ -z "$REMOTE" ]; then
  echo "one of --workspace / --remote is required" >&2; usage >&2; exit 2
fi
case "$(basename "$INSTRUCTIONS")" in
  MEMORY.md) echo "refusing --instructions MEMORY.md: generic adapter never writes MEMORY.md (see docs/HARNESS.md)" >&2; exit 2 ;;
esac
MODE="local"; WS_TARGET="$WORKSPACE"
if [ -n "$REMOTE" ]; then
  MODE="remote"; WS_TARGET="$REMOTE"
  case "$REMOTE" in *@*:/*) : ;; *) echo "--remote must look like user@host:/absolute/path" >&2; exit 2 ;; esac
else
  [ -d "$WORKSPACE" ] || { echo "workspace not found: $WORKSPACE" >&2; exit 1; }
  WORKSPACE="$(cd "$WORKSPACE" && pwd)"; WS_TARGET="$WORKSPACE"
fi
mkdir -p "$TARGET" 2>/dev/null || true
TARGET="$(cd "$TARGET" && pwd)"
[ -n "$SKILLS_DIR" ] || SKILLS_DIR="$TARGET/skills"
case "$SKILLS_DIR" in /*) : ;; *) SKILLS_DIR="$TARGET/$SKILLS_DIR" ;; esac
case "$INSTRUCTIONS" in /*) INSTR="$INSTRUCTIONS" ;; *) INSTR="$TARGET/$INSTRUCTIONS" ;; esac

CONFIG_DIR="$SKILLS_DIR/$REPO-generic"
CONFIG="$CONFIG_DIR/config.json"
BEGIN="<!-- BEGIN $REPO-generic-adapter -->"
END="<!-- END $REPO-generic-adapter -->"
SKILL_NAMES="memory-pinning dinomem-memory ruminate-bootstrap process-hygiene"

echo "$REPO generic adapter v$VERSION (any shell-capable harness)"
echo "  mode:         $MODE"
echo "  workspace:    $WS_TARGET"
echo "  target:       $TARGET"
echo "  skills-dir:   $SKILLS_DIR"
for s in $SKILL_NAMES; do echo "  skill:        $SKILLS_DIR/$s/SKILL.md"; done
echo "  config:       $CONFIG"
echo "  instructions: $INSTR (marker-bounded block, backup first)"
echo "  schedules:    $CONFIG_DIR/schedules.md (doc only; no cron jobs created)"
if [ "$DRY_RUN" = 1 ]; then echo "dry-run: nothing written"; exit 0; fi

if [ -f "$CONFIG" ] && [ "$FORCE" != 1 ]; then
  EXISTING="$(python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(c.get("mode",""), c.get("workspace",""))' "$CONFIG" 2>/dev/null || echo '? ?')"
  if [ "$EXISTING" != "$MODE $WS_TARGET" ]; then
    echo "existing config points at '$EXISTING'; re-run with --force to change it" >&2; exit 1
  fi
fi

mkdir -p "$SKILLS_DIR" "$CONFIG_DIR" "$(dirname "$INSTR")"
for s in $SKILL_NAMES; do
  mkdir -p "$SKILLS_DIR/$s"
  cp "$ADAPTER_DIR/skills/$s/SKILL.md" "$SKILLS_DIR/$s/SKILL.md"
done
cp "$ADAPTER_DIR/schedules.md" "$CONFIG_DIR/schedules.md"

MEMORY_SHA=""
if [ -f "$TARGET/MEMORY.md" ]; then
  MEMORY_SHA="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TARGET/MEMORY.md")"
fi
REPO="$REPO" VERSION="$VERSION" MODE="$MODE" WS_TARGET="$WS_TARGET" \
TARGET="$TARGET" SKILLS_DIR="$SKILLS_DIR" INSTR="$INSTR" MEMORY_SHA="$MEMORY_SHA" \
python3 - "$CONFIG" <<'PY'
import json, os, sys
_prev = {}
try:
    _prev = json.load(open(sys.argv[1]))
except Exception:
    pass
cfg = {
    "repo": os.environ["REPO"],
    "version": os.environ["VERSION"],
    "harness": "generic",
    "mode": os.environ["MODE"],
    "workspace": os.environ["WS_TARGET"],
    "target": os.environ["TARGET"],
    "skills_dir": os.environ["SKILLS_DIR"],
    "instructions": os.environ["INSTR"],
    "memory_md_sha256_at_install": os.environ["MEMORY_SHA"] or None,
    "auto_apply": _prev.get("auto_apply", True),
}
with open(sys.argv[1], "w") as f:
    json.dump(cfg, f, indent=2); f.write("\n")
PY

# Instruction block: replace existing block in place, never duplicate.
CONFIG="$CONFIG" python3 - "$INSTR" "$BEGIN" "$END" "$ADAPTER_DIR/agents-block.md" "$CONFIG_DIR/agents-block.pending.md" <<'PY'
import os, shutil, sys, time
instr, begin, end, template, pending = sys.argv[1:6]
body = open(template).read().rstrip().replace("__DINOMEM_CONFIG__", os.environ["CONFIG"])
block = begin + "\n" + body + "\n" + end + "\n"
old = open(instr).read() if os.path.exists(instr) else ""
if begin in old and end in old:
    pre, rest = old.split(begin, 1)
    _, post = rest.split(end, 1)
    new = pre + block + post.lstrip("\n")
else:
    new = old + ("\n" if old and not old.endswith("\n") else "") + ("\n" if old else "") + block
if new != old:
    if old:
        shutil.copyfile(instr, instr + ".bak." + time.strftime("%Y%m%dT%H%M%S"))
    try:
        with open(instr, "w") as f:
            f.write(new)
    except OSError as e:
        with open(pending, "w") as f:
            f.write(block)
        print(f"WARNING: could not write {instr} ({e}); append {pending} to it, then re-run verify")
        raise SystemExit(0)
    print("instruction block written (backup saved)" if old else "instruction file created with adapter block")
else:
    print("instruction block already current")
PY
echo "installed. Verify: bash adapters/generic/verify.sh --target \"$TARGET\" --skills-dir \"$SKILLS_DIR\" --instructions \"$INSTR\""
