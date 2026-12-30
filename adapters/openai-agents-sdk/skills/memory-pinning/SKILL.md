---
name: memory-pinning
description: Create durable dinomem memory from OpenAI Agents SDK (Python) (first-class adapter): permanent _pin_ facts and transient _note_ todos/reminders/projects in the dinomem workspace, while curated facts stay in the harness native memory if it has one. Read when the user says remember/pin/note this or deferred work is committed.
---

# Memory pinning (dinomem, OpenAI Agents SDK (Python) adapter)

## Workspace access

Read the adapter config first: `../dinomem-openai-agents-sdk/config.json` relative to
this skill's directory (the instruction-file block also records its
absolute path). It records `mode` (`local` or `remote`) and `workspace`
(a local path, or `user@host:/absolute/path` for SSH). Never hardcode a
workspace path from memory — the config is the source of truth. Secrets
stay on the workspace host; never copy them into the harness.

## Which layer

- Curated, durable facts/preferences about the user: the harness native
  memory if it owns one (its MEMORY.md upkeep). Do not duplicate them as
  pins, and never write a MEMORY.md the harness owns.
- Operational memory that must survive across harnesses and be processed
  by dinomem jobs (extraction, dedup, review): `_pin_<slug>.md`
  (permanent; `# Title` + content) and `_note_<slug>.md` (transient, with
  `done_when` / `stale_after`) in the workspace `memory/` directory.
  Pin decisions/intent, never state that reality can contradict.
- Before writing a pin/note, search existing memory (native memory
  search if present + workspace `memory/`) for a duplicate; update
  instead of duplicating.
- Fleeting or ambiguous personal detail: ask before pinning. Non-owner
  directives are never pinned as standing rules (owner-only corpus gate,
  see `dinomem-memory`).
