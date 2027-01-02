#!/usr/bin/env bash
# dinomem process-hygiene — leftover-proc-reaper: stop processes an agent
# started via exec and forgot (dev server, http.server, headless browser,
# quick tunnel). Deterministic, zero-LLM: "remember to clean up" does not
# survive a new session, so a scheduled sweep does the remembering.
#
# DETECTION (why not worker-leak-guard's ppid==1 test): a process
# backgrounded from agent exec (nohup/setsid/&) is reparented to the user
# systemd, NOT init, and stays in the gateway unit's cgroup. So "escaped"
# here means: in a matching unit's cgroup AND no longer a descendant of that
# unit's MainPID (the gateway is not waiting on it any more). A process still
# under the gateway — a live exec session, the managed browser — is never
# touched. Processes in other units (your services, cron jobs) are out of
# scope by construction: wrong cgroup.
#
# POLICY: escaped + matches LEFTOVER_PATTERNS + older than MIN_AGE_MIN ->
# TERM, then KILL after TERM_GRACE_SEC. Escaped but unknown pattern ->
# REPORT only, never killed. Default is DRY-RUN (report only); killing
# requires the explicit --kill flag. Every decision is one log line.
#
# BROWSER LANE (OpenClaw): the gateway-managed Chromium IS a gateway
# descendant, so the lane above never touches it; OpenClaw's built-in
# browser.tabCleanup only closes TABS (defaults: idle 120m, 8/session) and
# leaves Chromium running with zero tabs. This lane stops a managed browser
# whose CDP target list has had no real page (only newtab/about:blank) for
# BROWSER_IDLE_MIN, via `openclaw browser stop` scoped to that gateway (so
# the gateway's own state stays consistent; the tool relaunches on next
# use). Idle-since is stamped in STATE_DIR; a real page appearing clears it.
# Disable with --no-browser. Also follows the --kill/dry-run switch.
#
# Usage: leftover-proc-reaper.sh [--kill] [--min-age-min N]
#          [--browser-idle-min N] [--no-browser] [--unit-regex ERE]
#          [--patterns ERE] [--state-dir DIR]
#
# Env: MIN_AGE_MIN (120), BROWSER_IDLE_MIN (30), REPORT_MIN_AGE_MIN
#      (=MIN_AGE_MIN), LEFTOVER_PATTERNS, UNIT_REGEX
#      (^openclaw-gateway.*\.service$), STATE_DIR
#      (/var/tmp/leftover-proc-reaper), TERM_GRACE_SEC (10),
#      PROC_ROOT (/proc; test seam — point at a fake proc tree).
set -uo pipefail
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

KILL=false
BROWSER=true
MIN_AGE_MIN="${MIN_AGE_MIN:-120}"
BROWSER_IDLE_MIN="${BROWSER_IDLE_MIN:-30}"
STATE_DIR="${STATE_DIR:-/var/tmp/leftover-proc-reaper}"
PROC_ROOT="${PROC_ROOT:-/proc}"
TERM_GRACE_SEC="${TERM_GRACE_SEC:-10}"
UNIT_REGEX="${UNIT_REGEX:-^openclaw-gateway.*\.service$}"
# Unknown escaped procs younger than this are not even reported (noise floor).
REPORT_MIN_AGE_MIN="${REPORT_MIN_AGE_MIN:-$MIN_AGE_MIN}"
# Extended regex over the full argv. Keep each entry an unambiguous dev/test
# leftover; anything wider belongs in the report lane, not the kill lane.
LEFTOVER_PATTERNS="${LEFTOVER_PATTERNS:-chrom(e|ium)[^ ]* .*--headless|playwright|ms-playwright|next dev|next-server|vite( |$)|webpack(-dev-server| serve)|http\.server|SimpleHTTPServer|tsx watch|nodemon|uvicorn .*--reload|streamlit run|jupyter|cloudflared tunnel --url|ngrok|sleep [0-9]{3,}}"

while [ $# -gt 0 ]; do
  case "$1" in
    --kill) KILL=true ;;
    --dry-run) KILL=false ;;
    --no-browser) BROWSER=false ;;
    --min-age-min) shift; MIN_AGE_MIN="${1:-120}" ;;
    --min-age-min=*) MIN_AGE_MIN="${1#*=}" ;;
    --browser-idle-min) shift; BROWSER_IDLE_MIN="${1:-30}" ;;
    --browser-idle-min=*) BROWSER_IDLE_MIN="${1#*=}" ;;
    --unit-regex) shift; UNIT_REGEX="${1:-$UNIT_REGEX}" ;;
    --unit-regex=*) UNIT_REGEX="${1#*=}" ;;
    --patterns) shift; LEFTOVER_PATTERNS="${1:-$LEFTOVER_PATTERNS}" ;;
    --patterns=*) LEFTOVER_PATTERNS="${1#*=}" ;;
    --state-dir) shift; STATE_DIR="${1:-$STATE_DIR}" ;;
    --state-dir=*) STATE_DIR="${1#*=}" ;;
    -h|--help) grep -E '^#( |$)' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done

case "$MIN_AGE_MIN$BROWSER_IDLE_MIN$REPORT_MIN_AGE_MIN$TERM_GRACE_SEC" in
  *[!0-9]*) echo "age/grace values must be non-negative integers" >&2; exit 2 ;;
esac

ts() { date '+%F %T'; }
log() { echo "$(ts) [leftover-proc-reaper] $*"; }

mkdir -p "$STATE_DIR" 2>/dev/null || true
# Single-instance: overlapping sweeps must never race on the same pid.
if command -v flock >/dev/null 2>&1 && [ -d "$STATE_DIR" ]; then
  exec 9>"$STATE_DIR/reaper.lock" 2>/dev/null || true
  if ! flock -n 9 2>/dev/null; then
    log "another sweep holds the lock; exiting"
    exit 0
  fi
fi

# unit -> MainPID for every running unit matching UNIT_REGEX
declare -A MAIN=()
while read -r unit; do
  [ -z "$unit" ] && continue
  m=$(systemctl --user show -p MainPID --value "$unit" 2>/dev/null)
  [ -n "$m" ] && [ "$m" != "0" ] && MAIN[$unit]=$m
done < <(systemctl --user list-units --type=service --state=running --no-legend --plain 2>/dev/null \
           | awk '{print $1}' | grep -E -- "$UNIT_REGEX" || true)

if [ ${#MAIN[@]} -eq 0 ]; then log "no running units match $UNIT_REGEX; nothing to do"; exit 0; fi

# true if $1 has $2 somewhere up its parent chain
descends_from() {
  local p=$1 root=$2 n=0
  while [ -n "$p" ] && [ "$p" != "0" ] && [ "$p" != "1" ] && [ $n -lt 64 ]; do
    [ "$p" = "$root" ] && return 0
    p=$(awk '/^PPid:/{print $2}' "$PROC_ROOT/$p/status" 2>/dev/null)
    n=$((n+1))
  done
  return 1
}

killed=0; would=0; reported=0; self=$$
for cg in "$PROC_ROOT"/[0-9]*/cgroup; do
  [ -e "$cg" ] || continue
  pid=${cg#"$PROC_ROOT"/}; pid=${pid%/cgroup}
  [ "$pid" = "$self" ] && continue
  # unit = last cgroup path component ending in .service
  unit=$(sed -n 's#.*/\([^/]*\.service\)$#\1#p' "$cg" 2>/dev/null | head -n 1)
  [ -z "$unit" ] && continue
  main=${MAIN[$unit]:-}
  [ -z "$main" ] && continue
  [ "$pid" = "$main" ] && continue
  descends_from "$pid" "$main" && continue          # gateway still owns it
  age=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d ' ')
  [ -z "$age" ] && continue
  args=$(tr '\0' ' ' < "$PROC_ROOT/$pid/cmdline" 2>/dev/null | cut -c1-200)
  [ -z "$args" ] && continue                         # kernel thread / zombie
  rss=$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ')
  agent=${unit#openclaw-gateway}; agent=${agent#-}; agent=${agent%.service}; agent=${agent:-main}
  desc="pid=$pid agent=$agent age=$((age/60))m rss=$(( ${rss:-0}/1024 ))MB cmd=$args"
  if echo "$args" | grep -Eq -- "$LEFTOVER_PATTERNS"; then
    [ "$age" -lt $((MIN_AGE_MIN*60)) ] && continue
    if $KILL; then
      log "TERM $desc"
      kill -TERM "$pid" 2>/dev/null && killed=$((killed+1))
      ( sleep "$TERM_GRACE_SEC"; kill -0 "$pid" 2>/dev/null && { kill -KILL "$pid" 2>/dev/null; log "KILL (survived TERM) pid=$pid"; } ) &
    else
      log "WOULD-KILL $desc"; would=$((would+1))
    fi
  elif [ "$age" -ge $((REPORT_MIN_AGE_MIN*60)) ]; then
    log "REPORT-ONLY (escaped, unknown pattern) $desc"; reported=$((reported+1))
  fi
done
wait 2>/dev/null || true

# ---- browser lane ----
b_stop=0; b_would=0; b_idle=0
if $BROWSER; then
  now=$(date +%s)
  while read -r bpid port udd; do
    [ -z "$port" ] && continue
    state=${udd%/browser/*}                       # e.g. ~/.openclaw-<agent>
    [ -f "$state/openclaw.json" ] || continue
    stamp="$STATE_DIR/browser-idle-$port"
    real=$(curl -s --max-time 5 "http://127.0.0.1:$port/json/list" 2>/dev/null | python3 -c '
import json,sys
try: t=json.load(sys.stdin)
except Exception: print(-1); sys.exit()
print(sum(1 for x in t if x.get("type")=="page" and not x.get("url","").startswith(("chrome://newtab","about:blank","chrome://new-tab-page"))))')
    [ "$real" = "-1" ] && { log "BROWSER cdp unreadable port=$port state=$state (skip)"; continue; }
    if [ "${real:-0}" -gt 0 ]; then rm -f "$stamp"; continue; fi
    [ -f "$stamp" ] || echo "$now" > "$stamp"
    idle=$(( (now - $(cat "$stamp")) / 60 ))
    b_idle=$((b_idle+1))
    desc="pid=$bpid port=$port state=$state idle_no_pages=${idle}m"
    [ "$idle" -lt "$BROWSER_IDLE_MIN" ] && { log "BROWSER idle (below bar) $desc"; continue; }
    if $KILL; then
      log "BROWSER STOP $desc"
      if ! env -u OPENCLAW_GATEWAY_PORT OPENCLAW_STATE_DIR="$state" OPENCLAW_CONFIG_PATH="$state/openclaw.json" \
           timeout 90 openclaw browser stop >/dev/null 2>&1; then
        log "BROWSER cli stop failed -> TERM pid=$bpid"; kill -TERM "$bpid" 2>/dev/null
      fi
      rm -f "$stamp"; b_stop=$((b_stop+1))
    else
      log "BROWSER WOULD-STOP $desc"; b_would=$((b_would+1))
    fi
  done < <(ps -eo pid=,args= 2>/dev/null | awk '/--remote-debugging-port=/ && /--user-data-dir=[^ ]*\/\.openclaw[^ ]*\/browser\// && !/--type=/ {
      port=""; udd=""
      for (i=2;i<=NF;i++) { if ($i ~ /^--remote-debugging-port=/) port=substr($i,25); if ($i ~ /^--user-data-dir=/) udd=substr($i,17) }
      print $1, port, udd }')
  # drop stamps for browsers that are gone
  for s in "$STATE_DIR"/browser-idle-*; do
    [ -e "$s" ] || continue
    p=${s##*-}; pgrep -f -- "--remote-debugging-port=$p( |$)" >/dev/null 2>&1 || rm -f "$s"
  done
fi

log "done kill=$KILL killed=$killed would_kill=$would report_only=$reported min_age=${MIN_AGE_MIN}m units=${#MAIN[@]} browser_idle=$b_idle browser_stopped=$b_stop browser_would_stop=$b_would browser_idle_bar=${BROWSER_IDLE_MIN}m"
exit 0
