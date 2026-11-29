#!/usr/bin/env bash
# dinomem git-autosnapshot — installer.
# Sets up a timer that auto-snapshots an OpenClaw git repo every N minutes.
# Idempotent. Prefers systemd timer; falls back to cron when systemd is absent.
#
# Usage:
#   bash install.sh [--repo DIR] [--interval-min N] [--max-mb N]
#                   [--retain-days N] [--no-lfs] [--force] [--dry-run] [--uninstall]
#
# Options:
#   --repo DIR        git repo to snapshot   (default: $OPENCLAW_HOME or ~/.openclaw)
#   --interval-min N  snapshot interval      (default: 15)
#   --max-mb N        per-file ceiling for auto-added NEW files (default: 10)
#   --retain-days N   granular-history window before old snapshots collapse (default: 30)
#   --no-lfs          skip git-lfs media tracking setup
#   --force           overwrite existing units/scripts
#   --dry-run         preview only, write nothing
#   --uninstall       remove timer/cron + units (keeps your commits & scripts)
#   --config-path P   openclaw.json to snapshot (secret-masked) into configs/openclaw.json
#                     (default: auto-resolved by resolve-config.sh; none found -> skipped)
#   --no-config-snapshot  opt out of the default config snapshot
#   --config-snapshot SRC:DST  explicit pair(s), repeatable; replaces the default
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${OPENCLAW_HOME:-$HOME/.openclaw}"
GIT_DIR=""          # isolated snapshot git-dir; default set after REPO resolves
INTERVAL_MIN=15
MAX_MB=10
RETAIN_DAYS=30
# ── git-lfs IS OFF, PERMANENTLY (2026-10-08) ─────────────────────────────────
# Was DO_LFS=1. LFS is what turned this CHANGELOG into an accidental BACKUP:
# auto-commit.sh's size guard deliberately EXEMPTED LFS-tracked paths, so every
# binary bypassed the ceiling and git-lfs kept a byte-exact copy forever in
# .dinomem-snap.git/lfs/objects.
#
# MEASURED on workspace-analyst: that store reached 11.33 GB, of which 11 GB was
# lfs/objects (473 blobs, largest ~0.59 GB). Verified exact duplicates -- an LFS
# object's filename IS the sha256 of its contents, and the two largest .mp4s in
# work/hype_video/ both hashed onto existing objects. Across all 19 dinomem
# workspaces: ~15.6 GB of duplicated media.
#
# Binaries are now IGNORED (gitignore.snippet) instead of tracked, which also
# makes the size guard absolute -- nothing can be exempted from it again.
# Owner, 2026-10-08: "it shld be auto changelog only ... no backup, no media".
#
# Kept as a variable (not deleted) so --no-lfs stays accepted and existing
# install commands/docs do not break. There is deliberately NO --lfs flag to
# turn it back on.
DO_LFS=0
FORCE=0
DRY_RUN=0
UNINSTALL=0
# --all-workspaces: PER-AGENT mode. Instead of one root-level snapshot that
# lumps every workspace into a single timer (where one busy agent's churn can
# wedge the snapshot for ALL agents), install a SEPARATE isolated timer +
# .dinomem-snap.git per OpenClaw workspace dir. This is the multi-agent-correct
# layout: each agent's rollback history is independent. Implemented as a loop
# that re-invokes THIS installer once per discovered workspace-* dir.
ALL_WORKSPACES=0
# --include-only <glob> (repeatable): SCOPE the snapshot to only these repo-
# relative pathspecs instead of the whole $REPO. Used for the root-level store
# that should cover ONLY agents/ + shared/ (which live outside any workspace),
# so its `git add` stays small and cannot lump the whole box into one snapshot.
# Empty = snapshot everything (original behavior).
INCLUDE_ONLY=()
# --config-snapshot <src:dst> (repeatable): capture a SECRET-MASKED copy of an
# OpenClaw config each tick. src = live config (often out-of-tree, e.g. a
# sibling instance's openclaw.json); dst = repo-relative path the snapshot store
# tracks. Redaction via config-redact.sh keeps structure/keys, masks secret
# values, so config undo-history is captured without versioning live credentials.
CONFIG_SNAPSHOT=()
# Config history is DEFAULT ON (2026-11-29): the flag existed since 2026-09 but
# nothing ever passed it, so no box got config history unless hand-configured
# via a systemd drop-in. Default src = resolve-config.sh <repo> (the openclaw.json
# whose agents.list[].workspace is this repo, incl. sibling ~/.openclaw-<id>
# profiles); --config-path overrides; --no-config-snapshot opts out; explicit
# --config-snapshot pairs replace the default (never added on top of it).
CONFIG_PATH=""
NO_CONFIG_SNAPSHOT=0
CONFIG_DST_DEFAULT="configs/openclaw.json"

while [ $# -gt 0 ]; do
  case "$1" in
    --repo)         REPO="$2"; shift 2 ;;
    --git-dir)      GIT_DIR="$2"; shift 2 ;;
    --interval-min) INTERVAL_MIN="$2"; shift 2 ;;
    --max-mb)       MAX_MB="$2"; shift 2 ;;
    --retain-days)  RETAIN_DAYS="$2"; shift 2 ;;
    --no-lfs)       DO_LFS=0; shift ;;
    --force)          FORCE=1; shift ;;
    --dry-run)        DRY_RUN=1; shift ;;
    --uninstall)      UNINSTALL=1; shift ;;
    --all-workspaces) ALL_WORKSPACES=1; shift ;;
    --include-only) INCLUDE_ONLY+=("$2"); shift 2 ;;
    --config-snapshot) CONFIG_SNAPSHOT+=("$2"); shift 2 ;;
    --config-path)     CONFIG_PATH="$2"; shift 2 ;;
    --no-config-snapshot) NO_CONFIG_SNAPSHOT=1; shift ;;
    -h|--help)      grep -E '^#( |$)' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

ok()   { printf '  \033[32m[ok]\033[0m   %s\n' "$*"; }
skip() { printf '  \033[33m[skip]\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m[warn]\033[0m %s\n' "$*"; }
fail() { printf '  \033[31m[fail]\033[0m %s\n' "$*"; exit 1; }
hr()   { printf '\033[1m== %s ==\033[0m\n' "$*"; }
plan() { printf '  \033[36m[plan]\033[0m %s\n' "$*"; }

REPO="$(cd "$REPO" 2>/dev/null && pwd || echo "$REPO")"

# ── PER-AGENT FAN-OUT (--all-workspaces) ─────────────────────────────────────
# Multi-agent-correct install: one isolated timer + .dinomem-snap.git PER
# workspace, instead of a single root snapshot that lumps every agent together
# (where one busy agent's churn wedges the snapshot for ALL of them). We keep
# the single-repo installer below as the primitive and just re-invoke it once
# per discovered workspace-* dir. Each sub-install derives its own SVC/GIT_DIR
# from its $REPO (REPO_TAG already makes units distinct), so they never collide.
# The root-level global timer, if present, should be uninstalled separately
# (bash install.sh --repo "$OPENCLAW_HOME" --uninstall) so churn stays isolated.
if [ "$ALL_WORKSPACES" = 1 ]; then
  hr "git-autosnapshot -> ALL workspaces under $REPO"
  _found=0
  for ws in "$REPO"/workspace-*/; do
    [ -d "$ws" ] || continue
    _found=1
    ws="${ws%/}"
    plan "install per-agent snapshot -> $ws"
    if [ "$DRY_RUN" = 1 ]; then
      if [ "$NO_CONFIG_SNAPSHOT" = 1 ]; then _cfg="off (--no-config-snapshot)"
      else _cfg="$(bash "$SELF_DIR/resolve-config.sh" "$ws" 2>/dev/null)" || _cfg=""
           _cfg="${_cfg:-none resolved (skipped)}"; fi
      ok "(dry-run) would install: --repo $ws  [config: $_cfg]"
      continue
    fi
    # Re-invoke THIS installer for one workspace. Pass through the same tunables;
    # drop --all-workspaces so the child does a normal single-repo install.
    # Config: each child RESOLVES its own config (per-workspace), so a box-wide
    # --config-path / --config-snapshot is NOT forwarded (it would point every
    # agent at one profile). Only the opt-out passes through.
    _pt=(); [ "$DO_LFS" = 0 ] && _pt+=(--no-lfs); [ "$FORCE" = 1 ] && _pt+=(--force)
    [ "$NO_CONFIG_SNAPSHOT" = 1 ] && _pt+=(--no-config-snapshot)
    bash "$SELF_DIR/install.sh" --repo "$ws" \
      --interval-min "$INTERVAL_MIN" --max-mb "$MAX_MB" --retain-days "$RETAIN_DAYS" \
      "${_pt[@]}" || warn "per-agent install failed for $ws (continuing)"
  done
  [ "$_found" = 0 ] && warn "no workspace-* dirs found under $REPO — nothing installed"
  ok "per-agent fan-out complete"
  exit 0
fi

# Isolated snapshot git-dir INSIDE the repo, but SEPARATE from any user .git.
# Files stay in place; only the object DB lives here. Never collides with the
# user's own $REPO/.git (which we never read or write).
[ -z "$GIT_DIR" ] && GIT_DIR="$REPO/.dinomem-snap.git"
# git addressing helper: isolated git-dir + repo as work-tree.
g() { git --git-dir="$GIT_DIR" --work-tree="$REPO" "$@"; }
UNIT_BASE="dinomem-autosnapshot"
# Distinct unit name per repo so multiple repos don't collide.
REPO_TAG="$(echo "$REPO" | tr -c 'a-zA-Z0-9' '-' | sed 's/--*/-/g;s/^-//;s/-$//')"
SVC="${UNIT_BASE}-${REPO_TAG}"
BIN_DIR="$REPO/scripts/git-autosnapshot"

echo
hr "git-autosnapshot -> $REPO"
[ "$DRY_RUN" = 1 ] && printf '\033[1;36m== DRY RUN — nothing will be written ==\033[0m\n'

# ── uninstall path ───────────────────────────────────────────────────────────
if [ "$UNINSTALL" = 1 ]; then
  hr "Uninstall"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now "${SVC}.timer" 2>/dev/null || true
    rm -f "/etc/systemd/system/${SVC}.timer" "/etc/systemd/system/${SVC}.service" 2>/dev/null || true
    systemctl daemon-reload 2>/dev/null || true
    ok "systemd timer removed (${SVC})"
  fi
  # cron fallback removal
  if crontab -l 2>/dev/null | grep -q "git-autosnapshot.*$REPO"; then
    crontab -l 2>/dev/null | grep -v "git-autosnapshot.*$REPO" | crontab - 2>/dev/null || true
    ok "cron entry removed"
  fi
  ok "Done. Snapshot store removed nothing; your files, commits, and any own repo are untouched."
  exit 0
fi

# ── pre-flight ───────────────────────────────────────────────────────────────
hr "Pre-flight"
# git is THE core dependency. Auto-install it (latest stable from the OS pkg
# manager, never a pinned version) the same way we handle git-lfs below and the
# main installer handles Python -- so the feature is self-provisioning instead of
# hard-failing. Detect -> attempt install -> only fail if it is STILL absent.
if ! command -v git >/dev/null 2>&1; then
  if [ "$DRY_RUN" = 1 ]; then
    plan "git not found -> attempt install via apt/brew/dnf/yum/apk/pacman (latest stable)"
  else
    warn "git not found -- attempting install (latest stable from your pkg manager)..."
    if command -v apt-get >/dev/null 2>&1; then
      apt-get update -q >/dev/null 2>&1 || true
      apt-get install -y git >/dev/null 2>&1 || true
    elif command -v brew >/dev/null 2>&1; then
      brew install git >/dev/null 2>&1 || true
    elif command -v dnf >/dev/null 2>&1; then
      dnf install -y git >/dev/null 2>&1 || true
    elif command -v yum >/dev/null 2>&1; then
      yum install -y git >/dev/null 2>&1 || true
    elif command -v apk >/dev/null 2>&1; then
      apk add git >/dev/null 2>&1 || true
    elif command -v pacman >/dev/null 2>&1; then
      pacman -S --noconfirm git >/dev/null 2>&1 || true
    fi
  fi
fi
if [ "$DRY_RUN" != 1 ]; then
  command -v git >/dev/null 2>&1 || fail "git not found and auto-install failed -- install git manually, then re-run."
  ok "git $(git --version | awk '{print $3}')"
fi
# Init the ISOLATED snapshot git-dir (NOT $REPO/.git). This is the whole point:
# the user's own repo, if any, is left completely untouched.
if [ ! -f "$GIT_DIR/HEAD" ]; then
  if [ "$DRY_RUN" = 1 ]; then
    plan "git init --separate-git-dir style snapshot store at $GIT_DIR (isolated; your own .git untouched)"
  else
    # PURE standalone git-dir. NOT --separate-git-dir (that would drop a gitlink
    # .git FILE into the tree and CONVERT an existing user repo). We create the
    # store in isolation and only ever address it via --git-dir/--work-tree, so
    # the user's own $REPO/.git (if any) is never read, written, or replaced.
    mkdir -p "$GIT_DIR"
    git --git-dir="$GIT_DIR" --work-tree="$REPO" init -q
    # Make the store bare-of-worktree-config safe: point it at the work-tree and
    # keep it from ever trying to check out into the tree.
    git --git-dir="$GIT_DIR" config core.worktree "$REPO" 2>/dev/null || true
    git --git-dir="$GIT_DIR" config core.bare false 2>/dev/null || true
    ok "isolated snapshot store initialized at $GIT_DIR (your own repo untouched)"
  fi
else
  ok "snapshot store present: $GIT_DIR"
fi
BRANCH="$(g symbolic-ref --short -q HEAD 2>/dev/null || echo main)"
ok "branch: $BRANCH"

# ── scale-friendly git config (safe, idempotent) ─────────────────────────────
hr "Scale config"
if [ "$DRY_RUN" = 1 ]; then
  plan "git config core.fsmonitor / core.untrackedcache / feature.manyFiles = true"
else
  g config core.untrackedcache true 2>/dev/null || true
  g config core.fsmonitor true 2>/dev/null || true
  g config feature.manyFiles true 2>/dev/null || true
  ok "fsmonitor + untrackedcache + manyFiles enabled (keeps staging fast at scale)"
fi

# ── copy scripts into the repo ───────────────────────────────────────────────
hr "Scripts"
if [ "$DRY_RUN" = 1 ]; then
  plan "install auto-commit.sh + git-retention.sh -> $BIN_DIR/"
else
  mkdir -p "$BIN_DIR"
  # ── CONTENT-COMPARED, NOT MERE-PRESENCE (fixed 2026-10-08) ────────────────
  #
  # This used to skip any script that already existed unless --force. Same
  # write-once bug as the ignore block below: these are dinomem-OWNED scripts,
  # not user-authored files, so "it exists" is not a reason to keep a stale
  # copy. Every shipped bugfix silently failed to deploy on upgrade.
  #
  # MEASURED 2026-10-08: the live copies had drifted into three versions
  # (12194 / 17138 / 26484 bytes) and a plain `install.sh` run reported
  # "[skip] auto-commit.sh (exists)" -- so the LFS-exemption removal did NOT
  # reach the running script, while the attribute/ignore half DID. A
  # half-applied migration, exactly the failure this project set out to fix.
  #
  # Now: identical content -> skip (idempotent, no churn). Different content ->
  # overwrite. --force is still honoured and still forces, it is just no longer
  # REQUIRED to ship a fix.
  for s in auto-commit.sh git-retention.sh dinomem-undo.sh rebuild-store.sh config-redact.sh; do
    if [ -f "$BIN_DIR/$s" ] && [ "$FORCE" = 0 ] && cmp -s "$SELF_DIR/$s" "$BIN_DIR/$s"; then
      skip "$s (already current)"
    else
      if [ -f "$BIN_DIR/$s" ] && [ "$FORCE" = 0 ]; then
        cp "$SELF_DIR/$s" "$BIN_DIR/$s" && chmod +x "$BIN_DIR/$s" && ok "$s (updated — live copy was stale)"
      else
        cp "$SELF_DIR/$s" "$BIN_DIR/$s" && chmod +x "$BIN_DIR/$s" && ok "$s"
      fi
    fi
  done
fi

# ── ignore rules go in the snapshot git-dir's OWN info/exclude ────────────────
# CRUCIAL for isolation: we do NOT drop a .gitignore into the user's working
# tree (that would pollute their repo and their diffs). The snapshot store's
# private info/exclude does the same job, invisible to the user and to any
# repo they run themselves.
hr "ignore rules (private to snapshot store)"
EXC="$GIT_DIR/info/exclude"
MARKER="# >>> dinomem git-autosnapshot ignores >>>"
END_MARKER="# <<< dinomem git-autosnapshot ignores <<<"
# ── CONTENT-VERSIONED, NOT MARKER-PRESENT (fixed 2026-10-08) ────────────────
#
# This used to `grep -qF "$MARKER"` and skip if found. That made the ignore block
# WRITE-ONCE: any later change to gitignore.snippet was silently never deployed,
# because the marker from the first install was still sitting there.
#
# It bit immediately and dangerously. Installing the LFS-removal onto
# workspace-webdev stripped the 23 filter=lfs rules (good) but skipped the new
# media globs (bad), leaving a state WORSE than before the fix: media was no
# longer routed to LFS *and* not ignored, so any file under AUTOSNAP_MAX_MB went
# straight into git history as a raw blob. A half-applied migration.
#
# So the block is now keyed to the snippet's CHECKSUM. Same content -> skip.
# Different content -> excise the old block between the markers and re-append.
# cksum is POSIX (unlike sha256sum/md5sum which vary across mac/busybox), and
# only needs to detect change, not resist attack.
SNIP_SUM="$(cksum < "$SELF_DIR/gitignore.snippet" 2>/dev/null | awk '{print $1}')"
VER_LINE="# dinomem-ignores-cksum: $SNIP_SUM"
if [ "$DRY_RUN" = 1 ]; then
  if grep -qF "$VER_LINE" "$EXC" 2>/dev/null; then
    plan "info/exclude already current (cksum $SNIP_SUM)"
  elif grep -qF "$MARKER" "$EXC" 2>/dev/null; then
    plan "REFRESH stale info/exclude block in $EXC (content changed)"
  else
    plan "append runtime-noise ignore block to $EXC (private; NOT the user's .gitignore)"
  fi
elif grep -qF "$VER_LINE" "$EXC" 2>/dev/null; then
  skip "info/exclude block (already current)"
else
  mkdir -p "$GIT_DIR/info" 2>/dev/null || true
  if grep -qF "$MARKER" "$EXC" 2>/dev/null; then
    # Excise the previous block so repeated installs cannot stack duplicates.
    # THE CKSUM LINE IS NOT IN THAT RANGE: it is appended AFTER the end marker
    # (see below), so the range above leaves it behind and each refresh adds one
    # more. Measured 2026-11-04 while refreshing all 20 stores on a fleet box --
    # every refreshed file would have carried N cksum lines after N refreshes.
    # Not cosmetic: the skip test is `grep -qF "$VER_LINE"`, so once a file
    # accumulates several, a snippet that is reverted to an EARLIER content hash
    # matches a leftover line and the refresh is skipped -- leaving the file
    # holding a DIFFERENT block than the cksum claims. Drop both together.
    sed -i -e "\|$MARKER|,\|$END_MARKER|d" -e '/^# dinomem-ignores-cksum: /d' "$EXC" 2>/dev/null || true
    ok "removed stale info/exclude block (was out of date)"
  fi
  cat "$SELF_DIR/gitignore.snippet" >> "$EXC"
  echo "$VER_LINE" >> "$EXC"
  ok "runtime-noise ignore block written to snapshot store (user's tree untouched)"
fi
# ── ATTRIBUTES: installed UNCONDITIONALLY, and git-lfs is NOT used ──────────
#
# This used to be two DO_LFS-gated blocks: one that apt/brew-installed git-lfs,
# and one that ran `git lfs install --local` + copied LFS media rules into
# $GIT_DIR/info/attributes.
#
# BOTH ARE GONE (2026-10-08). LFS is exactly what turned this CHANGELOG into an
# accidental BACKUP: auto-commit.sh's size guard deliberately EXEMPTED
# LFS-tracked paths, so every binary bypassed the ceiling and git-lfs kept a
# byte-exact copy of it forever under $GIT_DIR/lfs/objects.
#
# MEASURED on workspace-analyst: the snapshot store reached 11.33 GB, of which
# 11 GB was lfs/objects (473 blobs, largest ~0.59 GB). Verified as exact
# duplicates -- an LFS object's filename IS the sha256 of its contents, and the
# two largest .mp4 files in work/hype_video/ both hashed onto existing objects.
# Across all 19 dinomem workspaces that was ~15.6 GB of duplicated media.
#
# Binaries are now IGNORED via gitignore.snippet -> info/exclude (written above),
# which is both the fix and a stronger guarantee: with no lfs filter configured
# there is nothing left to exempt, so the size guard is absolute.
#
# The attributes file is STILL installed, because it now does something
# different and useful: declare the memory corpus as text (readable, line-based
# diffs) and the few remaining binary-ish paths as binary so git never tries to
# diff or mangle them. It carries NO filter=lfs rules.
#
# Installed unconditionally -- it no longer depends on git-lfs being present, and
# gating it behind DO_LFS would have made it dead code the moment DO_LFS went 0.
ATTR="$GIT_DIR/info/attributes"
if grep -qF 'dinomem git-autosnapshot' "$ATTR" 2>/dev/null; then
  skip "info/attributes (already present)"
else
  if [ "$DRY_RUN" = 1 ]; then
    plan "write info/attributes (text/binary rules, no lfs)"
  else
    mkdir -p "$(dirname "$ATTR")"
    {
      echo "# >>> dinomem git-autosnapshot attributes >>>"
      cat "$SELF_DIR/gitattributes.template"
      echo "# <<< dinomem git-autosnapshot attributes <<<"
    } >> "$ATTR"
    ok "info/attributes written (no git-lfs)"
  fi
fi

# MIGRATION: a store installed before 2026-10-08 still has lfs filter config and
# the old LFS attribute rules. Strip them so this install actually changes
# behaviour instead of leaving the old media pipeline live underneath.
if [ "$DRY_RUN" = 1 ]; then
  plan "strip any legacy git-lfs config/attributes from existing store"
else
  g config --remove-section filter.lfs 2>/dev/null || true
  g config --unset-all lfs.repositoryformatversion 2>/dev/null || true
  if [ -f "$ATTR" ] && grep -q 'filter=lfs' "$ATTR" 2>/dev/null; then
    sed -i '/filter=lfs/d' "$ATTR" 2>/dev/null || true
    ok "stripped legacy filter=lfs rules from info/attributes"
  fi
fi

# ── scheduler: systemd timer preferred, cron fallback ────────────────────────
hr "Scheduler (every ${INTERVAL_MIN} min)"
# --include-only globs -> a single space-joined AUTOSNAP_INCLUDE_ONLY env value
# (auto-commit.sh splits on whitespace into pathspecs). Empty when unset, so the
# default whole-repo behavior is untouched. Globs here must not contain spaces.
INCLUDE_ONLY_ENV=""
if [ "${#INCLUDE_ONLY[@]}" -gt 0 ]; then
  INCLUDE_ONLY_ENV="${INCLUDE_ONLY[*]}"
fi
# Base env (no spaces in any value here). AUTOSNAP_INCLUDE_ONLY is space-separated
# globs (e.g. "agents/** shared/**") so it MUST be quoted wherever it lands, or
# the scheduler splits it into separate tokens and only the first glob survives
# (observed: scoped root store fell back to whole-repo, tracking (root) not
# agents/+shared/). systemd Environment= and cron get it as its OWN quoted var.
ENVLINE="AUTOSNAP_REPO=$REPO AUTOSNAP_GIT_DIR=$GIT_DIR AUTOSNAP_MAX_MB=$MAX_MB AUTOSNAP_RETAIN_DAYS=$RETAIN_DAYS AUTOSNAP_BRANCH=$BRANCH"
# --config-snapshot pairs -> a single space-joined AUTOSNAP_CONFIG_SNAPSHOT env
# value (auto-commit.sh splits on whitespace into src:dst pairs). Default (no
# --config-snapshot) = ONE pair <resolved openclaw.json>:configs/openclaw.json.
CONFIG_SNAPSHOT_ENV=""
if [ "$NO_CONFIG_SNAPSHOT" = 1 ]; then
  skip "config snapshot (--no-config-snapshot)"
elif [ "${#CONFIG_SNAPSHOT[@]}" -gt 0 ]; then
  CONFIG_SNAPSHOT_ENV="${CONFIG_SNAPSHOT[*]}"
elif [ "${#INCLUDE_ONLY[@]}" -gt 0 ] && [ -z "$CONFIG_PATH" ]; then
  # A scoped store (e.g. root agents/**+shared/**) tracks only its pathspecs, so
  # a default configs/openclaw.json would be written but never committed.
  skip "config snapshot (scoped --include-only store; pass --config-path to force)"
else
  _cfg_src="$CONFIG_PATH"
  [ -z "$_cfg_src" ] && _cfg_src="$(bash "$SELF_DIR/resolve-config.sh" "$REPO" 2>/dev/null)" || true
  if [ -n "$_cfg_src" ] && [ -f "$_cfg_src" ]; then
    CONFIG_SNAPSHOT_ENV="$(cd "$(dirname "$_cfg_src")" && pwd)/$(basename "$_cfg_src"):$CONFIG_DST_DEFAULT"
    ok "config snapshot: $_cfg_src -> $CONFIG_DST_DEFAULT (secret-masked)"
  elif [ -n "$CONFIG_PATH" ]; then
    warn "--config-path $CONFIG_PATH not found — config snapshot skipped"
  else
    skip "config snapshot (no openclaw.json claims $REPO; pass --config-path)"
  fi
fi
[ "$DRY_RUN" = 1 ] && plan "AUTOSNAP_CONFIG_SNAPSHOT=${CONFIG_SNAPSHOT_ENV:-<unset>}"
ENV_CFG_SYSTEMD=""
[ -n "$CONFIG_SNAPSHOT_ENV" ] && ENV_CFG_SYSTEMD=$'\n'"Environment=\"AUTOSNAP_CONFIG_SNAPSHOT=$CONFIG_SNAPSHOT_ENV\""
ENV_CFG_CRON=""
[ -n "$CONFIG_SNAPSHOT_ENV" ] && ENV_CFG_CRON=" AUTOSNAP_CONFIG_SNAPSHOT='$CONFIG_SNAPSHOT_ENV'"
# systemd: separate quoted Environment= line (a single Environment= can't safely
# hold a space-containing value inline among other bare KEY=VAL pairs).
ENV_INCLUDE_SYSTEMD=""
[ -n "$INCLUDE_ONLY_ENV" ] && ENV_INCLUDE_SYSTEMD=$'\n'"Environment=\"AUTOSNAP_INCLUDE_ONLY=$INCLUDE_ONLY_ENV\""
# cron: append as a quoted assignment so the shell keeps the globs as ONE value.
ENV_INCLUDE_CRON=""
[ -n "$INCLUDE_ONLY_ENV" ] && ENV_INCLUDE_CRON=" AUTOSNAP_INCLUDE_ONLY='$INCLUDE_ONLY_ENV'"
# ── deterministic per-repo stagger ───────────────────────────────────────────
# WHY: every timer used OnBootSec=5min + OnUnitActiveSec=Nmin with NO per-repo
# phase offset, so all timers installed near the same moment (boot/install) end
# up PHASE-LOCKED — their N-min cycles tick together. On a box with many
# workspaces that means K timers fire in the same minute, K concurrent git
# scans, load spikes (observed: load 21 with ~8 ticks in 6 min). RandomizedDelaySec
# alone is only jitter (re-rolled each cycle, can still collide). The real fix is
# a FIXED, UNIQUE offset per repo so ticks spread evenly across the window.
#
# Derive the offset DETERMINISTICALLY from REPO_TAG (stable hash) -> 0..(interval-1)
# minutes + 0..59 seconds. Same repo => same offset forever (idempotent across
# reinstalls); different repos => scattered across the whole window. We add it to
# OnBootSec (so the initial fire is already phased) and keep a small
# RandomizedDelaySec as a secondary de-clump. This needs no central coordinator —
# each install self-assigns its slot from its own path.
# Hash the repo tag to a stable integer, then map to a phase offset in SECONDS
# across the FULL window (0..interval*60-1). Spreading in seconds (not whole
# minutes) avoids minute-bucket clumping: even if two hashes share a minute they
# land seconds apart. cksum is POSIX, stable, and dependency-free.
_hash="$(printf '%s' "$REPO_TAG" | cksum | cut -d' ' -f1)"
_window_s=$(( INTERVAL_MIN * 60 ))
STAGGER_S=$(( _hash % _window_s ))               # 0..(interval*60-1) seconds
STAGGER_MIN=$(( STAGGER_S / 60 ))
STAGGER_SEC=$(( STAGGER_S % 60 ))
BOOT_OFFSET_S=$(( 300 + STAGGER_S ))             # 5min base + phase offset
if command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ] && [ -w /etc/systemd/system ]; then
  if [ "$DRY_RUN" = 1 ]; then
    plan "write /etc/systemd/system/${SVC}.{service,timer} + enable --now (stagger offset ${STAGGER_MIN}m${STAGGER_SEC}s)"
    [ -f "/etc/systemd/system/${SVC}.service.d/config-snapshot.conf" ] && \
      plan "remove legacy drop-in ${SVC}.service.d/config-snapshot.conf (value now lives in the unit)"
  else
    cat > "/etc/systemd/system/${SVC}.service" <<EOF
[Unit]
Description=dinomem git auto-snapshot for ${REPO}
After=network.target

[Service]
Type=oneshot
Environment=${ENVLINE}${ENV_INCLUDE_SYSTEMD}${ENV_CFG_SYSTEMD}
ExecStart=${BIN_DIR}/auto-commit.sh
# ── RESOURCE CEILING — the OUTER kill-switch the script cannot provide ──────
# gto() bounds the SCANS, but housekeeping (gc/repack/lfs prune) has no
# in-script timeout: git-lfs-prune walks all history via git-log-G and can
# wedge. A oneshot with no TimeoutStartSec inherits systemd's infinity, so a
# wedged tick stays ACTIVATING FOREVER and that store's timer never fires again.
# NOTE: no backticks in this block -- the heredoc is unquoted (<<EOF), so a
# backtick here would be COMMAND-SUBSTITUTED into the generated unit file.
# MEASURED 2026-11-03, 20-store box: 5 units stuck, 16 git procs, load 33 on 8
# cores. MemoryMax stops a runaway repack OOM-killing the gateway (the kernel
# picks the biggest proc — the gateway, not this niced tick). Nice/IOSchedulingClass
# mirror the in-script gnice(). These live HERE, not in a drop-in: per-host
# drop-ins drift (observed: 4 of 20 units silently had no cap at all).
TimeoutStartSec=900
TimeoutStopSec=60
MemoryMax=1536M
MemoryHigh=1280M
MemorySwapMax=256M
OOMPolicy=stop
Nice=19
IOSchedulingClass=idle
EOF
    cat > "/etc/systemd/system/${SVC}.timer" <<EOF
[Unit]
Description=Run dinomem git auto-snapshot every ${INTERVAL_MIN} min (${REPO})

[Timer]
# Deterministic per-repo phase offset (see stagger derivation above): keeps the
# ${INTERVAL_MIN}min cadence but shifts THIS repo's tick to its own slot so many
# workspaces don't fire simultaneously. RandomizedDelaySec is a secondary smear.
OnBootSec=${BOOT_OFFSET_S}
OnUnitActiveSec=${INTERVAL_MIN}min
RandomizedDelaySec=45
Persistent=true

[Install]
WantedBy=timers.target
EOF
    # Remove any stale hand-written stagger.conf drop-in from earlier band-aid
    # attempts — the offset now lives in the unit itself, a leftover drop-in
    # would just re-introduce conflicting OnUnitActiveSec lines.
    rm -f "/etc/systemd/system/${SVC}.timer.d/stagger.conf" 2>/dev/null || true
    # Same idea for a hand-written config-snapshot.conf drop-in (boxes configured
    # before config history was default-on). A drop-in's Environment= silently
    # WINS over the unit's, so leaving it would freeze the old value and make
    # --config-path / --no-config-snapshot no-ops. The unit is now the one source.
    rm -f "/etc/systemd/system/${SVC}.service.d/config-snapshot.conf" 2>/dev/null || true
    rmdir "/etc/systemd/system/${SVC}.service.d" 2>/dev/null || true
    rmdir "/etc/systemd/system/${SVC}.timer.d" 2>/dev/null || true
    systemctl daemon-reload
    systemctl enable --now "${SVC}.timer" >/dev/null 2>&1
    ok "systemd timer active (${SVC}.timer, every ${INTERVAL_MIN}min, +${STAGGER_MIN}m${STAGGER_SEC}s stagger)"
  fi
else
  # cron fallback
  CRON_LINE="*/${INTERVAL_MIN} * * * * ${ENVLINE}${ENV_INCLUDE_CRON}${ENV_CFG_CRON} ${BIN_DIR}/auto-commit.sh >> ${REPO}/logs/git-autosnapshot.log 2>&1  # git-autosnapshot ${REPO}"
  if [ "$DRY_RUN" = 1 ]; then
    plan "register cron: $CRON_LINE"
  elif ! command -v crontab >/dev/null 2>&1; then
    warn "NO SCHEDULER: neither systemd nor crontab available. Scripts installed but nothing"
    warn "will run them automatically. Wire ${BIN_DIR}/auto-commit.sh into your own scheduler,"
    warn "e.g. run every ${INTERVAL_MIN}min with: ${ENVLINE} ${BIN_DIR}/auto-commit.sh"
  elif crontab -l 2>/dev/null | grep -q "git-autosnapshot.*$REPO"; then
    skip "cron entry (exists)"
  else
    { crontab -l 2>/dev/null; echo "$CRON_LINE"; } | crontab -
    ok "cron entry registered (systemd unavailable, using crontab)"
  fi
fi

# ── first snapshot ───────────────────────────────────────────────────────────
# (2b) NON-BLOCKING first snapshot. On a big/busy repo the very first `git add`
# can take minutes (13k+ files observed). When THIS installer is invoked as a
# sub-step of a larger installer (dinomem base/neuron), a synchronous first
# snapshot HANGS the whole install before it reaches later stages (AGENTS.md
# wiring). So we run it in the BACKGROUND with a hard timeout: the scheduled
# timer/cron will take the first real snapshot on its next tick anyway, so a
# missed/slow initial run is harmless. AUTOSNAP_FIRST_SNAPSHOT_SYNC=1 forces the
# old blocking behavior (e.g. for a standalone interactive install that wants to
# confirm the first snapshot before exiting).
if [ "$DRY_RUN" != 1 ]; then
  hr "First snapshot"
  _FS_TIMEOUT="${AUTOSNAP_FIRST_SNAPSHOT_TIMEOUT_S:-90}"
  _run_first_snapshot() {
    # Export the env in the function body so a space-containing value
    # (AUTOSNAP_INCLUDE_ONLY="agents/** shared/**") keeps its quoting. The old
    # inline `${INCLUDE_ONLY_ENV:+AUTOSNAP_INCLUDE_ONLY="$INCLUDE_ONLY_ENV"}`
    # prefix dropped the quotes on expansion, so `shared/**` was parsed as a
    # COMMAND (observed: "AUTOSNAP_INCLUDE_ONLY=agents/** shared/**: No such
    # file or directory" -> first snapshot failed, scoped root store empty).
    export AUTOSNAP_REPO="$REPO" AUTOSNAP_GIT_DIR="$GIT_DIR" AUTOSNAP_MAX_MB="$MAX_MB" \
           AUTOSNAP_RETAIN_DAYS="$RETAIN_DAYS" AUTOSNAP_BRANCH="$BRANCH"
    [ -n "$INCLUDE_ONLY_ENV" ] && export AUTOSNAP_INCLUDE_ONLY="$INCLUDE_ONLY_ENV"
    if command -v timeout >/dev/null 2>&1; then
      timeout "$_FS_TIMEOUT" "$BIN_DIR/auto-commit.sh"
    else
      "$BIN_DIR/auto-commit.sh"
    fi
  }
  if [ "${AUTOSNAP_FIRST_SNAPSHOT_SYNC:-0}" = 1 ]; then
    # Blocking (opt-in): wait for the first snapshot, still bounded by timeout.
    _run_first_snapshot && ok "initial snapshot run complete" \
      || warn "initial snapshot returned non-zero/timed out (check logs/git-autosnapshot.log; the timer will retry)"
  else
    # Default: fire-and-forget so a slow first `git add` can't stall the caller.
    ( _run_first_snapshot >> "$REPO/logs/git-autosnapshot.log" 2>&1 ) &
    ok "initial snapshot dispatched in background (timer will also snapshot on next tick; set AUTOSNAP_FIRST_SNAPSHOT_SYNC=1 to block)"
  fi

  # Safety net (defense-in-depth): the snapshot store object DB lives INSIDE the
  # work-tree. info/exclude is written BEFORE the first snapshot so its internals
  # never get tracked -- but a hand-init, a reordered future edit, or a
  # pre-existing store could slip them into the index. Once tracked, git ignore
  # rules can't retroactively untrack them, and every tick would then see git
  # internals as churn (a self-committing loop). This explicitly untracks any
  # store internals that reached the index, so the invariant holds regardless of
  # how the store was created. No-op on a clean install.
  if git --git-dir="$GIT_DIR" --work-tree="$REPO" ls-files -- '.dinomem-snap.git/' 2>/dev/null | grep -q .; then
    git --git-dir="$GIT_DIR" --work-tree="$REPO" rm -r --cached --quiet -- '.dinomem-snap.git' 2>/dev/null || true
    git --git-dir="$GIT_DIR" --work-tree="$REPO" commit --quiet \
      -m "chore: untrack snapshot store internals (self-ignore safety net)" 2>/dev/null || true
    ok "untracked snapshot-store internals from index (self-tracking guard)"
  fi
fi

echo
ok "git-autosnapshot installed. Snapshots every ${INTERVAL_MIN}min, disk-aware cleanup, ${RETAIN_DAYS}d retention."
echo "  Logs:      $REPO/logs/git-autosnapshot.log"
echo "  Uninstall: bash $SELF_DIR/install.sh --repo $REPO --uninstall"
