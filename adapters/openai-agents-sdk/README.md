# dinomem on OpenAI Agents SDK (Python) (first-class native adapter)

> One of the dinomem harness adapters — see [adapters/README.md](../README.md)
> for choosing and the capability matrix, and [docs/HARNESS.md](../../docs/HARNESS.md)
> for the spec. Every named harness has a dedicated adapter; the
> [generic adapter](../generic/README.md) remains for unnamed shell-capable agents.

This adapter wires an **existing** dinomem workspace (local, or remote over
SSH) into OpenAI Agents SDK (Python) using its native instruction/skills surfaces, while
the memory data plane (archive, indexes, embedding services, bulk jobs)
stays where it already runs. Installer-tested in temp dirs
(`test/openai-agents-sdk_adapter_test.sh`); live behavior depends on your OpenAI Agents SDK (Python)
version — see caveats.

## Prerequisites

- An existing dinomem workspace (installed via the OpenClaw core path, or
  any workspace with the standard `memory/` layout), local or on an SSH
  host. This adapter does not create the data plane.
- OpenAI Agents SDK (Python) installed / available in the target project or profile.

## Install

```bash
bash scripts/install.sh --harness openai-agents-sdk --remote user@host:/path/to/workspace --target /path/to/your-app
# Local workspace
bash scripts/install.sh --harness openai-agents-sdk --workspace /path/to/workspace --target /path/to/your-app
pip install openai-agents   # in your app's environment; the adapter itself is stdlib-only
```

Flags (identical across adapters): `--workspace PATH` or
`--remote user@host:PATH`, `--target DIR`, `--skills-dir DIR`,
`--instructions FILE` (relative = against `--target`; `MEMORY.md` is
refused), `--dry-run` (writes nothing), `--force` (allow repointing an
existing config). Defaults: --target = current project, package/skills = `<target>/dinomem_openai_agents`, instructions = `<target>/AGENTS.md`. Idempotent; instruction file
and config are backed up (timestamped) before any change. If the
instruction file is not script-writable, the block is saved as
`agents-block.pending.md` next to the config.

`--harness auto` may select this adapter only when its fingerprint is the
sole one detected; ambiguity fails closed and generic is never
auto-selected. Explicit `--harness openai-agents-sdk` always works.

## Verify / uninstall

```bash
bash adapters/openai-agents-sdk/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/openai-agents-sdk/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

Verify is read-only and honors `DINOMEM_SSH_OPTS`. Uninstall removes
exactly what install added (wrapper skills, config, instruction block)
and never touches workspace data or `MEMORY.md`.

## What gets installed

- Wrapper skills `memory-pinning` + `dinomem-memory` (recall-first,
  owner-only corpus gate, surface arbiter, host-cron rule).
- Config `dinomem-openai-agents-sdk/config.json` in the skills dir (mode, workspace,
  target, skills dir, instructions, version) — skills/code read it; no
  hardcoded paths.
- `schedules.md` next to the config: host-side jobs doc. The installer
  creates no cron jobs and registers no local timer.
- A marker-bounded block in the instruction file (replaced in place on
  re-run, backup first).

## Capability mapping

| Core need | OpenAI Agents SDK equivalent |
|---|---|
| Instruction file | None auto-loaded (it is a library). `DINOMEM_INSTRUCTIONS` constant passed to `Agent(instructions=...)`; the `AGENTS.md` marker block is for coding agents working on your app |
| Skills | No skills directory is auto-loaded. Wrapper `SKILL.md` files ship inside the package as reference; the operative surface is code |
| Memory tools | `make_tools(owner=True)` → `function_tool`-wrapped `dinomem_search_memory`, `dinomem_read_memory`, `dinomem_list_open_notes`, `dinomem_pin_memory` (plain callables if the SDK is absent). `owner=False` returns no corpus tools |
| Hooks | `DinomemHooks` (`RunHooks` when the SDK is present): records open notes on agent start, audits tool calls. Hooks observe only — use `DinomemMemory.recall_context(query)` to inject recall into input/instructions |
| Example | `dinomem_openai_agents/example_agent.py` — runnable Agent + Runner wiring |
| Scheduler | Host crontab/systemd on the workspace host (schedules.md); the SDK app creates no schedules |
| Compaction-model config | None; bulk jobs route to the workspace host's cheap model (`DINOMEM_CHEAP_MODEL`) |

## Caveats

Owner gating is your app's job: derive `owner=` from auth/session, never from model or user input. Remote mode shells out to `ssh` (honors `DINOMEM_SSH_OPTS`); the app host needs SSH access to the workspace host, and secrets stay there. ChatGPT (the hosted product) is a different surface — see the capability matrix in docs/HARNESS.md; this adapter is for apps you build with the SDK.

## Non-goals

No Docker or TEI install. No harness config patching. No `MEMORY.md`
rewrite. No cron creation, and never a schedule on an ephemeral harness
timer. Bulk extraction/review stays on the workspace host; this adapter is
the operator surface, not a second data plane.
