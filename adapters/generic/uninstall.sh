#!/usr/bin/env bash
# dinomem generic adapter uninstaller. Removes wrapper skills, config, and
# the instruction block. Never touches workspace data or MEMORY.md.
set -euo pipefail
REPO="dinomem"
TARGET="$PWD"; SKILLS_DIR=""; INSTRUCTIONS="AGENTS.md"; DRY_RUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --target) TARGET="${2:-}"; shift 2 ;;
    --skills-dir) SKILLS_DIR="${2:-}"; shift 2 ;;
    --instructions) INSTRUCTIONS="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) echo "Usage: bash adapters/generic/uninstall.sh [--target DIR] [--skills-dir DIR] [--instructions FILE] [--dry-run]"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -d "$TARGET" ] && TARGET="$(cd "$TARGET" && pwd)"
[ -n "$SKILLS_DIR" ] || SKILLS_DIR="$TARGET/skills"
case "$SKILLS_DIR" in /*) : ;; *) SKILLS_DIR="$TARGET/$SKILLS_DIR" ;; esac
case "$INSTRUCTIONS" in /*) INSTR="$INSTRUCTIONS" ;; *) INSTR="$TARGET/$INSTRUCTIONS" ;; esac
for s in memory-pinning dinomem-memory ruminate-bootstrap process-hygiene "$REPO-generic"; do
  echo "remove $SKILLS_DIR/$s"
  [ "$DRY_RUN" = 1 ] || rm -rf "$SKILLS_DIR/$s"
done
echo "strip adapter block from $INSTR"
if [ "$DRY_RUN" != 1 ] && [ -f "$INSTR" ]; then
  python3 - "$INSTR" "<!-- BEGIN $REPO-generic-adapter -->" "<!-- END $REPO-generic-adapter -->" <<'PY'
import sys
path, begin, end = sys.argv[1:4]
text = open(path).read()
if begin in text and end in text:
    pre, rest = text.split(begin, 1)
    _, post = rest.split(end, 1)
    with open(path, "w") as f:
        f.write((pre.rstrip() + "\n" + post.lstrip("\n")) if pre.strip() else post.lstrip("\n"))
PY
fi
[ "$DRY_RUN" = 1 ] && echo "dry-run: nothing removed" || echo "uninstalled (workspace data and MEMORY.md untouched)"
