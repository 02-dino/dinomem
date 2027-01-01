#!/usr/bin/env python3
"""
ruminate_bootstrap.py — one-shot bootstrap mining of existing history.

A fresh dinomem install starts empty even when the owner has months of
chat history. Ruminate mines that history ONCE for durable candidates
(preferences, rules, identity facts), filters them by frequency and
impact, and presents an approval table where every candidate carries a
verbatim quote of the user as evidence. Nothing is ingested silently:

  1. Mine (dry-run, the default — writes nothing):
       python3 procedures/ruminate_bootstrap.py --source <history-dir-or-file> [...]
     Prints the approval table. Add --plan-out plan.json to also write a
     reviewable plan file (still no memory writes).
  2. Review: set "approved": true on the rows you accept in plan.json.
     Edit candidate text or destination freely; unapproved rows are ignored.
  3. Apply (explicit, one-shot):
       python3 procedures/ruminate_bootstrap.py --apply --plan plan.json
     Approved memory rows become memory/_pin_ruminate-<slug>.md (existing
     files are never overwritten). Approved govern rows are NOT written
     here: they are listed for routing through tools/route.py classify
     (structural check if mechanically checkable, else skill/root), because
     a rule must land on a surface that loads. A marker under kb/ records
     the one-shot apply; re-applying needs --force.

Filter: a candidate survives when impact >= --min-impact (default 2) AND
(it recurs across >= --min-frequency distinct sources/occurrences
(default 2) OR its impact is high (>= 4) on a single occurrence).
Impact is scored from the statement itself: standing rule > preference >
identity fact. Mining is deterministic and zero-LLM; the approval table
is where judgement happens, with the quote in front of the owner.

Sources: .md/.txt exports (candidate lines/sentences), .jsonl session
archives (user-role messages only). Default source is <workspace>/memory.
Mine owner history only: a non-owner's directive is never a standing rule.
"""

import argparse
import json
import os
import re
import sys
from collections import Counter
from pathlib import Path

# (pattern, impact, destination) — first matching class sets the floor;
# multiple classes stack up to the cap in _impact().
_RULE = re.compile(
    r"\b(always|never|must|do not|don't|stop|selalu|jangan|harus|"
    r"tidak boleh|wajib)\b", re.I)
_PREF = re.compile(
    r"\b(prefer|preference|i like|i love|i hate|i want|i need|"
    r"lebih suka|suka|tidak suka|maunya|pengen|ingin)\b", re.I)
_FACT = re.compile(
    r"\b(my name|call me|i am|i'm|my birthday|timezone|i live|i work|"
    r"nama saya|nama aku|panggil|ulang tahun|tinggal di|kerja di)\b", re.I)
_REMEMBER = re.compile(r"\b(remember|note that|ingat|catat)\b", re.I)
_GOVERN = re.compile(
    r"\b(always|never|must|do not|don't|selalu|jangan|harus|tidak boleh)\b",
    re.I)

_STOP = set(
    "the a an and or to of in on for with is are be i you me my it this that "
    "please ya yang dan di ke dari aku saya kamu ini itu untuk dengan".split())
_TOKEN = re.compile(r"[a-z0-9]+")
_SENTENCE = re.compile(r"(?<=[.!?])\s+")


def _workspace(arg):
    if arg:
        return Path(arg).expanduser()
    env = os.environ.get("DINOMEM_WORKSPACE")
    if env:
        return Path(env).expanduser()
    return Path(__file__).resolve().parent.parent


def _impact(text):
    score = 0
    if _RULE.search(text):
        score += 3
    if _PREF.search(text):
        score += 2
    if _FACT.search(text):
        score += 2
    if _REMEMBER.search(text):
        score += 1
    return min(score, 6)


def _tokens(text):
    return {t for t in _TOKEN.findall(text.lower()) if t not in _STOP}


def _candidate_sentences(text):
    """Sentences that look like a durable user statement, not chitchat."""
    out = []
    for raw in text.splitlines():
        line = raw.strip().lstrip(">-*0123456789. ").strip()
        if not line or line.startswith("#") or line.startswith("```"):
            continue
        # Strip a leading speaker label when the export carries one.
        line = re.sub(r"^(user|human|owner)\s*:\s*", "", line, flags=re.I)
        for sent in _SENTENCE.split(line):
            sent = sent.strip(" \t\"'")
            if 12 <= len(sent) <= 300 and _impact(sent) > 0:
                out.append(sent)
    return out


def _jsonl_user_texts(path):
    texts = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except Exception:
            continue
        stack = [obj]
        while stack:
            cur = stack.pop()
            if isinstance(cur, dict):
                role = str(cur.get("role", "")).lower()
                content = cur.get("content")
                if role in ("user", "human") and isinstance(content, str):
                    texts.append(content)
                stack.extend(cur.values())
            elif isinstance(cur, list):
                stack.extend(cur)
    return texts


def _source_files(sources):
    files = []
    for src in sources:
        p = Path(src).expanduser()
        if p.is_dir():
            files.extend(sorted(
                f for f in p.rglob("*")
                if f.is_file() and f.suffix.lower() in (".md", ".txt", ".jsonl")
                and not any(part.startswith(".") for part in f.parts)))
        elif p.is_file():
            files.append(p)
        else:
            print(f"warning: source not found, skipped: {src}", file=sys.stderr)
    return files


def mine(sources, min_frequency=2, min_impact=2, max_candidates=50):
    """Cluster candidate statements; keep frequency/impact survivors.

    Returns candidate dicts sorted by (impact, frequency) descending.
    Every candidate carries verbatim user quotes as evidence.
    """
    clusters = []  # {tokens, quotes: [(source, quote)], texts: Counter}
    for path in _source_files(sources):
        if path.suffix.lower() == ".jsonl":
            sentences = []
            for text in _jsonl_user_texts(path):
                sentences.extend(_candidate_sentences(text))
        else:
            sentences = _candidate_sentences(
                path.read_text(encoding="utf-8", errors="replace"))
        for sent in sentences:
            toks = _tokens(sent)
            if len(toks) < 3:
                continue
            placed = None
            for cluster in clusters:
                union = toks | cluster["tokens"]
                jaccard = len(toks & cluster["tokens"]) / len(union) if union else 0
                if jaccard >= 0.6:
                    placed = cluster
                    break
            if placed is None:
                placed = {"tokens": set(toks), "quotes": [], "texts": Counter()}
                clusters.append(placed)
            placed["tokens"] |= toks
            placed["quotes"].append((str(path), sent))
            placed["texts"][sent] += 1

    candidates = []
    for cluster in clusters:
        text = cluster["texts"].most_common(1)[0][0]
        impact = _impact(text)
        occurrences = len(cluster["quotes"])
        distinct_sources = len({src for src, _ in cluster["quotes"]})
        frequency = max(occurrences, distinct_sources)
        if impact < min_impact:
            continue
        if frequency < min_frequency and impact < 4:
            continue
        evidence = []
        seen = set()
        for src, quote in cluster["quotes"]:
            if quote in seen:
                continue
            seen.add(quote)
            evidence.append({"source": src, "quote": quote})
            if len(evidence) >= 3:
                break
        candidates.append({
            "candidate": text,
            "frequency": frequency,
            "occurrences": occurrences,
            "distinct_sources": distinct_sources,
            "impact": impact,
            "destination": "govern" if _GOVERN.search(text) else "memory",
            "evidence": evidence,
            "approved": False,
        })
    candidates.sort(key=lambda c: (-c["impact"], -c["frequency"],
                                   c["candidate"].lower()))
    candidates = candidates[:max_candidates]
    for i, cand in enumerate(candidates, 1):
        cand["id"] = f"r{i}"
    return candidates


def _esc(text, limit=160):
    text = " ".join(str(text).split())
    if len(text) > limit:
        text = text[:limit - 1] + "…"
    return text.replace("|", "\\|")


def approval_table(candidates):
    lines = [
        "| # | Candidate | Freq | Impact | Destination | Evidence (user quote) | Approve? |",
        "|---|-----------|------|--------|-------------|------------------------|----------|",
    ]
    for cand in candidates:
        quote = cand["evidence"][0]["quote"] if cand["evidence"] else ""
        dest = ("govern → route.py classify" if cand["destination"] == "govern"
                else "memory _pin_")
        lines.append(
            f"| {cand['id']} | {_esc(cand['candidate'])} | {cand['frequency']} "
            f"| {cand['impact']} | {dest} | \"{_esc(quote)}\" | ☐ |")
    return "\n".join(lines)


def _slug(text):
    slug = "-".join(_TOKEN.findall(text.lower())[:6])
    return slug or "candidate"


def apply_plan(workspace, plan_path, force=False):
    marker = workspace / "kb" / "ruminate_bootstrap_done.json"
    if marker.exists() and not force:
        print(f"ruminate bootstrap already applied ({marker}); "
              "re-applying needs --force", file=sys.stderr)
        return 2
    plan = json.loads(Path(plan_path).read_text(encoding="utf-8"))
    approved = [c for c in plan.get("candidates", []) if c.get("approved")]
    if not approved:
        print("nothing approved in plan; set \"approved\": true on the rows "
              "to ingest, then re-run --apply", file=sys.stderr)
        return 2
    memory_dir = workspace / "memory"
    memory_dir.mkdir(parents=True, exist_ok=True)
    written, skipped, manual = [], [], []
    for cand in approved:
        if cand.get("destination") == "govern":
            manual.append(cand)
            continue
        target = memory_dir / f"_pin_ruminate-{_slug(cand['candidate'])}.md"
        if target.exists():
            skipped.append(str(target))
            continue
        evidence = "\n".join(
            f"> {e['quote']}  \n> — {e['source']}"
            for e in cand.get("evidence", []))
        target.write_text(
            f"# {cand['candidate']}\n\n"
            f"Bootstrap candidate approved by the owner "
            f"(frequency {cand.get('frequency')}, impact {cand.get('impact')}).\n\n"
            f"Evidence:\n{evidence}\n",
            encoding="utf-8")
        written.append(str(target))
    marker.parent.mkdir(parents=True, exist_ok=True)
    marker.write_text(json.dumps({
        "plan": str(plan_path), "written": written,
        "skipped_existing": skipped,
        "govern_manual": [c["candidate"] for c in manual],
    }, indent=2) + "\n", encoding="utf-8")
    for path in written:
        print(f"wrote {path}")
    for path in skipped:
        print(f"skipped (exists, never overwritten): {path}")
    for cand in manual:
        print(f"govern (not written here — route it): {cand['candidate']}\n"
              "  run tools/route.py classify; a mechanically checkable rule "
              "lands as a structural check, else skill/root")
    print(f"applied: {len(written)} pin(s), {len(skipped)} skipped, "
          f"{len(manual)} govern row(s) left for routing")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="One-shot ruminate bootstrap: mine existing history into "
                    "an approval table (dry-run by default, no silent ingest)")
    ap.add_argument("--workspace", default=None,
                    help="dinomem workspace (default: parent of procedures/)")
    ap.add_argument("--source", action="append", default=[],
                    help="history file/dir to mine (repeatable; default "
                         "<workspace>/memory)")
    ap.add_argument("--min-frequency", type=int, default=2)
    ap.add_argument("--min-impact", type=int, default=2)
    ap.add_argument("--max-candidates", type=int, default=50)
    ap.add_argument("--plan-out", default=None,
                    help="also write the reviewable JSON plan here")
    ap.add_argument("--apply", action="store_true",
                    help="apply approved rows from --plan (explicit ingest)")
    ap.add_argument("--plan", default=None, help="reviewed plan JSON for --apply")
    ap.add_argument("--force", action="store_true",
                    help="overwrite --plan-out / re-apply past the one-shot marker")
    args = ap.parse_args(argv)
    workspace = _workspace(args.workspace)

    if args.apply:
        if not args.plan:
            ap.error("--apply needs --plan <reviewed-plan.json>")
        return apply_plan(workspace, args.plan, force=args.force)

    sources = args.source or [str(workspace / "memory")]
    candidates = mine(sources, args.min_frequency, args.min_impact,
                      args.max_candidates)
    print(f"Ruminate bootstrap — {len(candidates)} candidate(s) from "
          f"{len(sources)} source(s). Dry-run: nothing ingested.\n")
    if candidates:
        print(approval_table(candidates))
    else:
        print("No candidate cleared the frequency/impact filter. "
              "Lower --min-frequency/--min-impact or point --source at "
              "richer history.")
    if args.plan_out:
        out = Path(args.plan_out).expanduser()
        if out.exists() and not args.force:
            print(f"plan file exists (use --force to overwrite): {out}",
                  file=sys.stderr)
            return 2
        out.write_text(json.dumps({
            "version": 1, "sources": sources, "candidates": candidates,
        }, indent=2) + "\n", encoding="utf-8")
        print(f"\nPlan written: {out}\n"
              "Review it, set \"approved\": true on accepted rows, then:\n"
              f"  python3 procedures/ruminate_bootstrap.py --apply --plan {out}")
    else:
        print("\nTo ingest: re-run with --plan-out plan.json, approve rows "
              "in the plan, then --apply --plan plan.json. "
              "Nothing is written to memory before that approval.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
