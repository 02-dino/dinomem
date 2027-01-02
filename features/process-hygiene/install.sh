#!/usr/bin/env bash
# dinomem process-hygiene — installer.
# Registers an hourly cron running leftover-proc-reaper.sh, which reports
# (and, only with --kill, stops) processes an agent started via exec and
# forgot: dev servers, http.server, headless browsers, quick tunnels.
#
# SAFETY: the cron installed by default is DRY-RUN — it only logs
# WOULD-KILL / REPORT-ONLY lines. Killing is opt-in: pass --kill here to
# bake it into the cron line, after reviewing the dry-run log. Unknown
# escaped processes are report-only in every mode; a process still owned
# by its gateway, or in any other unit, is never touched. See README.md.
#
# Usage:
#   bash install.sh [--kill] [--min-age-min N] [--browser-idle-min N]
#                   [--no-browser] [--force] [--dry-run] [--uninstall]
#
# Options:
#   --kill              cron actually stops leftovers (default: dry-run log)
#   --min-age-min N     leftover age floor, minutes (default 120)
#   --browser-idle-min N  idle managed-browser bar, minutes (default 30)
#   --no-browser        skip the managed-browser lane
#   --force             overwrite an existing reaper script
#   --dry-run           preview only, write nothing
#   --uninstall         remove the cron line (leaves the script on disk)
#
# Idempotent: re-running updates the single tagged cron line in place; it
# never appends a second copy, and never touches untagged user jobs.
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPENCLAW_DIR="${OPENCLAW_HOME:-$HOME/.openclaw}"
MIN_AGE_MIN=120
BROWSER_IDLE_MIN=30
KILL=0
NO_BROWSER=0
FORCE=0
DRY_RUN=0
UNINSTALL=0

while [ $# -gt 0 ]; do
  case "$1" in
    --openclaw-dir) OPENCLAW_DIR="$2"; shift 2 ;;
    --kill)         KILL=1; shift ;;
    --min-age-min)  MIN_AGE_MIN="$2"; shift 2 ;;
    --browser-idle-min) BROWSER_IDLE_MIN="$2"; shift 2 ;;
    --no-browser)   NO_BROWSER=1; shift ;;
    --force)        FORCE=1; shift ;;
    --dry-run)      DRY_RUN=1; shift ;;
    --uninstall)    UNINSTALL=1; shift ;;
    -h|--help)      grep -E '^#( |$)' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

ok()   { printf '  \033[32m[ok]\033[0m   %s\n' "$*"; }
warn() { printf '  \033[33m[warn]\033[0m %s\n' "$*"; }
plan() { printf '  \033[36m[plan]\033[0m %s\n' "$*"; }

TAG="# dinomem-managed:process-hygiene"
DEST_DIR="$OPENCLAW_DIR/scripts"
DEST="$DEST_DIR/leftover-proc-reaper.sh"
LOG="$OPENCLAW_DIR/logs/leftover-proc-reaper.log"
SRC="$SELF_DIR/leftover-proc-reaper.sh"

if ! command -v crontab >/dev/null 2>&1; then
  warn "crontab not found — reaper not registered (script still usable manually)"
  exit 0
fi

# Rewrite the crontab through a temp file and verify the line delta before
# installing. NEVER pipe a producer straight into `crontab -`: under pipefail
# a failing producer emits nothing and `crontab -` happily installs an EMPTY
# crontab (same trap documented in scripts/install.sh).
write_crontab() {   # $1 = new content file, $2 = expected delta (+1/0/-1)
  local new=$1 delta=$2 before after
  before=$(crontab -l 2>/dev/null | wc -l || echo 0)
  after=$(wc -l < "$new")
  if [ "$after" -ne $((before + delta)) ]; then
    warn "cron write refused: line count $before -> $after (expected delta $delta)"
    return 1
  fi
  crontab "$new"
}

if [ "$UNINSTALL" = 1 ]; then
  if crontab -l 2>/dev/null | grep -qF "$TAG"; then
    tmp=$(mktemp)
    crontab -l 2>/dev/null | grep -vF "$TAG" > "$tmp" || true
    if [ "$DRY_RUN" = 1 ]; then
      plan "remove cron line tagged '$TAG'"
    else
      write_crontab "$tmp" -1 && ok "cron line removed" || warn "cron removal skipped"
    fi
    rm -f "$tmp"
  else
    ok "no cron line to remove"
  fi
  echo "  (script left at $DEST — delete manually if you want it gone)"
  exit 0
fi

# ── 1) place the reaper script ──────────────────────────────────────────────
if [ ! -f "$SRC" ]; then
  warn "leftover-proc-reaper.sh missing next to this installer — aborting"
  exit 1
fi

if [ "$DRY_RUN" = 1 ]; then
  plan "install $SRC -> $DEST"
elif [ -f "$DEST" ] && [ "$FORCE" != 1 ]; then
  ok "reaper script already present (use --force to overwrite): $DEST"
else
  mkdir -p "$DEST_DIR" "$(dirname "$LOG")"
  install -m 0755 "$SRC" "$DEST"
  ok "reaper script installed: $DEST"
fi

# ── 2) register cron (replace-in-place on the tag) ─────────────────────────
# Opt-out marker: a box that already runs an equivalent leftover reaper
# comments our line out and renames the tag to DISABLED_TAG. Re-adding it
# would make two sweepers race on the same pids, so a re-install must
# respect that choice instead of "repairing" it.
DISABLED_TAG="dinomem-managed-disabled:process-hygiene"
if crontab -l 2>/dev/null | grep -qF "$DISABLED_TAG"; then
  ok "cron registration skipped: operator disabled this reaper ($DISABLED_TAG present)"
  exit 0
fi
ARGS="--min-age-min $MIN_AGE_MIN --browser-idle-min $BROWSER_IDLE_MIN"
[ "$NO_BROWSER" = 1 ] && ARGS="$ARGS --no-browser"
[ "$KILL" = 1 ] && ARGS="$ARGS --kill"
MODE="dry-run (report only)"
[ "$KILL" = 1 ] && MODE="--kill (stops leftovers)"
LINE="17 * * * * /bin/bash $DEST $ARGS >> $LOG 2>&1 $TAG"

if crontab -l 2>/dev/null | grep -qF "$TAG"; then
  if [ "$DRY_RUN" = 1 ]; then
    plan "update existing cron line (hourly, $MODE, min age ${MIN_AGE_MIN}m)"
  else
    tmp=$(mktemp)
    crontab -l 2>/dev/null | awk -v tag="$TAG" -v new="$LINE" \
      'index($0, tag) > 0 { print new; next } { print }' > "$tmp"
    write_crontab "$tmp" 0 && ok "cron line updated (hourly, $MODE)" \
      || warn "cron update skipped"
    rm -f "$tmp"
  fi
else
  if [ "$DRY_RUN" = 1 ]; then
    plan "register cron: $LINE"
  else
    tmp=$(mktemp)
    crontab -l 2>/dev/null > "$tmp" || true
    echo "$LINE" >> "$tmp"
    write_crontab "$tmp" 1 && ok "cron registered (hourly, $MODE, leftovers older than ${MIN_AGE_MIN}m)" \
      || warn "cron registration skipped"
    rm -f "$tmp"
  fi
fi

echo
echo "  process-hygiene active ($MODE). Check:  tail -f $LOG"
echo "  Preview once, kill nothing:             bash $DEST"
echo "  Enable killing after log review:        bash $SELF_DIR/install.sh --kill --force"
echo "  Remove:                                 bash $SELF_DIR/install.sh --uninstall"
