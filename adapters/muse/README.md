# dinomem on Muse (first-class native adapter)

> One of the dinomem harness adapters — see [adapters/README.md](../README.md) for choosing and the capability matrix, and [docs/HARNESS.md](../../docs/HARNESS.md) for the spec. Claude Code, Codex, Cursor, Hermes, and the OpenAI Agents SDK have their own native adapters; the [generic adapter](../generic/README.md) is for unnamed shell-capable agents.

Muse support for dinomem: wrapper skills, config, and an AGENTS.md block
that let a Muse agent operate an existing dinomem workspace — local, or
remote over SSH — while the memory data plane (archive, indexes, embedding
services, bulk jobs) stays where it already runs.

## Prerequisites

- An existing dinomem workspace (installed via the OpenClaw path, or any
  workspace with the standard `memory/` layout), local or on an SSH host.
- Muse with custom skills (`~/workspace/custom-skills/`).

## Install

Pick a harness explicitly, or let the installer detect it:

```bash
# Muse, workspace on an SSH host
bash scripts/install.sh --harness muse --remote user@host:/path/to/workspace

# Muse, local workspace
bash scripts/install.sh --harness muse --workspace /path/to/workspace

# Auto-detect (fails closed if both or neither harness is detected)
bash scripts/install.sh --harness auto --remote user@host:/path/to/workspace

# No --harness flag = OpenClaw install, exactly as before
bash scripts/install.sh --workspace ~/.openclaw/workspace-myagent --agent-id myagent
```

Adapter flags: `--workspace PATH` or `--remote user@host:PATH`,
`--muse-home DIR` (default `$MUSE_HOME` or `$HOME`), `--dry-run`,
`--force`. The installer is idempotent and backs up AGENTS.md before
writing its marker-bounded block.

## Verify / uninstall

```bash
bash adapters/muse/verify.sh [--muse-home DIR]
bash adapters/muse/uninstall.sh [--muse-home DIR] [--dry-run]
```

Uninstall removes the wrapper skills, config, and AGENTS.md block. It never
touches workspace data or MEMORY.md. If AGENTS.md is not script-writable,
the installer saves the block as `agents-block.pending.md` next to the
config for the agent/user to append. Verify honors `DINOMEM_SSH_OPTS` for
non-default SSH identity/known-hosts setups.

## What gets installed

- Wrapper skills in `~/workspace/custom-skills/`: `memory-pinning`, `dinomem-memory`.
- Config at `~/workspace/custom-skills/dinomem-muse/config.json`
  (mode, workspace, version) — skills read it; no hardcoded paths.
- `schedules.md` next to the config: judgment jobs to schedule on the
  workspace host. The installer creates no cron jobs and registers no
  local crontab/systemd timer on the Muse VM (Muse VM timers do not
  survive to the next day).
- A marker-bounded block in `~/AGENTS.md` (replaced in place on re-run).

## Harness mapping

| OpenClaw mechanism | Muse equivalent |
|---|---|
| Native memory_search/memory_get | Muse memory search (curated layer) + workspace archive recall |
| Recall-gate plugin | AGENTS.md recall-first rule + routing skills |
| Open-notes bootstrap hook | Cold-start rule in the AGENTS.md block |
| Session extraction cron | Muse native memory upkeep; bulk extraction stays on workspace host |
| Gateway/agent crons (judgment) | Host-side triggers on the workspace host, Muse supervising over SSH (see schedules.md), cut over per job |
| System crontab plumbing | Unchanged, on the workspace host |
| TEI / vector stores | Unchanged, on the workspace host |
| Compaction-model config | Not configurable on Muse (runtime-managed; no compaction-vs-primary split). Bulk jobs route to the workspace-host cheap model — no OpenClaw-style `compaction.model` anchor exists here |

## Non-goals

No Docker or TEI install. No OpenClaw config patching. No MEMORY.md
rewrite — Muse owns its curated memory file. No cron creation, and
never a crontab/systemd timer on the Muse VM. Bulk
extraction/review/synthesis stays on the workspace host; this adapter is
the operator surface, not a second data plane.
