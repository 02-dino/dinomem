#!/usr/bin/env bash
# git_history_test.sh — pins the procedures/git_history.py RECALL CLI.  [v1]
#
# WHY: the CLI exists because an agent read only the MAIN repo's git log and
# reported "no history" for a file the snapshot store had tracked and recorded
# the deletion of. So the contract pinned here is: snap store answers FIRST
# (even when a plain .git also exists), deleted files are findable by name,
# --before-delete returns the pre-deletion bytes, -S pickaxe finds the text,
# and a non-repo fails OPEN (exit 1, "no match", no traceback).
set -uo pipefail 2>/dev/null || true
HERE="$(cd "$(dirname "$0")" && pwd)"
GH="$HERE/../procedures/git_history.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0 fail=0
_ck() { # $1=label $2=grep-pattern (on $out) $3=expected exit
  if printf '%s' "$out" | grep -q -- "$2" && [ "$rc" -eq "$3" ]; then
    echo "  ok   $1"; pass=$((pass+1))
  else
    echo "  FAIL $1 -> want /$2/ exit=$3, got exit=$rc:"; printf '%s\n' "$out" | head -5; fail=$((fail+1))
  fi
}
W="$TMP/ws"; mkdir -p "$W/app/lib"
# A plain .git with NO trace of the file: the trap the CLI must not fall into.
git -C "$W" init -q; git -C "$W" commit -q --allow-empty -m "manual"
SNAP="$W/.dinomem-snap.git"
s() { git --git-dir="$SNAP" --work-tree="$W" "$@"; }
s init -q
echo '.git/' > "$SNAP/info/exclude"
printf 'export function redactProse(x){return x}\n' > "$W/app/lib/preview.ts"
s add app/lib/preview.ts; GIT_COMMITTER_DATE="2026-11-20T10:00:00" s commit -q -m "tick 1"
printf 'export function redactProse(x){return "v2"}\n' > "$W/app/lib/preview.ts"
s add app/lib/preview.ts; GIT_COMMITTER_DATE="2026-11-22T10:00:00" s commit -q -m "tick 2"
rm "$W/app/lib/preview.ts"
s add -A app; GIT_COMMITTER_DATE="2026-11-25T11:03:00" s commit -q -m "tick 3"
DEL_SHA=$(s log -1 --format=%h)

run() { out="$(cd "$TMP" && python3 "$GH" --repo "$W" "$@" 2>&1)"; rc=$?; }
run find preview.ts --deleted;  _ck "find deleted file (snap store first)" "deleted-at $DEL_SHA" 0
_ck "find reports which store answered" "store: snap-store" 0
run find PREVIEW;               _ck "find is case-insensitive substring" "app/lib/preview.ts  \[DELETED\]" 0
run show app/lib/preview.ts --before-delete; _ck "show --before-delete = last content" 'return "v2"' 0
run show app/lib/preview.ts --at 2026-11-21; _ck "show --at date = content then" 'return x}' 0
run show app/lib/preview.ts;    _ck "show at HEAD of deleted file -> no match" "no match" 1
run grep redactProse;           _ck "grep pickaxe finds the commit" "A  app/lib/preview.ts" 0
run log app/lib/preview.ts;     _ck "log timeline incl. deletion" "D  app/lib/preview.ts" 0
run --json find preview;        _ck "--json output" '"store": "snap-store' 0
run diff app/lib/preview.ts --at 2026-11-21; _ck "diff historic -> now (file gone)" "^-export function redactProse(x){return x}" 0
run since 2026-11-21;          _ck "since DATE lists changes to now" "^D  app/lib/preview.ts" 0
_ck "since counts snapshots in between" "2 snapshot(s) since" 0
run since 2099-01-01;          _ck "since future date -> nothing changed" "0 path(s)" 0
run stores;                    _ck "stores lists snap store first" "^snap-store .*commits=3" 0
_ck "stores also lists the plain repo" "^git repo " 0
# Regression shape: file still present, changed since D -> real unified diff.
printf 'a\nb\n' > "$W/app/cfg.txt"; s add app/cfg.txt; GIT_COMMITTER_DATE="2026-11-26T09:00:00" s commit -q -m "tick 4"
printf 'a\nBROKEN\n' > "$W/app/cfg.txt"
run diff app/cfg.txt --at 2026-11-26; _ck "diff vs working tree shows the regression" "^+BROKEN" 0
run since 2026-11-26T08:00;    _ck "since includes uncommitted working-tree edits" "^A  app/cfg.txt" 0
# Fallback: no snap store -> the workspace's own git answers.
mkdir -p "$TMP/plain"; git -C "$TMP/plain" init -q
echo hi > "$TMP/plain/a.txt"; git -C "$TMP/plain" add a.txt; git -C "$TMP/plain" commit -q -m a
git -C "$TMP/plain" rm -q a.txt; git -C "$TMP/plain" commit -q -m rm
out="$(python3 "$GH" --repo "$TMP/plain" find a.txt --deleted 2>&1)"; rc=$?
_ck "fallback to plain git repo" "store: git repo" 0
# Fail-open on a non-repo.
mkdir -p "$TMP/nogit"
out="$(cd "$TMP/nogit" && GIT_CEILING_DIRECTORIES="$TMP" python3 "$GH" --repo "$TMP/nogit" find x 2>&1)"; rc=$?
_ck "non-repo fails open (exit 1, no traceback)" "no match. stores checked: none" 1
if printf '%s' "$out" | grep -q Traceback; then echo "  FAIL traceback on non-repo"; fail=$((fail+1)); fi
# Library API still works through the snap store (relative-path show fix).
out="$(cd "$TMP" && python3 -c "
import sys; sys.path.insert(0, '$HERE/../procedures'); import git_history as g
print('OK' if 'v2' in (g.content_at('$W', 'app/lib/preview.ts', '$DEL_SHA~1') or '') else 'BAD')" 2>&1)"; rc=$?
_ck "content_at via snap store from outside cwd" "^OK" 0
echo "git_history_test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
