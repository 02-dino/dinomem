# dinomem on OpenAI Agents SDK (Python)

> Shared flags, install/verify/uninstall behavior, and non-goals: [adapters/README.md](../README.md#common-adapter-behavior). Capability matrix: [docs/HARNESS.md](../../docs/HARNESS.md#capability-matrix).

Installer-tested in temp dirs (`test/openai-agents-sdk_adapter_test.sh`); live behavior depends on your OpenAI Agents SDK (Python) version — see caveats.

## Prerequisites

- An existing dinomem workspace, local or on an SSH host.
- OpenAI Agents SDK (Python) installed / available in the target project or profile.

## Install

```bash
bash scripts/install.sh --harness openai-agents-sdk --remote user@host:/path/to/workspace --target /path/to/your-app
# Local workspace
bash scripts/install.sh --harness openai-agents-sdk --workspace /path/to/workspace --target /path/to/your-app
pip install openai-agents   # in your app's environment; the adapter itself is stdlib-only
```

Defaults: --target = current project, package/skills = `<target>/dinomem_openai_agents`, instructions = `<target>/AGENTS.md`.

## Verify / uninstall

```bash
bash adapters/openai-agents-sdk/verify.sh --target DIR [--skills-dir DIR] [--instructions FILE]
bash adapters/openai-agents-sdk/uninstall.sh --target DIR [--skills-dir DIR] [--instructions FILE] [--dry-run]
```

## Capability mapping

| Core need | OpenAI Agents SDK equivalent |
|---|---|
| Instruction file | None auto-loaded (it is a library). `DINOMEM_INSTRUCTIONS` constant passed to `Agent(instructions=...)`; the `AGENTS.md` marker block is for coding agents working on your app |
| Skills | No skills directory is auto-loaded. Wrapper `SKILL.md` files ship inside the package as reference; the operative surface is code |
| Memory tools | `make_tools(owner=True)` → `function_tool`-wrapped `dinomem_search_memory`, `dinomem_read_memory`, `dinomem_list_open_notes`, `dinomem_pin_memory` (plain callables if the SDK is absent). `owner=False` returns no corpus tools |
| Hooks | `DinomemHooks` (`RunHooks` when the SDK is present): records open notes on agent start, audits tool calls. Hooks observe only — use `DinomemMemory.recall_context(query)` to inject recall into input/instructions |
| Example | `dinomem_openai_agents/example_agent.py` — runnable Agent + Runner wiring |
| Scheduler | Host crontab/systemd on the workspace host (schedules.md); the SDK app creates no schedules |

## Caveats

Owner gating is your app's job: derive `owner=` from auth/session, never from model or user input. Remote mode shells out to `ssh` (honors `DINOMEM_SSH_OPTS`); the app host needs SSH access to the workspace host, and secrets stay there. ChatGPT (the hosted product) is a different surface — see the capability matrix in docs/HARNESS.md; this adapter is for apps you build with the SDK.
