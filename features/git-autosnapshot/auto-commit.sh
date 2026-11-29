#!/usr/bin/env bash
# dinomem git-autosnapshot — periodic local git snapshot of an OpenClaw repo.
#
# Commits ALL non-ignored changes (tracked mods/deletions AND brand-new files)
# on a timer, so your work is always recoverable. Local-only: no remote, nothing
# leaves the box. Purely a rollback-safety net on top of your real commits.
#
# ISOLATION (why this never touches your own repo):
#   The snapshot object DB lives in a SEPARATE git-dir INSIDE the repo
#   (default: $REPO/.dinomem-snap.git) addressed via --git-dir/--work-tree.
#   Your own $REPO/.git (if any) is never read or written. Ignore rules live in
#   the snapshot git-dir's own info/exclude, so no .gitignore is dropped into
#   your working tree.
#
# CONFIG (all overridable via env; installer bakes REPO in):
#   AUTOSNAP_REPO      repo root (work-tree) to snapshot   (required)
#   AUTOSNAP_GIT_DIR   snapshot git-dir  (default: $REPO/.dinomem-snap.git)
#   AUTOSNAP_MAX_MB    per-file ceiling for NEW files that get auto-added (default 10)
#   AUTOSNAP_RETAIN_DAYS  granular-history window before old snapshots collapse (30)
#   AUTOSNAP_BRANCH    branch to snapshot           (default: current branch)
#
# A size guard refuses to auto-add any single NEW file larger than MAX_MB, so a
# stray model/data dump can never bloat the snapshot DB. LFS-tracked paths
# (media/archives/pdf per gitattributes) are EXEMPT from the size guard: LFS
# stores their bytes outside history, so a 40MB .mp4 is added via LFS instead of
# being dropped. Only oversized NON-LFS blobs (e.g. .jsonl/.sqlite dumps) are
# excluded. Disk-aware housekeeping (gc / lfs prune / history retention)
# escalates as the disk fills.
set -euo pipefail

REPO="${AUTOSNAP_REPO:-}"
MAX_MB="${AUTOSNAP_MAX_MB:-10}"
# AUTOSNAP_INCLUDE_ONLY (optional, whitespace-separated globs): SCOPE the snapshot
# to only these repo-relative pathspecs. Empty = whole repo (default). Used by the
# scoped ROOT store to cover ONLY agents/ + shared/ (which live outside any
# workspace) so its `git add` never lumps the whole box into one snapshot.
INCLUDE_ONLY_PS=()
for _ip in ${AUTOSNAP_INCLUDE_ONLY:-}; do INCLUDE_ONLY_PS+=("$_ip"); done
RETAIN_DAYS="${AUTOSNAP_RETAIN_DAYS:-30}"
# AUTOSNAP_CONFIG_SNAPSHOT (optional, whitespace-separated src:dst pairs): before
# each snapshot, write a SECRET-MASKED copy of an OpenClaw config so its undo
# history is captured WITHOUT versioning live credentials. src is the real
# (often out-of-tree) config; dst is a path INSIDE $REPO that the snapshot then
# tracks. WHY masked: openclaw.json is the highest-value file to keep history on
# (one bad comma crash-loops the gateway) but is dense with apiKey/botToken/auth
# secrets; committing it raw every tick turns the local store into a key
# time-machine. See config-redact.sh. Empty = disabled (default, back-compat).
CONFIG_SNAPSHOT_PAIRS=()
for _cp in ${AUTOSNAP_CONFIG_SNAPSHOT:-}; do CONFIG_SNAPSHOT_PAIRS+=("$_cp"); done
_REDACT_SH="$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/config-redact.sh"
[ -z "$REPO" ] && { echo "auto-commit: AUTOSNAP_REPO not set" >&2; exit 2; }

# Isolated snapshot git-dir (NOT the user's $REPO/.git).
GIT_DIR="${AUTOSNAP_GIT_DIR:-$REPO/.dinomem-snap.git}"
[ -f "$GIT_DIR/HEAD" ] || { echo "auto-commit: snapshot git-dir not initialized at $GIT_DIR (run install.sh)" >&2; exit 2; }

# -- SINGLE-INSTANCE GUARD (flock) ------------------------------------------
# WHY: without this a tick that HANGS (e.g. `git ls-files` stalling on a huge
# dirty tree — observed 15k+ files after a migration) keeps holding the git
# index, and the timer keeps spawning NEW ticks on top of it every interval.
# They stack, all wedge on the same held index, and the snapshot silently dies.
# A non-blocking flock makes a new tick EXIT immediately if one is already
# running, so ticks never pile up. Fail-open: if flock is absent (busybox/mac)
# or the lock dir isn't writable, just proceed (old behavior) rather than abort.
_RUN_LOCK="$GIT_DIR/.autosnap-run.lock"
if command -v flock >/dev/null 2>&1; then
  # BRACE-WRAPPED DELIBERATELY: `exec` with no command applies its redirections
  # to THE WHOLE REMAINING SCRIPT, so the old bare `exec 9>... 2>/dev/null`
  # muted stderr permanently from here down. That is exactly how the size_gate
  # `set -e` abort (fixed below) stayed invisible -- ticks died with NO output.
  { exec 9>"$_RUN_LOCK"; } 2>/dev/null || true
  if [ -e /proc/self/fd/9 ] && ! flock -n 9; then
    # Could not grab the lock. TWO cases, must be told apart:
    #  (a) a LIVE sibling tick holds it -> correct to quiet-exit (single-instance).
    #  (b) NO live holder, but the advisory lock lingers (e.g. a background
    #      first-snapshot proc whose fd 9 outlived a bounded/killed parent, or an
    #      inherited-fd leak). Case (b) used to wedge the store FOREVER: every
    #      future tick saw `flock -n 9` fail and quiet-exit(0), so NO commit ever
    #      landed again (observed: install left no snapshot + a stuck lock).
    # Distinguish via a bounded blocking wait: if we can acquire within a short
    # window, no live holder was really there (case b) -> proceed. If the wait
    # times out, a real tick is running (case a) -> quiet-exit as before.
    _LOCK_WAIT_S="${AUTOSNAP_LOCK_WAIT_S:-3}"
    if flock -w "$_LOCK_WAIT_S" 9 2>/dev/null; then
      : # acquired -> the earlier failure was a lingering/orphaned lock, continue
    else
      # A live sibling tick genuinely holds it. Normal on a busy box -> quiet exit.
      exit 0
    fi
  fi
  # Release fd 9 (and drop the advisory lock) on ANY exit. WHY: when this script
  # is invoked SYNCHRONOUSLY inside a parent shell (the installer's first-snapshot
  # under AUTOSNAP_FIRST_SNAPSHOT_SYNC=1), a bare `exec 9>` leaks fd 9 into the
  # parent's process group; the advisory lock then lingers past our exit and the
  # NEXT tick sees `flock -n 9` fail -> quiet-exit(0) -> no commit (observed:
  # first install landed no snapshot + left a stale .autosnap-run.lock). An
  # explicit trap closes fd 9 so the lock is always freed the instant we finish.
  trap 'flock -u 9 2>/dev/null || true; { exec 9>&-; } 2>/dev/null || true' EXIT
fi

# -- STALE index.lock GUARD -------------------------------------------------
# WHY: if a previous tick was SIGKILLed mid git-write (OOM / reboot / disk-full
# panic), git leaves a 0-byte $GIT_DIR/index.lock behind. Git then refuses ALL
# subsequent index ops forever, so the snapshot wedges permanently even after
# the original cause cleared. We ONLY hold the flock at this point (so no live
# sibling tick owns the lock), so an index.lock older than the stale threshold
# is provably orphaned -> remove it. Threshold guards against nuking a lock a
# concurrent NON-autosnap git op (unlikely on an isolated git-dir) just made.
_STALE_LOCK_AGE_S="${AUTOSNAP_STALE_LOCK_AGE_S:-120}"
if [ -f "$GIT_DIR/index.lock" ]; then
  _lk_age=$(( $(date +%s) - $(stat -c %Y "$GIT_DIR/index.lock" 2>/dev/null || echo 0) ))
  if [ "$_lk_age" -ge "$_STALE_LOCK_AGE_S" ]; then
    rm -f "$GIT_DIR/index.lock" 2>/dev/null || true
    echo "$(date '+%F %T') RECOVER: removed stale index.lock (age ${_lk_age}s)" >> "$REPO/logs/git-autosnapshot.log" 2>/dev/null || true
  fi
fi

# SEMANTIC commit-subject hint (two-tier subjects). A meaningful-write caller
# (memory_promote graduate/demote, valid_time supersede, resolve_done_notes
# resolve, extract_memory dedup-merge) drops the WHY of its change here as ONE
# line via scripts/lib/commit_reason.sh; this tick reads it FIRST, uses it as the
# commit subject, then clears it. Absent/stale/empty -> fall through to the
# structural auto-snapshot subject (a blind timer genuinely has no why). Keeps
# ALL git-writing in THIS one sanctioned script (callers stay git-free), zero new
# per-tick cost (the reason is a string the caller already held). Fail-open.
REASON_HINT="${AUTOSNAP_REASON_HINT:-$REPO/.dinomem-commit-reason}"
# A hint older than this is stale (its write already got committed / was missed).
REASON_MAX_AGE_S="${AUTOSNAP_REASON_MAX_AGE_S:-900}"

# Address git via the isolated git-dir + the repo as work-tree. Everything below
# uses `g` instead of bare `git`, so the user's own repo is never touched.
g() { git --git-dir="$GIT_DIR" --work-tree="$REPO" "$@"; }

# Housekeeping (gc/repack/lfs prune/retention) is background maintenance — it must
# NEVER compete with the live gateway. `gnice` runs the SAME git op at idle CPU
# (nice 19) + idle IO (ionice class 3) priority, so a heavy repack yields the
# machine instead of driving load to 12-20. nice/ionice are optional: if absent
# (busybox/mac), fall through to plain `g` so behavior is preserved.
_NICE=""; command -v nice   >/dev/null 2>&1 && _NICE="nice -n 19"
_IONICE=""; command -v ionice >/dev/null 2>&1 && _IONICE="ionice -c3"
# MEMORY CAP (why): nice/ionice throttle CPU+IO but NOT RAM. A default `gc
# --aggressive` runs `repack --window=250 --no-reuse-delta`, which holds ~250
# objects in core and recomputes every delta from scratch -> ~1.3GB RSS per
# store. With one autosnapshot timer PER agent (~20 on this box), a handful
# colliding on the same wall-clock minute = 5-6GB spike -> host OOM -> the
# kernel kills the biggest proc (the gateway), NOT this niced repack (observed
# 2026-09-09: repeated gateway OOM-kills during a multi-agent install). These
# -c overrides bound EVERY git op run via gnice: windowMemory caps the delta
# window to a byte budget (git evicts objects instead of growing RSS unbounded),
# threads=1 stops N-core parallel packers from N-plying the footprint, and
# window/depth trade a few % pack ratio for a flat, predictable memory profile.
# Overridable via env for a beefy host. Fail-open: bad values just fall through.
AUTOSNAP_PACK_WINDOW_MEM="${AUTOSNAP_PACK_WINDOW_MEM:-64m}"
AUTOSNAP_PACK_THREADS="${AUTOSNAP_PACK_THREADS:-1}"
AUTOSNAP_PACK_WINDOW="${AUTOSNAP_PACK_WINDOW:-32}"
AUTOSNAP_PACK_DEPTH="${AUTOSNAP_PACK_DEPTH:-24}"
_PACKMEM=( -c "pack.windowMemory=$AUTOSNAP_PACK_WINDOW_MEM" -c "pack.threads=$AUTOSNAP_PACK_THREADS" -c "pack.window=$AUTOSNAP_PACK_WINDOW" -c "pack.depth=$AUTOSNAP_PACK_DEPTH" )
gnice() { $_NICE $_IONICE git "${_PACKMEM[@]}" --git-dir="$GIT_DIR" --work-tree="$REPO" "$@"; }
# BOUNDED twin of g(). The comment at the staging block has promised a `_to` timeout
# wrap since the flock guard landed, but the function was NEVER defined (measured
# 2026-11-04: `grep -c '_to()'` = 0 in this file) -- so the documented protection did
# not exist and a wedged scan could only be killed by systemd's TimeoutStartSec, which
# kills the WHOLE tick instead of letting it fall through and retry. Wraps the git
# BINARY, not g(): `timeout` execs a program and cannot call a shell function.
# Fail-open: no `timeout` on the host (busybox/mac) -> behaves exactly like g().
_SCAN_TO_S="${AUTOSNAP_SCAN_TIMEOUT_S:-120}"
if command -v timeout >/dev/null 2>&1; then
  gto() { timeout "$_SCAN_TO_S" git --git-dir="$GIT_DIR" --work-tree="$REPO" "$@"; }
else
  gto() { git --git-dir="$GIT_DIR" --work-tree="$REPO" "$@"; }
fi
# Pathspec scope shared by EVERY tree-walking ls-files below. WHY: `git add` already
# honoured AUTOSNAP_INCLUDE_ONLY, but the size_gate and self-heal scans did not, so a
# SCOPED store still walked the entire box each tick. Measured on the root store
# 2026-11-04: 118387 untracked paths unscoped (89427 of them under credentials/) vs
# 1 in scope. Each path is stat(1)ed in a bash while-loop, so the slow reader starved
# the pipe and `ls-files` parked in pipe_write until the 15min unit timeout killed it
# -- the snapshot had not committed for 25h. The scan scope MUST track the add scope.
# Bare `--` when unscoped = whole repo, and keeps the array non-empty under `set -u`.
SCOPE_PS=( -- )
[ "${#INCLUDE_ONLY_PS[@]}" -gt 0 ] && SCOPE_PS+=( "${INCLUDE_ONLY_PS[@]}" )
# git-lfs prune resolves HEAD from the CWD, not from --git-dir/--work-tree flags,
# so calling it via gnice() fails with "Git can't resolve ref HEAD" and leaks
# orphaned LFS objects forever (observed: ~1GB of stale blobs never pruned despite
# the timer running). Run lfs FROM INSIDE the work-tree with GIT_DIR via env so
# HEAD resolves. Still niced/ioniced; still fail-open.
lfsnice() { ( cd "$REPO" && GIT_DIR="$GIT_DIR" GIT_WORK_TREE="$REPO" $_NICE $_IONICE git lfs "$@"; ); }

# Aggressive gc (full delta recompute) is expensive and near-useless to repeat:
# once the pack is optimal, re-running it every ≥90% tick burns CPU for nothing.
# Gate it to at most once per AGGR_GC_COOLDOWN_H hours via a stamp file.
AGGR_GC_COOLDOWN_H="${AUTOSNAP_AGGR_GC_COOLDOWN_H:-24}"
_AGGR_STAMP="$GIT_DIR/.last-aggressive-gc"
aggr_gc_due() {
  [ -f "$_AGGR_STAMP" ] || return 0
  local last now
  last=$(cat "$_AGGR_STAMP" 2>/dev/null || echo 0)
  now=$(date +%s)
  [ $(( now - last )) -ge $(( AGGR_GC_COOLDOWN_H * 3600 )) ]
}

BRANCH="${AUTOSNAP_BRANCH:-$(g symbolic-ref --short -q HEAD || echo main)}"
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="$REPO/logs/git-autosnapshot.log"
mkdir -p "$REPO/logs" 2>/dev/null || true

# -- CHEAP IDLE SHORT-CIRCUIT (the efficiency gate) --------------------------
# Most 15-min ticks have NOTHING to commit. `git status --porcelain` is fast
# (backed by the fsmonitor + untracked-cache enabled at install), so probe it
# FIRST; when the tree is clean, skip ALL the expensive work (ls-files scan,
# add -A over the whole tree, commit). This makes an idle tick genuinely cheap
# and prevents redundant snapshots. Housekeeping below stays gated too.
# -- Config snapshot (secret-masked) BEFORE the dirty probe so a config change
# shows up as tree churn this same tick. Each pair is src:dst; src is the live
# config, dst is written (redacted) inside $REPO for tracking. Fail-open: a
# missing redactor / invalid src / jq-less host just skips (never blocks a
# snapshot). Only rewrites dst when the redacted content actually changed, so a
# static config doesn't manufacture churn every tick.
for _pair in "${CONFIG_SNAPSHOT_PAIRS[@]:-}"; do
  [ -z "$_pair" ] && continue
  _src="${_pair%%:*}"; _dst="${_pair#*:}"
  [ -n "$_src" ] && [ -n "$_dst" ] && [ "$_src" != "$_dst" ] || continue
  [ -f "$_src" ] && [ -x "$_REDACT_SH" ] || continue
  case "$_dst" in /*) : ;; *) _dst="$REPO/$_dst" ;; esac  # dst relative to REPO
  mkdir -p "$(dirname "$_dst")" 2>/dev/null || true
  _new="$(mktemp "${_dst}.new.XXXXXX" 2>/dev/null)" || continue
  if "$_REDACT_SH" "$_src" "$_new" 2>/dev/null; then
    if [ ! -f "$_dst" ] || ! cmp -s "$_new" "$_dst"; then mv -f "$_new" "$_dst"; else rm -f "$_new"; fi
  else
    rm -f "$_new"
  fi
done

if [ -n "$(g status --porcelain 2>/dev/null | head -c1)" ]; then

  # -- Size guard: exclude oversized NEW files from this run (stay on disk) ---
  # Allowlist: an optional `.dinomem-keep-large` at the repo root lets the user
  # opt specific oversized NON-LFS blobs (irreproducible dumps you explicitly
  # want versioned) past the guard. One glob per line; blank lines and lines
  # starting with # are ignored. Globs are matched against the repo-relative
  # path (e.g. `data/snapshot-*.jsonl`, `exports/*.sqlite`). Default: absent =
  # nothing allowlisted = original safe behavior.
  KEEP_GLOBS=()
  if [ -f "$REPO/.dinomem-keep-large" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%%$'\r'}"                    # strip CR (CRLF files)
      case "$line" in ''|'#'*) continue ;; esac  # skip blank / comment
      KEEP_GLOBS+=("$line")
    done < "$REPO/.dinomem-keep-large"
  fi
  # keep_large <relpath> -> 0 if it matches any allowlist glob, else 1
  keep_large() {
    local p="$1" glob
    for glob in "${KEEP_GLOBS[@]:-}"; do
      [ -z "$glob" ] && continue
      # shellcheck disable=SC2254  # glob is intentionally a pattern here
      case "$p" in $glob) return 0 ;; esac
    done
    return 1
  }
  # size_gate <relpath> -> append :(exclude) if oversized and not allowlisted.
  # WHY a fn: the guard runs over TWO file sets (new + already-tracked-that-grew),
  # so the size/allowlist decision must not be copy-pasted per set.
  EXCLUDES=()
  # EVERY early return here MUST be an explicit `return 0`. This script runs
  # under `set -e` and this fn is called from a `while read` loop, so a non-zero
  # return propagates and kills the whole tick.
  # MEASURED 2026-10-08 (regression introduced by this very LFS cleanup):
  # `[ "$sz" -gt N ] || return` inherited exit 1 from the failed test, so the
  # FIRST under-limit file aborted auto-commit before `git add` ever ran. The
  # store silently stopped snapshotting entirely -- and because the fd-9 `exec`
  # above had muted stderr, it failed with zero error output.
  size_gate() {
    local f="$1" sz
    [ -z "$f" ] && return 0
    sz=$(stat -c '%s' "$REPO/$f" 2>/dev/null || echo 0)
    # Under the ceiling -> nothing to exclude. Explicit `return 0`, see above.
    if [ "$sz" -le $((MAX_MB*1024*1024)) ]; then return 0; fi
    # ── THE LFS EXEMPTION IS GONE (2026-10-08) ──────────────────────────────
    #
    # This used to ask `git check-attr filter` and, if the path was LFS-tracked,
    # let it through at ANY size — reasoning that "its bytes live OUTSIDE
    # history, so size is irrelevant". Outside *history*, yes. Still on disk,
    # inside .dinomem-snap.git/lfs/objects, forever.
    #
    # That one exemption is what turned this changelog into an accidental
    # backup. MEASURED on workspace-analyst (2026-10-08): the snapshot store hit
    # 11.33 GB, of which 11 GB was lfs/objects — 473 media blobs, largest
    # ~0.59 GB. Verified as exact duplicates (an LFS object's filename IS the
    # sha256 of its contents): both of the two largest .mp4 files in
    # work/hype_video/ hashed straight onto existing objects. Across all 19
    # dinomem workspaces that was ~15.6 GB of duplicated media.
    #
    # The guard exists so "a stray model/data dump can never bloat the snapshot
    # DB". An exemption that lets the BIGGEST class of files through defeats it
    # by construction. The guard is now ABSOLUTE: size is the only question, and
    # the sole escape hatch is the explicit, user-authored allowlist below.
    #
    # Binaries are now IGNORED instead (gitignore.snippet), so they never reach
    # this gate at all. This check is the second line of defence for a binary
    # that slips past the ignores, or any oversized text blob.
    #
    # DO NOT re-add an attribute-based exemption here. Owner, 2026-10-08:
    # "it shld be auto changelog only ... no backup, no media, etc".
    if keep_large "$f"; then
      : # user-allowlisted oversized non-LFS blob -> keep (opted in explicitly)
    else
      EXCLUDES+=(":(exclude)$f")
    fi
  }
  # (a) NEW untracked files.
  while IFS= read -r f; do size_gate "$f"; done \
    < <(gto ls-files --others --exclude-standard "${SCOPE_PS[@]}" 2>/dev/null)
  # (b) ALREADY-TRACKED files that CHANGED this tick and have since grown past
  # the limit. WHY: the original guard only checked --others, so a file tracked
  # once while small (e.g. chroma.sqlite3) that later rewrites to 580MB every
  # tick was NEVER re-excluded -> it kept getting committed and blew up .git.
  # Gating on the modified set keeps the scan cheap (only dirty paths), and the
  # same size/allowlist policy applies. An oversized grown file is dropped
  # from THIS commit (stays on disk); ignore it permanently via info/exclude or
  # allowlist it via .dinomem-keep-large if you truly want it versioned.
  while IFS= read -r f; do size_gate "$f"; done \
    < <(gto ls-files --modified "${SCOPE_PS[@]}" 2>/dev/null)

  # -- Self-heal: evict already-tracked paths that info/exclude NOW matches ---
  # WHY: git ignore rules only stop UNtracked files from being added; a path
  # already in the index keeps getting committed even after it's ignored. So
  # when an exclude pattern is added AFTER a file was tracked (a store predating
  # the pattern, or an upgrade that ships new ignores), that file leaks forever
  # until someone hand-runs `git rm --cached`. This reconciles it every tick:
  # `ls-files -i -c` is git's own authoritative "tracked AND ignored" query (no
  # manual regex), and `rm --cached` drops them from the index while KEEPING the
  # files on disk. Generalizes the one-off .dinomem-snap.git self-untrack the
  # installer already does to "anything the exclude now matches". -z/xargs-0 is
  # NUL-safe for paths with spaces/newlines. Fail-open: no matches -> no-op.
  gto ls-files -z -i -c --exclude-standard "${SCOPE_PS[@]}" 2>/dev/null \
    | xargs -0 --no-run-if-empty git --git-dir="$GIT_DIR" --work-tree="$REPO" rm --cached -q -- 2>/dev/null || true

  # -- Stage everything not ignored, minus oversized new files ---------------
  # WHY the _to timeout wrap: on a huge dirty tree these scans can stall for
  # minutes (observed hang in `ls-files` at pipe_write). A bounded timeout makes
  # a wedged tick DIE and release the flock/index instead of hanging forever;
  # the next tick retries clean. Fail-open: `timeout` absent -> plain g.
  # Stage scope: whole repo ('.') by default, OR only the include-only pathspecs
  # when AUTOSNAP_INCLUDE_ONLY is set (scoped root store). Excludes still apply.
  if [ "${#INCLUDE_ONLY_PS[@]}" -gt 0 ]; then
    g add -A -- "${INCLUDE_ONLY_PS[@]}" "${EXCLUDES[@]}" 2>/dev/null || g add -A -- "${INCLUDE_ONLY_PS[@]}" 2>/dev/null || true
  else
    g add -A -- . "${EXCLUDES[@]}" 2>/dev/null || g add -A 2>/dev/null || true
  fi

  # After excludes/ignores there may be nothing actually staged -> no empty commit.
  if ! g diff --cached --quiet 2>/dev/null; then
    STAMP="$(date '+%Y-%m-%d %H:%M:%S %Z')"
    N="$(g diff --cached --name-only | wc -l | tr -d ' ')"

    # -- TIER 1: SEMANTIC subject+body from meaningful-write hint(s) (zero LLM) -
    # Callers that KNEW why they wrote (memory promote/supersede/dedup, or a
    # config/skill/hook/cron mutation) APPENDED their WHY to $REASON_HINT (one
    # line each, via procedures/commit_reason.py drop()). This is a WHOLE-
    # WORKSPACE changelog, so several whys can accumulate in one 15-min tick:
    # line 1 -> commit SUBJECT, lines 2+ -> commit BODY. Read when present+fresh,
    # then CLEAR (consume-once) so a later blind tick doesn't reuse a stale why.
    # Zero cost: the reasons are strings callers already held; no model, no git
    # in callers.
    SUBJ=""; BODY=""
    if [ -s "$REASON_HINT" ]; then
      _hint_age=$(( $(date +%s) - $(stat -c %Y "$REASON_HINT" 2>/dev/null || echo 0) ))
      if [ "$_hint_age" -ge 0 ] && [ "$_hint_age" -le "$REASON_MAX_AGE_S" ]; then
        SUBJ="$(head -1 "$REASON_HINT" | tr -d '\r' | cut -c1-72)"
        # Lines 2+ (if any) become the commit body — this is where the commit
        # body, previously always empty, finally carries the extra whys.
        BODY="$(tail -n +2 "$REASON_HINT" | tr -d '\r' | sed '/^[[:space:]]*$/d')"
      fi
      rm -f "$REASON_HINT" 2>/dev/null || true   # consume-once, even if stale
    fi

    # -- TIER 2: STRUCTURAL subject (pure git, zero LLM) — the fallback --------
    # A blind timer genuinely has no why. A machine-recoverable diff already
    # exists; this line just makes `git log --oneline` scannable for RECOVERY
    # TRIAGE: how many added/modified/deleted and which top-level dir dominated.
    # No semantic summary (would cost a cheap-model call per 15-min tick for a
    # log almost nobody reads); the real "what changed" stays in the diff itself.
    if [ -z "$SUBJ" ]; then
      ADDED=$(g diff --cached --name-status | grep -c '^A' || true)
      MODED=$(g diff --cached --name-status | grep -c '^M' || true)
      DELED=$(g diff --cached --name-status | grep -c '^D' || true)
      # Dominant top-level dir among staged paths (e.g. 'memory', 'logs').
      # top-level dir per staged path: dir before first '/', else '(root)' for a
      # root-level file. Single-pass awk (the old two -e sed rules collided: rule
      # 2 's#^[^/]*$#(root)#' re-matched the top-dir that rule 1 already produced,
      # so EVERY path collapsed to '(root)' in the subject line).
      TOPDIR=$(g diff --cached --name-only \
        | awk -F/ '{ if (NF>1) print $1; else print "(root)" }' \
        | sort | uniq -c | sort -rn | head -1 | awk '{print $2}')
      [ -z "$TOPDIR" ] && TOPDIR='(root)'
      SUBJ="auto-snapshot ${STAMP} · +${ADDED} ~${MODED} -${DELED} · ${TOPDIR} (${N} file(s))"
      # Name the deleted paths when there are few (<=3): a deletion is the event
      # someone later asks "when did X go?" about, and `-1` alone made it
      # invisible in `git log --oneline`. Mass deletions (retention, rebuilds)
      # stay a count. Each path capped at 80 chars so the subject stays bounded.
      if [ "$DELED" -ge 1 ] && [ "$DELED" -le 3 ]; then
        _DPATHS=$(g diff --cached --name-status 2>/dev/null \
          | awk -F'\t' '$1 ~ /^D/ { p=$2; if (length(p) > 80) p="…" substr(p, length(p)-78); printf "%s%s", s, p; s=", " }')
        [ -n "$_DPATHS" ] && SUBJ="${SUBJ} · -${DELED} ${_DPATHS}"
      fi
    fi

    # Commit: subject always; a second -m adds the body ONLY when Tier-1 gave us
    # extra reason lines (a structural tick has no body). Fallbacks stay simple.
    if [ -n "$BODY" ]; then
      g commit --quiet -m "$SUBJ" -m "$BODY" 2>/dev/null \
        || g commit --quiet -m "$SUBJ" 2>/dev/null \
        || g commit --quiet -m "auto-snapshot ${STAMP} (${N} file(s))" 2>/dev/null \
        || true
    else
      g commit --quiet -m "$SUBJ" 2>/dev/null \
        || g commit --quiet -m "auto-snapshot ${STAMP} (${N} file(s))" 2>/dev/null \
        || true
    fi
  fi
fi

# -- STALE REBUILD-ORPHAN SWEEP ----------------------------------------------
# WHY: rebuild-store.sh (a full store rewrite for a pathologically bloated
# store — e.g. a leaked vector_db/sqlite history that gc alone can't shrink)
# parks the OLD store as "$GIT_DIR.OLD-<timestamp>" and only deletes it after
# verifying the fresh store committed cleanly. If that verify step never runs
# (the process was SIGKILLed mid-rebuild — OOM/reboot/disk-full, exactly what
# happened 2026-09-09: a manual rebuild died mid-swap and left a 34G orphan
# that nothing ever swept, which is HALF of what filled the disk to 0 bytes),
# the parked copy sits there forever silently eating disk. Every tick, sweep
# any "$GIT_DIR".OLD-*/.old-* older than the threshold — self-healing
# regardless of how the orphan was created (this script's own rebuild, an
# ad-hoc manual one, or a future variant). Threshold gives a short human
# window to notice/abort a fresh rebuild before it's auto-reclaimed.
_ORPHAN_AGE_MIN="${AUTOSNAP_ORPHAN_AGE_MIN:-30}"
for _orphan in "$GIT_DIR".OLD-* "$GIT_DIR".old-* "$GIT_DIR".new; do
  [ -e "$_orphan" ] || continue
  _o_age_min=$(( ( $(date +%s) - $(stat -c %Y "$_orphan" 2>/dev/null || echo 0) ) / 60 ))
  if [ "$_o_age_min" -ge "$_ORPHAN_AGE_MIN" ]; then
    _o_size=$(du -sh "$_orphan" 2>/dev/null | cut -f1)
    rm -rf "$_orphan" 2>/dev/null || true
    echo "$(date '+%F %T') SWEEP: removed stale rebuild orphan $_orphan (${_o_size}, age ${_o_age_min}min)" >> "$LOG" 2>/dev/null || true
  fi
done

# ── DISK-AWARE housekeeping ──────────────────────────────────────────────────
# Escalate by how full the filesystem holding the repo actually is.
DISK_PCT=$(df --output=pcent "$REPO" 2>/dev/null | tail -1 | tr -dc '0-9')
[ -z "$DISK_PCT" ] && DISK_PCT=0

# -- GLOBAL HOUSEKEEPING LOCK (cross-store, box-wide) ------------------------
# WHY: the per-store flock above only serializes ticks WITHIN one store. It does
# NOT stop store A's repack colliding with store B's repack. With ~20 autosnap
# timers on one host, several can hit their gc/repack on the same wall-clock
# minute; even memory-capped (~150MB each) 20-in-parallel is a needless spike,
# and pre-cap it was the 5x1.3GB OOM that killed the gateway (2026-09-09). A
# SHARED non-blocking flock across ALL stores means at most ONE housekeeping
# pass runs box-wide at a time; a store that can't grab it simply SKIPS
# housekeeping this tick (the cheap snapshot/commit above already happened) and
# retries next interval. The commit path is intentionally OUTSIDE this lock so
# snapshots are never delayed by a busy gc elsewhere. Fail-open: no flock or
# unwritable lock dir -> run housekeeping unguarded (old behavior).
_GC_LOCK="${AUTOSNAP_GLOBAL_GC_LOCK:-${XDG_RUNTIME_DIR:-/run}/dinomem-autosnap-gc.lock}"
_GC_LOCK_HELD=0
if command -v flock >/dev/null 2>&1; then
  # Brace-wrapped for the same reason as the fd-9 run lock above: a bare
  # `exec 8>... 2>/dev/null` would mute stderr for the whole remaining script.
  if { exec 8>"$_GC_LOCK"; } 2>/dev/null && flock -n 8; then
    _GC_LOCK_HELD=1
    trap 'flock -u 8 2>/dev/null || true; { exec 8>&-; } 2>/dev/null || true' EXIT
  else
    # Another store is doing housekeeping right now -> skip ours this tick.
    { exec 8>&-; } 2>/dev/null || true
    echo "$(date '+%F %T') SKIP housekeeping (global gc lock busy)" >> "$LOG" 2>/dev/null || true
    DISK_PCT=-1   # sentinel: fall through to the no-op else-branch below
  fi
else
  _GC_LOCK_HELD=1   # no flock available -> fail-open, run unguarded
fi

# All housekeeping git ops below run via `gnice` (idle CPU+IO) so they never
# drive gateway-competing load. Aggressive gc is additionally cooldown-gated.
if [ "$DISK_PCT" -ge 90 ]; then
  gnice reflog expire --expire=now --all 2>/dev/null || true
  if aggr_gc_due; then
    echo "$(date '+%F %T') EMERGENCY disk=${DISK_PCT}% -> aggressive gc + full lfs prune + 7d retention" >> "$LOG"
    gnice gc --quiet --prune=now --aggressive 2>/dev/null || true
    date +%s > "$_AGGR_STAMP" 2>/dev/null || true
  else
    # Aggressive repack ran within the cooldown window; do the cheap prune only
    # so we still reclaim space each tick without re-paying the full repack.
    echo "$(date '+%F %T') EMERGENCY disk=${DISK_PCT}% -> light gc prune=now (aggressive on cooldown) + full lfs prune + 7d retention" >> "$LOG"
    gnice gc --quiet --prune=now 2>/dev/null || true
  fi
  command -v git-lfs >/dev/null 2>&1 && lfsnice prune --force 2>/dev/null || true
  AUTOSNAP_RETAIN_DAYS=7 AUTOSNAP_REPO="$REPO" AUTOSNAP_GIT_DIR="$GIT_DIR" AUTOSNAP_BRANCH="$BRANCH" \
    $_NICE $_IONICE bash "$SELF_DIR/git-retention.sh" 2>/dev/null || true
elif [ "$DISK_PCT" -ge 80 ]; then
  echo "$(date '+%F %T') WARN disk=${DISK_PCT}% -> gc prune=now + lfs prune + ${RETAIN_DAYS}d retention" >> "$LOG"
  gnice gc --quiet --prune=now 2>/dev/null || true
  command -v git-lfs >/dev/null 2>&1 && lfsnice prune 2>/dev/null || true
  AUTOSNAP_RETAIN_DAYS="$RETAIN_DAYS" AUTOSNAP_REPO="$REPO" AUTOSNAP_GIT_DIR="$GIT_DIR" AUTOSNAP_BRANCH="$BRANCH" \
    $_NICE $_IONICE bash "$SELF_DIR/git-retention.sh" 2>/dev/null || true
else
  # HEALTHY (<80%): light housekeeping, one 15-min window per hour.
  # WHICH window is a per-store hash (0..3), not a hardcoded :00-:14 -- a
  # fixed window meant every store on the box attempted the shared
  # non-blocking gc lock (_GC_LOCK above) in the SAME 15 minutes each hour.
  # Measured on a 20-store box: 223-308 "SKIP housekeeping (global gc lock
  # busy)" lines per store, i.e. roughly half of every store's hourly
  # attempt lost the race. Spreading across all 4 quarter-hours quarters the
  # simultaneous contention. Same cksum-hash technique install.sh already
  # uses for timer phase offset, applied to GIT_DIR instead of REPO_TAG.
  _HK_SLOT=$(( $(printf '%s' "$GIT_DIR" | cksum | cut -d' ' -f1) % 4 ))
  if [ "$(( $(date +%-M) / 15 ))" -eq "$_HK_SLOT" ]; then
    # `gc --auto` decides whether to pack by SAMPLING one fanout dir
    # (objects/17) * 256, not by counting. When loose objects cluster
    # unevenly across the 256 fanout dirs -- observed: sample=4 files ->
    # estimate=1024, while the REAL loose count was 65681 (64x off) -- that
    # estimate never crosses gc.auto's threshold (default 6700) and gc
    # silently no-ops forever: verified EXIT=0, zero bytes freed, no gc.log
    # written, on a store that still had 65681 loose objects untouched.
    # Count the real loose total (cheap, <1s) and compare to the SAME
    # threshold git would use, so the sampling blind spot can't mask
    # unbounded growth; fall through to plain `gc --auto` otherwise so the
    # common small-repo case keeps git's normal (cheaper) heuristic.
    _GC_AUTO_THRESH="$(git --git-dir="$GIT_DIR" config --get gc.auto 2>/dev/null || echo 6700)"
    case "$_GC_AUTO_THRESH" in ''|*[!0-9]*) _GC_AUTO_THRESH=6700 ;; esac
    if [ "$_GC_AUTO_THRESH" -gt 0 ]; then
      _LOOSE_N="$(git --git-dir="$GIT_DIR" count-objects -v 2>/dev/null | awk '/^count:/{print $2}')"
      case "$_LOOSE_N" in ''|*[!0-9]*) _LOOSE_N=0 ;; esac
      if [ "$_LOOSE_N" -ge "$_GC_AUTO_THRESH" ]; then
        echo "$(date '+%F %T') HEALTHY loose=${_LOOSE_N} >= gc.auto(${_GC_AUTO_THRESH}) -> gc prune=now (sampling estimate would have missed this)" >> "$LOG" 2>/dev/null || true
        gnice gc --quiet --prune=now 2>/dev/null || true
      else
        gnice gc --quiet --auto 2>/dev/null || true
      fi
    else
      gnice gc --quiet --auto 2>/dev/null || true
    fi
    command -v git-lfs >/dev/null 2>&1 && lfsnice prune 2>/dev/null || true
  fi
fi
