#!/usr/bin/env bash
# auto-commit_test.sh — pins the STRUCTURAL tick subject of git-autosnapshot.  [v1]
#
# WHY: a deletion used to show as a bare "-1" in `git log --oneline`, so "when
# was X deleted?" needed a --name-status walk. Contract pinned here: a tick with
# 1..3 deletions names the deleted paths in the subject; >3 stays a count only
# (retention/rebuild mass deletes must not explode the subject); a long path is
# truncated so the subject stays bounded. Runs the REAL script on a temp store.
set -uo pipefail 2>/dev/null || true
HERE="$(cd "$(dirname "$0")" && pwd)"
AC="$HERE/../features/git-autosnapshot/auto-commit.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export AUTOSNAP_REPO="$TMP/ws" AUTOSNAP_GLOBAL_GC_LOCK="$TMP/gc.lock" AUTOSNAP_REASON_HINT="$TMP/none"
pass=0 fail=0
_ck() { # $1=label $2=grep -E pattern $3=1 must match / 0 must NOT match
  local hit=0; printf '%s' "$subj" | grep -qE -- "$2" && hit=1
  if [ "$hit" -eq "$3" ]; then echo "  ok   $1"; pass=$((pass+1))
  else echo "  FAIL $1 -> subject: $subj"; fail=$((fail+1)); fi
}
W="$AUTOSNAP_REPO"; mkdir -p "$W/lib" "$W/bulk"
GD="$W/.dinomem-snap.git"
git --git-dir="$GD" --work-tree="$W" init -q
tick() { bash "$AC" >/dev/null 2>&1; subj="$(git --git-dir="$GD" log -1 --format=%s)"; }
LONG="lib/$(printf 'd%.0s' $(seq 1 120))/x.ts"
mkdir -p "$W/$(dirname "$LONG")"
echo a > "$W/lib/preview.ts"; echo b > "$W/lib/keep.ts"; echo c > "$W/$LONG"
for i in 1 2 3 4 5; do echo "$i" > "$W/bulk/f$i.txt"; done
tick;                         _ck "baseline tick committed" "^auto-snapshot .*file\(s\)\)$" 1
rm "$W/lib/preview.ts"; tick; _ck "1 deletion names the path" "· -1 lib/preview\.ts$" 1
rm "$W/bulk/"*;          tick; _ck ">3 deletions stay a count" "· -5 bulk" 0
_ck ">3 deletions: no path list" "bulk/f1" 0
rm "$W/$LONG";           tick; _ck "long path truncated with ellipsis" "· -1 …d+/x\.ts$" 1
[ "${#subj}" -le 260 ] && { echo "  ok   subject bounded (${#subj} chars)"; pass=$((pass+1)); } \
  || { echo "  FAIL subject too long (${#subj})"; fail=$((fail+1)); }
echo "auto-commit_test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
