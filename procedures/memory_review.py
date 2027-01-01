#!/usr/bin/env python3
"""
memory_review.py — Full review of memory files with LLM.

No marking. No flags. Actual review.

Age is filename-based (YYYY-MM-DD.md), not mtime. This is intentional because
memory files are named by the date they were created, and mtime changes on edits.

For each file at review age:
1. Read file content
2. Send to LLM with current date
3. LLM classifies each entry: valid | invalidated | uncertain | noise
4. Rewrite file with reviewed entries (noise removed)
5. Delete file if entirely redundant

Output format: machine-readable tagged lines compatible with OpenClaw memory indexing.

Age buckets (full review triggers):
- 7 days:   Full review
- 14 days:  Full review
- 30 days:  Full review
- 60 days:  Full review
- 120 days: Full review

Deletion at 180 days is handled by cleanup_old_data.py — NOT this script.

Deduplication: .review_tracker.json prevents re-reviewing at same bucket.

MEDITATE (the daily review quality bar):
An entry survives review only if it clears all three bars:
- SIGNAL: specific and verifiable (a named fact, decision, preference, or
  outcome), not generic commentary or a vague prediction.
- FREQUENCY or IMPACT: it recurs / has been reinforced, OR keeping it would
  change a future answer, decision, or action. One-off, low-impact entries
  are pruned even when true.
- CURRENCY: still accurate, or its invalidation itself carries a lesson
  worth keeping as an outcome note.
Anything failing a bar is [noise] and removed. Uncertain entries survive
only when the impact bar is high if they turn out true.

EARLY EXIT: the deep (LLM) review runs only when at least
MIN_ACTIONABLE files are due across the workspace. Below that, the run
logs and exits without LLM calls and without marking anything reviewed;
due files stay due and accumulate until the threshold is met.
DINOMEM_REVIEW_MIN_ACTIONABLE tunes the threshold;
DINOMEM_REVIEW_FORCE=1 bypasses it for a manual run.

BATCHED REVIEW (scale guard):
To handle large memory collections without overwhelming LLM context, review runs
in daily batches. Each run processes BATCH_SIZE files, rotating via cursor in
.review_cursor.json. Full cycle = ceil(total_files / BATCH_SIZE) days.
BATCH_SIZE is adaptive: scales with total file count so full cycle stays ~7 days.
"""

import json
import math
import subprocess
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

# Optional git-backing (support-only, base-owned shared helper). git_history.py
# ships in base's procedures/. Used here ONLY to enrich the review prompt with a
# real edit-timeline hint ("last touched in git N days ago") so the LLM can weigh
# recent reinforcement when judging [valid] vs [noise]. Additive prompt context
# only — it never changes the review/freeze/delete control flow. FAIL-OPEN: any
# import/git error → no hint line, prompt is exactly as before.
try:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import git_history as _gh
except Exception:
    _gh = None

# Self-locating: workspace is the parent of the directory containing this script
# (procedures/memory_review.py -> workspace root). Overridable via MEMORY_REVIEW_WORKSPACE.
import os
WORKSPACE = Path(os.environ.get("MEMORY_REVIEW_WORKSPACE", str(Path(__file__).resolve().parent.parent)))
MEMORY_DIR = WORKSPACE / "memory"
REVIEW_TRACKER = MEMORY_DIR / ".review_tracker.json"
REVIEW_CURSOR = MEMORY_DIR / ".review_cursor.json"
REPORT_LOG = MEMORY_DIR / ".review_reports.log"

# Batched review config
# Adaptive batch size: ceil(total_files / 7) so full cycle ~= 7 days
# Minimum 5, maximum 50 per run to bound LLM calls
BATCH_MIN = 5
BATCH_MAX = 150
CYCLE_DAYS = 7

AGE_BUCKETS = [
    (7, "review"),
    (14, "review"),
    (30, "review"),
    (60, "review"),
    (120, "review"),
]

# Terminal review bucket. Surviving this with an all-[valid] verdict graduates a
# file to FROZEN (immortal, no more scheduled review). Bounds per-entry review
# cost to its first ~120 days. Must match base memory_review.py.
TERMINAL_BUCKET = 120

# Inline frozen marker (first line). Self-contained, greppable by the
# deterministic deleter (memory_retention.py), no sidecar desync. frozen != _pin_.
FROZEN_MARKER = "<!-- frozen: true -->"

VERDICT_TAGS = ("[valid]", "[invalidated]", "[uncertain]", "[noise]")

# Meditate early-exit threshold: minimum due files before the deep LLM
# review is worth its tokens. Env-tunable; 1 effectively disables the exit.
try:
    MIN_ACTIONABLE = max(1, int(os.environ.get("DINOMEM_REVIEW_MIN_ACTIONABLE", "3")))
except (TypeError, ValueError):
    MIN_ACTIONABLE = 3


def is_frozen(filepath):
    """A file is frozen if its first non-empty line is the FROZEN_MARKER."""
    try:
        with open(filepath, "r", encoding="utf-8") as f:
            for line in f:
                s = line.strip()
                if not s:
                    continue
                return s == FROZEN_MARKER
    except Exception:
        return False
    return False


def all_entries_valid(reviewed_text):
    """True iff every verdict-tagged entry is [valid] (and there is >=1 tagged)."""
    saw_tagged = False
    for raw in reviewed_text.splitlines():
        s = raw.strip().lstrip("-").strip()
        for tag in VERDICT_TAGS:
            if s.startswith(tag):
                saw_tagged = True
                if tag != "[valid]":
                    return False
                break
    return saw_tagged


def load_tracker():
    if REVIEW_TRACKER.exists():
        with open(REVIEW_TRACKER, "r", encoding="utf-8") as f:
            return json.load(f)
    return {}


def save_tracker(tracker):
    with open(REVIEW_TRACKER, "w", encoding="utf-8") as f:
        json.dump(tracker, f, indent=2)

def load_cursor():
    if REVIEW_CURSOR.exists():
        try:
            with open(REVIEW_CURSOR, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass
    return {"offset": 0, "total": 0, "cycle": 0}

def save_cursor(cursor):
    with open(REVIEW_CURSOR, "w", encoding="utf-8") as f:
        json.dump(cursor, f, indent=2)

def get_batch_size(total_files):
    """Adaptive batch size: ceil(total / CYCLE_DAYS), clamped to [BATCH_MIN, BATCH_MAX]."""
    import math
    if total_files == 0:
        return BATCH_MIN
    size = math.ceil(total_files / CYCLE_DAYS)
    return max(BATCH_MIN, min(BATCH_MAX, size))


def get_file_age(filepath):
    """Age is based on filename date (YYYY-MM-DD), not mtime.

    Files are named either a bare date ("YYYY-MM-DD.md") or the
    extract_memory.py format ("YYYY-MM-DD_type_slug.md") — the date is
    always the leading 10 chars, so parse a prefix, not the full stem.
    """
    file_date = filepath.stem[:10]
    try:
        file_dt = datetime.strptime(file_date, "%Y-%m-%d").replace(tzinfo=timezone.utc)
        today = datetime.now(timezone.utc)
        return (today - file_dt).days
    except ValueError:
        return None


def _applicable_bucket(age):
    """Highest review bucket an age qualifies for, or None if not due."""
    bucket = None
    for days, _action in AGE_BUCKETS:
        if age >= days:
            bucket = days
    return bucket


def _eligible_files(files, tracker):
    """[(filepath, age, bucket)] for files actually due a deep review:
    dated, at a review bucket, not frozen, not already reviewed there.
    This is the actionable count the meditate early exit gates on."""
    out = []
    for filepath in files:
        age = get_file_age(filepath)
        if age is None:
            continue
        bucket = _applicable_bucket(age)
        if bucket is None:
            continue
        if tracker.get(str(filepath), -1) >= bucket:
            continue
        if is_frozen(filepath):
            continue
        out.append((filepath, age, bucket))
    return out


def _drop_reason(verb, detail):
    """Fail-open semantic-commit hint (see procedures/commit_reason.py). Cosmetic."""
    try:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from commit_reason import drop
        drop(f"{verb}: {detail}")
    except Exception:
        pass


def _find_openclaw_bin():
    """Find openclaw binary: PATH first, then common install locations."""
    import shutil
    found = shutil.which("openclaw")
    if found:
        return found
    candidates = [
        "/home/linuxbrew/.linuxbrew/bin/openclaw",
        "/usr/local/bin/openclaw",
        "/usr/bin/openclaw",
    ]
    for c in candidates:
        if Path(c).exists():
            return c
    return "openclaw"  # fallback, let subprocess raise if missing

# memory_review is a non-reasoning task (dedup/cleanup judgment) -> cheap tier.
# Cheap tier AUTO-LINKED to agents.defaults.compaction.model via _cheap_model
# helper. One anchor: change compaction.model -> this follows. Precedence:
# DINOMEM_CHEAP_MODEL env override -> compaction anchor -> haiku fallback.
try:
    import sys as _sys, os as _os2
    _sys.path.insert(0, _os2.path.dirname(_os2.path.abspath(__file__)))
    from _cheap_model import cheap_model as _cheap_model_fn
    NO_REASONING_MODEL = _cheap_model_fn()
except Exception:
    NO_REASONING_MODEL = (
        os.environ.get("DINOMEM_CHEAP_MODEL", "").strip()
        or os.environ.get("DINOMEM_NO_REASONING_MODEL", "").strip()
        or ""  # no hardcoded id (owner 2026-11-17): resolver lands on compaction or primary
    )

# LLM per-call timeout. The cheap-model call is ~40s idle, but under host
# load (many agents' heavy crons contending) it balloons: measured 70-91s at
# loadavg ~21 on a 6-core box. A 120s cap then trips en masse -> hundreds of
# "LLM call failed" per run + a review that burns hours doing nothing. 300s
# gives headroom without letting a truly-hung call run forever. Env-tunable.
_LLM_TIMEOUT = float(os.environ.get("DINOMEM_REVIEW_LLM_TIMEOUT", "300"))

def call_llm(prompt, max_tokens=4000):
    """Call LLM via OpenClaw gateway (cheap no-reasoning model)."""
    try:
        result = subprocess.run(
            [
                _find_openclaw_bin(),
                "capability", "model", "run",
                "--prompt", prompt,
                "--gateway",
                "--json",
                "--model", NO_REASONING_MODEL,
            ],
            capture_output=True,
            text=True,
            timeout=_LLM_TIMEOUT,
        )
        if result.returncode == 0:
            output = json.loads(result.stdout)
            if output.get("ok") and output.get("outputs"):
                return output["outputs"][0].get("text", "")
    except Exception:
        pass
    return None


def _git_timeline_hint(filepath):
    """One-line git edit-timeline hint for the review prompt, or '' (fail-open).
    'Last edited in git N days ago' lets the LLM weigh RECENT reinforcement when
    judging [valid] vs [noise] — a recently re-touched entry is being actively
    used. Additive context only; empty string if git_history absent or git errors.
    """
    if _gh is None:
        return ""
    try:
        last = _gh.file_last_touched(MEMORY_DIR, filepath.name)
        if last is None:
            return ""
        days = (datetime.now(timezone.utc) - last).days
        return f"\nLast edited in git: {days} days ago (recent edits = actively reinforced; lean toward keeping)"
    except Exception:
        return ""

# Largest file we will hand to the reviewer in one prompt.
#
# WHY (measured 2026-10-29): the prompt goes to `openclaw ... model run
# --prompt <text>` as ONE argv entry, and Linux caps a single argv string at
# MAX_ARG_STRLEN = 32 pages = 131072 bytes -- a SEPARATE limit from total
# ARG_MAX, so no box tuning avoids it. Two real memory files were ALREADY over
# it (248,827 and 209,255 bytes), so those reviews died with errno 7 every run.
#
# WHY WE SKIP INSTEAD OF TRUNCATING: this function's return value REPLACES the
# file on disk (see the writer in review_memory_files). Sending a truncated file
# would make the LLM return only the entries it saw, and the write-back would
# then DELETE every entry past the cut. Silent, unrecoverable data loss on the
# deletion path. Skipping is the only safe failure here.
#
# 120_000 sits just under the ceiling, leaving room for the instruction text
# wrapped around the content.
MAX_REVIEW_CONTENT_CHARS = 120_000


def review_file_with_llm(filepath, age):
    """Send file to LLM for full review. Returns reviewed content or None if failed."""
    with open(filepath, "r", encoding="utf-8") as f:
        content = f.read()

    if not content.strip():
        return None

    # Oversize guard. Returning None routes this file to the caller's existing
    # failure branch, which does NOT write and does NOT record it in the tracker
    # -- so nothing is lost and it is retried later. Logged explicitly because
    # the old behaviour was an opaque errno 7 that looked like a flaky LLM call.
    if len(content) > MAX_REVIEW_CONTENT_CHARS:
        print(
            f"   SKIP {filepath.name}: {len(content)} chars exceeds the "
            f"{MAX_REVIEW_CONTENT_CHARS} prompt budget (argv limit). Not reviewed, "
            f"not modified. Split this file to get it reviewed."
        )
        return None

    today = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    file_date = filepath.stem
    git_line = _git_timeline_hint(filepath)

    # PROMPT NEUTRALITY (fixed 2026-10-29): this prompt used to pin the reviewer
    # to one specific industry persona and prune anything not useful to THAT
    # vertical. This is the DELETION path, run daily on EVERY agent, so the
    # persona silently graded sales/support/event memory against the wrong bar.
    # Keep every line below domain-neutral: the agent's own subject matter must
    # be INFERRED from the file, never assumed by this prompt.
    prompt = f"""You are reviewing a memory file for an AI assistant. Infer the assistant's domain from the memory itself; do NOT assume any particular industry or subject matter.

File date: {file_date}
Review date: {today}
File age: {age} days{git_line}

Memory file content:
---
{content}
---

Instructions:
1. For each entry, classify it:
   - [valid] — clears the quality bar below and is still accurate. Keep the original text.
   - [invalidated] — wrong, expired, or the opposite happened, AND the outcome carries a lesson. Keep the original text and add a brief outcome note.
   - [uncertain] — cannot verify, but high-impact if true. Keep as [uncertain] with original text.
   - [noise] — fails the quality bar. REMOVE it (do not include in output).

2. THE QUALITY BAR (meditate): an entry survives only if it clears all three:
   - SIGNAL: specific and verifiable — a named fact, decision, preference, or outcome. Generic commentary and vague predictions fail.
   - FREQUENCY or IMPACT: it recurs or has been reinforced, OR keeping it would change a future answer, decision, or action. A one-off, low-impact entry is pruned even when true.
   - CURRENCY: still accurate, or its invalidation teaches something. An expired entry with no lesson is noise, not [invalidated].
   Be AGGRESSIVE: when in doubt between [valid] and [noise], choose [noise] unless the impact of losing it is concrete.
   Examples of noise: generic commentary, vague predictions without specifics, restatements of known facts without new insight, social chat, "interesting" observations that don't affect decisions, one-off details nothing will ever act on.

3. If ALL entries are redundant or noise, return exactly: ALL_REDUNDANT

4. Return ONLY the reviewed entries. One per line. Format:
   - [status] original text

5. For invalidated claims: include what actually happened (e.g., "the deal closed at half the quoted value"; "the launch slipped two quarters"; "the fix held, issue did not recur").

6. For expired predictions or time-sensitive calls: note the expiry and what actually happened if known.

7. For framework/workflow facts (e.g. a workflow block or response template) that also appear in newer files: they are redundant. Omit them.

8. Be concise. Do not add commentary outside the tagged lines.

9. Preserve the original text as much as possible. Only change the tag and add a brief outcome note for invalidated entries."""

    return call_llm(prompt, max_tokens=4000)


# ── Embedding pre-filter ─────────────────────────────────────────────────────
TEI_URL = "http://localhost:8080/v1/embeddings"
# Cosine similarity threshold — files above this are "similar enough" to need conflict check
PREFILTER_SIM_THRESHOLD = 0.82

def get_embeddings_for_files(filepaths):
    """
    Get TEI embeddings for a list of files.
    Returns dict {filepath: vector} or None if TEI unavailable.
    """
    if not filepaths:
        return {}
    texts = []
    valid_paths = []
    for fp in filepaths:
        try:
            content = fp.read_text(encoding="utf-8", errors="replace").strip()
            if content:
                texts.append(content[:1000])  # cap per-file to avoid huge payloads
                valid_paths.append(fp)
        except Exception:
            continue
    if not texts:
        return {}
    # TEI has a per-request payload/batch limit; sending all files at once can
    # return HTTP 413. Chunk into small batches and merge. If any batch fails,
    # treat TEI as unavailable (return None) so the caller falls back cleanly.
    EMBED_BATCH = 8
    vectors = []
    # Resilient to transient TEI unavailability (cold start, cron-storm queueing,
    # reload windows): each batch retries with backoff instead of failing on the
    # first blip. Fail-soft: returns None only after retries exhaust, so the
    # caller falls back cleanly. Tunable via env: DINOMEM_EMBED_TIMEOUT (s),
    # DINOMEM_EMBED_RETRIES.
    import time as _t
    try:
        _timeout = float(os.environ.get("DINOMEM_EMBED_TIMEOUT", "20"))
    except (TypeError, ValueError):
        _timeout = 20.0
    try:
        _retries = int(os.environ.get("DINOMEM_EMBED_RETRIES", "2"))
    except (TypeError, ValueError):
        _retries = 2
    try:
        for i in range(0, len(texts), EMBED_BATCH):
            chunk = texts[i:i + EMBED_BATCH]
            # e5 asymmetric: symmetric similarity task -> uniform 'query: ' prefix (env-gated).
            if os.environ.get("DINOMEM_EMBED_PREFIX", "1") != "0":
                chunk = ["query: " + t for t in chunk]
            payload = json.dumps({"input": chunk, "model": ""}).encode()
            _batch_vecs = None
            for _attempt in range(_retries + 1):
                try:
                    req = urllib.request.Request(
                        TEI_URL, data=payload,
                        headers={"Content-Type": "application/json"}, method="POST"
                    )
                    with urllib.request.urlopen(req, timeout=_timeout) as resp:
                        data = json.loads(resp.read())
                    _batch_vecs = [item["embedding"] for item in data["data"]]
                    break
                except Exception:
                    if _attempt < _retries:
                        _t.sleep(0.5 * (2 ** _attempt))  # 0.5s, 1.0s backoff
                        continue
                    raise
            vectors.extend(_batch_vecs)
        if len(vectors) != len(valid_paths):
            return None  # mismatch — treat as unavailable
        return dict(zip(valid_paths, vectors))
    except Exception:
        return None  # TEI unavailable

def cosine(a, b):
    dot = sum(x * y for x, y in zip(a, b))
    na = sum(x * x for x in a) ** 0.5
    nb = sum(x * x for x in b) ** 0.5
    return dot / (na * nb) if na and nb else 0.0

def prefilter_batch(filepaths):
    """
    Given a batch of files, return two lists:
    - priority: files that have at least one similar neighbor (need conflict/redundancy check)
    - isolated: files with no similar neighbors (safe to review without pre-check)

    If TEI unavailable, returns (filepaths, []) — all files treated as priority.
    """
    embeddings = get_embeddings_for_files(filepaths)
    if embeddings is None:
        # TEI unavailable — skip pre-filter, treat all as priority
        return list(filepaths), []

    paths = list(embeddings.keys())
    vectors = [embeddings[p] for p in paths]
    has_neighbor = [False] * len(paths)

    for i in range(len(paths)):
        for j in range(i + 1, len(paths)):
            if cosine(vectors[i], vectors[j]) >= PREFILTER_SIM_THRESHOLD:
                has_neighbor[i] = True
                has_neighbor[j] = True

    priority = [paths[i] for i in range(len(paths)) if has_neighbor[i]]
    isolated = [paths[i] for i in range(len(paths)) if not has_neighbor[i]]
    return priority, isolated


def review():
    today_display = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M")
    tracker = load_tracker()
    cursor = load_cursor()

    all_md_files = sorted([f for f in MEMORY_DIR.glob("*.md") if f.name != "MEMORY.md" and not f.name.startswith("_")])
    total = len(all_md_files)
    batch_size = get_batch_size(total)

    # Rotate cursor: if total changed significantly, reset offset
    if cursor["total"] != total:
        cursor["offset"] = 0
        cursor["total"] = total

    offset = cursor["offset"]
    # Wrap around if offset exceeds total
    if offset >= total:
        offset = 0
        cursor["cycle"] = cursor.get("cycle", 0) + 1

    # Meditate early exit: count actionable (due) files across the whole
    # workspace, not just this batch slice. Below MIN_ACTIONABLE the deep
    # LLM review is skipped entirely -- no LLM calls, nothing marked
    # reviewed, cursor not advanced -- so due files accumulate until a run
    # is worth its tokens. A manual run bypasses with DINOMEM_REVIEW_FORCE=1.
    eligible_all = _eligible_files(all_md_files, tracker)
    force = os.environ.get("DINOMEM_REVIEW_FORCE", "") == "1"
    if len(eligible_all) < MIN_ACTIONABLE and not force:
        cursor["offset"] = offset
        save_cursor(cursor)
        summary = (
            f"\n=== MEMORY REVIEW REPORT ({today_display}) ===\n\n"
            f"Meditate early exit: {len(eligible_all)} actionable file(s) due, "
            f"below the {MIN_ACTIONABLE} minimum -- deep review skipped, "
            f"nothing marked reviewed. Due files accumulate for a later run "
            f"(DINOMEM_REVIEW_FORCE=1 overrides).\n"
        )
        print(summary)
        with open(REPORT_LOG, "a", encoding="utf-8") as f:
            f.write(summary + "\n")
        return summary

    md_files = all_md_files[offset:offset + batch_size]
    cursor["offset"] = offset + len(md_files)
    save_cursor(cursor)

    slice_paths = set(md_files)
    eligible = [e for e in eligible_all if e[0] in slice_paths]
    if len(eligible) < MIN_ACTIONABLE:
        # The workspace has enough due work but this slice does not; pull
        # due files forward so the run still clears the threshold instead
        # of reviewing a near-empty batch.
        for entry in eligible_all:
            if len(eligible) >= MIN_ACTIONABLE:
                break
            if entry[0] not in slice_paths:
                eligible.append(entry)
    eligible_by_path = {fp: (age, bucket) for fp, age, bucket in eligible}
    due_files = [fp for fp, _age, _bucket in eligible]

    print(f"Batched review: {len(due_files)} due in batch of {len(md_files)}/{total} files (offset {offset}, batch_size {batch_size}, cycle {cursor['cycle']})")

    # Embedding pre-filter: prioritize files with similar neighbors
    priority_files, isolated_files = prefilter_batch(due_files)
    tei_active = not (priority_files == due_files and not isolated_files)
    if tei_active:
        print(f"Pre-filter: {len(priority_files)} priority (similar neighbors), {len(isolated_files)} isolated")
    else:
        # TEI down -> no prefilter -> we'd review the WHOLE batch (up to BATCH_MAX,
        # 150) with no similarity narrowing. Combined with slow under-load LLM
        # calls that is exactly the multi-hour run that hogs the heavy-llm lock
        # and starves every other agent. Degrade gracefully: cap this run to a
        # small slice so it still makes progress (cursor advances next tick) but
        # can't balloon. Env-tunable; the full batch resumes once TEI is back.
        _degraded_cap = int(os.environ.get("DINOMEM_REVIEW_NOTEI_CAP", "25"))
        if len(priority_files) > _degraded_cap:
            print(f"Pre-filter: TEI unavailable, degraded run capped to {_degraded_cap}/{len(priority_files)} files (resumes next tick)")
            priority_files = priority_files[:_degraded_cap]
        else:
            print(f"Pre-filter: TEI unavailable, reviewing {len(priority_files)} files (under cap)")

    # Review priority files first (conflict/redundancy candidates), then isolated
    ordered_files = priority_files + isolated_files

    files_reviewed = 0
    files_redundant = 0
    files_failed = 0
    all_changes = []

    files_frozen = 0

    for filepath in ordered_files:
        age, applicable_bucket = eligible_by_path[filepath]
        file_key = str(filepath)

        # Full review with LLM
        llm_output = review_file_with_llm(filepath, age)

        if llm_output is None:
            files_failed += 1
            all_changes.append(f"FAILED: {filepath.name} (LLM call failed)")
            # Don't record in tracker -- retry next run
            continue

        if llm_output.strip() == "ALL_REDUNDANT":
            try:
                filepath.unlink()
                files_redundant += 1
                all_changes.append(f"REDUNDANT: {filepath.name} (all entries noise/redundant)")
            except Exception as e:
                all_changes.append(f"REDUNDANT_ERROR: {filepath.name}: {e}")
            if file_key in tracker:
                del tracker[file_key]
            save_tracker(tracker)
            continue

        # GRADUATION: at the terminal bucket, an all-[valid] survivor freezes
        # (prepend inline marker). Frozen files are immortal to scheduled review
        # and honored (skipped) by memory_retention.py.
        graduate = (
            applicable_bucket >= TERMINAL_BUCKET
            and all_entries_valid(llm_output)
        )

        # Write reviewed content
        try:
            body = llm_output.strip() + "\n"
            if graduate:
                body = FROZEN_MARKER + "\n" + body
            with open(filepath, "w", encoding="utf-8") as f:
                f.write(body)
            files_reviewed += 1
            tracker[file_key] = applicable_bucket
            save_tracker(tracker)
            if graduate:
                files_frozen += 1
                _drop_reason("memory", f"graduate {filepath.name} (all-valid @ {applicable_bucket}d)")
                all_changes.append(f"FROZEN: {filepath.name} (age {age}d, all [valid] @ {applicable_bucket}d -- graduated, immortal)")
            else:
                all_changes.append(f"REVIEWED: {filepath.name} (age {age}d)")
        except Exception as e:
            all_changes.append(f"WRITE_ERROR: {filepath.name}: {e}")

    save_tracker(tracker)

    summary = f"""
=== MEMORY REVIEW REPORT ({today_display}) ===

Files reviewed: {files_reviewed}
Files frozen (graduated): {files_frozen}
Files redundant/noise: {files_redundant}
Files failed: {files_failed}

Changes:
"""
    for change in all_changes:
        summary += f"  {change}\n"

    print(summary)

    with open(REPORT_LOG, "a", encoding="utf-8") as f:
        f.write(summary + "\n")

    return summary


if __name__ == "__main__":
    review()
