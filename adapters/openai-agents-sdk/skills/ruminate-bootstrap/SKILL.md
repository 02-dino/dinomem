---
name: ruminate-bootstrap
description: One-shot bootstrap mining of existing owner history into dinomem memory from OpenAI Agents SDK (Python) — frequency/impact filter, quote-the-user evidence, approval table before any ingest, dry-run by default. Read when setting up dinomem over prior chat history or when the owner asks to seed memory from old conversations.
---

# Ruminate bootstrap (OpenAI Agents SDK (Python))

Read the adapter config first: `../dinomem-openai-agents-sdk/config.json` relative to this skill's directory. It records `mode` (`local` or
`remote`) and `workspace`. Run the commands below in that workspace
(over SSH for remote mode); history sources stay where they are and
secrets are never copied into the harness.

## What it is

One-shot bootstrap for a fresh install with existing history. It mines
owner history for durable candidates (preferences, rules, identity facts),
filters by frequency and impact, and presents an approval table where
every candidate carries a verbatim quote of the user as evidence.
Dry-run is the default; nothing is ingested before explicit approval.

## Flow

1. **Mine (dry-run, writes nothing to memory):**
   `python3 procedures/ruminate_bootstrap.py --source <history-dir-or-file> --plan-out plan.json`
   Sources: `.md`/`.txt` exports and `.jsonl` session archives (user-role
   messages only). Default source is the workspace `memory/`. Mine owner
   history only — a non-owner directive is never a standing rule.
2. **Approval table before apply:** show the owner the table (candidate,
   frequency, impact, destination, quote). The owner approves rows by
   setting `"approved": true` in the plan; candidate text and destination
   are editable there. Never approve rows on the owner's behalf.
3. **Apply (explicit):**
   `python3 procedures/ruminate_bootstrap.py --apply --plan plan.json`
   Approved memory rows become `memory/_pin_ruminate-<slug>.md` with their
   evidence quotes; existing files are never overwritten. Approved govern
   rows are not written by the tool — route each through
   `tools/route.py classify` (structural check when mechanically
   checkable, else skill/root). A marker under `kb/` makes apply one-shot;
   re-applying needs `--force`.

## Filter

A candidate survives when impact clears the bar (standing rule >
preference > identity fact) and it either recurs across sources or is
high-impact on a single occurrence. Tune with `--min-frequency` /
`--min-impact`; a candidate with no quote evidence never reaches the table.
