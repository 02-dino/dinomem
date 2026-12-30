# dinomem on Cursor (first-class native adapter)

> One of the dinomem harness adapters — see [adapters/README.md](../README.md)
> for choosing and the capability matrix, and [docs/HARNESS.md](../../docs/HARNESS.md)
> for the spec. Every named harness has a dedicated adapter; the
> [generic adapter](../generic/README.md) remains for unnamed shell-capable agents.

This adapter wires an **existing** dinomem workspace (local, or remote over
SSH) into Cursor using its native instruction/skills surfaces, while
the memory data plane (archive, indexes, embedding services, bulk jobs)
stays where it already runs. Installer-tested in temp dirs
(`test/cursor_adapter_test.sh`); live behavior depends on your Cursor
version — see caveats.

## Prerequisites

- An existing dinomem workspace (installed via the OpenClaw core path, or
  any workspace with the standard `memory/` layout), local or on an SSH
  host. This adapter does not create the data plane.
- Cursor installed / available in the target project or profile.

## Install

```bash
bash scripts/install.sh --harness cursor --remote user@host:/path/to/workspace --target /path/to/project
# Local workspace
bash scripts/install.sh --harness cursor --workspace /path/to/workspace --target /path/to/project
```

Flags (identical across adapters): `--workspace PATH` or
`--remote user@host:PATH`, `--target DIR`, `--skills-dir DIR`,
`--instructions FILE` (relative = against `--target`; `MEMORY.md` is
refused), `--dry-run` (writes nothing), `--force` (allow repointing an
existing config). Defaults: --target = current project, skills = `<target>/.cursor/skills`, instructions = `<target>/.cursor/rules/dinomem.mdc` (dedicated rule file). Idempotent; instruction file
and config are backed up (timestamped) before any change. If the
instruction file is not script-writable, the block is saved as
`agents-block.pending.md` next to the config.

`--harness auto` may select this adapter only when its fingerprint is the
sole one detected; ambiguity fails closed and generic is never
auto-selected. Explicit `--harness cursor` always works.

## Verify / uninstall

```bash
bash adapters/cursor/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/cursor/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

Verify is read-only and honors `DINOMEM_SSH_OPTS`. Uninstall removes
exactly what install added (wrapper skills, config, instruction block)
and never touches workspace data or `MEMORY.md`.

## What gets installed

- Wrapper skills `memory-pinning` + `dinomem-memory` (recall-first,
  owner-only corpus gate, surface arbiter, host-cron rule).
- Config `dinomem-cursor/config.json` in the skills dir (mode, workspace,
  target, skills dir, instructions, version) — skills/code read it; no
  hardcoded paths.
- `schedules.md` next to the config: host-side jobs doc. The installer
  creates no cron jobs and registers no local timer.
- A marker-bounded block in the instruction file (replaced in place on
  re-run, backup first).

## Capability mapping

| Core need | Cursor equivalent |
|---|---|
| Instruction file | `.cursor/rules/dinomem.mdc` project rule, `alwaysApply: true` frontmatter — included in every Agent chat. Dedicated file: installer refuses to clobber a pre-existing non-dinomem file without `--force` (backup first); uninstall removes it when only adapter content remains |
| Skills | `.cursor/skills/<name>/SKILL.md` (Agent Skills) |
| Native memory search | Cursor Memories (if enabled) are Cursor-owned; archive recall via rule + skills + terminal/SSH. Adapter never writes Cursor memory |
| Scope limits | Rules apply to Agent chat only — not Tab completion, inline edit, or Bugbot. Legacy `.cursorrules` is deprecated and not written |
| Scheduler | Host crontab/systemd on the workspace host (schedules.md); Cursor has no dinomem scheduler wiring |
| Compaction-model config | None assumed; bulk jobs route to the workspace host's cheap model (`DINOMEM_CHEAP_MODEL`) |

## Caveats

Commit `.cursor/rules/dinomem.mdc` and `.cursor/skills/` to share with a team — but the config inside the skills dir records your workspace path/SSH target; keep `dinomem-cursor/config.json` out of shared repos or repoint it per machine with `--force`.

## Non-goals

No Docker or TEI install. No harness config patching. No `MEMORY.md`
rewrite. No cron creation, and never a schedule on an ephemeral harness
timer. Bulk extraction/review stays on the workspace host; this adapter is
the operator surface, not a second data plane.
