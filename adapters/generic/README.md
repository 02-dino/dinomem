# dinomem on any shell-capable harness (generic adapter)

For an unnamed shell-capable agent: a shell (local or SSH to the workspace
host), an always-loaded instruction file (`AGENTS.md`, `CLAUDE.md`, or
equivalent), and a skills directory of `SKILL.md` files. OpenClaw, Muse,
Claude Code, Codex, Cursor, Hermes, and the OpenAI Agents SDK have
dedicated adapters — use those for those harnesses.

> Shared flags, install/verify/uninstall behavior, and non-goals: [adapters/README.md](../README.md#common-adapter-behavior). Capability matrix: [docs/HARNESS.md](../../docs/HARNESS.md#capability-matrix).

## Prerequisites

- An existing dinomem workspace, local or on an SSH host.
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


## Verify / uninstall

```bash
bash adapters/generic/verify.sh --target DIR --skills-dir DIR --instructions FILE
bash adapters/generic/uninstall.sh --target DIR --skills-dir DIR --instructions FILE [--dry-run]
```

## Capability mapping

| Core need | Generic equivalent |
|---|---|
| Native memory search | Harness native memory if it has one (curated layer) + workspace archive recall |
| Recall-gate plugin | Instruction-file recall-first rule + wrapper skills |
| Open-notes bootstrap hook | Cold-start rule in the instruction block |
| Session extraction cron | Host-side, on the workspace host; needs a transcript source the extractor can read |
| Judgment-job schedules | Host crontab/systemd on the workspace host (see schedules.md), cut over per job |
| System crontab plumbing | Workspace host |
| TEI / vector stores | Workspace host |

Generic-specific non-goal: no `MEMORY.md` rewrite — `--instructions MEMORY.md` is refused. A harness that needs dedicated wiring gets its own adapter (see [adapters/README.md](../README.md)).
