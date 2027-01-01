---
name: self-config
description: Change the agent's own behavior, rules, workflows, persona, tools, or preferences by routing edits to the right bootstrap file via dinomem's config_tool.py. Read this when the user implies modifying how the agent works or who it is.
---

# Self-config (dinomem)

When the user asks to change the agent's behavior, rules, workflow, persona,
tools, or preferences, route the edit to the correct workspace bootstrap file
using `tools/config_tool.py`.

## Route first

Run `tools/route.py classify` first. Its **structural precheck** runs before
every prose surface: a mechanically checkable violation routes to a
lint/script/test/runtime check, not a rule — and writing the same instruction
a second time makes that escalation mandatory. Only when the precheck does
not fire, confirm the arbiter selected **root** (schema ids 5, 6, 8). Id 7
(tool spec) routes to **skill**.
A schedule -> cron-config; a gateway event -> hook-config; on-demand procedure -> skill-config.
Root files load EVERY turn — AGENTS.md is the LAST resort. Only unconditional, always-on config lands here.

### Is it actually a FACT? -> memory, not root

Before writing any root file, answer the arbiter's discriminator **3** question:

> Does this **RECORD** something (a fact, a decision already taken, a person's
> detail, an outcome, a todo), or does it **GOVERN** every future turn (a rule,
> an SOP, a tool spec, a persona trait)?

- **Records** -> this is the **memory** surface. Stop here and read the
  `memory-pinning` skill: write `memory/_pin_<slug>.md` (permanent fact) or
  `memory/_note_<slug>.md` (transient todo), after the dedup gate.
- **Governs** -> continue below; root is correct.
- **Both** -> **split it.** The rule goes to root, the fact goes to memory.
  Never funnel both into one file.

Why this matters: a fact on a root file pays always-on context tokens forever
for something only ever needed on demand. And `USER.md`'s managed block is a
*forbidden* write target — biographical facts belong in the memory source that
`compile_user.py` reads, not in a root file you edit by hand.

## When to use

The user implies changing behavior / rules / workflows / persona / tools /
preferences — e.g. "stop doing X", "always Y", "call me Z", "add a tool for…",
"change your tone".

## How

> Writing more than a few lines of new code (a rule block, a helper)? Read the
> **build-quality** skill first — small, DRY, reused, documented, tested.

1. **Read the routing map:** open `tools/config_tool.py` and read its docstring
   — it maps intents to the target file (SOUL.md / IDENTITY.md / AGENTS.md /
   USER.md). A tool spec / how-to-call is NOT a root write: the spec goes into
   a skill (`skill-config`) and only the one-line WHEN goes into AGENTS.md.
2. **Generate the content** for that file.
3. **Call `config_tool.py`** to apply it.
4. **Verify it landed (don't assume):** run
   `tools/route.py verify root "<a unique phrase from what you wrote>" --file <TARGET.md>`
   — exit 0 = present, exit 1 = missing/failed. If it failed (or the target was a
   forbidden managed file), the write did NOT stick: fix and re-verify, don't
   report success. This is the mechanized post-condition for the route (same
   test-don't-assume rule the arbiter is built on).

## Confirm-before-write

| Files | Policy |
| ----- | ------ |
| `SOUL.md`, `IDENTITY.md`, `AGENTS.md` | **Confirm with the user before writing** — these change core behavior/persona. |
| `USER.md` (outside the managed markers) | Write directly, no confirmation needed. |
| `TOOLS.md` | **Not a target** — `config_tool.py` refuses it. Tool spec -> skill. |

If the intent is ambiguous about which file/behavior to change — OR more than
one target file/behavior is a plausible reading — **surface the fork, don't pick
silently**: name the interpretations, ask one clarifying question, then route.
A wrong-target root write is always-on and costly to unwind.

## `config_tool.py` spec

All commands print a JSON result (`ok`, plus `error` on refusal). Back-up,
dedup/conflict review and the bootstrap-size check run inside the tool.

| Command | Does |
| ------- | ---- |
| `python3 DINOMEM_WORKSPACE_PLACEHOLDER/tools/config_tool.py append <file> "<content>"` | append a section |
| `python3 DINOMEM_WORKSPACE_PLACEHOLDER/tools/config_tool.py patch <file> <section_key> "<content>"` | replace the section headed by `section_key` |
| `python3 DINOMEM_WORKSPACE_PLACEHOLDER/tools/config_tool.py remove <file> <section_key>` | delete that section (confirm with the user first) |
| `python3 DINOMEM_WORKSPACE_PLACEHOLDER/tools/config_tool.py write <file> "<full content>"` | replace the whole file (rare; prefer patch) |

`<file>` ∈ `SOUL.md IDENTITY.md AGENTS.md USER.md`. `MEMORY.md` and USER.md's
managed block are refused (compiled outputs). Mode: read_write.
