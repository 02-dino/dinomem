#!/usr/bin/env python3
"""
git_history.py — git-backed history helper for dinomem (base-owned, shared).

WHY
  Several dinomem/neuron components independently hand-roll version control:
    - _memory_diff.py       : audit log of add/update/delete + before/after
    - resolve_done_notes.py : snapshot-before-delete recoverability
    - memory_retention.py   : age via filename (mtime unreliable)
  When the git-autosnapshot feature is active, git ALREADY captures all of this,
  byte-exact + timestamped + truly reversible. This helper exposes that git truth
  through a tiny stable API so those consumers can be BACKED by git instead of
  each reinventing it — while degrading cleanly to their old behavior when git is
  absent.

DESIGN CONSTRAINTS (dinomem philosophy)
  - stdlib ONLY (subprocess) — no new pip deps.
  - GIT-OPTIONAL / FAIL-OPEN: every public call returns a benign default (None /
    [] / False) if git is missing, the dir isn't a repo, or any git call errors.
    A caller can ALWAYS fall back to its non-git path. This helper NEVER raises to
    the caller and NEVER mutates the repo (all reads; the one write path,
    restore(), only ever `git checkout`s a path the caller explicitly asked for).
  - SCOPE-BOUNDED, NOT TIME-BOUNDED: the snapshot store keeps every tick (no
    rolling window; measured 2026-11-29: analyst store granular back to its
    2026-10-08 rebuild). git-retention.sh collapses old ticks ONLY as emergency
    housekeeping when disk >= 80%. The real limit is SCOPE: a curated text set
    (store's info/exclude; files > 10 MB skipped) -> "not in snap" = check the
    next store, not "too old".
"""
import os
import subprocess
from datetime import datetime, timezone

# Per-call git timeout (seconds) so a wedged git can never hang a cron.
_GIT_TIMEOUT = float(os.environ.get("DINOMEM_GIT_TIMEOUT", "8") or "8")

# Cache repo-availability per top-level dir so we don't re-probe every call.
_repo_cache = {}


# Cache the resolved git base args (isolated git-dir vs plain -C) per repo.
_gitbase_cache = {}

# Isolated snapshot store: git-autosnapshot keeps its object DB in a SEPARATE
# git-dir INSIDE the repo (default name below) so it never collides with a
# user's own <repo>/.git. When that dir is present we address git via
# --git-dir/--work-tree; otherwise fall back to the classic in-tree -C form.
# Overridable via DINOMEM_SNAP_GITDIR (dir name or absolute path).
_SNAP_GITDIR_NAME = os.environ.get("DINOMEM_SNAP_GITDIR", ".dinomem-snap.git")

def _git_base(repo):
    """Leading git args addressing THIS repo's history.
    Prefers the isolated snapshot git-dir (<repo>/.dinomem-snap.git +
    --work-tree=<repo>) when it exists; else classic -C <repo>. Cached.
    Fail-open: on any doubt, returns the classic -C form.
    """
    key = str(repo)
    if key in _gitbase_cache:
        return _gitbase_cache[key]
    base = ["-C", str(repo)]
    try:
        gd_path = _snap_gitdir(repo)
        if gd_path:
            # -C first: `<rev>:./path` (content_at) resolves against the work
            # tree only when git's cwd is inside it; without -C it died with
            # "relative path syntax can't be used outside working tree".
            base = ["-C", str(repo), "--git-dir", gd_path,
                    "--work-tree", os.path.abspath(str(repo))]
    except Exception:
        base = ["-C", str(repo)]
    _gitbase_cache[key] = base
    return base
def _snap_gitdir(repo):
    """Absolute path of <repo>'s snapshot git-dir, or None (HEAD-file probe)."""
    gd = _SNAP_GITDIR_NAME
    gd_path = os.path.abspath(gd if os.path.isabs(gd) else os.path.join(str(repo), gd))
    return gd_path if os.path.isfile(os.path.join(gd_path, "HEAD")) else None

def _run(repo, args, timeout=None, base=None):
    """Run `git -C <repo> <args>`; return stdout str on success, else None.
    `base` overrides the store-addressing args (the CLI walks several stores).
    Fail-open: any error (missing git, non-repo, timeout, non-zero exit) -> None.
    """
    try:
        p = subprocess.run(
            ["git"] + (base or _git_base(repo)) + list(args),
            capture_output=True, text=True,
            timeout=timeout or _GIT_TIMEOUT,
        )
        if p.returncode != 0:
            return None
        return p.stdout
    except Exception:
        return None


def available(repo):
    """True if git exists AND <repo> is inside a git work tree. Cached."""
    key = str(repo)
    if key in _repo_cache:
        return _repo_cache[key]
    out = _run(repo, ["rev-parse", "--is-inside-work-tree"])
    ok = (out is not None and out.strip() == "true")
    _repo_cache[key] = ok
    return ok


def _repo_root(repo):
    """Absolute work-tree root, or None."""
    out = _run(repo, ["rev-parse", "--show-toplevel"])
    return out.strip() if out else None


# ─────────────────────────────────────────────────────────────────────────────
# Public API — every function is FAIL-OPEN (benign default on any failure) and
# READ-ONLY except restore(). Consumers use these as an ADDITIVE second source;
# they must keep their existing non-git behavior as the primary/fallback path.
# ─────────────────────────────────────────────────────────────────────────────

def file_first_seen(repo, path):
    """UTC datetime a file first entered git history, or None.
    Uses --follow so renames are traced. If history was collapsed (a store
    rebuild, or disk-pressure retention), this reflects the earliest RETAINED commit, not the
    true origin — callers needing absolute origin must not rely on this alone.
    """
    if not available(repo):
        return None
    out = _run(repo, ["log", "--follow", "--diff-filter=A", "--format=%ct",
                      "--", str(path)])
    if not out:
        # No add-commit found (e.g. collapsed baseline) -> fall back to oldest
        # commit touching the path at all.
        out = _run(repo, ["log", "--follow", "--format=%ct", "--", str(path)])
    if not out:
        return None
    epochs = [int(x) for x in out.split() if x.strip().isdigit()]
    if not epochs:
        return None
    return datetime.fromtimestamp(min(epochs), tz=timezone.utc)


def file_last_touched(repo, path):
    """UTC datetime a file was last modified in git history, or None."""
    if not available(repo):
        return None
    out = _run(repo, ["log", "-1", "--format=%ct", "--", str(path)])
    if not out or not out.strip().isdigit():
        return None
    return datetime.fromtimestamp(int(out.strip()), tz=timezone.utc)


def commit_count(repo, path):
    """How many commits touched a path (a recurrence/reinforcement signal).
    0 on any failure. Bounded by the store's start (rebuild baseline).
    """
    if not available(repo):
        return 0
    out = _run(repo, ["rev-list", "--count", "HEAD", "--", str(path)])
    try:
        return int((out or "0").strip())
    except Exception:
        return 0


def content_at(repo, path, ref="HEAD"):
    """File content at a given ref (default last commit), or None.
    Useful as an ADDITIONAL recovery source (e.g. a note about to be deleted).
    """
    if not available(repo):
        return None
    return _run(repo, ["show", f"{ref}:./{path}"])


def diff_since(repo, ref="HEAD~1", pathspec=None):
    """Name-status diff (A/M/D + path) since ref, as a list of dicts.
    Returns [] on any failure. Cross-reference / enrichment ONLY — callers keep
    their own change-tracking as authoritative.
    """
    if not available(repo):
        return []
    args = ["diff", "--name-status", ref]
    if pathspec:
        args += ["--", str(pathspec)]
    out = _run(repo, args)
    if out is None:
        return []
    changes = []
    for line in out.splitlines():
        parts = line.split("\t")
        if len(parts) >= 2:
            code = parts[0].strip()[:1]  # A/M/D (or R# -> take first char)
            changes.append({"status": code, "path": parts[-1].strip()})
    return changes


def restore(repo, path, ref="HEAD"):
    """ADDITIONAL recovery option: restore a path from a ref via `git checkout`.
    The ONLY write path in this module, and only ever the caller-named path.
    Returns True on success, False otherwise. Callers must treat this as a
    supplementary recovery aid, never the sole safety mechanism.
    """
    if not available(repo):
        return False
    out = _run(repo, ["checkout", ref, "--", str(path)])
    return out is not None
# ─────────────────────────────────────────────────────────────────────────────
# CLI — history RECALL for an agent (read-only; restore stays in backup-restore).
# WHY: an agent that needed a deleted file ran `git log` in the MAIN repo (last
# manual commit days old) and told the owner "no history exists", while the
# snapshot store held a 15-min tick of the file and the exact deletion commit.
# So every command asks the SNAP STORE FIRST, falls back to the workspace's own
# git repo, and always prints which store answered + which were tried — "not
# found" is only ever a statement about the stores listed.
# Gotchas: tick subjects are structural, so deletions are found via
# --name-status, never by reading subjects; a path can be deleted, re-added by a
# rebuild tick, and deleted again -> every deletion is reported, not just one.
# ─────────────────────────────────────────────────────────────────────────────
_CLI_TIMEOUT = float(os.environ.get("DINOMEM_GIT_CLI_TIMEOUT", "180") or "180")
_REC = "\x1e"
def _stores(repo):
    """[(label, base_args)] snap store first, then the repo's own git (if any)."""
    repo = os.path.abspath(str(repo))
    stores = []
    snap = _snap_gitdir(repo)
    if snap:
        stores.append((f"snap-store {snap}",
                       ["-C", repo, "--git-dir", snap, "--work-tree", repo]))
    top = _run(repo, ["rev-parse", "--show-toplevel"], base=["-C", repo])
    if top:
        stores.append((f"git repo {top.strip()}", ["-C", repo]))
    return stores
def _when(ct):
    return datetime.fromtimestamp(int(ct)).astimezone().strftime("%Y-%m-%d %H:%M %Z")
def _log_events(base, args):
    """Parse `git log --name-status` into [{sha, ct, date, subject, status, path}]
    (newest first). --relative keeps paths repo-relative even when the fallback
    repo's toplevel is a parent dir. None = git failed (vs [] = no match)."""
    out = _run(None, ["log", "--relative", "--no-renames", "--name-status",
                      f"--format={_REC}%h%x09%ct%x09%s"] + args,
               timeout=_CLI_TIMEOUT, base=base)
    if out is None:
        return None
    ev = []
    for rec in out.split(_REC)[1:]:
        lines = rec.strip("\n").split("\n")
        head = lines[0].split("\t", 2)
        if len(head) < 2 or not head[1].isdigit():
            continue
        for ln in lines[1:]:
            parts = ln.split("\t")
            if len(parts) >= 2 and parts[0]:
                ev.append({"sha": head[0], "ct": int(head[1]), "date": _when(head[1]),
                           "subject": head[2] if len(head) > 2 else "",
                           "status": parts[0][:1], "path": parts[-1]})
    return ev
def _pathspec(pat):
    """name / substring / glob -> case-insensitive glob pathspec at any depth."""
    if not any(c in pat for c in "*?["):
        pat = f"*{pat}*"
    return f":(glob,icase)**/{pat}"
def _first_hit(repo, fn):
    """Run fn(base) per store in order; first non-empty result wins."""
    tried = []
    for label, base in _stores(repo):
        tried.append(label)
        res = fn(base)
        if res:
            return label, res, tried
    return None, None, tried
def cli_find(repo, pat, deleted_only=False):
    def q(base):
        ev = _log_events(base, ["--", _pathspec(pat)]) or []
        by = {}
        for e in reversed(ev):  # oldest -> newest
            p = by.setdefault(e["path"], {"path": e["path"], "first_seen": e,
                                          "changes": 0, "deletions": []})
            p["changes"] += 1
            p["last_event"] = e
            if e["status"] == "D":
                p["deletions"].append(e)
        rows = []
        for p in by.values():
            p["deleted"] = p["last_event"]["status"] == "D"
            if deleted_only and not p["deleted"]:
                continue
            rows.append(p)
        return sorted(rows, key=lambda r: -r["last_event"]["ct"])
    return _first_hit(repo, q)
def cli_log(repo, path, n=30):
    return _first_hit(repo, lambda base: _log_events(base, ["-n", str(n), "--", path]))
def cli_grep(repo, text, path=None, n=20):
    args = ["-S", text, "-n", str(n)] + (["--", path] if path else [])
    return _first_hit(repo, lambda base: _log_events(base, args))
def _resolve_ref(base, path=None, at=None, sha=None, before_delete=False, day_end=True):
    """Pick the commit a question is about -> (ref, human note) or (None, None).
    at: YYYY-MM-DD[THH:MM] or any git date ("3 hours ago", "today"); a bare date
    means END of that day for show/diff (state as of D) but START of it for
    `since` (changes during D) -- git's approxidate would otherwise borrow the
    current wall-clock time-of-day."""
    if before_delete:
        ev = _log_events(base, ["--diff-filter=D", "-n", "1", "--", path]) if path else None
        if not ev:
            return None, None
        return ev[0]["sha"] + "~1", f"parent of deletion {ev[0]['sha']} ({ev[0]['date']})"
    if at:
        if at in ("today", "yesterday"):
            at = datetime.now().astimezone().strftime("%Y-%m-%d") if at == "today" else \
                datetime.fromtimestamp(datetime.now().timestamp() - 86400).strftime("%Y-%m-%d")
        when = at.replace("T", " ")
        if len(at) == 10 and at[4] == "-":
            when += " 23:59:59" if day_end else " 00:00:00"
        r = _run(None, ["rev-list", "-1", "--before=" + when, "HEAD"],
                 timeout=_CLI_TIMEOUT, base=base)
        if not r or not r.strip():
            return None, None
        return r.strip(), f"last snapshot {'at/before' if day_end else 'before start of'} {at}"
    if sha:
        return sha, f"sha {sha}"
    return "HEAD", "HEAD"
def _ref_meta(base, ref):
    meta = _run(None, ["log", "-1", "--format=%h%x09%ct", ref], base=base) or ""
    h, _, ct = meta.strip().partition("\t")
    return h, (_when(ct) if ct.isdigit() else "")
def cli_show(repo, path, at=None, sha=None, before_delete=False):
    """-> (store, {sha, date, ref_note, content}, tried)."""
    def q(base):
        ref, note = _resolve_ref(base, path, at, sha, before_delete)
        if not ref:
            return None
        content = _run(None, ["show", f"{ref}:./{path}"], timeout=_CLI_TIMEOUT, base=base)
        if content is None:
            return None
        h, d = _ref_meta(base, ref)
        return {"sha": h, "date": d, "ref_note": note, "content": content}
    return _first_hit(repo, q)
def cli_diff(repo, path, at=None, sha=None, before_delete=False):
    """Unified diff: historic version (ref) -> CURRENT working tree. The
    regression question "what changed since it last worked?". Empty diff =
    identical (reported as such, not as "no match")."""
    def q(base):
        ref, note = _resolve_ref(base, path, at, sha, before_delete)
        if not ref or _run(None, ["cat-file", "-e", f"{ref}:./{path}"], base=base) is None:
            return None
        out = _run(None, ["diff", ref, "--", path], timeout=_CLI_TIMEOUT, base=base)
        if out is None:
            return None
        if not out.strip() and not os.path.exists(os.path.join(_worktree(base), path)):
            # git shows nothing for a path no longer tracked -> diff vs /dev/null
            old = _run(None, ["show", f"{ref}:./{path}"], timeout=_CLI_TIMEOUT, base=base) or ""
            out = f"--- a/{path}\n+++ /dev/null (file no longer exists)\n" + \
                  "".join("-" + ln + "\n" for ln in old.splitlines())
        h, d = _ref_meta(base, ref)
        return {"sha": h, "date": d, "ref_note": note,
                "diff": out or f"(no difference: {path} is identical to {h})\n"}
    return _first_hit(repo, q)
def _worktree(base):
    return base[base.index("--work-tree") + 1] if "--work-tree" in base else base[1]
def cli_since(repo, at=None, sha=None, path=None):
    """A/M/D of every path changed between ref and NOW (working tree), plus how
    many snapshots happened in between. Files created after the last tick and
    never committed are not visible (<= one tick interval)."""
    def q(base):
        ref, note = _resolve_ref(base, None, at, sha, day_end=False)
        if not ref:
            return None
        out = _run(None, ["diff", "--relative", "--no-renames", "--name-status", ref]
                   + (["--", path] if path else []), timeout=_CLI_TIMEOUT, base=base)
        if out is None:
            return None
        n = (_run(None, ["rev-list", "--count", f"{ref}..HEAD"], base=base) or "0").strip()
        h, d = _ref_meta(base, ref)
        ch = [{"status": ln.split("\t")[0][:1], "path": ln.split("\t")[-1]}
              for ln in out.splitlines() if "\t" in ln]
        return {"sha": h, "date": d, "ref_note": note, "snapshots_since": n, "changes": ch}
    return _first_hit(repo, q)
def cli_stores(repo):
    """Every store this workspace has, with its span (oldest..newest commit) -- answers
    "is there history at all, and how far back?" before any other command."""
    rows = []
    for label, base in _stores(repo):
        cnt = (_run(None, ["rev-list", "--count", "HEAD"], base=base) or "?").strip()
        new = _run(None, ["log", "-1", "--format=%ct"], base=base) or ""
        old = _run(None, ["log", "--reverse", "--format=%ct", "--max-parents=0"], base=base) or ""
        rows.append({"store": label, "commits": cnt,
                     "newest": _when(new.split()[0]) if new.split() else "",
                     "oldest": _when(old.split()[0]) if old.split() else ""})
    return ("all", rows, [r["store"] for r in rows])
def _default_repo():
    """cwd if it holds a snap store, else the workspace this script is installed in."""
    if _snap_gitdir(os.getcwd()):
        return os.getcwd()
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
def _fmt_ev(e):
    # Structural tick subjects are noise; a SEMANTIC subject (a caller's
    # commit_reason why, e.g. a memory supersede) is the most useful field.
    why = "" if e["subject"].startswith("auto-snapshot") else f"  -- {e['subject'][:100]}"
    return f"{e['sha']}  {e['date']}  {e['status']}  {e['path']}{why}"
def _ref_opts(p):
    g = p.add_mutually_exclusive_group()
    g.add_argument("--at", help="YYYY-MM-DD[THH:MM] -> last snapshot at/before that time")
    g.add_argument("--sha")
    g.add_argument("--before-delete", action="store_true",
                   help="version just before the most recent deletion")
def main(argv=None):
    import argparse
    import json
    import sys
    ap = argparse.ArgumentParser(
        description="Recall OLD / DELETED versions of files from the dinomem snapshot "
                    "store (.dinomem-snap.git) first, then the repo's own git. Read-only.")
    ap.add_argument("--repo", help="workspace root (default: cwd if it has a snap store, "
                                   "else this script's workspace)")
    ap.add_argument("--json", action="store_true")
    sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("find", help="paths ever seen in history (incl. deleted)")
    f.add_argument("name", help="name, substring, or glob (case-insensitive, any depth)")
    f.add_argument("--deleted", action="store_true", help="only paths that no longer exist")
    f.add_argument("--limit", type=int, default=40)
    lg = sub.add_parser("log", help="timeline of one path")
    lg.add_argument("path")
    lg.add_argument("-n", type=int, default=30)
    s = sub.add_parser("show", help="print a file's content from history")
    s.add_argument("path")
    _ref_opts(s)
    d = sub.add_parser("diff", help="unified diff: historic version -> current file")
    d.add_argument("path")
    _ref_opts(d)
    sn = sub.add_parser("since", help="every path changed since a date/sha (A/M/D)")
    sn.add_argument("when", help="YYYY-MM-DD[THH:MM] | today | yesterday | '3 hours ago' | sha")
    sn.add_argument("--path", help="limit to a path/dir")
    sub.add_parser("stores", help="which history stores exist + their span (oldest..newest)")
    gr = sub.add_parser("grep", help="commits where TEXT was added/removed (git log -S)")
    gr.add_argument("text")
    gr.add_argument("--path")
    gr.add_argument("-n", type=int, default=20)
    a = ap.parse_args(argv)
    repo = os.path.abspath(a.repo or _default_repo())
    if a.cmd == "find":
        store, res, tried = cli_find(repo, a.name, a.deleted)
    elif a.cmd == "log":
        store, res, tried = cli_log(repo, a.path, a.n)
    elif a.cmd == "grep":
        store, res, tried = cli_grep(repo, a.text, a.path, a.n)
    elif a.cmd == "diff":
        store, res, tried = cli_diff(repo, a.path, a.at, a.sha, a.before_delete)
    elif a.cmd == "since":
        is_sha = all(c in "0123456789abcdef" for c in a.when) and len(a.when) >= 7
        store, res, tried = cli_since(repo, None if is_sha else a.when,
                                      a.when if is_sha else None, a.path)
    elif a.cmd == "stores":
        store, res, tried = cli_stores(repo)
    else:
        store, res, tried = cli_show(repo, a.path, a.at, a.sha, a.before_delete)
    if a.json:
        print(json.dumps({"store": store, "tried": tried, "result": res}, indent=1))
        return 0 if res else 1
    if not res:
        where = "; ".join(tried) if tried else f"none (no .dinomem-snap.git and no git repo at {repo})"
        print(f"no match. stores checked: {where}", file=sys.stderr)
        return 1
    if a.cmd in ("show", "diff"):
        print(f"# store: {store} | {res['sha']} {res['date']} | {res['ref_note']}", file=sys.stderr)
        sys.stdout.write(res["content" if a.cmd == "show" else "diff"])
        return 0
    if a.cmd == "stores":
        print("# precedence: snap-store (15-min ticks) > git repo (manual commits) > "
              "workspace_backup.py (see backup-restore skill)")
        for r in res:
            print(f"{r['store']}  commits={r['commits']}  oldest={r['oldest']}  newest={r['newest']}")
        return 0
    print(f"# store: {store}")
    if a.cmd == "find":
        for r in res[:a.limit]:
            fs, le = r["first_seen"], r["last_event"]
            state = "DELETED" if r["deleted"] else "present"
            print(f"{r['path']}  [{state}]  first-seen {fs['sha']} {fs['date']}"
                  f"  last-change {le['sha']} {le['date']}  ({r['changes']} change(s))")
            for d in r["deletions"]:
                print(f"    deleted-at {d['sha']} {d['date']}")
        if len(res) > a.limit:
            print(f"# ... {len(res) - a.limit} more (raise --limit)")
    elif a.cmd == "since":
        print(f"# base {res['sha']} {res['date']} ({res['ref_note']}) -> now; "
              f"{res['snapshots_since']} snapshot(s) since; {len(res['changes'])} path(s)")
        for c in res["changes"]:
            print(f"{c['status']}  {c['path']}")
    else:
        for e in res:
            print(_fmt_ev(e))
    return 0
if __name__ == "__main__":
    raise SystemExit(main())
