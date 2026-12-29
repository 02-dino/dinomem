# dinomem adapters

dinomem core is harness-agnostic (see [docs/HARNESS.md](../docs/HARNESS.md)
for the core/adapter boundary and capability contract). An adapter wires
that core into one agent harness: wrapper skills, an instruction-file
block, and a config pointing at the dinomem workspace (local or SSH
remote). The data plane — archive, indexes, embedding services, bulk
jobs — stays on the workspace host.

## Support tiers

| Tier | Adapter | Harness | Status |
|---|---|---|---|
| 1 — tested | core installer (`scripts/install.sh`, no flag) | OpenClaw | Full install: workspace, TEI, cron, config patches, hooks, plugins |
| 1 — tested | [`muse/`](muse/README.md) | Muse | Wrapper skills + AGENTS.md block over an existing workspace |
| 2 — generic | [`generic/`](generic/README.md) | Any shell-capable agent (Claude Code, Codex, Hermes, Cursor-class, …) | Instruction file (`AGENTS.md`/`CLAUDE.md`/…) + skills dir + shell/SSH. Not individually certified per product |
| 3 — spec-only | — | Everything else | [docs/HARNESS.md](../docs/HARNESS.md) only; nothing wired or promised |

## Choosing

- **OpenClaw** → `bash scripts/install.sh --workspace ~/.openclaw/workspace-<agent> --agent-id <agent>`
  (no `--harness` flag, unchanged). This is the only path that installs
  the full data plane.
- **Muse** → `bash scripts/install.sh --harness muse --remote user@host:/path/to/workspace`
  (or `--workspace` for local). Needs an existing dinomem workspace.
- **Anything else with a shell, an instruction file, and a skills dir** →
  `bash scripts/install.sh --harness generic --remote user@host:/path/to/workspace --target <harness-home> --skills-dir <skills> --instructions <AGENTS.md|CLAUDE.md|...>`
- **Not sure** → `--harness auto` detects OpenClaw vs Muse and fails
  closed if ambiguous. It never guesses `generic`; generic is
  explicit-only.

Muse and generic adapters operate an **existing** workspace; they do not
install Docker/TEI, patch harness config, create crons, or touch
`MEMORY.md`. Schedules stay on the workspace host (see each adapter's
`schedules.md`).

## Writing a new adapter

Copy `generic/` as the neutral reference and satisfy the interface in
[docs/HARNESS.md](../docs/HARNESS.md#adapter-interface):

- [ ] `install.sh` — `--workspace|--remote`, `--dry-run` (writes
      nothing), `--force` (config change), idempotent, marker-bounded
      instruction block with backup-first, pending-block fallback if the
      instruction file is not script-writable
- [ ] `verify.sh` — read-only, same locating flags, `VERIFY: OK/FAILED`
- [ ] `uninstall.sh` — removes exactly what install added, `--dry-run`
      parity, never touches workspace data or `MEMORY.md`
- [ ] `README.md` — prerequisites, install/verify/uninstall, mechanism
      mapping table, honest non-goals
- [ ] `agents-block.md`, `schedules.md`, `skills/` (recall-first,
      owner-only corpus gate, surface arbiter, host-cron rule)
- [ ] Temp-dir test in `test/` covering dry-run no-writes, install,
      verify, idempotency, `MEMORY.md` untouched, uninstall, dispatch
- [ ] Dispatch entry in `scripts/install.sh` (explicit selection;
      `auto` only with a reliable fingerprint and fail-closed ambiguity)
- [ ] No core-format forks, no data-plane moves, no secret copying
