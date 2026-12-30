# Contributing to dinomem

## Before you PR

1. **No hardcoded paths** — use placeholders (see table below), never `workspace-analyst`, `agent:analyst`, `/home/linuxbrew/...`
2. **stdlib only** — scripts must not require pip installs unless absolutely necessary
3. **Test install.sh** on a clean workspace before submitting — and the adapter tests (`test/*_adapter_test.sh`: muse, generic, claude-code, codex, cursor, hermes, openai-agents-sdk) if you touch dispatch or adapters
4. **Update README** if you change any user-facing behavior
5. **Harness-agnostic core, every harness first-class** — core formats/procedures/tools must not assume a harness; harness wiring belongs in `adapters/<harness>/` (see `docs/HARNESS.md`). No support tiers: a named harness gets a dedicated native adapter or an honest capability-matrix row explaining why it cannot (e.g. ChatGPT: remote API/MCP only). No quality regression on any existing path, OpenClaw no-flag install included

## Placeholders

All placeholders are replaced by `install.sh` at install time via `sed`:

| Placeholder | Replaced with |
|-------------|---------------|
| `DINOMEM_WORKSPACE_PLACEHOLDER` | `<workspace>` absolute path |
| `DINOMEM_AGENT_ID_PLACEHOLDER` | agent ID string |
| `DINOMEM_AGENT_SESSIONS_PLACEHOLDER` | sessions directory path |

### Workspace resolution fallback

Scripts that need the workspace path resolve it in this priority order:

1. `DINOMEM_WORKSPACE` environment variable, if set (runtime override)
2. The `sed`-substituted `DINOMEM_WORKSPACE_PLACEHOLDER` value (normal install)
3. Self-locate from the script's own location (`Path(__file__).resolve().parent.parent`)

Step 3 is a safety net: if the install-time `sed` is skipped or fails (manual
copy, partial install, moved workspace dir), the script still finds its workspace
instead of dying on a literal placeholder string. Normal installs are unaffected
— `sed` runs, step 2 wins, and the `grep PLACEHOLDER` test below still returns
nothing. Only `DINOMEM_WORKSPACE_PLACEHOLDER` has this self-heal fallback; the
agent-id and sessions placeholders cannot be self-located and still require `sed`.

## Testing locally

```bash
# Test install on a clean temp workspace
bash scripts/install.sh \
  --workspace /tmp/test-dinomem \
  --agent-id test \
  --no-docker \
  --no-cron \
  --force

# Verify placeholders were replaced
grep -r "PLACEHOLDER" /tmp/test-dinomem/
# Should return nothing
```

## Reporting bugs

Use the GitHub issue template. Include:
- OS and version
- Harness + version (OpenClaw `openclaw --version`, Muse, Claude Code, Codex, Cursor, Hermes, OpenAI Agents SDK, or generic-adapter target) and which `--harness` path you installed with
- Relevant log output from `<workspace>/logs/`

## Writing a harness adapter

dinomem core is harness-agnostic; adapters wire it into one harness.
Read `docs/HARNESS.md` (core/adapter boundary, capability contract,
capability matrix) and the checklist in `adapters/README.md` first. Start
from `adapters/generic/` (neutral reference) or a named adapter (shared
engine in `adapters/_shared/lib.sh`) and ship
`install.sh` / `verify.sh` / `uninstall.sh` / `README.md` /
`agents-block.md` / `schedules.md` / `skills/` with a temp-dir test in
`test/`. Non-negotiables: idempotent, `--dry-run` writes nothing,
marker-bounded backup-first instruction edits, never rewrite a
`MEMORY.md` the adapter does not own, schedules documented for the
workspace host (never ephemeral harness timers), no data-plane moves,
no secret copying. Dispatch is explicit (`--harness <name>`);
`--harness auto` only gains a harness with a reliable fingerprint and
fail-closed ambiguity — generic is never auto-selected. Declare evidence
honestly (live install vs installer-tested); never claim a local surface
a hosted product does not have.
