#!/usr/bin/env python3
"""
config_tool.py — Safe writer for agent root config files.

LLM detects intent, generates content, calls this script.
This script handles: backup, validation, pre-write LLM review (dedup/conflict/grouping), append/patch/remove/write.

Usage (CLI):
  python3 tools/config_tool.py append SOUL.md "tone: concise"
  python3 tools/config_tool.py patch AGENTS.md "my_rule" "rule_content_here"
  python3 tools/config_tool.py remove AGENTS.md "my_rule"
  python3 tools/config_tool.py write IDENTITY.md "<full content>"

Usage (import):
  from tools.config_tool import append_to, patch_section, remove_section, write_file

## ARBITER FIRST (surface selection before this tool)
Root files load EVERY turn. Before writing one, run `tools/route.py classify` and confirm the
surface is genuinely ROOT (not structural/cron/hook/skill). A mechanically checkable
violation -> a structural lint/script/test/runtime check, never prose (writing the same
instruction a second time makes that mandatory). If the behavior has a schedule -> cron_tool.py;
an event trigger -> hook_tool.py; is on-demand procedure -> skill_tool.py. Only unconditional,
always-on config lands here. Among root files there is NO ranking — pick the file that matches
the content type. AGENTS.md is the CORRECT home for SOPs/rules/when_to_use, not a last resort.

## ROUTING MAP (classify intent → select target file; ROOT surface only; equal-weight homes)
SOUL.md:     tone, verbosity, style, personality
IDENTITY.md: name, role, persona, avatar
AGENTS.md:   SOP, rule/constraint, workflow, when_to_use (with NO event/schedule) + thin skill triggers
TOOLS.md:    RETIRED by OpenClaw -> tool spec/how-to = a SKILL (skill_tool.py), the WHEN = one AGENTS.md line
USER.md:     user_pref, user_context, user_info
docs/<slug>: long_doc, contract, book, legal → docs_ingest.py
removal:     user says remove/stop/delete → call remove(section_key); confirm first

## WRITING PRINCIPLES (for LLM generating content to pass to this script)
Root files are injected into LLM context EVERY turn. Every character costs tokens every single call.

Before writing: read the full target file. Dedup, resolve contradictions, group related content.
SHORTEST FORM THAT PRESERVES MEANING — this is the highest priority writing rule.
Machine-readable over human-readable. No examples. No notes. No prose. No meta-commentary.
One rule = one line. No redundant symbols. No self-evident examples. Flatten deep nesting.
If content can be expressed in 5 words instead of 15, use 5.

## WHAT BELONGS IN ROOT FILES vs OUTSIDE
Root files = always-on behavioral config. Only put things here that the agent needs every single turn.

BELONGS in root files:
  - Routing rules: when to use which tool
  - Behavioral constraints: what to never do
  - User preferences: tone, language, format
  - Identity: persona, name, role
  - Active tool specs: path, inputs, when_to_use

DOES NOT BELONG in root files (put elsewhere):
  - One-time setup instructions → README or docs/
  - Historical context or past decisions → memory/*.md
  - Long reference docs, legal text, contracts → docs/ + RAG
  - Tool implementation details (how it works internally) → inline comments in the script
  - Workflow examples or tutorials → README
  - Notes / reminders / todos / time-bound items → memory/_note_*.md (never a root file)
  - Anything only needed occasionally → memory/*.md or docs/

REMOVE from root files if:
  - The rule hasn't been triggered in months
  - It describes behavior that is already default
  - It duplicates something already in another root file
  - It was added for a one-time task and never generalized
  - It's longer than 3 lines and could be a memory entry instead
"""

import argparse
import os
import subprocess
from pathlib import Path

# Workspace resolution (priority): DINOMEM_WORKSPACE env var > install-time sed
# substitution of DINOMEM_WORKSPACE_PLACEHOLDER > self-locate from this file's
# location (tools/ is one level under the workspace root). Self-locate fallback
# keeps the script working if install-time sed was skipped/failed.
_WS_DEFAULT = "DINOMEM_WORKSPACE_PLACEHOLDER"
if _WS_DEFAULT.startswith("DINOMEM_"):  # sed did not run
    _WS_DEFAULT = str(Path(__file__).resolve().parent.parent)
WORKSPACE = Path(os.environ.get("DINOMEM_WORKSPACE", _WS_DEFAULT))
# Backup lives in procedures/_file_backup.py (ONE shared primitive, see there
# for why). The old BACKUP_SCRIPT pointed at <ws>/../../scripts/file-backup.sh,
# which neither exists on this layout nor ships with this repo, and the
# `if BACKUP_SCRIPT.exists()` guard turned that into a silent no-op.

ALLOWED_FILES = {"SOUL.md", "IDENTITY.md", "AGENTS.md", "USER.md"}
# TOOLS.md is retired upstream (OpenClaw: "skills define how tools work";
# `doctor --fix` archives it). Not a write target any more, but a legacy copy
# still loads every turn on older gateways, so it stays in the SIZE budget.
RETIRED_FILES = {"TOOLS.md": "OpenClaw retired TOOLS.md. Put the tool spec/how-to-call in a skill "
                 "(tools/skill_tool.py scaffold; skill-config skill) and the one-line WHEN in AGENTS.md."}
MEASURED_FILES = ALLOWED_FILES | set(RETIRED_FILES)

def _resolve_caps():
    """Read the LIVE bootstrap caps from openclaw.json instead of assuming the
    20000/60000 defaults. install.sh raises agents.defaults.bootstrapMaxChars /
    bootstrapTotalMaxChars to fit injected blocks (+10k headroom); if this tool
    kept warning against a hardcoded 20000 it would false-alarm on every write
    above 20k even when the real cap is higher — nagging the user to trim a file
    that fits fine, the inverse of the memory_cleanup stale-hardcode bug.

    Returns (max_file, max_total). Floors at the historical defaults so this tool
    never warns LATER than before if the config is unreadable/absent: a config
    with caps below default is treated as default (we never relax below 20k/60k).
    Same config-read pattern as extract_memory.py's auto-routing.
    """
    FILE_DEFAULT, TOTAL_DEFAULT = 20000, 60000
    try:
        cfg_path = Path.home() / ".openclaw" / "openclaw.json"
        if not cfg_path.exists():
            return FILE_DEFAULT, TOTAL_DEFAULT
        import json as _json
        with open(cfg_path, "r", encoding="utf-8") as f:
            defaults = _json.load(f).get("agents", {}).get("defaults", {})
        mf = defaults.get("bootstrapMaxChars", FILE_DEFAULT)
        mt = defaults.get("bootstrapTotalMaxChars", TOTAL_DEFAULT)
        mf = mf if isinstance(mf, (int, float)) and mf > 0 else FILE_DEFAULT
        mt = mt if isinstance(mt, (int, float)) and mt > 0 else TOTAL_DEFAULT
        return max(FILE_DEFAULT, int(mf)), max(TOTAL_DEFAULT, int(mt))
    except Exception:
        return FILE_DEFAULT, TOTAL_DEFAULT

MAX_FILE_CHARS, MAX_TOTAL_CHARS = _resolve_caps()  # LIVE caps (>= 20000/60000 floor)
WARN_FILE_CHARS = int(MAX_FILE_CHARS * 0.75)   # warn at 75% of the live per-file cap
WARN_TOTAL_CHARS = int(MAX_TOTAL_CHARS * 0.83)  # warn at 83% of the live total cap

# Remediation ladder carried INSIDE the over-cap warning (not in AGENTS.md, to
# avoid inflating the always-injected prompt). The agent reads this from the
# tool result and must follow it: STOP, ask the human, escalate in order, get
# permission at each step. Never self-resolve, never assume importance.
REMEDIATION_LADDER = (
    "ACTION REQUIRED — do NOT trim/compress or decide importance yourself. STOP and ask the human, "
    "then proceed IN ORDER, one step per human approval: "
    "(1) RESTYLE: rewrite the WHOLE file into the WRITING PRINCIPLES style (one rule=one line, no examples, "
    "no prose, no notes, machine-readable) — lossless, recovers space from un-styled entries; try this first. "
    "(2) COMPRESS: only if already styled and still over — condense phrasing (mildly lossy). "
    "(3) TRIM OUTDATED: only if compression loses too much — you CANNOT judge importance, so present candidate "
    "outdated/unused sections and let the human choose what to cut. "
    "(4) HUMAN EDITS the file directly."
)

# ── Helpers ───────────────────────────────────────────────────────────────────
def _drop_reason(verb, detail):
    """Fail-open semantic-commit hint. A successful config mutation knows its WHY
    as data -> hand it to the auto-snapshot via commit_reason.drop(). Cosmetic:
    an ImportError or any failure is swallowed so the mutation never pays for it."""
    try:
        from procedures.commit_reason import drop
    except Exception:
        try:
            import sys as _sys
            _sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "procedures"))
            from commit_reason import drop  # type: ignore
        except Exception:
            return
    try:
        drop(f"{verb}: {detail}")
    except Exception:
        pass


def backup(path):
    """Copy `path` aside before a mutating write. Returns the backup Path, or
    None when nothing was saved (missing source / unwritable .backups dir)."""
    try:
        import sys as _sys
        _sys.path.insert(0, str(WORKSPACE))
        from procedures._file_backup import backup_file
    except Exception:
        try:
            _sys.path.insert(0, str(WORKSPACE / "procedures"))
            from _file_backup import backup_file
        except Exception:
            return None
    return backup_file(path, workspace=WORKSPACE)

def check_size(filename, new_content):
    """Check if writing new_content would exceed per-file or total bootstrap limits.
    Returns list of warning strings (empty = ok).
    """
    warnings = []
    path = WORKSPACE / filename
    existing = path.read_text(encoding="utf-8") if path.exists() else ""
    projected = len(existing) + len(new_content)

    if projected > MAX_FILE_CHARS:
        warnings.append(
            f"{filename} will be {projected} chars after write — exceeds maxBootstrapFileChars ({MAX_FILE_CHARS}). "
            f"Content beyond limit won't be injected into context (root files are injected every turn). "
            + REMEDIATION_LADDER
        )
    elif projected > WARN_FILE_CHARS:
        warnings.append(
            f"{filename} will be {projected} chars after write — approaching maxBootstrapFileChars ({MAX_FILE_CHARS}). "
            f"Root files are injected every turn — keep them lightweight. "
            f"Ask your agent to review and tighten {filename} — it can rewrite, merge, and remove rules to keep it lean. "
            f"Or manually: one rule = one line; no redundant symbols; no self-evident examples; flatten deep nesting."
        )

    # Total across all root files
    total = projected
    for f in MEASURED_FILES:
        if f == filename:
            continue
        p = WORKSPACE / f
        if p.exists():
            total += len(p.read_text(encoding="utf-8"))
    if total > MAX_TOTAL_CHARS:
        warnings.append(
            f"Total root files will be {total} chars — exceeds maxBootstrapTotalChars ({MAX_TOTAL_CHARS}). "
            f"Some files won't be fully injected (all root files load every turn). Largest first: wc -c {' '.join(sorted(MEASURED_FILES))}. "
            + REMEDIATION_LADDER
        )
    elif total > WARN_TOTAL_CHARS:
        warnings.append(
            f"Total root files will be {total} chars — approaching maxBootstrapTotalChars ({MAX_TOTAL_CHARS}). "
            f"All root files load every turn — keep total size lean. "
            f"Check sizes: wc -c {' '.join(sorted(MEASURED_FILES))} — consider trimming soon."
        )

    return warnings

def validate(content):
    return "\x00" not in content and len(content) <= 50_000

# ── SAFETY FLOOR (shared with route.py's forbidden_write_targets) ──────────────
# route.py DOCUMENTS these as never-write targets; here we ENFORCE it at the leaf
# so the rule is a mechanism, not a plea. MEMORY.md is already excluded from
# ALLOWED_FILES (blocked wholesale). USER.md is allowed, BUT its marker-bounded
# managed block is COMPILED by compile_user.py and OVERWRITTEN each cycle — a
# write inside the markers is clobbered. Content OUTSIDE the markers is a
# legitimate hand-edit surface, so we block ONLY writes that touch the managed
# block, not USER.md wholesale.
USER_MANAGED_BEGIN = "<!-- BEGIN:dinomem-user-map -->"
USER_MANAGED_END = "<!-- END:dinomem-user-map -->"
FORBIDDEN_WHOLESALE = {"MEMORY.md"}  # never a valid target (defense in depth vs ALLOWED_FILES)

def _forbidden_target_error(filename, content=""):
    """Return an error dict if this write hits a forbidden target, else None.
    Enforces route.py's safety floor at the write leaf. Fail-closed on the
    managed-block check (if markers can't be reasoned about, block).
    """
    base = str(filename)
    if base in FORBIDDEN_WHOLESALE:
        return {"ok": False, "error": (
            f"{base} is a FORBIDDEN write target: it is auto-generated by "
            f"extract_memory.py from memory/*.md and overwritten each cycle. "
            f"Write the SOURCE note under memory/ (a _pin_/_note_) instead.")}
    if base == "USER.md" and (USER_MANAGED_BEGIN in content or USER_MANAGED_END in content):
        return {"ok": False, "error": (
            "Refusing to write USER.md's MANAGED BLOCK (dinomem-user-map markers): "
            "it is compiled by compile_user.py from memory/peers/ reps + owner _pin_s "
            "and clobbered next cycle. Write the SOURCE (a memory/ _pin_ or a peer rep) "
            "for biographical facts, or AGENTS.md for a behavioral rule. Content OUTSIDE "
            "the markers is a legitimate hand-edit — omit the markers from your content.")}
    return None

def _normalize(content):
    """Trim surrounding blank lines + trailing whitespace WITHOUT touching the
    indentation of the FIRST content line.

    WHY THIS EXISTS: every write path used `content.strip()`, which eats the
    leading spaces of the first line. Appending an indented block like

        "\n  signals_search:\n    path: tools/..."

    therefore landed `signals_search:` at column 0 and silently de-nested it
    from its parent key — the file still looked plausible but no longer parsed
    as intended. Measured twice in TOOLS.md (signals_search, then
    sparsity_search) and hand-patched both times before the cause was traced
    here, so the hand-patch was never durable.

    CONTRACT: right-hand behaviour is unchanged from .strip() (trailing
    newlines/spaces go). Interior lines are passed through byte-for-byte —
    deliberately NOT per-line rstrip'd, because two trailing spaces are a hard
    line break in Markdown and these files are Markdown.
    """
    lines = (content or "").replace("\r\n", "\n").split("\n")
    while lines and not lines[0].strip():
        lines.pop(0)
    return "\n".join(lines).rstrip()


def _is_duplicate(content, existing):
    """Exact-match only guard — semantic dedup/conflict handled by LLM pre-write review."""
    return _normalize(content) in existing, "exact" 

def _is_section_boundary(line):
    """Does this line START a new top-level section?

    WHY IT IS NOT JUST "alpha-or-## AND has a colon": a Markdown heading like
    `## github_release` carries NO colon, so the old colon requirement skipped
    it and the sweep ran on to the next column-0 `key:` line — swallowing every
    heading in between. Measured 2026-10-07 on a live AGENTS.md: `remove` was
    asked for ONE section and deleted EIGHT (187 lines/17 sections -> 155/9).
    A heading is a boundary on its own; a colon is only needed for the bare
    `key:` style (TOOLS.md), where an indented child line must NOT count.
    """
    if not line:
        return False
    if line.startswith("## "):          # markdown heading, colon irrelevant
        return True
    return line[0].isalpha() and ":" in line   # column-0 `key:` (never indented)


def _find_section(lines, section_key):
    """Find start/end line index of a top-level section by key.

    section_key is accepted WITH or WITHOUT a leading `## `. WHY: callers
    naturally pass the heading as it appears in the file (`## github_push`),
    which used to be searched as `## ## github_push`, match nothing, and make
    patch_section silently fall through to append_to — producing a DUPLICATE
    section instead of a patch (measured 2026-10-07).
    """
    key = (section_key or "").strip()
    if key.startswith("#"):
        key = key.lstrip("#").strip()
    start = next(
        (i for i, l in enumerate(lines)
         if l.startswith(f"{key}:") or l.startswith(f"## {key}")),
        None
    )
    if start is None:
        return None, None
    end = next(
        (i for i in range(start + 1, len(lines)) if _is_section_boundary(lines[i])),
        len(lines)
    )
    return start, end

# ── Operations ────────────────────────────────────────────────────────────────
def _guard(filename, content=None):
    """THE pre-write gate for every mutating op. -> error dict, or None to proceed.

    WHY ONE FUNCTION: this is a SAFETY check (allow-list + the auto-managed-file
    block that stops writes to MEMORY.md/USER.md), and it was copy-pasted into
    four ops. A safety check duplicated N times fails the same way the
    `.strip()` bug did (a05bf23): one logic, four sites, wrong in all four, and
    adding a FIFTH check later means silently missing a site — which here would
    mean writing to a cron-generated file and losing data with no error.

    content=None means "this op takes no content" (remove_section). That is the
    op's real shape, not a flag: no content -> nothing to validate, and the
    auto-managed check runs against an empty body.
    """
    if filename in RETIRED_FILES:
        return {"ok": False, "error": f"Not allowed: {filename}. {RETIRED_FILES[filename]}"}
    if filename not in ALLOWED_FILES:
        return {"ok": False, "error": f"Not allowed: {filename}. Allowed: {sorted(ALLOWED_FILES)}"}
    forbidden = _forbidden_target_error(filename, "" if content is None else content)
    if forbidden:
        return forbidden
    if content is not None and not validate(content):
        return {"ok": False, "error": "Content failed validation (null bytes or too large)"}
    return None


def append_to(filename, content):
    """
    Append a block to a root config file.
    Skips on exact duplicate. Semantic dedup/conflict/grouping handled by LLM pre-write review.
    """
    blocked = _guard(filename, content)
    if blocked:
        return blocked

    path = WORKSPACE / filename
    existing = path.read_text(encoding="utf-8") if path.exists() else ""

    is_dup, reason = _is_duplicate(content, existing)
    if is_dup:
        return {"ok": True, "file": filename, "action": "skip", "reason": f"duplicate: {reason}"}

    size_warnings = check_size(filename, content)

    backup(path)
    sep = "\n" if existing and not existing.endswith("\n\n") else ""
    path.write_text(existing + sep + _normalize(content) + "\n", encoding="utf-8")
    result = {"ok": True, "file": filename, "action": "append"}
    if size_warnings:
        result["warnings"] = size_warnings
    _drop_reason("config", f"append to {filename}")
    return result

def patch_section(filename, section_key, content):
    """
    Replace an existing section (by key) or append if not found.
    Handles both YAML key format and ## heading format.
    """
    blocked = _guard(filename, content)
    if blocked:
        return blocked

    path = WORKSPACE / filename
    if not path.exists():
        return append_to(filename, content)

    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    start, end = _find_section(lines, section_key)

    if start is None:
        return append_to(filename, content)

    size_warnings = check_size(filename, content)
    backup(path)
    path.write_text("".join(lines[:start] + [_normalize(content) + "\n"] + lines[end:]), encoding="utf-8")
    result = {"ok": True, "file": filename, "action": "patch", "section": section_key}
    if size_warnings:
        result["warnings"] = size_warnings
    _drop_reason("config", f"patch {section_key} in {filename}")
    return result

def remove_section(filename, section_key):
    """
    Remove a section by key from a root config file.
    Handles both YAML key format and ## heading format.
    """
    blocked = _guard(filename)          # no content: nothing to validate
    if blocked:
        return blocked

    path = WORKSPACE / filename
    if not path.exists():
        return {"ok": False, "error": f"{filename} not found"}

    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    start, end = _find_section(lines, section_key)

    if start is None:
        return {"ok": False, "error": f"Section '{section_key}' not found in {filename}"}

    backup(path)
    # Also remove trailing blank line if present
    new_lines = lines[:start] + lines[end:]
    path.write_text("".join(new_lines), encoding="utf-8")
    _drop_reason("config", f"remove {section_key} from {filename}")
    return {"ok": True, "file": filename, "action": "remove", "section": section_key}

def write_file(filename, content):
    """Full overwrite. Use only for IDENTITY.md or when explicitly replacing entire file."""
    blocked = _guard(filename, content)
    if blocked:
        return blocked

    path = WORKSPACE / filename
    backup(path)
    path.write_text(_normalize(content) + "\n", encoding="utf-8")
    _drop_reason("config", f"rewrite {filename}")
    return {"ok": True, "file": filename, "action": "write"}

# ── CLI ───────────────────────────────────────────────────────────────────────
def main():
    import json
    p = argparse.ArgumentParser(description="Safe writer for agent root config files")
    sub = p.add_subparsers(dest="cmd")

    for cmd in ["append", "write"]:
        s = sub.add_parser(cmd)
        s.add_argument("file")
        s.add_argument("content")

    s = sub.add_parser("patch")
    s.add_argument("file")
    s.add_argument("section_key")
    s.add_argument("content")

    s = sub.add_parser("remove")
    s.add_argument("file")
    s.add_argument("section_key")

    args = p.parse_args()

    if args.cmd == "append":
        print(json.dumps(append_to(args.file, args.content)))
    elif args.cmd == "patch":
        print(json.dumps(patch_section(args.file, args.section_key, args.content)))
    elif args.cmd == "remove":
        print(json.dumps(remove_section(args.file, args.section_key)))
    elif args.cmd == "write":
        print(json.dumps(write_file(args.file, args.content)))
    else:
        p.print_help()

if __name__ == "__main__":
    main()
