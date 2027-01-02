#!/usr/bin/env bash
# Shared engine for dinomem harness adapters. Each adapter/<harness>/
# {install,verify,uninstall}.sh is a thin wrapper that sets HARNESS_* /
# DEFAULT_* variables and calls one function here, so every harness gets
# identical flags, idempotency, backup, and fail-closed behavior:
#   install:   (--workspace PATH | --remote user@host:PATH)
#              [--target DIR] [--skills-dir DIR] [--instructions FILE]
#              [--dry-run] [--force]
#   verify:    [--target DIR] [--skills-dir DIR] [--instructions FILE]
#              [--skip-remote-check]            (read-only)
#   uninstall: [--target DIR] [--skills-dir DIR] [--instructions FILE]
#              [--dry-run]
# Adapters operate an EXISTING dinomem workspace. They never install
# Docker/TEI, patch harness config, create crons/timers, copy secrets, or
# write MEMORY.md. Schedules stay on the workspace host (schedules.md).

# Wrapper-set variables (defaults):
#   HARNESS_ID          e.g. claude-code
#   HARNESS_LABEL       e.g. "Claude Code"
#   ADAPTER_DIR         adapters/<harness> absolute path
#   DEFAULT_TARGET      default --target (absolute or $PWD-based)
#   DEFAULT_SKILLS_REL  skills dir relative to target (or absolute)
#   DEFAULT_INSTRUCTIONS instruction file relative to target (or absolute)
#   DEDICATED_INSTRUCTIONS 1 = instruction file is adapter-owned (Cursor .mdc)
#   EXTRA_FILES         space list of src-rel-to-adapter:dst-rel-to-skills-dir
#   VERIFY_KIND         "" | cursor-rule | python-package | hermes
#   SHADOW_FILE_REL     optional file in target that shadows instructions

_dinomem_adapter_setup() {
  REPO="dinomem"
  REPO_DIR="$(cd "$ADAPTER_DIR/../.." && pwd)"
  VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo unknown)"
  CONFIG_NAME="$REPO-$HARNESS_ID"
  BEGIN="<!-- BEGIN $REPO-$HARNESS_ID-adapter -->"
  END="<!-- END $REPO-$HARNESS_ID-adapter -->"
  SKILL_NAMES="memory-pinning dinomem-memory ruminate-bootstrap process-hygiene"
  DEDICATED_INSTRUCTIONS="${DEDICATED_INSTRUCTIONS:-0}"
  EXTRA_FILES="${EXTRA_FILES:-}"
  VERIFY_KIND="${VERIFY_KIND:-}"
  SHADOW_FILE_REL="${SHADOW_FILE_REL:-}"
}

_dinomem_resolve_paths() {
  # TARGET / SKILLS_DIR / INSTRUCTIONS already parsed (may be defaults).
  mkdir -p "$TARGET" 2>/dev/null || true
  [ -d "$TARGET" ] && TARGET="$(cd "$TARGET" && pwd)"
  [ -n "$SKILLS_DIR" ] || SKILLS_DIR="$DEFAULT_SKILLS_REL"
  case "$SKILLS_DIR" in /*) : ;; *) SKILLS_DIR="$TARGET/$SKILLS_DIR" ;; esac
  case "$INSTRUCTIONS" in /*) INSTR="$INSTRUCTIONS" ;; *) INSTR="$TARGET/$INSTRUCTIONS" ;; esac
  CONFIG_DIR="$SKILLS_DIR/$CONFIG_NAME"
  CONFIG="$CONFIG_DIR/config.json"
}

_dinomem_parse_locating() {
  # Parses --target/--skills-dir/--instructions; echoes leftover args count
  # via globals. Callers handle their own extra flags before calling with
  # the full arg list filtered? Simpler: this parses ALL args and sets
  # WORKSPACE/REMOTE/DRY_RUN/FORCE/SKIP_REMOTE too; unknown -> exit 2.
  WORKSPACE=""; REMOTE=""; TARGET="$DEFAULT_TARGET"; SKILLS_DIR=""
  INSTRUCTIONS="$DEFAULT_INSTRUCTIONS"; DRY_RUN=0; FORCE=0; SKIP_REMOTE=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --workspace) WORKSPACE="${2:-}"; shift 2 ;;
      --remote) REMOTE="${2:-}"; shift 2 ;;
      --target) TARGET="${2:-}"; shift 2 ;;
      --skills-dir) SKILLS_DIR="${2:-}"; shift 2 ;;
      --instructions) INSTRUCTIONS="${2:-}"; shift 2 ;;
      --dry-run) DRY_RUN=1; shift ;;
      --force) FORCE=1; shift ;;
      --skip-remote-check) SKIP_REMOTE=1; shift ;;
      -h|--help) _dinomem_usage; exit 0 ;;
      *) echo "unknown argument: $1" >&2; _dinomem_usage >&2; exit 2 ;;
    esac
  done
}

_dinomem_usage() {
  cat <<EOF
Usage: bash adapters/$HARNESS_ID/install.sh (--workspace PATH | --remote user@host:PATH)
         [--target DIR] [--skills-dir DIR] [--instructions FILE]
         [--dry-run] [--force]
       bash adapters/$HARNESS_ID/verify.sh [--target DIR] [--skills-dir DIR]
         [--instructions FILE] [--skip-remote-check]
       bash adapters/$HARNESS_ID/uninstall.sh [--target DIR] [--skills-dir DIR]
         [--instructions FILE] [--dry-run]

  --workspace PATH   Local dinomem workspace (directory containing memory/)
  --remote TARGET    SSH remote workspace, form user@host:/absolute/path
  --target DIR       Harness home/project dir (default: $DEFAULT_TARGET)
  --skills-dir DIR   Wrapper skills dir (default: $DEFAULT_SKILLS_REL under target)
  --instructions FILE
                     Instruction file receiving the marker block
                     (default: $DEFAULT_INSTRUCTIONS under target).
                     MEMORY.md is refused: adapters never write MEMORY.md.
  --dry-run          Print the plan, write/remove nothing
  --force            Allow changing an existing config to a different workspace
EOF
}

dinomem_adapter_install() {
  _dinomem_adapter_setup
  _dinomem_parse_locating "$@"
  if [ -n "$WORKSPACE" ] && [ -n "$REMOTE" ]; then
    echo "pass only one of --workspace / --remote" >&2; exit 2
  fi
  if [ -z "$WORKSPACE" ] && [ -z "$REMOTE" ]; then
    echo "one of --workspace / --remote is required" >&2; _dinomem_usage >&2; exit 2
  fi
  case "${INSTRUCTIONS##*/}" in
    MEMORY.md) echo "refusing --instructions MEMORY.md: dinomem adapters never write MEMORY.md (see docs/HARNESS.md)" >&2; exit 2 ;;
  esac
  MODE="local"; WS_TARGET="$WORKSPACE"
  if [ -n "$REMOTE" ]; then
    MODE="remote"; WS_TARGET="$REMOTE"
    case "$REMOTE" in *@*:/*) : ;; *) echo "--remote must look like user@host:/absolute/path" >&2; exit 2 ;; esac
  else
    [ -d "$WORKSPACE" ] || { echo "workspace not found: $WORKSPACE" >&2; exit 1; }
    WORKSPACE="$(cd "$WORKSPACE" && pwd)"; WS_TARGET="$WORKSPACE"
  fi
  _dinomem_resolve_paths

  echo "$REPO $HARNESS_LABEL adapter v$VERSION (see docs/HARNESS.md)"
  echo "  mode:         $MODE"
  echo "  workspace:    $WS_TARGET"
  echo "  target:       $TARGET"
  echo "  skills-dir:   $SKILLS_DIR"
  for s in $SKILL_NAMES; do echo "  skill:        $SKILLS_DIR/$s/SKILL.md"; done
  for pair in $EXTRA_FILES; do echo "  file:         $SKILLS_DIR/${pair#*:}"; done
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
  # Dedicated instruction file (e.g. Cursor .mdc): refuse to clobber a
  # pre-existing file that has no dinomem block unless --force (backup first).
  if [ "$DEDICATED_INSTRUCTIONS" = 1 ] && [ -s "$INSTR" ] && ! grep -q -F "$BEGIN" "$INSTR" && [ "$FORCE" != 1 ]; then
    echo "$INSTR exists without a dinomem block; move it aside or re-run with --force (a timestamped backup is saved first)" >&2; exit 1
  fi

  mkdir -p "$SKILLS_DIR" "$CONFIG_DIR" "$(dirname "$INSTR")"
  for s in $SKILL_NAMES; do
    mkdir -p "$SKILLS_DIR/$s"
    cp "$ADAPTER_DIR/skills/$s/SKILL.md" "$SKILLS_DIR/$s/SKILL.md"
  done
  for pair in $EXTRA_FILES; do
    mkdir -p "$SKILLS_DIR/$(dirname "${pair#*:}")"
    cp "$ADAPTER_DIR/${pair%%:*}" "$SKILLS_DIR/${pair#*:}"
  done
  cp "$ADAPTER_DIR/schedules.md" "$CONFIG_DIR/schedules.md"

  MEMORY_SHA=""
  if [ -f "$TARGET/MEMORY.md" ]; then
    MEMORY_SHA="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TARGET/MEMORY.md")"
  fi
  REPO="$REPO" VERSION="$VERSION" MODE="$MODE" WS_TARGET="$WS_TARGET" \
  TARGET="$TARGET" SKILLS_DIR="$SKILLS_DIR" INSTR="$INSTR" MEMORY_SHA="$MEMORY_SHA" \
  HARNESS_ID="$HARNESS_ID" python3 - "$CONFIG" <<'PY'
import json, os, shutil, sys, time
_prev = {}
try:
    _prev = json.load(open(sys.argv[1]))
except Exception:
    pass
cfg = {
    "repo": os.environ["REPO"],
    "version": os.environ["VERSION"],
    "harness": os.environ["HARNESS_ID"],
    "mode": os.environ["MODE"],
    "workspace": os.environ["WS_TARGET"],
    "target": os.environ["TARGET"],
    "skills_dir": os.environ["SKILLS_DIR"],
    "instructions": os.environ["INSTR"],
    "memory_md_sha256_at_install": os.environ["MEMORY_SHA"] or None,
    "auto_apply": _prev.get("auto_apply", True),
}
text = json.dumps(cfg, indent=2) + "\n"
path = sys.argv[1]
old = open(path).read() if os.path.exists(path) else None
if old is not None and old != text:
    shutil.copyfile(path, path + ".bak." + time.strftime("%Y%m%dT%H%M%S"))
    print("config backed up before update")
with open(path, "w") as f:
    f.write(text)
PY

  # Instruction block: replace existing block in place, never duplicate.
  # A template starting with YAML frontmatter (Cursor .mdc) keeps the
  # frontmatter at the very top of a newly created dedicated file, with
  # the marker block after it.
  CONFIG="$CONFIG" DEDICATED="$DEDICATED_INSTRUCTIONS" FORCE="$FORCE" \
  python3 - "$INSTR" "$BEGIN" "$END" "$ADAPTER_DIR/agents-block.md" "$CONFIG_DIR/agents-block.pending.md" <<'PY'
import os, shutil, sys, time
instr, begin, end, template, pending = sys.argv[1:6]
body = open(template).read().rstrip().replace("__DINOMEM_CONFIG__", os.environ["CONFIG"])
prefix = ""
if body.startswith("---\n"):
    head, sep, rest = body[4:].partition("\n---\n")
    if sep:
        prefix = "---\n" + head + "\n---\n\n"
        body = rest.lstrip("\n")
block = begin + "\n" + body + "\n" + end + "\n"
old = open(instr).read() if os.path.exists(instr) else ""
if begin in old and end in old:
    pre, rest = old.split(begin, 1)
    _, post = rest.split(end, 1)
    new = pre + block + post.lstrip("\n")
elif os.environ.get("DEDICATED") == "1":
    new = prefix + block
else:
    new = old + ("\n" if old and not old.endswith("\n") else "") + ("\n" if old else "") + prefix + block
if new != old:
    if old:
        shutil.copyfile(instr, instr + ".bak." + time.strftime("%Y%m%dT%H%M%S"))
    try:
        with open(instr, "w") as f:
            f.write(new)
    except OSError as e:
        with open(pending, "w") as f:
            f.write(prefix + block)
        print(f"WARNING: could not write {instr} ({e}); append {pending} to it, then re-run verify")
        raise SystemExit(0)
    print("instruction block written (backup saved)" if old else "instruction file created with adapter block")
else:
    print("instruction block already current")
PY
  echo "installed. Verify: bash adapters/$HARNESS_ID/verify.sh --target \"$TARGET\" --skills-dir \"$SKILLS_DIR\" --instructions \"$INSTR\""
}

dinomem_adapter_verify() {
  _dinomem_adapter_setup
  _dinomem_parse_locating "$@"
  _dinomem_resolve_paths
  FAIL=0
  pass() { echo "PASS $1"; }
  fail() { echo "FAIL $1"; FAIL=1; }

  for s in $SKILL_NAMES; do
    [ -f "$SKILLS_DIR/$s/SKILL.md" ] && pass "skill $s installed" || fail "skill $s missing"
  done
  for pair in $EXTRA_FILES; do
    [ -f "$SKILLS_DIR/${pair#*:}" ] && pass "file ${pair#*:} installed" || fail "file ${pair#*:} missing"
  done
  [ -f "$CONFIG_DIR/schedules.md" ] && pass "schedules doc present" || fail "schedules doc missing"

  MODE=""; WS=""; MEM_SHA=""; CFG_HARNESS=""
  if [ -f "$CONFIG" ]; then
    if read -r MODE WS MEM_SHA CFG_HARNESS <<EOF
$(python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(c.get("mode",""), c.get("workspace",""), c.get("memory_md_sha256_at_install") or "-", c.get("harness",""))' "$CONFIG" 2>/dev/null)
EOF
    then pass "config valid ($MODE $WS)"; else fail "config unreadable"; fi
    [ "$CFG_HARNESS" = "$HARNESS_ID" ] && pass "config harness=$HARNESS_ID" || fail "config harness=$CFG_HARNESS (want $HARNESS_ID)"
  else
    fail "config missing: $CONFIG"
  fi

  if [ -f "$INSTR" ]; then
    N="$(grep -c -F "$BEGIN" "$INSTR" || true)"
    [ "$N" = 1 ] && pass "instruction block present exactly once" || fail "instruction block count=$N"
  else
    fail "instruction file missing: $INSTR"
  fi
  if [ -n "$SHADOW_FILE_REL" ] && [ -f "$TARGET/$SHADOW_FILE_REL" ]; then
    echo "NOTE $SHADOW_FILE_REL exists in target and may shadow the instruction file; merge the dinomem block into it or remove it (see adapter README)"
  fi
  if [ "$VERIFY_KIND" = cursor-rule ] && [ -f "$INSTR" ]; then
    if head -n 6 "$INSTR" | grep -q "^alwaysApply: true"; then
      pass "cursor rule frontmatter alwaysApply: true"
    else
      fail "cursor rule frontmatter missing alwaysApply: true at top of $INSTR"
    fi
  fi
  if [ "$VERIFY_KIND" = python-package ]; then
    if PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$TARGET${PYTHONPATH:+:$PYTHONPATH}" python3 -c '
import dinomem_openai_agents as d
assert d.DINOMEM_INSTRUCTIONS
tools = d.make_tools(owner=True)
assert tools, "no tools"
print("tools:", ",".join(sorted(getattr(t, "name", getattr(t, "__name__", "?")) for t in tools)))
' 2>/dev/null; then
      pass "python package imports and builds tools (SDK optional)"
    else
      fail "python package import/tool build failed (run with PYTHONPATH=$TARGET python3 -c \"import dinomem_openai_agents\")"
    fi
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
}

dinomem_adapter_uninstall() {
  _dinomem_adapter_setup
  _dinomem_parse_locating "$@"
  _dinomem_resolve_paths
  for s in $SKILL_NAMES "$CONFIG_NAME"; do
    echo "remove $SKILLS_DIR/$s"
    [ "$DRY_RUN" = 1 ] || rm -rf "$SKILLS_DIR/$s"
  done
  for pair in $EXTRA_FILES; do
    echo "remove $SKILLS_DIR/${pair#*:}"
    [ "$DRY_RUN" = 1 ] || rm -f "$SKILLS_DIR/${pair#*:}"
  done
  echo "strip adapter block from $INSTR"
  if [ "$DRY_RUN" != 1 ] && [ -f "$INSTR" ]; then
    DEDICATED="$DEDICATED_INSTRUCTIONS" python3 - "$INSTR" "$BEGIN" "$END" <<'PY'
import os, re, sys
path, begin, end = sys.argv[1:4]
text = open(path).read()
if begin in text and end in text:
    pre, rest = text.split(begin, 1)
    _, post = rest.split(end, 1)
    remainder = (pre.rstrip() + "\n" + post.lstrip("\n")) if pre.strip() else post.lstrip("\n")
    # Dedicated adapter-owned file: if only YAML frontmatter remains,
    # the file was created by the installer -- remove it entirely.
    if os.environ.get("DEDICATED") == "1" and re.fullmatch(r"(---\n.*?\n---\n)?\s*", remainder, re.S):
        os.remove(path)
        print("removed dedicated instruction file (only adapter content remained)")
    else:
        with open(path, "w") as f:
            f.write(remainder)
PY
  fi
  # Prune now-empty package/skills dirs created by install (best effort).
  if [ "$DRY_RUN" != 1 ]; then
    [ "$VERIFY_KIND" = python-package ] && rm -rf "$SKILLS_DIR/__pycache__"
    rmdir "$SKILLS_DIR" 2>/dev/null || true
  fi
  [ "$DRY_RUN" = 1 ] && echo "dry-run: nothing removed" || echo "uninstalled (workspace data and MEMORY.md untouched)"
}
