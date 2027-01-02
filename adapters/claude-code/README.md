# dinomem on Claude Code

> Shared flags, install/verify/uninstall behavior, and non-goals: [adapters/README.md](../README.md#common-adapter-behavior). Capability matrix: [docs/HARNESS.md](../../docs/HARNESS.md#capability-matrix).

Installer-tested in temp dirs (`test/claude-code_adapter_test.sh`); live behavior depends on your Claude Code version — see caveats.

## Prerequisites

- An existing dinomem workspace, local or on an SSH host.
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

Defaults: `--target` = current project, skills = `<target>/.claude/skills`, instructions = `<target>/CLAUDE.md`.

## Verify / uninstall

```bash
bash adapters/claude-code/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/claude-code/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

## Capability mapping

| Core need | Claude Code equivalent |
|---|---|
| Instruction file | `CLAUDE.md` (project) or `~/.claude/CLAUDE.md` (user) — marker block |
| Skills | `.claude/skills/<name>/SKILL.md` project, `~/.claude/skills/` user; invoke `/dinomem-memory`, `/memory-pinning`, `/ruminate-bootstrap`, `/process-hygiene` or let Claude select by description |
| Native memory search | Claude Code auto-memory (its own `MEMORY.md`) is the curated layer; archive recall via wrapper skills + shell/SSH. Adapter never writes auto-memory |
| Hooks | Claude Code hooks exist but this adapter installs none (no harness config patching); recall-first/cold-start are CLAUDE.md rules |
| Scheduler | Host crontab/systemd on the workspace host (schedules.md); no Claude Code cron wiring |

## Caveats

Claude Code also reads `AGENTS.md`, but `CLAUDE.md` is its native instruction file and is what this adapter writes. Restart/reload the session after install so skills are discovered.
