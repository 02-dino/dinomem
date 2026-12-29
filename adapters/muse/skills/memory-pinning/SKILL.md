---
name: memory-pinning
description: Create durable dinomem memory from Muse: permanent _pin_ facts and transient _note_ todos/reminders/projects in the dinomem workspace, while curated facts about the user go to Muse native memory. Read when the user says remember/pin/note this or deferred work is committed.
---

# Memory pinning (dinomem on Muse)

## Workspace access

Read `~/workspace/custom-skills/dinomem-muse/config.json` first. It records
`mode` (`local` or `remote`) and `workspace` (a local path, or
`user@host:/absolute/path` for SSH). Run workspace commands directly for
local mode; for remote mode run them over SSH on that host, in that
directory. Never hardcode a workspace path from memory — the config is the
source of truth. Secrets stay on the workspace host; never copy them here.

## Which layer

- Curated, durable facts/preferences about the user: Muse native memory
  (MEMORY.md upkeep). Do not duplicate them as pins.
- Operational memory that must survive across harnesses and be processed by
  dinomem jobs (extraction, dedup, review): `_pin_*.md` (permanent) and
  `_note_*.md` (transient, with `done_when` / `stale_after`) in the
  workspace `memory/` directory, using the formats in the repo's
  memory-pinning skill.
- Before writing a pin/note, search existing memory (Muse memory search +
  workspace `memory/`) for a duplicate; update instead of duplicating.
- Fleeting or ambiguous personal detail: ask before pinning.
