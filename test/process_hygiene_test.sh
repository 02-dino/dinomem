#!/usr/bin/env bash
# process_hygiene_test.sh — leftover-proc-reaper + installer contract:
# dry-run by default (kills nothing), --kill stops only escaped known
# leftovers past the age floor, unknown escaped = report-only, gateway
# descendants and other units untouched, installer cron is dry-run unless
# --kill, tagged line idempotent, disabled tag respected.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
REAPER="$R/features/process-hygiene/leftover-proc-reaper.sh"
INSTALLER="$R/features/process-hygiene/install.sh"
pass=0; failn=0
t() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; failn=$((failn+1)); fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"; kill $(jobs -p) 2>/dev/null' EXIT
mkdir -p "$T/proc" "$T/bin" "$T/state" "$T/home"

# Real sleep processes stand in for pids the reaper may TERM; their argv in
# the fake proc tree is what classification reads.
sleep 300 & P_ESCAPED=$!    # escaped http.server, old -> kill lane
sleep 300 & P_UNKNOWN=$!    # escaped tail -f, old -> report only
sleep 300 & P_YOUNG=$!      # escaped http.server, young -> ignored
sleep 300 & P_CHILD=$!      # descendant of MainPID -> untouched
sleep 300 & P_OTHER=$!      # other unit -> untouched
MAIN=424242

mkproc() { # pid ppid unit cmd...
  local pid=$1 ppid=$2 unit=$3; shift 3
  mkdir -p "$T/proc/$pid"
  printf 'Name:\tx\nPPid:\t%s\n' "$ppid" > "$T/proc/$pid/status"
  printf '0::/user.slice/user-0.slice/app.slice/%s\n' "$unit" > "$T/proc/$pid/cgroup"
  printf '%s\0' "$@" > "$T/proc/$pid/cmdline"
}
GW=openclaw-gateway-analyst.service
mkproc $MAIN 1 $GW openclaw gateway
mkproc $P_CHILD $MAIN $GW python3 -m http.server 8000
mkproc $P_ESCAPED 999 $GW python3 -m http.server 8001
mkproc $P_UNKNOWN 999 $GW tail -f /var/log/x
mkproc $P_YOUNG 999 $GW python3 -m http.server 8002
mkproc $P_OTHER 999 cera.service python3 -m http.server 8003
# age table for the ps stub: pid etimes rss
cat > "$T/ps.txt" <<EOF
$MAIN 99999 102400
$P_CHILD 99999 10240
$P_ESCAPED 12000 10240
$P_UNKNOWN 12000 5120
$P_YOUNG 600 10240
$P_OTHER 12000 10240
EOF

cat > "$T/bin/systemctl" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *"list-units"*) echo "$GW loaded active running gateway"; echo "cera.service loaded active running cera" ;;
  *"show"*) case "\$*" in *"$GW"*) echo $MAIN ;; *) echo 777 ;; esac ;;
esac
EOF
cat > "$T/bin/ps" <<EOF
#!/usr/bin/env bash
# ps -o etimes=|-o rss= -p PID  (browser lane disabled in these tests)
field=""; pid=""
while [ \$# -gt 0 ]; do case "\$1" in -o) field=\$2; shift 2;; -p) pid=\$2; shift 2;; *) shift;; esac; done
awk -v p="\$pid" -v f="\$field" '\$1==p {print (f ~ /etimes/ ? \$2 : \$3)}' "$T/ps.txt"
EOF
chmod +x "$T/bin/systemctl" "$T/bin/ps"

run_reaper() {
  PATH="$T/bin:$PATH" PROC_ROOT="$T/proc" STATE_DIR="$T/state" TERM_GRACE_SEC=1 \
    bash "$REAPER" --no-browser "$@"
}

out="$(run_reaper)"; rc=$?
t "dry-run exit 0" '[ $rc -eq 0 ]'
t "dry-run is default (kill=false)" 'echo "$out" | grep -q "done kill=false"'
t "escaped old http.server WOULD-KILL" 'echo "$out" | grep -q "WOULD-KILL pid=$P_ESCAPED "'
t "unknown escaped REPORT-ONLY" 'echo "$out" | grep -q "REPORT-ONLY.*pid=$P_UNKNOWN "'
t "young leftover ignored" '! echo "$out" | grep -q "pid=$P_YOUNG "'
t "gateway descendant untouched" '! echo "$out" | grep -q "pid=$P_CHILD "'
t "other unit untouched" '! echo "$out" | grep -q "pid=$P_OTHER "'
t "dry-run killed nothing" 'kill -0 $P_ESCAPED 2>/dev/null'

out="$(run_reaper --kill)"
t "kill mode TERM escaped leftover" 'echo "$out" | grep -q "TERM pid=$P_ESCAPED "'
sleep 1
t "escaped leftover actually dead" '! kill -0 $P_ESCAPED 2>/dev/null'
t "unknown still alive after --kill" 'kill -0 $P_UNKNOWN 2>/dev/null'
t "descendant still alive after --kill" 'kill -0 $P_CHILD 2>/dev/null'
t "other unit still alive after --kill" 'kill -0 $P_OTHER 2>/dev/null'

run_reaper --bogus >/dev/null 2>&1; rc=$?
t "unknown arg exit 2" '[ $rc -eq 2 ]'
bash "$REAPER" --help >/dev/null 2>&1; rc=$?
t "--help exit 0" '[ $rc -eq 0 ]'

# ── installer against a fake crontab ────────────────────────────────────────
export FAKE_CRON="$T/crontab.txt"; : > "$FAKE_CRON"
cat > "$T/bin/crontab" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-l" ]; then cat "$FAKE_CRON" 2>/dev/null; exit 0; fi
if [ -f "${1:-}" ]; then cp "$1" "$FAKE_CRON"; exit 0; fi
exit 0
EOF
chmod +x "$T/bin/crontab"
run_installer() { PATH="$T/bin:$PATH" OPENCLAW_HOME="$T/home" bash "$INSTALLER" "$@"; }

run_installer >/dev/null
t "installer registers one tagged line" '[ "$(grep -cF "# dinomem-managed:process-hygiene" "$FAKE_CRON")" = 1 ]'
t "default cron is dry-run (no --kill)" '! grep -F "# dinomem-managed:process-hygiene" "$FAKE_CRON" | grep -q -- "--kill"'
t "reaper script installed executable" '[ -x "$T/home/scripts/leftover-proc-reaper.sh" ]'
run_installer --kill >/dev/null
t "--kill install updates in place (still one line)" '[ "$(grep -cF "# dinomem-managed:process-hygiene" "$FAKE_CRON")" = 1 ]'
t "--kill cron carries --kill" 'grep -F "# dinomem-managed:process-hygiene" "$FAKE_CRON" | grep -q -- "--kill"'
run_installer >/dev/null
t "re-install without --kill returns cron to dry-run" '! grep -F "# dinomem-managed:process-hygiene" "$FAKE_CRON" | grep -q -- "--kill"'
run_installer --uninstall >/dev/null
t "uninstall removes tagged line" '! grep -qF "# dinomem-managed:process-hygiene" "$FAKE_CRON"'
echo "17 * * * * /bin/bash /x/leftover-proc-reaper.sh # dinomem-managed-disabled:process-hygiene" > "$FAKE_CRON"
run_installer >/dev/null
t "disabled tag respected (no new line)" '[ "$(wc -l < "$FAKE_CRON")" = 1 ] && ! grep -qF "# dinomem-managed:process-hygiene" "$FAKE_CRON"'

for a in claude-code codex cursor generic hermes muse openai-agents-sdk; do
  t "adapter $a ships process-hygiene skill" '[ -f "$R/adapters/'"$a"'/skills/process-hygiene/SKILL.md" ]'
done
t "shared adapter skill list includes process-hygiene" 'grep -q "SKILL_NAMES=.*process-hygiene" "$R/adapters/_shared/lib.sh"'
t "muse adapter skill list includes process-hygiene" 'grep -q "SKILL_NAMES=.*process-hygiene" "$R/adapters/muse/install.sh"'
t "generic adapter skill list includes process-hygiene" 'grep -q "SKILL_NAMES=.*process-hygiene" "$R/adapters/generic/install.sh"'

echo "passed=$pass failed=$failn"
[ "$failn" -eq 0 ]
