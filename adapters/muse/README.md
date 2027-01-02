# dinomem on Muse

> Shared flags, install/verify/uninstall behavior, and non-goals: [adapters/README.md](../README.md#common-adapter-behavior). Capability matrix: [docs/HARNESS.md](../../docs/HARNESS.md#capability-matrix).

Wrapper skills, config, and an AGENTS.md block that let a Muse agent operate an existing dinomem workspace, local or remote over SSH. Live install.

## Prerequisites

- An existing dinomem workspace, local or on an SSH host.
- Muse with custom skills (`~/workspace/custom-skills/`).

## Install

```bash
# Muse, workspace on an SSH host
bash scripts/install.sh --harness muse --remote user@host:/path/to/workspace

# Muse, local workspace
bash scripts/install.sh --harness muse --workspace /path/to/workspace

# Auto-detect (selects only if exactly one harness is detected)
bash scripts/install.sh --harness auto --remote user@host:/path/to/workspace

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

## What gets installed

- Wrapper skills in `~/workspace/custom-skills/`: `memory-pinning`, `dinomem-memory`, `ruminate-bootstrap`, `process-hygiene`.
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
| System crontab plumbing | Workspace host |
| TEI / vector stores | Workspace host |

Muse-specific non-goals: no `MEMORY.md` rewrite (Muse owns its curated memory file) and never a crontab/systemd timer on the Muse VM.
