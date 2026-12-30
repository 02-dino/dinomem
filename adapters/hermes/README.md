# dinomem on Hermes Agent (Nous Research) (first-class native adapter)

> One of the dinomem harness adapters — see [adapters/README.md](../README.md)
> for choosing and the capability matrix, and [docs/HARNESS.md](../../docs/HARNESS.md)
> for the spec. Every named harness has a dedicated adapter; the
> [generic adapter](../generic/README.md) remains for unnamed shell-capable agents.

This adapter wires an **existing** dinomem workspace (local, or remote over
SSH) into Hermes Agent (Nous Research) using its native instruction/skills surfaces, while
the memory data plane (archive, indexes, embedding services, bulk jobs)
stays where it already runs. Installer-tested in temp dirs
(`test/hermes_adapter_test.sh`); live behavior depends on your Hermes Agent (Nous Research)
version — see caveats.

## Prerequisites

- An existing dinomem workspace (installed via the OpenClaw core path, or
  any workspace with the standard `memory/` layout), local or on an SSH
  host. This adapter does not create the data plane.
- Hermes Agent (Nous Research) installed / available in the target project or profile.

## Install

```bash
# Profile scope (default): ~/.hermes/AGENTS.md + ~/.hermes/skills
bash scripts/install.sh --harness hermes --remote user@host:/path/to/workspace
# Local workspace
bash scripts/install.sh --harness hermes --workspace /path/to/workspace
# Project scope: AGENTS.md in the project, skills in .agents/skills
# (then run `hermes skills trust` in the project so Hermes loads them)
bash scripts/install.sh --harness hermes --remote user@host:/path/to/workspace --target /path/to/project --skills-dir /path/to/project/.agents/skills
```

Flags (identical across adapters): `--workspace PATH` or
`--remote user@host:PATH`, `--target DIR`, `--skills-dir DIR`,
`--instructions FILE` (relative = against `--target`; `MEMORY.md` is
refused), `--dry-run` (writes nothing), `--force` (allow repointing an
existing config). Defaults: --target = `${HERMES_HOME:-~/.hermes}` (profile home), skills = `<target>/skills`, instructions = `<target>/AGENTS.md`. Idempotent; instruction file
and config are backed up (timestamped) before any change. If the
instruction file is not script-writable, the block is saved as
`agents-block.pending.md` next to the config.

`--harness auto` may select this adapter only when its fingerprint is the
sole one detected; ambiguity fails closed and generic is never
auto-selected. Explicit `--harness hermes` always works.

## Verify / uninstall

```bash
bash adapters/hermes/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/hermes/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

Verify is read-only and honors `DINOMEM_SSH_OPTS`. Uninstall removes
exactly what install added (wrapper skills, config, instruction block)
and never touches workspace data or `MEMORY.md`.

## What gets installed

- Wrapper skills `memory-pinning` + `dinomem-memory` (recall-first,
  owner-only corpus gate, surface arbiter, host-cron rule).
- Config `dinomem-hermes/config.json` in the skills dir (mode, workspace,
  target, skills dir, instructions, version) — skills/code read it; no
  hardcoded paths.
- `schedules.md` next to the config: host-side jobs doc. The installer
  creates no cron jobs and registers no local timer.
- A marker-bounded block in the instruction file (replaced in place on
  re-run, backup first).

## Capability mapping

| Core need | Hermes equivalent |
|---|---|
| Instruction file | `AGENTS.md` in the profile/working directory. Precedence: `.hermes.md` > `AGENTS.md` > `CLAUDE.md` — if `.hermes.md` exists, verify warns and you should merge the block into it |
| Skills | Profile `~/.hermes/skills/<name>/SKILL.md`; project `.agents/skills/` after `hermes skills trust`; shared dirs via `skills.external_dirs` in `~/.hermes/config.yaml` (adapter does not patch config) |
| Native memory search | Hermes persistent memory is Hermes-owned (curated layer); archive recall via wrapper skills + terminal/SSH. Adapter never writes Hermes memory files |
| Scheduler | Hermes has native cron, but dinomem judgment/plumbing jobs stay on the workspace host under one operator (schedules.md) — do not duplicate them into Hermes cron |
| Compaction-model config | None assumed; bulk jobs route to the workspace host's cheap model (`DINOMEM_CHEAP_MODEL`) |

## Caveats

Hermes can edit skills in shared/external dirs — a change there reaches other harnesses sharing the dir. Keep the dinomem wrapper skills profile-local unless you want that.

## Non-goals

No Docker or TEI install. No harness config patching. No `MEMORY.md`
rewrite. No cron creation, and never a schedule on an ephemeral harness
timer. Bulk extraction/review stays on the workspace host; this adapter is
the operator surface, not a second data plane.
