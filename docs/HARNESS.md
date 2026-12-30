# dinomem harness spec — core vs adapter

dinomem is a **harness-agnostic** agent memory system. It was born on
OpenClaw, but the memory system itself — formats, pipeline, discipline —
does not belong to any one agent harness. **Every named harness is
first-class**: OpenClaw, Muse, Claude Code, Codex (OpenAI), Cursor,
Hermes Agent, and the OpenAI Agents SDK each have a dedicated native
adapter; unnamed shell-capable agents use the generic adapter. There are
no support tiers — what differs is mechanism and evidence, declared
honestly per harness below. This document is the contract that keeps it
that way: what is **core**, what an **adapter** may wire, and what a
harness must provide.

## Core vs adapter boundary

**Core** (harness-neutral; lives in the workspace / on the workspace host):

- Memory formats: per-item `memory/YYYY-MM-DD_<type>_<slug>.md`,
  `_pin_*.md` (permanent), `_note_*.md` (transient, `done_when` /
  `stale_after` lifecycle), peer reps, the `MEMORY.md` navigation index
  where dinomem owns it.
- Procedures and tools: session archiving, extraction, dedup, batched
  review, cleanup, backup/restore, git-versioned snapshots, health and
  verify tooling.
- Embedding/vector plane: TEI embedder (+ reranker), vector store
  (Chroma where neuron is installed), local-only by default.
- Cron plumbing scripts and their host-side schedules.
- Skill *content*: the disciplines (recall-first, pinning, surface
  arbiter, open-notes cold start) as portable `SKILL.md` text.

**Adapter** (harness wiring only; lives in `adapters/<harness>/`):

- Installing wrapper skills into the harness's skills directory.
- Writing a marker-bounded block into the harness's instruction file.
- Recording workspace location in an adapter config (local path or SSH
  remote) so skills never hardcode paths.
- Documenting how harness mechanisms map to core needs (native memory
  search, hooks, scheduler) and which jobs stay host-side.
- Verify/uninstall parity with install.

An adapter must never fork core formats, move the data plane into the
harness, or rewrite files the harness owns. If a capability cannot be
wired, the adapter degrades to instruction-file discipline and says so —
it does not fake the mechanism.

## Capability contract

A harness is dinomem-capable to the degree it provides:

| Capability | Core need | Notes |
|---|---|---|
| Workspace access | Local directory, or SSH remote (`user@host:/abs/path`) | Data plane stays where the workspace lives; secrets stay on that host |
| Instruction file | `AGENTS.md`, `CLAUDE.md`, or equivalent always-loaded file | Receives one marker-bounded block; backup-first; replaced in place |
| Skills directory | A dir of `SKILL.md` skills the harness loads on demand | Wrapper skills are thin pointers + discipline; content is core |
| Session transcript source | Archived sessions the extractor can read (JSONL or export) | Without it, extraction is manual/pin-driven; recall still works |
| Host scheduler | crontab / systemd timer **on the workspace host** | Never ephemeral harness/VM timers — a schedule that dies with the session silently stops upkeep |
| Native memory search | Harness memory search/get for its curated layer, if any | Complements, never replaces, archive recall; two writers never share one `MEMORY.md` |
| Lifecycle hooks | Bootstrap / open-notes / recall-gate equivalents, if any | Missing hooks degrade to instruction-file rules (cold-start, recall-first) |
| Config rules | A safe way to change harness config, if the adapter must | Prefer not touching harness config at all (no adapter does) |
| Owner / non-owner lanes | A way to tell owner sessions from peer/public ones | Corpus is owner-only; non-owner lanes get generic categories and scoped peer memory only |

### Optional capabilities

Not every harness exposes every knob, and an adapter must declare —
never imply — support for these:

**Compaction-model config** (choosing a separate, cheaper model for
context compaction vs the primary model):

| Harness | Support |
|---|---|
| OpenClaw | Configurable: `agents.defaults.compaction.model` is the anchor — OpenClaw compaction and every dinomem bulk script auto-follow it; `DINOMEM_CHEAP_MODEL` is a per-script override |
| Muse | **Not configurable.** Muse has no user/agent-configurable compaction-vs-primary model split; the runtime handles compaction. There is no compaction anchor to set, and docs must not imply one. Bulk jobs route to the workspace host's cheap model instead |
| Claude Code / Codex / Cursor / Hermes / OpenAI Agents SDK | No OpenClaw-style compaction anchor is assumed or set by the adapter. Whatever compaction the harness does internally is harness-managed; dinomem bulk jobs route to the workspace host's cheap model (`DINOMEM_CHEAP_MODEL` / host route) |
| Generic | Depends on the harness; declare it in your setup notes. If no knob exists, bulk jobs route to the workspace-host cheap model as above |

The same declare-don't-imply rule applies to other optional knobs
(native hooks, recall-gate enforcement, session-reset triggers): if the
harness does not expose it, the adapter degrades to instruction-file
discipline and says so in its README mapping table.

## Adapter interface

Every adapter ships the same shape:

```
adapters/<harness>/
  install.sh        # --workspace PATH | --remote user@host:PATH
                    # [--target DIR] [--skills-dir DIR] [--instructions FILE]
                    # [--dry-run] [--force]   (harness-specific extras allowed)
  verify.sh         # read-only; same locating flags as install
  uninstall.sh      # removes exactly what install added; --dry-run parity
  README.md         # prerequisites, install/verify/uninstall, mapping, non-goals
  agents-block.md   # instruction-file block template
  schedules.md      # host-side jobs doc; installer creates none
  skills/           # wrapper SKILL.md files
```

Rules every adapter obeys:

- **Idempotent.** Re-running converges; the instruction block is replaced
  in place, never duplicated. Changing an existing config to a different
  workspace requires `--force`.
- **Marker-bounded, backup-first.** Instruction edits happen inside
  `<!-- BEGIN dinomem-<harness>-adapter -->` … `<!-- END ... -->`, with a
  timestamped backup before any write. If the file is not script-writable,
  the block is saved as `agents-block.pending.md` for the agent/user.
- **Never rewrite `MEMORY.md`** unless that harness's dinomem install owns
  it (OpenClaw core install does; every other adapter never does).
  Install records its hash so verify can report drift without writing.
- **`--dry-run` writes nothing** — no files, no crons, no config.
- **No data-plane moves.** No Docker/TEI install, no archive copy, no
  secret copying in adapter installs. Bulk extraction/review/cleanup
  stays on the workspace host.
- **Schedules are documented, not created** (except the OpenClaw core
  installer, which owns its host crontab). One operator per job: cut over
  per job, disable the old harness's copy, never duplicate output.
- **Tests in a temp dir**: dry-run no-writes, install, verify,
  idempotent re-install, `MEMORY.md` untouched, uninstall, dispatch.

## Detection and dispatch

`scripts/install.sh --harness openclaw|muse|claude-code|codex|cursor|hermes|openai-agents-sdk|generic|auto`:

- **No flag = OpenClaw**, exactly as before (backward compatible).
- Each named harness selects its dedicated adapter explicitly.
- `auto` fingerprints every named harness (CLI on PATH, harness home/
  project markers such as `.claude/`, `.codex/`, `.cursor/`, `.hermes/`,
  `dinomem_openai_agents/` or an `openai-agents` dependency) and selects
  only when **exactly one** is detected. Ambiguity or none **fails
  closed** with the detected list. **`auto` never selects `generic`** — a
  generic shell agent has no reliable fingerprint, and guessing would wire
  the wrong instruction file. Generic is explicit-only.

## Capability matrix (no tiers)

Every named harness is first-class: dedicated adapter, identical flags
and safety behavior, temp-dir tests. Evidence differs and is declared:
OpenClaw and Muse are exercised on live installs; Claude Code, Codex,
Cursor, Hermes, and the OpenAI Agents SDK adapters are installer-tested
(temp-dir install/verify/idempotency/uninstall/dispatch against each
harness's documented native surfaces) and not yet live-certified on every
product version. Installer-tested is not a lesser tier — it is an honest
statement of what has been exercised; live reports upgrade the evidence,
not the support.

| Harness | Native instruction surface | Native skills/tools surface | Limits declared |
|---|---|---|---|
| OpenClaw | `AGENTS.md` + hooks/plugins | workspace skills | Full data plane; only path that installs Docker/TEI/cron/config |
| Muse | `~/AGENTS.md` block | `~/workspace/custom-skills/` | Existing workspace only; no VM timers |
| Claude Code | `CLAUDE.md` / `~/.claude/CLAUDE.md` | `.claude/skills/` / `~/.claude/skills/` | Auto-memory never written; no config patching |
| Codex (OpenAI) | `AGENTS.md` chain, `~/.codex/AGENTS.md` global | `.agents/skills/` repo, `~/.agents/skills/` personal; legacy `~/.codex/skills/` deprecated but still scanned | AGENTS.md size cap; `config.toml` never patched |
| Cursor | `.cursor/rules/dinomem.mdc`, `alwaysApply: true` | `.cursor/skills/` | Agent chat only (not Tab/inline/Bugbot); legacy `.cursorrules` not written |
| Hermes Agent | `AGENTS.md` in profile/working dir (`.hermes.md` wins if present) | `~/.hermes/skills/`; project `.agents/skills/` after `hermes skills trust` | Native memory/cron stay Hermes-owned; dinomem jobs stay host-side, one operator |
| OpenAI Agents SDK (Python) | None auto-loaded (library): `DINOMEM_INSTRUCTIONS` constant | Importable `dinomem_openai_agents`: `function_tool` memory tools, `RunHooks`, example agent; owner gate explicit (`owner=False` = no corpus tools) | App must wire tools/hooks and derive ownership from auth; remote mode needs SSH from the app host |
| Generic (unnamed shell agents) | `--instructions` file | `--skills-dir` | Explicit-only; you point at the surfaces |
| ChatGPT (hosted product) | **None** — no local instruction file | **None** — no local workspace, shell, SSH, or skills | **Remote API/MCP only**: expose dinomem via an MCP server/API you build and host (not shipped here), or paste/export manually. There is no local ChatGPT adapter and docs must not imply one |

A harness with no shell, no instruction file, and no skills/tools surface
can still read the core formats, but nothing is wired or promised beyond
this spec.

## Writing a new adapter

See [adapters/README.md](../adapters/README.md) for the checklist. Start
from `adapters/generic/` (neutral reference) or a named adapter
(shared engine in `adapters/_shared/lib.sh`) —
and keep every harness-specific assumption inside your adapter directory.
