# dinomem adapters — every harness first-class

dinomem core is harness-agnostic (see [docs/HARNESS.md](../docs/HARNESS.md)
for the core/adapter boundary and capability contract). An adapter wires
that core into one agent harness using its **native** instruction and
skills surfaces, plus a config pointing at the dinomem workspace (local or
SSH remote). The data plane — archive, indexes, embedding services, bulk
jobs — stays on the workspace host.

There are no support tiers. Every named harness below has a dedicated
adapter with identical flags, idempotency, backup, verify, and uninstall
behavior, exercised by temp-dir tests in `test/`. What differs per harness
is mechanism and evidence, stated honestly in the matrix: OpenClaw and
Muse are exercised on live installs; the other adapters are
installer-tested (temp-dir install/verify/uninstall + dispatch) against
each harness's documented native surfaces, not yet live-certified on every
product version.

## Capability matrix

| Harness | `--harness` | Native instruction surface | Native skills surface | Evidence |
|---|---|---|---|---|
| OpenClaw | *(none — unchanged)* / `openclaw` | `AGENTS.md` + hooks/plugins | workspace skills | Live install; full data plane (workspace, TEI, cron, config, hooks, plugins) |
| Muse | `muse` | `~/AGENTS.md` block | `~/workspace/custom-skills/` | Live install over existing workspace (local/SSH) |
| Claude Code | `claude-code` | `CLAUDE.md` (project) / `~/.claude/CLAUDE.md` (user) | `.claude/skills/` / `~/.claude/skills/` | Installer-tested |
| Codex (OpenAI) | `codex` | `AGENTS.md` chain (`~/.codex/AGENTS.md` global) | `.agents/skills/` (repo) / `~/.agents/skills/` (personal); legacy `~/.codex/skills/` deprecated but still scanned | Installer-tested |
| Cursor | `cursor` | `.cursor/rules/dinomem.mdc` (`alwaysApply: true`) | `.cursor/skills/` | Installer-tested |
| Hermes Agent (Nous Research) | `hermes` | `AGENTS.md` in profile/working dir (`.hermes.md` takes precedence) | `~/.hermes/skills/`; project `.agents/skills/` after `hermes skills trust` | Installer-tested |
| OpenAI Agents SDK (Python) | `openai-agents-sdk` | None auto-loaded (library): `DINOMEM_INSTRUCTIONS` → `Agent(instructions=...)`; `AGENTS.md` block for coding agents on the app | None auto-loaded: importable `dinomem_openai_agents` package — `function_tool` memory tools + `RunHooks` + example agent | Installer-tested incl. tool search/pin smoke (stdlib; SDK optional at import) |
| Any other shell-capable agent | `generic` | `--instructions` file you point at | `--skills-dir` you point at | Installer-tested; explicit-only, never auto-selected |
| ChatGPT (hosted product) | — | No local instruction file | No local skills/workspace | **Not a local harness.** ChatGPT cannot read your workspace, run shell/SSH, or load skills. The only routes are remote: build/host an MCP server or API that exposes dinomem tools to it (not shipped here), or paste/export memory manually. Anyone claiming a local ChatGPT adapter is faking the mechanism |

All adapters except the OpenClaw core installer operate an **existing**
workspace; they do not install Docker/TEI, patch harness config, create
crons, or touch `MEMORY.md`. Schedules stay on the workspace host (see each
adapter's `schedules.md`).

## Choosing

```bash
# OpenClaw — full data plane, no flag, exactly as before
bash scripts/install.sh --workspace ~/.openclaw/workspace-<agent> --agent-id <agent>

# Any named harness over an existing workspace (local or SSH remote)
bash scripts/install.sh --harness muse            --remote user@host:/path/to/workspace
bash scripts/install.sh --harness claude-code     --remote user@host:/path/to/workspace --target /path/to/project
bash scripts/install.sh --harness codex           --remote user@host:/path/to/workspace --target /path/to/project
bash scripts/install.sh --harness cursor          --remote user@host:/path/to/workspace --target /path/to/project
bash scripts/install.sh --harness hermes          --remote user@host:/path/to/workspace
bash scripts/install.sh --harness openai-agents-sdk --remote user@host:/path/to/workspace --target /path/to/your-app

# Unnamed shell-capable agent
bash scripts/install.sh --harness generic --remote user@host:/path/to/workspace \
  --target <harness-home> --skills-dir <skills> --instructions <AGENTS.md|CLAUDE.md|...>

# Auto-detect: fingerprints every named harness, selects only if exactly
# one is detected, fails closed on ambiguity/none, never selects generic
bash scripts/install.sh --harness auto --remote user@host:/path/to/workspace
```

Per-adapter flags are identical: `--workspace|--remote`, `--target`,
`--skills-dir`, `--instructions`, `--dry-run`, `--force` (Muse:
`--muse-home` instead of target/skills/instructions). Each adapter's
README documents its native defaults, mechanism mapping, and caveats.

## Writing a new adapter

Copy `generic/` as the neutral reference (or a named adapter for the
shared-engine shape in `_shared/lib.sh`) and satisfy the interface in
[docs/HARNESS.md](../docs/HARNESS.md#adapter-interface):

- [ ] `install.sh` — `--workspace|--remote`, `--dry-run` (writes
      nothing), `--force` (config change), idempotent, marker-bounded
      instruction block with backup-first, pending-block fallback if the
      instruction file is not script-writable
- [ ] `verify.sh` — read-only, same locating flags, `VERIFY: OK/FAILED`
- [ ] `uninstall.sh` — removes exactly what install added, `--dry-run`
      parity, never touches workspace data or `MEMORY.md`
- [ ] `README.md` — prerequisites, install/verify/uninstall, mechanism
      mapping table, honest non-goals and evidence level
- [ ] `agents-block.md`, `schedules.md`, `skills/` (recall-first,
      owner-only corpus gate, surface arbiter, host-cron rule)
- [ ] Temp-dir test in `test/` covering dry-run no-writes, install,
      verify, idempotency, `MEMORY.md` untouched, uninstall, dispatch
- [ ] Dispatch entry in `scripts/install.sh` (explicit selection;
      `auto` only with a reliable fingerprint and fail-closed ambiguity)
- [ ] Capability-matrix row here + in `docs/HARNESS.md`, honest about
      what the harness cannot do
- [ ] No core-format forks, no data-plane moves, no secret copying
