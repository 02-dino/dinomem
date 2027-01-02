# dinomem adapters

An adapter wires the harness-agnostic dinomem core into one agent harness
through its native instruction and skills surfaces, plus a config pointing
at the dinomem workspace (local or SSH remote). Supported: OpenClaw (core
installer), Muse, Claude Code, Codex (OpenAI), Cursor, Hermes Agent,
OpenAI Agents SDK, and generic for unnamed shell-capable agents. The
capability matrix, evidence labels, and core/adapter contract are in
[docs/HARNESS.md](../docs/HARNESS.md#capability-matrix).

## Common adapter behavior

Every adapter except the OpenClaw core installer operates an **existing**
workspace. It installs wrapper skills (`memory-pinning`, `dinomem-memory`,
`ruminate-bootstrap`, `process-hygiene`),
a `dinomem-<harness>/config.json` in the skills dir, a `schedules.md`
host-side jobs doc, and a marker-bounded block in the harness's instruction
file. It does not install Docker/TEI, patch harness config, create crons,
copy secrets, or touch `MEMORY.md`; the data plane (archive, indexes,
embedding services, bulk jobs) stays on the workspace host, and schedules
stay there too (see each adapter's `schedules.md`).

Shared flags: `--workspace PATH` or `--remote user@host:PATH`, `--target
DIR`, `--skills-dir DIR`, `--instructions FILE` (relative = against
`--target`; `MEMORY.md` is refused), `--dry-run` (writes nothing),
`--force` (allow repointing an existing config). Muse uses `--muse-home`
instead of target/skills/instructions. Installs are idempotent; the
instruction file and config are backed up (timestamped) before any change,
the block is replaced in place on re-run, and if the instruction file is
not script-writable the block is saved as `agents-block.pending.md` next to
the config. `verify.sh` is read-only and honors `DINOMEM_SSH_OPTS`;
`uninstall.sh` removes exactly what install added and never touches
workspace data or `MEMORY.md`.

`--harness auto` fingerprints the named harnesses and selects only when
exactly one is detected; ambiguity or none fails closed. Generic is
explicit-only and never auto-selected.

## Install

These adapter installs are also the **lite (reflect-only)** path: point
one at a fresh folder containing a `memory/` directory and you get
recall-first, pinning, and review discipline with no data plane. Framing
and upgrade path: [README — Lite](../README.md#lite-reflect-only--start-here).

```bash
# OpenClaw — full data plane, no flag
bash scripts/install.sh --workspace ~/.openclaw/workspace-<agent> --agent-id <agent>

# Adapter over an existing workspace (local or SSH remote)
bash scripts/install.sh --harness muse            --remote user@host:/path/to/workspace
bash scripts/install.sh --harness claude-code     --remote user@host:/path/to/workspace --target /path/to/project
bash scripts/install.sh --harness codex           --remote user@host:/path/to/workspace --target /path/to/project
bash scripts/install.sh --harness cursor          --remote user@host:/path/to/workspace --target /path/to/project
bash scripts/install.sh --harness hermes          --remote user@host:/path/to/workspace
bash scripts/install.sh --harness openai-agents-sdk --remote user@host:/path/to/workspace --target /path/to/your-app

# Unnamed shell-capable agent
bash scripts/install.sh --harness generic --remote user@host:/path/to/workspace \
  --target <harness-home> --skills-dir <skills> --instructions <AGENTS.md|CLAUDE.md|...>

# Auto-detect (exactly one named harness, else fails closed)
bash scripts/install.sh --harness auto --remote user@host:/path/to/workspace
```

Each adapter's README documents its defaults, mechanism mapping, and
caveats: [muse](muse/README.md), [claude-code](claude-code/README.md),
[codex](codex/README.md), [cursor](cursor/README.md),
[hermes](hermes/README.md), [openai-agents-sdk](openai-agents-sdk/README.md),
[generic](generic/README.md).

## Writing a new adapter

Copy `generic/` as the neutral reference (or a named adapter for the
shared-engine shape in `_shared/lib.sh`) and satisfy the interface in
[docs/HARNESS.md](../docs/HARNESS.md#adapter-interface):

- [ ] `install.sh` / `verify.sh` / `uninstall.sh` with the shared flags and
      behavior above
- [ ] `README.md` — prerequisites, install/verify/uninstall, mechanism
      mapping, limits, evidence level
- [ ] `agents-block.md`, `schedules.md`, `skills/` (recall-first,
      owner-only corpus gate, surface arbiter, host-cron rule)
- [ ] Temp-dir test in `test/` covering dry-run no-writes, install,
      verify, idempotency, `MEMORY.md` untouched, uninstall, dispatch
- [ ] Dispatch entry in `scripts/install.sh` (`auto` only with a reliable
      fingerprint and fail-closed ambiguity)
- [ ] Capability-matrix row in `docs/HARNESS.md`, stating what the harness
      cannot do
- [ ] No core-format forks, no data-plane moves, no secret copying
