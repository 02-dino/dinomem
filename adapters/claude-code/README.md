# dinomem on Claude Code (first-class native adapter)

> One of the dinomem harness adapters — see [adapters/README.md](../README.md)
> for choosing and the capability matrix, and [docs/HARNESS.md](../../docs/HARNESS.md)
> for the spec. Every named harness has a dedicated adapter; the
> [generic adapter](../generic/README.md) remains for unnamed shell-capable agents.

This adapter wires an **existing** dinomem workspace (local, or remote over
SSH) into Claude Code using its native instruction/skills surfaces, while
the memory data plane (archive, indexes, embedding services, bulk jobs)
stays where it already runs. Installer-tested in temp dirs
(`test/claude-code_adapter_test.sh`); live behavior depends on your Claude Code
version — see caveats.

## Prerequisites

- An existing dinomem workspace (installed via the OpenClaw core path, or
  any workspace with the standard `memory/` layout), local or on an SSH
  host. This adapter does not create the data plane.
- Claude Code installed / available in the target project or profile.

## Install

```bash
# Project scope (default): CLAUDE.md + .claude/skills in the project
bash scripts/install.sh --harness claude-code --remote user@host:/path/to/workspace --target /path/to/project
# Local workspace
bash scripts/install.sh --harness claude-code --workspace /path/to/workspace --target /path/to/project
# User scope: ~/.claude/CLAUDE.md + ~/.claude/skills
bash scripts/install.sh --harness claude-code --remote user@host:/path/to/workspace --target ~/.claude --skills-dir ~/.claude/skills
```

Flags (identical across adapters): `--workspace PATH` or
`--remote user@host:PATH`, `--target DIR`, `--skills-dir DIR`,
`--instructions FILE` (relative = against `--target`; `MEMORY.md` is
refused), `--dry-run` (writes nothing), `--force` (allow repointing an
existing config). Defaults: `--target` = current project, skills = `<target>/.claude/skills`, instructions = `<target>/CLAUDE.md`. Idempotent; instruction file
and config are backed up (timestamped) before any change. If the
instruction file is not script-writable, the block is saved as
`agents-block.pending.md` next to the config.

`--harness auto` may select this adapter only when its fingerprint is the
sole one detected; ambiguity fails closed and generic is never
auto-selected. Explicit `--harness claude-code` always works.

## Verify / uninstall

```bash
bash adapters/claude-code/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/claude-code/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

Verify is read-only and honors `DINOMEM_SSH_OPTS`. Uninstall removes
exactly what install added (wrapper skills, config, instruction block)
and never touches workspace data or `MEMORY.md`.

## What gets installed

- Wrapper skills `memory-pinning` + `dinomem-memory` (recall-first,
  owner-only corpus gate, surface arbiter, host-cron rule).
- Config `dinomem-claude-code/config.json` in the skills dir (mode, workspace,
  target, skills dir, instructions, version) — skills/code read it; no
  hardcoded paths.
- `schedules.md` next to the config: host-side jobs doc. The installer
  creates no cron jobs and registers no local timer.
- A marker-bounded block in the instruction file (replaced in place on
  re-run, backup first).

## Capability mapping

| Core need | Claude Code equivalent |
|---|---|
| Instruction file | `CLAUDE.md` (project) or `~/.claude/CLAUDE.md` (user) — marker block |
| Skills | `.claude/skills/<name>/SKILL.md` project, `~/.claude/skills/` user; invoke `/dinomem-memory`, `/memory-pinning` or let Claude select by description |
| Native memory search | Claude Code auto-memory (its own `MEMORY.md`) is the curated layer; archive recall via wrapper skills + shell/SSH. Adapter never writes auto-memory |
| Hooks | Claude Code hooks exist but this adapter installs none (no harness config patching); recall-first/cold-start are CLAUDE.md rules |
| Scheduler | Host crontab/systemd on the workspace host (schedules.md); no Claude Code cron wiring |
| Compaction-model config | Not an OpenClaw-style anchor here; bulk jobs route to the workspace host's cheap model (`DINOMEM_CHEAP_MODEL`) |

## Caveats

Claude Code also reads `AGENTS.md` in recent versions, but `CLAUDE.md` is its native instruction file and is what this adapter writes. Restart/reload the session after install so skills are discovered.

## Non-goals

No Docker or TEI install. No harness config patching. No `MEMORY.md`
rewrite. No cron creation, and never a schedule on an ephemeral harness
timer. Bulk extraction/review stays on the workspace host; this adapter is
the operator surface, not a second data plane.
