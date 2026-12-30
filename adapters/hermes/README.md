# dinomem on Hermes Agent (Nous Research)

> Shared flags, install/verify/uninstall behavior, and non-goals: [adapters/README.md](../README.md#common-adapter-behavior). Capability matrix: [docs/HARNESS.md](../../docs/HARNESS.md#capability-matrix).

Installer-tested in temp dirs (`test/hermes_adapter_test.sh`); live behavior depends on your Hermes Agent (Nous Research) version — see caveats.

## Prerequisites

- An existing dinomem workspace, local or on an SSH host.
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

Defaults: --target = `${HERMES_HOME:-~/.hermes}` (profile home), skills = `<target>/skills`, instructions = `<target>/AGENTS.md`.

## Verify / uninstall

```bash
bash adapters/hermes/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/hermes/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

## Capability mapping

| Core need | Hermes equivalent |
|---|---|
| Instruction file | `AGENTS.md` in the profile/working directory. Precedence: `.hermes.md` > `AGENTS.md` > `CLAUDE.md` — if `.hermes.md` exists, verify warns and you should merge the block into it |
| Skills | Profile `~/.hermes/skills/<name>/SKILL.md`; project `.agents/skills/` after `hermes skills trust`; shared dirs via `skills.external_dirs` in `~/.hermes/config.yaml` (adapter does not patch config) |
| Native memory search | Hermes persistent memory is Hermes-owned (curated layer); archive recall via wrapper skills + terminal/SSH. Adapter never writes Hermes memory files |
| Scheduler | Hermes has native cron, but dinomem judgment/plumbing jobs stay on the workspace host under one operator (schedules.md) — do not duplicate them into Hermes cron |

## Caveats

Hermes can edit skills in shared/external dirs — a change there reaches other harnesses sharing the dir. Keep the dinomem wrapper skills profile-local unless you want that.
