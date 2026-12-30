# dinomem on any shell-capable harness (generic adapter)

The generic adapter wires dinomem into an agent harness that has three
things: a shell (local or SSH to the workspace host), an always-loaded
instruction file (`AGENTS.md`, `CLAUDE.md`, or equivalent), and a skills
directory of `SKILL.md` files. Named harnesses (Claude Code, Codex,
Cursor, Hermes, OpenAI Agents SDK, Muse, OpenClaw) each have a dedicated
native adapter — prefer those; generic is for unnamed shell-capable
agents. See [docs/HARNESS.md](../../docs/HARNESS.md) for the capability
matrix and contract.

It installs neutral wrapper skills, a config, and a marker-bounded
instruction block that operate an **existing** dinomem workspace — local,
or remote over SSH — while the memory data plane (archive, indexes,
embedding services, bulk jobs) stays where it already runs.

## Prerequisites

- An existing dinomem workspace (installed via the OpenClaw core path, or
  any workspace with the standard `memory/` layout), local or on an SSH
  host. The generic adapter does not create the data plane.
- A harness home/project directory (`--target`) with an instruction file
  and a skills directory you can point the installer at.

## Install

Generic is **explicit-only** — `--harness auto` never selects it:

```bash
# Workspace on an SSH host; Claude Code-style layout as an example
bash scripts/install.sh --harness generic \
  --remote user@host:/path/to/workspace \
  --target /path/to/project \
  --skills-dir /path/to/project/.claude/skills \
  --instructions CLAUDE.md

# Local workspace; defaults: --target $PWD, --skills-dir <target>/skills,
# --instructions AGENTS.md
bash scripts/install.sh --harness generic --workspace /path/to/workspace

# Preview first (writes nothing)
bash scripts/install.sh --harness generic --workspace /path/to/workspace --dry-run
```

Flags: `--workspace PATH` or `--remote user@host:PATH`, `--target DIR`,
`--skills-dir DIR`, `--instructions FILE` (relative = against `--target`;
`MEMORY.md` is refused), `--dry-run`, `--force` (allow repointing an
existing config). The installer is idempotent and backs up the
instruction file before writing its marker-bounded block. If the
instruction file is not script-writable, the block is saved as
`agents-block.pending.md` next to the config for the agent/user to append.

## Verify / uninstall

```bash
bash adapters/generic/verify.sh --target DIR --skills-dir DIR --instructions FILE
bash adapters/generic/uninstall.sh --target DIR --skills-dir DIR --instructions FILE [--dry-run]
```

Uninstall removes the wrapper skills, config, and instruction block. It
never touches workspace data or `MEMORY.md`. Verify honors
`DINOMEM_SSH_OPTS` for non-default SSH identity/known-hosts setups.

## What gets installed

- Wrapper skills in `--skills-dir`: `memory-pinning`, `dinomem-memory`
  (recall-first, owner-only corpus gate, surface arbiter, host-cron rule).
- Config at `<skills-dir>/dinomem-generic/config.json` (mode, workspace,
  target, skills dir, instructions, version) — skills read it; no
  hardcoded paths.
- `schedules.md` next to the config: judgment jobs to schedule on the
  workspace host. The installer creates no cron jobs and registers no
  local crontab/systemd timer.
- A marker-bounded block in the instruction file (replaced in place on
  re-run, backup first).

## Capability mapping

| Core need | Generic equivalent |
|---|---|
| Native memory search | Harness native memory if it has one (curated layer) + workspace archive recall |
| Recall-gate plugin | Instruction-file recall-first rule + wrapper skills |
| Open-notes bootstrap hook | Cold-start rule in the instruction block |
| Session extraction cron | Host-side, on the workspace host; needs a transcript source the extractor can read |
| Judgment-job schedules | Host crontab/systemd on the workspace host (see schedules.md), cut over per job |
| System crontab plumbing | Unchanged, on the workspace host |
| TEI / vector stores | Unchanged, on the workspace host |
| Compaction-model config | Depends on the harness — declare support in your setup notes; if none exists (as on Muse), bulk jobs route to the workspace-host cheap model. Do not assume an OpenClaw-style `compaction.model` anchor |

## Non-goals

No Docker or TEI install. No harness config patching. No `MEMORY.md`
rewrite — if your harness owns one, it stays yours; the installer even
refuses `--instructions MEMORY.md`. No cron creation, and never a
schedule on an ephemeral harness timer. Bulk extraction/review stays on
the workspace host; this adapter is the operator surface, not a second
data plane. If a harness needs dedicated wiring, it gets its own native
adapter (see [adapters/README.md](../README.md)) — that is how Claude
Code, Codex, Cursor, Hermes, and the OpenAI Agents SDK adapters came to
exist.
