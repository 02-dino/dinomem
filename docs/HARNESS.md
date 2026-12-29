# dinomem harness spec — core vs adapter

dinomem is a **harness-agnostic** agent memory system. It was born on
OpenClaw and OpenClaw remains a first-class, fully tested target, but the
memory system itself — formats, pipeline, discipline — does not belong to
any one agent harness. This document is the contract that keeps it that
way: what is **core**, what an **adapter** may wire, what a harness must
provide, and how support tiers are earned.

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
| Config rules | A safe way to change harness config, if the adapter must | Prefer not touching harness config at all (Muse/generic do not) |
| Owner / non-owner lanes | A way to tell owner sessions from peer/public ones | Corpus is owner-only; non-owner lanes get generic categories and scoped peer memory only |

### Optional capabilities

Not every harness exposes every knob, and an adapter must declare —
never imply — support for these:

**Compaction-model config** (choosing a separate, cheaper model for
context compaction vs the primary model):

| Harness | Support |
|---|---|
| OpenClaw (Tier 1) | Configurable: `agents.defaults.compaction.model` is the anchor — OpenClaw compaction and every dinomem bulk script auto-follow it; `DINOMEM_CHEAP_MODEL` is a per-script override |
| Muse (Tier 1) | **Not configurable.** Muse has no user/agent-configurable compaction-vs-primary model split; the runtime handles compaction. There is no compaction anchor to set, and docs must not imply one. Bulk extraction/review jobs route to the workspace host's cheap model (`DINOMEM_CHEAP_MODEL` / host route) instead |
| Generic (Tier 2) | Depends on the harness. The adapter/user declares whether a compaction-model knob exists; if it does not, bulk jobs route to the workspace-host cheap model as on Muse |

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
  it (OpenClaw core install does; Muse and generic adapters never do).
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

`scripts/install.sh --harness openclaw|muse|generic|auto`:

- **No flag = OpenClaw**, exactly as before (backward compatible).
- `openclaw` / `muse` / `generic` select that path explicitly.
- `auto` detects OpenClaw vs Muse signals and **fails closed** when both
  or neither are present. **`auto` never selects `generic`** — a generic
  shell agent has no reliable fingerprint, and guessing would wire the
  wrong instruction file. Generic is explicit-only.

## Support tiers

| Tier | Meaning | Members |
|---|---|---|
| **Tier 1 — tested** | Dedicated adapter (or core installer), temp-dir tests in CI, mechanism mapping documented, exercised on a real install | **OpenClaw** (core installer), **Muse** (`adapters/muse/`) |
| **Tier 2 — generic** | `adapters/generic/` against the capability contract: instruction file + skills dir + shell/SSH. Works with Claude Code, Codex, Hermes, Cursor-class and similar shell-capable agents **via the generic adapter — not individually certified** per product | Any harness meeting the contract |
| **Tier 3 — spec-only** | This document only; no adapter code. A harness with no shell, no instruction file, or no skills surface can still read the formats, but nothing is wired or promised | Everything else |

Tier promotion requires: an `adapters/<harness>/` implementation of the
interface above, temp-dir tests passing, a README with the mechanism
mapping and honest non-goals, and a real install exercised end to end.
Demotion is equally possible if a harness removes a capability.

## Writing a new adapter

See [adapters/README.md](../adapters/README.md) for the checklist. Start
from `adapters/generic/` — it is the neutral reference implementation —
and keep every harness-specific assumption inside your adapter directory.
