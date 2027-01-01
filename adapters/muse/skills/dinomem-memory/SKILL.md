---
name: dinomem-memory
description: Operate dinomem memory from Muse: recall-first discipline, open-notes cold start, surface arbiter (record vs govern), and backup/restore pointers. Read at session start for ongoing work and before claiming prior context is missing.
---

# dinomem memory (Muse)

## Workspace access

Read `~/workspace/custom-skills/dinomem-muse/config.json` first. It records
`mode` (`local` or `remote`) and `workspace` (a local path, or
`user@host:/absolute/path` for SSH). Run workspace commands directly for
local mode; for remote mode run them over SSH on that host, in that
directory. Never hardcode a workspace path from memory — the config is the
source of truth. Secrets stay on the workspace host; never copy them here.

## Recall first

Before answering from assumption about prior work, decisions, people, or
preferences: search Muse native memory, then the dinomem workspace archive
(`memory/`, and hybrid recall tooling if neuron is installed). Never claim
absence from a single search.

## Open-notes cold start

At the start of work that may continue earlier threads, list open
`_note_*.md` files in the workspace and read the relevant `resume_state`
before resuming. Claim a note before editing it if a scheduled job could
touch it.

## Surface arbiter

Record (a fact/outcome) -> memory. Govern (a rule that must shape future
turns) -> a structural check first when the violation is mechanically
checkable (lint/script/test/runtime check) — writing the same instruction
a second time makes that escalation mandatory, never duplicate prose —
else AGENTS.md or a skill. A rule parked in memory is never loaded.
Scheduling -> workspace-host crontab/systemd timer (never a Muse VM
timer; those do not survive to the next day); event reaction -> Muse hooks.

## Backup / restore

Use the workspace backup procedures documented in the repo
(`procedures/workspace_backup.py`); verify against a pre-incident snapshot
before claiming anything is recovered. The Muse adapter itself never
writes MEMORY.md or workspace data.

## Obsidian export

On the workspace host: `python3 procedures/obsidian_export.py --out <vault-dir>`
exports `memory/` as an Obsidian-openable vault with a wikilink index
(`--index-format markdown` / `--link-mode symlink` optional). The vault
is a snapshot; dinomem never reads it back.
