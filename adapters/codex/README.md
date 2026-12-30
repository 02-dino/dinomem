# dinomem on Codex (OpenAI) (first-class native adapter)

> One of the dinomem harness adapters — see [adapters/README.md](../README.md)
> for choosing and the capability matrix, and [docs/HARNESS.md](../../docs/HARNESS.md)
> for the spec. Every named harness has a dedicated adapter; the
> [generic adapter](../generic/README.md) remains for unnamed shell-capable agents.

This adapter wires an **existing** dinomem workspace (local, or remote over
SSH) into Codex (OpenAI) using its native instruction/skills surfaces, while
the memory data plane (archive, indexes, embedding services, bulk jobs)
stays where it already runs. Installer-tested in temp dirs
(`test/codex_adapter_test.sh`); live behavior depends on your Codex (OpenAI)
version — see caveats.

## Prerequisites

- An existing dinomem workspace (installed via the OpenClaw core path, or
  any workspace with the standard `memory/` layout), local or on an SSH
  host. This adapter does not create the data plane.
- Codex (OpenAI) installed / available in the target project or profile.

## Install

```bash
# Project scope (default): AGENTS.md + .agents/skills in the repo
bash scripts/install.sh --harness codex --remote user@host:/path/to/workspace --target /path/to/project
# Local workspace
bash scripts/install.sh --harness codex --workspace /path/to/workspace --target /path/to/project
# Personal scope: ~/.codex/AGENTS.md (global) + ~/.agents/skills (personal)
bash scripts/install.sh --harness codex --remote user@host:/path/to/workspace --target ~/.codex --skills-dir ~/.agents/skills
# Legacy skills location (deprecated, still scanned by current Codex):
bash scripts/install.sh --harness codex --remote user@host:/path/to/workspace --target ~/.codex --skills-dir ~/.codex/skills
```

Flags (identical across adapters): `--workspace PATH` or
`--remote user@host:PATH`, `--target DIR`, `--skills-dir DIR`,
`--instructions FILE` (relative = against `--target`; `MEMORY.md` is
refused), `--dry-run` (writes nothing), `--force` (allow repointing an
existing config). Defaults: --target = current project, skills = `<target>/.agents/skills`, instructions = `<target>/AGENTS.md`. Idempotent; instruction file
and config are backed up (timestamped) before any change. If the
instruction file is not script-writable, the block is saved as
`agents-block.pending.md` next to the config.

`--harness auto` may select this adapter only when its fingerprint is the
sole one detected; ambiguity fails closed and generic is never
auto-selected. Explicit `--harness codex` always works.

## Verify / uninstall

```bash
bash adapters/codex/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/codex/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

Verify is read-only and honors `DINOMEM_SSH_OPTS`. Uninstall removes
exactly what install added (wrapper skills, config, instruction block)
and never touches workspace data or `MEMORY.md`.

## What gets installed

- Wrapper skills `memory-pinning` + `dinomem-memory` (recall-first,
  owner-only corpus gate, surface arbiter, host-cron rule).
- Config `dinomem-codex/config.json` in the skills dir (mode, workspace,
  target, skills dir, instructions, version) — skills/code read it; no
  hardcoded paths.
- `schedules.md` next to the config: host-side jobs doc. The installer
  creates no cron jobs and registers no local timer.
- A marker-bounded block in the instruction file (replaced in place on
  re-run, backup first).

## Capability mapping

| Core need | Codex equivalent |
|---|---|
| Instruction file | `AGENTS.md` chain: global `~/.codex/AGENTS.md`, then repo root → cwd (`AGENTS.override.md` wins per directory) — marker block in the file you point at |
| Skills | `.agents/skills/<name>/SKILL.md` (repo), `~/.agents/skills/` (personal), `/etc/codex/skills` (admin). Legacy `~/.codex/skills/` is deprecated but still scanned; `--skills-dir` can target it |
| Native memory search | Codex has no dinomem-style curated memory file this adapter touches; archive recall via wrapper skills + shell/SSH |
| Config | `~/.codex/config.toml` — never patched by this adapter |
| Scheduler | Host crontab/systemd on the workspace host (schedules.md) |
| Compaction-model config | No OpenClaw-style anchor assumed; bulk jobs route to the workspace host's cheap model (`DINOMEM_CHEAP_MODEL`) |

## Caveats

Codex caps combined AGENTS.md size (`project_doc_max_bytes`, default 32 KiB) — the dinomem block is deliberately short; detail lives in the skills. If an `AGENTS.override.md` sits beside your `AGENTS.md`, Codex reads the override instead: point `--instructions AGENTS.override.md` at it.

## Non-goals

No Docker or TEI install. No harness config patching. No `MEMORY.md`
rewrite. No cron creation, and never a schedule on an ephemeral harness
timer. Bulk extraction/review stays on the workspace host; this adapter is
the operator surface, not a second data plane.
