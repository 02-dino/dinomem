# dinomem on Cursor

> Shared flags, install/verify/uninstall behavior, and non-goals: [adapters/README.md](../README.md#common-adapter-behavior). Capability matrix: [docs/HARNESS.md](../../docs/HARNESS.md#capability-matrix).

Installer-tested in temp dirs (`test/cursor_adapter_test.sh`); live behavior depends on your Cursor version — see caveats.

## Prerequisites

- An existing dinomem workspace, local or on an SSH host.
- Cursor installed / available in the target project or profile.

## Install

```bash
bash scripts/install.sh --harness cursor --remote user@host:/path/to/workspace --target /path/to/project
# Local workspace
bash scripts/install.sh --harness cursor --workspace /path/to/workspace --target /path/to/project
```

Defaults: --target = current project, skills = `<target>/.cursor/skills`, instructions = `<target>/.cursor/rules/dinomem.mdc` (dedicated rule file).

## Verify / uninstall

```bash
bash adapters/cursor/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/cursor/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

## Capability mapping

| Core need | Cursor equivalent |
|---|---|
| Instruction file | `.cursor/rules/dinomem.mdc` project rule, `alwaysApply: true` frontmatter — included in every Agent chat. Dedicated file: installer refuses to clobber a pre-existing non-dinomem file without `--force` (backup first); uninstall removes it when only adapter content remains |
| Skills | `.cursor/skills/<name>/SKILL.md` (Agent Skills) |
| Native memory search | Cursor Memories (if enabled) are Cursor-owned; archive recall via rule + skills + terminal/SSH. Adapter never writes Cursor memory |
| Scope limits | Rules apply to Agent chat only — not Tab completion, inline edit, or Bugbot. `.cursorrules` is not written |
| Scheduler | Host crontab/systemd on the workspace host (schedules.md); Cursor has no dinomem scheduler wiring |

## Caveats

Commit `.cursor/rules/dinomem.mdc` and `.cursor/skills/` to share with a team — but the config inside the skills dir records your workspace path/SSH target; keep `dinomem-cursor/config.json` out of shared repos or repoint it per machine with `--force`.
