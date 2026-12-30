# dinomem on Codex (OpenAI)

> Shared flags, install/verify/uninstall behavior, and non-goals: [adapters/README.md](../README.md#common-adapter-behavior). Capability matrix: [docs/HARNESS.md](../../docs/HARNESS.md#capability-matrix).

Installer-tested in temp dirs (`test/codex_adapter_test.sh`); live behavior depends on your Codex (OpenAI) version — see caveats.

## Prerequisites

- An existing dinomem workspace, local or on an SSH host.
- Codex (OpenAI) installed / available in the target project or profile.

## Install

```bash
# Project scope (default): AGENTS.md + .agents/skills in the repo
bash scripts/install.sh --harness codex --remote user@host:/path/to/workspace --target /path/to/project
# Local workspace
bash scripts/install.sh --harness codex --workspace /path/to/workspace --target /path/to/project
# Personal scope: ~/.codex/AGENTS.md (global) + ~/.agents/skills (personal)
bash scripts/install.sh --harness codex --remote user@host:/path/to/workspace --target ~/.codex --skills-dir ~/.agents/skills
# Alternate skills location (also scanned by Codex):
bash scripts/install.sh --harness codex --remote user@host:/path/to/workspace --target ~/.codex --skills-dir ~/.codex/skills
```

Defaults: --target = current project, skills = `<target>/.agents/skills`, instructions = `<target>/AGENTS.md`.

## Verify / uninstall

```bash
bash adapters/codex/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/codex/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

## Capability mapping

| Core need | Codex equivalent |
|---|---|
| Instruction file | `AGENTS.md` chain: global `~/.codex/AGENTS.md`, then repo root → cwd (`AGENTS.override.md` wins per directory) — marker block in the file you point at |
| Skills | `.agents/skills/<name>/SKILL.md` (repo), `~/.agents/skills/` (personal), `/etc/codex/skills` (admin). `~/.codex/skills/` is also scanned; `--skills-dir` can target it |
| Native memory search | Codex has no dinomem-style curated memory file this adapter touches; archive recall via wrapper skills + shell/SSH |
| Config | `~/.codex/config.toml` — never patched by this adapter |
| Scheduler | Host crontab/systemd on the workspace host (schedules.md) |

## Caveats

Codex caps combined AGENTS.md size (`project_doc_max_bytes`, default 32 KiB) — the dinomem block is deliberately short; detail lives in the skills. If an `AGENTS.override.md` sits beside your `AGENTS.md`, Codex reads the override instead: point `--instructions AGENTS.override.md` at it.
