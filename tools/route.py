#!/usr/bin/env python3
"""
route.py — Surface arbiter for self-modification intents (dinomem).

Single entry point BEFORE any leaf writer (config_tool/hook_tool/cron_tool/skill_tool).
The LLM classifies the request against the DECISION SCHEMA below and routes to ONE
surface. Prioritization is COST-ORDERED: root files load into context EVERY turn,
so they are the LAST resort. Prefer a trigger-gated surface (cron/hook/skill) whenever
the behavior is conditional (has a time trigger, an event trigger, or is only needed
sometimes). Fall to a root file ONLY when the behavior is always-on and has no trigger.

Usage (CLI):
  route.py classify        # print the machine-readable decision schema (JSON) for the LLM
  route.py surfaces        # list surfaces + their leaf tool
  route.py verify <surface> <needle> [--file F]  # confirm a routed write landed
This tool does NOT write. It emits the schema; the LLM reasons over it, then calls the
selected leaf tool. Keeping it write-free avoids duplicating any leaf-tool logic.

## STRUCTURAL ENFORCEMENT (checked before every prose surface)
  structural : a lint, script, test, schema validator, or runtime check that
           makes the violation fail mechanically -> zero always-on context
           cost, and it holds in sessions that never read the rule. When a
           violation is mechanically detectable at write/commit/run time,
           this is the destination; prose is only a one-line pointer to the
           check. Two triggers make it mandatory, not optional:
           (a) SECOND-WRITE TRIGGER: you are about to write the same
               instruction a second time (it already exists on some surface,
               or the same correction recurs). A duplicate prose rule is
               evidence the first copy did not enforce anything; escalate to
               a check instead of restating it.
           (b) DURABILITY TEST: ask "would this need to be included in the
               prompt for a different task or a fresh session to hold?" If
               yes and the violation is checkable, a prompt/memory/skill
               body is the wrong home -- it is absent exactly when the other
               task runs. Land a check that fires without being read.
           Not structural: judgement calls with no mechanical test (tone,
           taste, ambiguous intent) -- those stay on the prose surfaces
           below. Verify by running the check on a violating case (must
           fail) and a passing case (must pass), then
           `route.py verify structural <path-to-check>`.

## SURFACE COST ORDER (cheapest/most-preferred first; root files last)
  cron   : fires on a SCHEDULE only        -> zero always-on context cost
  hook   : fires on a GATEWAY EVENT only   -> zero always-on context cost
  skill  : loaded ON-DEMAND when relevant  -> ~1 line always-on (thin AGENTS.md trigger) + body only when read
  root   : injected EVERY turn             -> full always-on context cost -> the FALLBACK
           (only when the behavior has NO trigger). Among root files there is NO ranking:
           they are equal-weight homes for different content types (schema ids 5, 6, 8).
           SOP/rule/when_to_use -> AGENTS.md is the CORRECT home, not a last resort.

## DISCRIMINATORS (ask in order; first hit wins; semantic, not keyword; multilingual)
  1. TIME TRIGGER   -> does it run on a clock/interval/date? ("every day", "in 2h",
                       "remind me", "check X periodically") ................ cron
  2. EVENT TRIGGER  -> does it react to a gateway lifecycle moment? ("every
                       time a session starts", "when a message comes in",
                       "on /reset", "before compaction", "at bootstrap") ... hook
  3. ON-DEMAND BODY -> is it procedural knowledge / a multi-step method only
                       needed SOMETIMES (not every turn)? A workflow, a
                       checklist, a how-to, domain steps the agent reads when
                       a specific task appears .......................... skill
  4. IDENTITY/STYLE -> is it WHO the agent is or HOW it sounds, always true,
                       no trigger? name/role/avatar -> IDENTITY.md;
                       tone/verbosity/personality -> SOUL.md ............. root(identity)
  5. USER FACT      -> a durable fact/preference ABOUT the human? name to
                       call them, timezone, context.
                       ⚠️ DO NOT write USER.md's MANAGED BLOCK directly — the
                       marker-bounded router block is COMPILED (compile_user.py
                       assembles owner block + user map from peer reps + owner
                       _pin_s each cycle; content OUTSIDE the markers is
                       hand-written and preserved). A write inside the markers is
                       CLOBBERED next cycle. Route a durable user fact to its
                       SURVIVING source instead:
                         - a persistent preference/rule the agent must obey ->
                           a memory `_pin_`/`_note_` file (extract_memory reads
                           these) OR AGENTS.md if it is a behavioral rule.
                         - a per-person fact -> the peer rep under memory/peers/
                           (that IS the durable source USER.md is derived from).
                       See AUTO-MANAGED ROOT FILES below. ......... memory/AGENTS.md (NOT USER.md)
  6. TOOL SPEC      -> an ON-DEMAND tool the AGENT ITSELF invokes at will
                       (path, inputs, flags, output, caveats)? ............ skill
                       TOOLS.md is RETIRED (OpenClaw: "skills define how tools
                       work"; `doctor --fix` archives it). Split the intent:
                       HOW (spec/schema/flags/how-to-read) -> the skill BODY;
                       WHEN (the trigger) -> one line in AGENTS.md / the skill
                       description (schema id 7; same skill_split as any skill).
                       EXCLUDE anything invoked purely by another script, a
                       cron, a hook, or an internal tool (operator/plumbing) —
                       not agent-facing, so it gets no skill. No operator
                       runbooks, no cron/poller internals — spec + invocation only.
  7. SOP / RULE     -> an SOP, behavioral rule/constraint, workflow, or
                       when_to_use with NO time/event trigger .......... root(AGENTS.md)

  NOTE: the root homes are NOT a priority ladder — they are equal-weight content homes. Pick the file
  that matches the content type. AGENTS.md is the RIGHT home for SOPs/rules/when_to_use.

## ⛔ AUTO-MANAGED ROOT FILES — NEVER route a write here (they are OVERWRITTEN)
  In dinomem, two root files are AUTO-GENERATED and periodically OVERWRITTEN by
  the extraction crons — they are OUTPUTS, not editable homes:
    - MEMORY.md : regenerated by procedures/extract_memory.py from the memory/*.md
                  source files (_note_/_pin_/dated notes). Writing MEMORY.md directly
                  is pointless — it is a COMPILED VIEW; your edit vanishes on the next
                  extract cycle. To make something persist in MEMORY.md, write the
                  SOURCE note under memory/ and let extraction compile it in.
    - USER.md   : its managed router block is (re)compiled by procedures/compile_user.py
                  from memory/peers/ reps + owner _pin_s (extract_user.py writes the
                  peer reps; compile_user.py assembles them into USER.md). Same rule —
                  edit the SOURCE (peer rep or a _pin_), never the managed block. Content
                  OUTSIDE the markers is hand-written and preserved.
  ROUTER HARD RULE: classify NEVER selects MEMORY.md, nor USER.md's MANAGED BLOCK,
  as a write target. If a request's natural home *looks* like one of them, redirect
  to its durable source (a memory/ note, a peer rep, or AGENTS.md for a rule). These
  targets are absent from every write path below BY DESIGN. (Scope note: MEMORY.md is
  off-limits ENTIRELY — wholesale-regenerated. For USER.md only the marker-bounded
  router block is off-limits; content OUTSIDE the markers is a legitimate hand-edit
  surface — but auto-routed FACTS still belong in their source, never typed in by hand.)

## 🔒 DON'T-TRUST-THIS-SESSION — durability MUST live on a surface the NEXT session loads
  THE PRINCIPLE (the reason this router exists): a fix/behavior that lives only in
  your LIVE CONTEXT — your working memory this turn, "I'll remember to do X",
  something you did but did not WRITE to a loaded surface — is GONE next session.
  A fresh session does NOT inherit this session's context. So durability comes ONLY
  from placing the behavior on a surface the next session actually loads:
    - root file (IDENTITY/SOUL/AGENTS.md) — injected EVERY turn, always present.
    - hook — fires on its gateway event, every session, no context needed.
    - skill — thin always-on trigger + on-demand body, loaded when its task recurs.
    - cron — fires on its schedule regardless of any session.
  If the ONLY place a behavior 'lives' is this conversation, it is NOT durable — it
  is a promise that dies at compaction. ROUTING RULE: whenever a request is "make the
  agent reliably do/remember X", you MUST land X on one of the four inherited surfaces
  above (never 'just keep it in mind', never a note you don't verify on disk), and
  VERIFY it landed. Do not trust THIS session to carry it forward — trust the surface.

  THE REFLEX (fires on YOUR OWN DRAFT, before you route): the trigger is not only an
  explicit "change yourself" request. If you are ABOUT TO REPLY with a commitment to
  remember / note / always-do / never-again / from-now-on X — and the ONLY thing making
  it stick is THIS session's context — that draft IS the routing trigger. A one-turn
  behavioral change dressed up as a fix is the red flag. STOP the send, treat it as a
  self-modification request, classify here, and land X on a durable surface so it stays
  true in a fresh session. Behavioral change must be SYSTEMATIC, not context-dependent.
  (Skip only if X is genuinely one-off, or already covered by an existing surface you
  verified — don't assume coverage.)

  COROLLARY (auto-managed files): even among loaded surfaces, MEMORY.md and USER.md's
  MANAGED BLOCK do NOT count as durable homes — they are regenerated/overwritten by the
  extraction crons (see ⛔ AUTO-MANAGED ROOT FILES). Note the scope differs: MEMORY.md is
  rewritten WHOLESALE by extract_memory.py (no safe zone), whereas only USER.md's
  marker-bounded router block is recompiled by compile_user.py — USER.md content OUTSIDE
  the markers is hand-written and durable. Durable = an inherited surface that is NOT
  auto-regenerated: root files you hand-maintain (AGENTS/SOUL/IDENTITY.md), a
  hook, a skill, a cron, or a memory/ _note_/_pin_ SOURCE the crons read FROM.

## CRON SUB-ROUTE (once surface=cron): linux crontab vs openclaw cron
  Two cron BACKENDS exist; pick by whether the job needs the gateway/agent:
    - LINUX CRONTAB  -> pure-script infra that MUST run even if the OpenClaw
      gateway is down (memory extraction, backups, session reset, cleanup).
      Zero gateway context cost; survives gateway restarts/outages. This is
      how dinomem's OWN install-time infra crons are registered (install.sh).
    - OPENCLAW CRON  -> anything that needs agent context, model routing,
      delivery, or an agentTurn/message payload (T2/T3), OR a gated worker.
      Managed by the gateway; this is what tools/cron_tool.py writes.
  RULE: deterministic script that must survive gateway-down -> linux crontab.
        needs agent/model/delivery (T1 gate worker, T2/T3 message) -> openclaw cron.
  Default for USER-requested scheduling -> openclaw cron (via cron_tool.py). Only
  base-infra plumbing chooses linux crontab, and that choice is made at install.

## CRON CONTEXT-WEIGHT (once surface=cron AND payload=agentTurn/message): light vs full
  The SAME logic that makes root files the expensive default for surface routing applies
  PER-FIRE to a cron's context: the bootstrap root files (AGENTS/SOUL/IDENTITY/USER)
  are injected into the run on EVERY fire. A mechanical cron re-pays that token cost each
  time for context it never reads. So classify the job's context need, not just its tier:
    - needs_persona_or_root_rules -> FULL context (default; omit --light-context).
      The job's quality depends on SOUL/IDENTITY tone, or an AGENTS.md
      behavioral rule it does NOT restate in its own prompt. Public-facing / voice /
      judgment jobs usually live here.
    - self_contained_mechanical   -> --light-context (skip bootstrap injection).
      The prompt carries everything the job needs (script-run + fill-fields + format /
      report). The root files add nothing but tokens on every fire.
  cron_tool.py exposes this as --light-context (AXIS 5, message jobs only). It is a NO-OP
  for command/system-event jobs (they inject no root context). DEFAULT light for a purely
  mechanical agentTurn; keep FULL when persona/root-rule dependence is real. When unsure,
  prefer FULL (correctness over a few tokens) — light is safe once the prompt is self-contained.
  This axis is ORTHOGONAL to model-tier: a job can be cheap-model AND full-context, or
  default-model AND light-context; decide context need independently of which model runs it.

## TRIGGER RE-CHECK (only about surface, not about avoiding any root file)
  The single hierarchy is trigger-gated (cron/hook/skill) vs always-on (root). Before routing
  to ANY root file, re-test whether the behavior actually has a trigger that fits it better:
    - reacts to a gateway event? (e.g. "always X on inbound" -> message:received hook) -> hook
    - needed only for a specific TASK class? -> skill (thin trigger + on-demand body)
    - runs on a schedule? -> cron
  If none fit, it's genuinely always-on -> route to the matching root file by content type.

## SKILL SPECIAL CASE (trigger vs body split)
  A skill is NOT fully root-free: it needs a SHORT trigger so the agent knows WHEN to read it.
  - trigger  -> ONE line in AGENTS.md when_to_use (or the skill `description` frontmatter) -> minimal always-on cost
  - body     -> the SKILL.md itself -> loaded on-demand only -> zero cost until read
  Keep the trigger to a single line; never inline the skill body into a root file.

## MEMORY SPECIAL CASE (why it needs NO per-item trigger)
  Asked often, because the skill case above invites it: "does a _pin_/_note_ also
  need a when_to_use line in AGENTS.md?" NO — and adding one is the mistake.
  - A skill needs a trigger because nothing else tells the agent the body exists.
  - Memory needs none: RETRIEVAL IS the gate. memory_search/memory_get find a pin
    by MEANING, so a pin is reachable without ever being announced always-on.
  Per-item triggers would scale linearly (20 pins -> 20 always-on lines) and
  destroy the exact property that makes memory free. That is root wearing a
  memory costume.
  WHAT AGENTS.md DOES need (once, not per item): a generic RECALL DOOR saying
  "recall before answering/acting" plus the memory-pinning trigger for the WRITE
  path. dinomem ships both in its managed AGENTS.md block (memory_index,
  recall_first constraints, memory_tools, skills.memory_pin). Verify those exist;
  do NOT add a line per pin.
  COROLLARY (the asymmetry that bites): retrieval-gated also means a RULE parked
  in a _pin_ is never loaded, so the behavior silently never happens. Facts are
  safe to leave unannounced; rules are not. That is why discriminator 3 sends
  only records here, and 4-8 (skill + root) keep the governing content.

## OUTPUT CONTRACT (what the LLM does with this)
  Pick exactly ONE surface. If two discriminators fire (e.g. a scheduled task that also
  needs procedural steps), the TRIGGER wins for placement (cron/hook), and the steps go in
  its payload/handler or a skill it calls — never duplicated into a root file.
  Then call the mapped leaf tool. If genuinely ambiguous, ask ONE question, then route.
"""
import argparse
import json
import os
import re
import sys

SURFACES = {
    "structural": {"leaf": "lint/script/test/runtime check (build-quality skill; no auto-apply leaf)",
                   "skill": "build-quality", "cost": "none (fires mechanically, unread)"},
    "cron":  {"leaf": "tools/cron_tool.py",  "skill": "cron-config",  "cost": "none (schedule-gated)"},
    "hook":  {"leaf": "tools/hook_tool.py",  "skill": "hook-config",  "cost": "none (event-gated)"},
    # memory is a FACT surface, not a behaviour surface: nothing is injected
    # always-on, it is pulled by memory_search/memory_get on demand. Added
    # 2026-10-07 because the arbiter previously had NO memory leaf at all, so
    # "is this a durable fact or an always-on rule?" — the single most common
    # fork before writing — had no answer here and silently fell through to root.
    "memory": {"leaf": "memory/_pin_<slug>.md | memory/_note_<slug>.md",
               "skill": "memory-pinning", "cost": "none (retrieval-gated)"},
    "skill": {"leaf": "tools/skill_tool.py", "skill": "skill-config", "cost": "~1 line trigger + on-demand body"},
    "root":  {"leaf": "tools/config_tool.py","skill": "self-config",   "cost": "full always-on (every turn)"},
}

# Machine-readable decision tree. Ordered list = evaluation order; first match wins.
SCHEMA = {
    "cost_order": ["structural", "cron", "hook", "memory", "skill", "root"],
    # Evaluated BEFORE the numbered discriminators: a mechanically checkable
    # violation never becomes prose, whatever trigger it also has. The check
    # may be wired through a hook/cron/CI, but its destination is the check
    # itself, not a rule telling the agent to remember.
    "structural_precheck": {
        "test": "violation_mechanically_detectable_at_write_commit_or_run_time",
        "surface": "structural",
        "destinations": ["lint", "script", "test", "schema validator", "runtime check"],
        "second_write_trigger": "writing the same instruction a second time (already on a surface, or the same correction recurs) -> mandatory structural escalation; never duplicate the prose rule",
        "durability_test": "would this need to be included in the prompt for a different task or a fresh session to hold? yes + checkable -> structural; yes + not checkable -> root/skill trigger; no -> memory or one-off",
        "prose_role": "at most a one-line pointer naming the check; the check carries the enforcement",
        "not_this_surface": "judgement with no mechanical test (tone, taste, ambiguous intent) stays on cron/hook/memory/skill/root",
        "verify": "run the check on a violating case (must fail) and a passing case (must pass), then route.py verify structural <path-to-check>",
    },
    "root_intra_order": ["IDENTITY.md", "SOUL.md", "AGENTS.md"],
    # TOOLS.md retired upstream: a tool spec is a SKILL (discriminator 7), never a root write.
    "retired_root_files": {"TOOLS.md": "OpenClaw retired TOOLS.md (skills define how tools work; doctor --fix archives it). Tool spec -> skill body; WHEN -> one AGENTS.md line."},
    "memory_intra_order": {
        "_pin_": "PERMANENT fact / decision / preference. Pin the DECISION and the why, never mutable STATE.",
        "_note_": "TRANSIENT todo / reminder / time-bound item / project, with a done_when.",
        "gate": "run procedures/memory_dedup_check.py BEFORE authoring a NEW file; match -> merge into the existing one, never a second file.",
    },
    # HARD FORBIDDEN write targets: auto-generated root files. classify() must NEVER
    # emit either as a `file`. They are COMPILED OUTPUTS overwritten by the extraction
    # crons (extract_memory.py -> MEMORY.md, extract_user.py -> USER.md). To persist,
    # write the SOURCE the cron reads (a memory/ _note_/_pin_, or a peer rep), not these.
    "forbidden_write_targets": {
        "MEMORY.md": "auto-generated by extract_memory.py from memory/*.md; edits clobbered next cycle. Write the source note under memory/ instead.",
        "USER.md": "managed router block compiled by compile_user.py from memory/peers/ reps + owner _pin_s (extract_user.py writes the reps); edits INSIDE the markers clobbered next cycle. Write a memory/ _pin_ or memory/peers/ rep instead. Content outside the markers is hand-written and preserved.",
    },
    # IDs are STABLE LABELS referenced by the self-config skill; the LIST ORDER is
    # the evaluation order and first match wins. Memory sits at 3 (ahead of every
    # root test) on purpose: a fact/history/todo used to fall through to #5 and be
    # answered "root", whose own redirect then said "write a memory/ _pin_ instead"
    # — an unclosed loop. Deciding memory FIRST closes it.
    "discriminators": [
        {"id": 1, "test": "runs_on_clock_interval_or_date", "surface": "cron",  "leaf": "tools/cron_tool.py"},
        {"id": 2, "test": "reacts_to_gateway_event",        "surface": "hook",  "leaf": "tools/hook_tool.py"},
        {"id": 3, "test": "durable_fact_or_history_or_todo", "surface": "memory",
         "file": ["memory/_pin_<slug>.md", "memory/_note_<slug>.md"],
         "leaf": "procedures/memory_dedup_check.py (gate) then write the file",
         "principle": "WHAT HAPPENED / WHAT IS TRUE / WHAT IS OWED -> memory. A fact, a decision already taken, a person's detail, an outcome, a todo or reminder. It is RETRIEVED on demand, so it costs nothing always-on and must NOT be promoted to a root file just to make it durable.",
         "not_this_surface": "If instead it tells the agent HOW TO BEHAVE on every future turn (a routing rule, an SOP, a tool spec, a persona trait), it is NOT memory — fall through to 4-8. One line of difference: memory records, root governs."},
        {"id": 4, "test": "procedural_knowledge_needed_sometimes", "surface": "skill", "leaf": "tools/skill_tool.py"},
        {"id": 5, "test": "identity_or_style_always_true",  "surface": "root", "file": ["IDENTITY.md", "SOUL.md"], "leaf": "tools/config_tool.py"},
        {"id": 6, "test": "behavioral_rule_or_pref_agent_must_obey", "surface": "root", "file": ["AGENTS.md"], "leaf": "tools/config_tool.py",
         "narrowed": "Was 'durable_user_fact_or_pref', which wrongly swallowed BIOGRAPHICAL facts and answered 'root' for them. Narrowed 2026-10-07: only the OBEY half lands here; the FACT half is discriminator 3 (memory).",
         "redirect": "USER.md's MANAGED ROUTER BLOCK is FORBIDDEN as a write target: it is compiled by compile_user.py (owner block + user map from peer reps + owner _pin_s) and OVERWRITTEN each cycle — you NEVER hand-edit inside the markers (content outside them IS hand-editable). Split the intent by TYPE, do not funnel both to one file: (a) a BEHAVIORAL rule/preference the agent must OBEY ('always call me X', 'never hard-sell') -> AGENTS.md (a loaded, hand-maintained rule surface). (b) a BIOGRAPHICAL fact (name, timezone, context) -> discriminator 3: write the SOURCE compile_user reads (a memory/ _pin_, or a memory/peers/ rep); USER.md's router block then gets it COMPILED IN automatically on the next cycle. Either way you change USER.md's *content* by editing its SOURCE, never the managed block itself. AGENTS.md does NOT replace USER.md — it is only the home for case (a)."},
        {"id": 7, "test": "on_demand_tool_agent_invokes_directly", "surface": "skill", "leaf": "tools/skill_tool.py",
         "principle": "Tool SPEC (path, flags, inputs, output, how-to-read caveats) = the skill BODY; the WHEN = one AGENTS.md trigger line or the skill description. ON-DEMAND agent-facing tools ONLY; EXCLUDE script/cron/hook/internal-tool-only invocations (operator plumbing).",
         "retired": "Was surface=root file=TOOLS.md. OpenClaw retired TOOLS.md; never write a tool spec into a root file again (config_tool.py refuses TOOLS.md)."},
        {"id": 8, "test": "sop_or_rule_or_when_to_use_no_trigger", "surface": "root", "file": ["AGENTS.md"], "leaf": "tools/config_tool.py"},
    ],
    # The fork that had no arbiter before this discriminator existed. Stated as a
    # pair because each side is only obvious next to the other.
    "memory_vs_root_fork": {
        "ask": "Does this RECORD something (fact/history/outcome/todo), or GOVERN every future turn (rule/SOP/tool spec/persona)?",
        "records": "memory (discriminator 3) — retrieval-gated, zero always-on cost",
        "governs": "root (schema ids 5, 6, 8) — full always-on cost, so it must earn it; a tool spec (id 7) governs too but lives in a skill",
        "both": "SPLIT it: the rule to root, the fact to memory. Do not funnel both into one file — that is how an always-on file accumulates history it never needs to read.",
        "wrong_direction_cost": "fact -> root pays always-on tokens forever for something only needed on demand; rule -> memory means it is never loaded, so the behaviour silently does not happen.",
    },
    "cron_backend_subroute": {
        "linux_crontab": "pure-script infra that must run even if gateway is down (extract/backup/reset/cleanup); zero gateway cost; install-time only",
        "openclaw_cron": "needs agent context / model routing / delivery / agentTurn payload (T1 gate, T2 cheap, T3 default); written by tools/cron_tool.py",
        "rule": "survives-gateway-down deterministic -> linux crontab; needs-agent-or-model-or-delivery -> openclaw cron",
        "default_for_user_requests": "openclaw cron",
    },
    "cron_context_weight": {
        "applies_to": "openclaw cron, agentTurn/message payload only (no-op for command/system-event)",
        "axis": "orthogonal to model-tier: context-need is decided independently of which model runs the job",
        "full": "needs_persona_or_root_rules -> omit --light-context (DEFAULT): job quality depends on SOUL/IDENTITY tone or an AGENTS.md rule it does not restate in its own prompt",
        "light": "self_contained_mechanical -> --light-context: prompt carries everything (script-run + fill-fields + format/report); bootstrap root files add only tokens on every fire",
        "why": "bootstrap root files (AGENTS/SOUL/IDENTITY/USER) inject on EVERY fire; a mechanical cron re-pays that for context it never reads",
        "default": "light for a purely mechanical agentTurn; full when persona/root-rule dependence is real; when unsure prefer full (correctness over a few tokens)",
        "flag": "cron_tool.py --light-context (AXIS 5)",
    },
    "trigger_recheck_before_root": [
        "could_it_be_a_hook_on_its_event -> prefer hook",
        "needed_only_for_task_class -> prefer skill",
        "runs_on_a_schedule -> prefer cron",
    ],
    "skill_split": {"trigger": "one_line AGENTS.md when_to_use OR skill description", "body": "SKILL.md on-demand"},
    "tie_break": "trigger_wins_for_placement; steps go in payload/handler/skill; never duplicate into root",

    # ── UPGRADE 1: TOTAL-COST MODEL (frequency-aware) ─────────────────────────
    # The naive cost_order above ranks by ALWAYS-ON weight only, which treats every
    # cron as free. FALSE for a high-frequency FULL-CONTEXT cron: it re-pays the
    # whole bootstrap-root token load on EVERY fire. A */5 full-context agentTurn
    # fires ~288x/day; that can EXCEED a one-line AGENTS.md rule's per-turn cost.
    # So the cheapest surface can FLIP with frequency. Fold fire-rate in:
    #
    #   total_daily_context_cost =
    #       always_on_weight_per_turn * turns_per_day          # root files pay this
    #     + per_fire_context_weight  * fires_per_day           # crons/hooks pay this
    #
    # where per_fire_context_weight = FULL bootstrap load if the cron is full-context
    # (agentTurn without --light-context), ~0 if light-context / command / event.
    # Hooks fire on events (usually low-rate, light) => ~0. Skills pay ~1 line
    # always-on + body only when read => still cheapest for recurring task-class work.
    "total_cost_model": {
        "why": "always-on ordering treats crons as free; a high-frequency FULL-CONTEXT cron re-pays bootstrap tokens every fire and can cost MORE than a root rule. Rank by TOTAL daily context tokens, not just always-on.",
        "formula": "total_daily = always_on_per_turn*turns_per_day + per_fire_context*fires_per_day",
        "inputs": {
            "always_on_per_turn": "root file: FULL bootstrap share every turn; skill: ~1 line; cron/hook: 0",
            "per_fire_context": "full-context agentTurn cron: FULL bootstrap load; light-context/command/system-event cron: ~0; hook: ~0",
            "fires_per_day": "derive from the schedule: */5=288, */15=96, hourly=24, daily=1, event-driven=estimate event rate",
            "turns_per_day": "conversation turns the agent takes/day (root files are paid on each)",
        },
        "flip_rule": "if a cron is FULL-CONTEXT and HIGH-FREQUENCY (fires_per_day large), its total can exceed a one-line AGENTS.md rule. Then: (a) FIRST try to make it light-context (self-contained prompt) -> per_fire_context ~0 -> cron wins again; (b) only if it genuinely needs root persona/rules every fire AND fires rarely, keep full cron; (c) if it is really an always-on behavior mis-modeled as a cron, a root rule may be cheaper -> reconsider surface.",
        "primary_still": "context-cost remains the PRIMARY axis; this only refines it with frequency. cost_order stays the default when per_fire_context can be driven to ~0 (which light-context usually achieves).",
        "g1_safe": "pure token-accounting; no market/TA content.",
    },

    # ── UPGRADE 2: MULTI-AXIS ARBITRATION (tie-breakers beyond context) ───────
    # When two surfaces are close on total context cost, break the tie on the
    # OTHER real costs. These are SECONDARY (never override a clear context win),
    # applied only on near-ties or as explicit overrides for safety.
    "secondary_axes": {
        "order": ["total_context_cost(primary)", "failure_blast_radius", "maintenance_staleness", "discoverability"],
        "failure_blast_radius": "how bad if this surface's content is wrong/breaks? A malformed root file degrades EVERY turn (high blast radius); a broken cron lane is isolated (gate swallows it). Prefer the surface whose failure is CONTAINED when cost is a tie. HARD OVERRIDE: never place something on a surface where a formatting error bricks bootstrap if an isolated surface fits equally.",
        "maintenance_staleness": "will this content go stale and need edits? Trigger-gated surfaces (cron/hook/skill) are edited in one place; a rule duplicated across root files rots. Prefer single-home surfaces for churny content.",
        "discoverability": "will a FUTURE session find/apply it when relevant? A skill's thin trigger + a hook's event binding are self-surfacing; a buried root paragraph may be ignored. Prefer self-surfacing placement for conditional behaviors.",
        "rule": "these NEVER beat a clear total-context winner; they decide near-ties and can HARD-OVERRIDE only for failure_blast_radius (safety).",
    },

    # ── UPGRADE 3: SAFETY FLOOR (shared with the cron-gate write-path) ────────
    # route.py is write-free, but the LEAF tools it selects (config_tool/cron_tool/
    # hook_tool/skill_tool) DO write. The forbidden-target rule above is today a
    # PLEA to the LLM. It must be ENFORCED at the leaf, via the SAME version-matched
    # validated-write floor the cron-gate lib uses. The shared primitive is NOT a
    # bash file -- it's the local `openclaw config` validator itself (version-matched
    # by construction, offline-proof). Both the bash gate (gate_lib safe_config_write)
    # and the Python leaf tools are thin adapters over that same CLI.
    "safety_floor": {
        "principle": "version-matched local validator is the unbypassable floor; docs are version-pinned enrichment, never authority.",
        "enforce_at": "leaf writers (config_tool.py etc.), NOT here -- route.py stays write-free.",
        "rules": [
            "config writes go through `openclaw config patch/set` (validated, refuses invalid) then `openclaw config validate`; NEVER raw openclaw.json edits.",
            "forbidden_write_targets (MEMORY.md, USER.md managed block) are BLOCKED programmatically at the leaf, not just documented -- a write attempt to them errors and redirects to the source.",
            "schema_field_ok: confirm a config field exists via local `openclaw config.schema.lookup` (version-matched) before writing it.",
        ],
        "offline": "the validator ships in the installed binary => works offline, matches the exact installed version. 'latest' docs are never the authority.",
    },

    # ── UPGRADE 4: VERIFICATION (test-don't-assume, mechanized) ───────────────
    # The docstring says 'VERIFY it landed' but ships no checker. `route.py verify`
    # confirms a routed write actually reached its surface, turning the plea into a
    # mechanized post-condition.
    "verify_contract": {
        "why": "don't-trust-this-session: a behavior is durable ONLY if it landed on an inherited surface. Verify on disk, don't assume.",
        "how": {
            "structural": "the check file exists (route.py verify structural <path>) AND it was run on a violating case (failed) and a passing case (passed).",
            "cron": "`openclaw cron list --all` shows the new job id / name.",
            "hook": "the hook dir exists under $WS/hooks/<name>/ and `openclaw hooks list` shows it enabled.",
            "skill": "SKILL.md exists under $WS/skills/<name>/ AND its one-line trigger is present in AGENTS.md.",
            "root": "grep the intended content in the target root file (AGENTS/SOUL/IDENTITY.md); confirm it is NOT in a forbidden or retired target.",
        },
        "cli": "route.py verify <surface> <needle> [--file F] -> exit 0 if present, 1 if missing.",
    },
}

def _workspace_dir():
    """Resolve THIS agent's workspace without assuming a single-agent layout.

    WHY: the old fallback was a hardcoded ~/.openclaw/workspace, which does not
    exist on a multi-agent box (workspace-analyst, workspace-ads, ...). Result:
    `route.py verify root --file AGENTS.md` returned "cannot read" for every
    agent, so the mechanized post-condition of a routed write silently stopped
    working exactly where it matters. route.py ships at <workspace>/tools/route.py,
    so __file__ pins the correct workspace with zero config; env still wins so
    the benchmark harnesses (drive_base/drive_neuron set OPENCLAW_WORKSPACE) can
    retarget a lab dir.
    """
    import os
    env = os.environ.get("OPENCLAW_WORKSPACE") or os.environ.get("DINOMEM_WORKSPACE")
    if env:
        return os.path.expanduser(env)
    here = os.path.dirname(os.path.abspath(__file__))   # <workspace>/tools
    cand = os.path.dirname(here)                        # <workspace>
    return cand if os.path.isdir(os.path.join(cand, "tools")) else os.getcwd()


def _route_log(event, surface=None, needle=None, ok=None, extra=None):
    """Append ONE routing event to kb/route_log/YYYY-MM-DD.jsonl. Fail-open: never raises.

    WHY THIS EXISTS (2026-10-18): route.py was deliberately write-free, which also
    made it UNMEASURABLE -- "the router is rarely used" was a feeling with no data
    behind it, so no fix to it could ever be proven to work. This is the minimum
    write that buys observability without turning the arbiter into a leaf writer:
    it logs the ROUTING EVENT only, never the routed content.

    WHY TWO EVENTS (the funnel): `classify` means the door was OPENED -- the surface
    is NOT yet decided at that moment, so logging only classify would count
    intentions, not outcomes. `verify` is where a concrete surface is named and
    pass/fail is known. Together they answer the only question that matters: of the
    times routing was considered, how many actually landed somewhere other than
    memory? A classify with no matching verify is an abandoned route.

    WHY NOT procedures/_retrieval_log.py (the DRY question, answered deliberately):
    its log_retrieval() schema is retrieval-shaped (tool/query/k/result_uris/
    top_scores/fallback_used) and a routing decision is not a retrieval -- forcing
    one into the other would corrupt both datasets. Only the ~8 lines of plumbing
    (daily file, atomic append, fail-open) are shared, and importing across
    tools/ -> procedures/ would need a sys.path hack that breaks route.py's
    zero-dependency property, which is exactly what keeps it working on a fresh
    install. So: same CONVENTIONS, separate store.
    """
    import os
    from datetime import datetime, timezone
    try:
        ws = _workspace_dir()
        d = os.path.join(ws, "kb", "route_log")
        os.makedirs(d, exist_ok=True)
        now = datetime.now(timezone.utc)
        rec = {
            "ts": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "event": str(event),
            "agent": os.path.basename(ws.rstrip("/")),
        }
        if surface is not None:
            rec["surface_decision"] = str(surface)
        if needle is not None:
            rec["needle"] = str(needle)[:200]
        if ok is not None:
            rec["ok"] = bool(ok)
        if extra and isinstance(extra, dict):
            try:
                json.dumps(extra)
                rec["extra"] = extra
            except Exception:
                pass
        # POSIX atomic append for a single <4KB line -- no lock needed even with
        # several agents/crons writing their own workspace logs concurrently.
        with open(os.path.join(d, now.strftime("%Y-%m-%d") + ".jsonl"), "a",
                  encoding="utf-8") as f:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
        return True
    except Exception:
        # An observability write must NEVER break the arbiter it observes.
        return False


def _verify(surface, needle, target_file=None):
    """Mechanized 'did the routed write actually land' check (test-don't-assume).
    Returns (ok: bool, detail: str). No writes; read-only probes. Fail-closed:
    an unknown surface or a probe error returns ok=False (never a false PASS).
    """
    import os, subprocess
    ws = _workspace_dir()
    surface = (surface or "").strip().lower()

    def _run(cmd):
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
            return (r.returncode, (r.stdout or "") + (r.stderr or ""))
        except Exception as e:
            return (127, str(e))

    if surface == "structural":
        # needle = path to the lint/script/test/runtime check, workspace-
        # relative or absolute. Existence only: verify never executes the
        # check (side effects); the violating/passing runs are the caller's
        # evidence, recorded with the route.
        path = needle if os.path.isabs(needle) else os.path.join(ws, needle)
        exists = os.path.isfile(path)
        return exists, (f"check present: {needle} (now run it on a violating "
                        "case -- must fail -- and a passing case -- must pass)"
                        if exists else f"check NOT found: {needle}")

    if surface == "cron":
        rc, out = _run(["openclaw", "cron", "list", "--all"])
        if rc == 127:
            return False, "openclaw CLI unavailable — cannot verify cron (fail-closed)"
        return (needle in out), ("found in cron list" if needle in out else "NOT in cron list")

    if surface == "hook":
        hook_dir = os.path.join(ws, "hooks", needle)
        exists = os.path.isdir(hook_dir)
        rc, out = _run(["openclaw", "hooks", "list"])
        listed = (needle in out) if rc != 127 else exists
        return (exists and listed), (f"hook dir={exists} listed={listed}")

    if surface == "skill":
        sk = os.path.join(ws, "skills", needle, "SKILL.md")
        exists = os.path.isfile(sk)
        agents = os.path.join(ws, "AGENTS.md")
        trig = False
        try:
            with open(agents, encoding="utf-8") as fh:
                trig = needle in fh.read()
        except Exception:
            trig = False
        return (exists and trig), (f"SKILL.md={exists} trigger_in_AGENTS={trig}")

    if surface == "root":
        # forbidden-target guard: verifying a write INTO a forbidden target is itself a failure.
        base = os.path.basename(target_file or "")
        if base in SCHEMA["forbidden_write_targets"]:
            return False, f"{base} is a FORBIDDEN write target — content must live in its source, not here"
        if base in SCHEMA["retired_root_files"]:
            return False, f"{base} is RETIRED — {SCHEMA['retired_root_files'][base]}"
        if not target_file:
            return False, "root verify needs --file <AGENTS|SOUL|IDENTITY.md>"
        path = target_file if os.path.isabs(target_file) else os.path.join(ws, target_file)
        try:
            with open(path, encoding="utf-8") as fh:
                present = needle in fh.read()
            return present, (f"found in {base}" if present else f"NOT in {base}")
        except Exception as e:
            return False, f"cannot read {base}: {e}"

    if surface == "memory":
        import glob as _glob
        mem = os.path.join(ws, "memory")
        if not os.path.isdir(mem):
            return False, "no memory/ dir under %s (fail-closed)" % ws
        hits = []
        for p in sorted(set(_glob.glob(os.path.join(mem, "**", "*.md"), recursive=True))):
            try:
                with open(p, encoding="utf-8", errors="replace") as fh:
                    if needle in fh.read():
                        hits.append(os.path.relpath(p, ws))
            except Exception:
                continue
        if hits:
            return True, "found in " + ", ".join(hits[:3])
        return False, ("'%s' not in any memory/**/*.md — the _pin_/_note_ write did "
                       "not land (don't-trust-this-session: verify on disk)" % needle)

    return False, f"unknown surface '{surface}' (expected structural|cron|hook|memory|skill|root)"


def _dup_scan(path, min_run=5):
    """Advisory copy-paste detector for a just-built script (build-quality DRY
    floor). Flags a block of >= min_run CONSECUTIVE non-trivial lines that appears
    2+ times -- the exact anti-pattern that shipped wrong this session (a 16-line
    gate block pasted across two files). HEURISTIC not proof: misses semantic dup,
    may flag legit repetition, so it is ADVISORY (a hint, not a verdict). Returns
    (clean, detail). Read-only; fail-closed (error -> clean=False so a broken scan
    never falsely reports 'no dup').
    """
    import os
    if not path or not os.path.isfile(path):
        return False, "cannot read %r (dup-scan needs a real file)" % (path,)
    try:
        with open(path, encoding="utf-8") as fh:
            raw = fh.readlines()
    except Exception as e:
        return False, "cannot read %s: %s" % (os.path.basename(path), e)
    trivial = {"{", "}", "fi", "done", "esac", "end", "else", ")", "do", "then"}
    norm = []
    for ln in raw:
        s = ln.strip()
        if not s or s.startswith("#") or s.startswith("//") or s in trivial:
            norm.append(None)
        else:
            norm.append(s)
    n = len(norm)
    seen = {}
    dup_at = None
    for i in range(n - min_run + 1):
        window = norm[i:i + min_run]
        if any(w is None for w in window):
            continue
        key = "\n".join(window)
        if key in seen and i - seen[key] >= min_run:
            dup_at = (seen[key], i)
            break
        seen.setdefault(key, i)
    if dup_at is None:
        return True, "no duplicated block of >=%d lines found" % min_run
    a, b = dup_at
    length = min_run
    while (a + length < b and b + length < n
           and norm[a + length] is not None and norm[a + length] == norm[b + length]):
        length += 1
    return False, ("ADVISORY: lines %d-%d repeat at %d-%d (%d identical lines) -- "
                   "factor into ONE shared function and call it (build-quality DRY "
                   "floor). Heuristic; confirm it's real before refactoring."
                   % (a+1, a+length, b+1, b+length, length))

# ── Autonomy policy ──────────────────────────────────────────────────────────
# Routine, reversible surfaces auto-apply by default (DINOMEM_AUTO_APPLY=1):
# memory pins/notes, skill writes/archives (archive is a move, never a delete),
# and root-file rules through config_tool's guards. Every apply still passes
# _validate_action + the leaf writer's own guards/caps/forbidden targets, is
# capped per run, never overwrites an existing different memory file, and is
# audit-logged (kb/route_log + the proposal record). Git-autosnapshot makes
# each write byte-exact reversible. Approval remains for consequential or
# runtime-mutating surfaces: structural (code), cron and hook (they run).
# DINOMEM_AUTO_APPLY=0 restores proposal-only behaviour for every surface.
AUTO_APPLY_SURFACES = ("memory", "skill", "root")
GATED_SURFACES = ("structural", "cron", "hook")


def _auto_apply_enabled():
    return os.environ.get("DINOMEM_AUTO_APPLY", "1").strip().lower() not in (
        "0", "false", "no", "off")


def _auto_apply_max():
    try:
        return max(1, int(os.environ.get("DINOMEM_AUTO_APPLY_MAX", "5")))
    except ValueError:
        return 5


# ── L3: the approval gate ────────────────────────────────────────────────────
# A pending proposal is AUTHORED BY A MODEL, so it is DATA, never intent. If
# `approve` simply ran whatever argv the file carried, anything able to write
# that directory would have arbitrary code execution behind a one-word owner
# reply. So the gate is allowlist-first: the proposal may only name one of the
# four existing leaf writers, and every write therefore still passes through
# that writer's own guards (config_tool._guard, forbidden targets, char caps,
# skill/cron/hook validation). No new write path is created by this feature.
LEAF_TOOLS = {
    "cron":  ("cron_tool.py", "--confirmed"),
    "hook":  ("hook_tool.py", "--confirmed"),
    "skill": ("skill_tool.py", "--confirmed"),
    "root":  ("config_tool.py", None),   # takes no confirm flag; guards internally
}
_MEM_NAME_OK = re.compile(r"^_(pin|note)_[A-Za-z0-9][A-Za-z0-9._-]*\.md$")
# A memory proposal that HEADS a section as a rule is a GOVERN item misrouted to
# a RECORD surface: memory is retrieved only on search, so the rule never fires
# when needed. Header-only on purpose -- counting imperative words (jangan/must)
# flagged 9 of 14 live pins, most of them legitimate facts that quote a rule;
# a gate that cries wolf gets bypassed. Fenced code is ignored (examples).
_MEM_RULE_HEADER = re.compile(
    r"^[ \t]*(?:#+[ \t]*|[-*][ \t]*)?(?:\*\*)?(?:aturan|rule|rules|sop)(?:\*\*)?[ \t]*:",
    re.I | re.M)


def _memory_rule_header(content):
    """First rule-header line in a memory proposal (outside code fences), or None."""
    body = re.sub(r"^[ \t]*```.*?^[ \t]*```", "", content or "", flags=re.S | re.M)
    m = _MEM_RULE_HEADER.search(body)
    return m.group(0).strip() if m else None


def _pending_dir():
    return os.path.join(_workspace_dir(), "kb", "improvement_pending")


def _pending_items():
    """Every proposal on disk, oldest first. Unreadable files are skipped, not
    guessed at (fail-closed: a corrupt proposal is never auto-approved)."""
    import glob as _glob
    out = []
    for path in sorted(_glob.glob(os.path.join(_pending_dir(), "*.json"))):
        try:
            with open(path, encoding="utf-8") as fh:
                data = json.load(fh)
        except Exception:
            continue
        if isinstance(data, dict) and data.get("id"):
            out.append((path, data))
    out.sort(key=lambda t: t[1].get("created_at", 0))
    return out


def _pending_find(pid):
    for path, data in _pending_items():
        if data.get("id") == pid or data.get("id", "").startswith(pid):
            return path, data
    return None, None


def _validate_action(data):
    """Gate every proposal BEFORE it can run. -> (ok, detail, plan).

    Rejects anything that is not one of the four leaf writers or a memory file
    with a legal _pin_/_note_ name inside memory/. Path traversal and the
    auto-generated root files are refused here as well as at the leaf, because
    defence in depth is the whole point of a gate.
    """
    surface = (data.get("surface") or "").strip().lower()
    action = data.get("action") or {}
    if surface not in SURFACES:
        return False, f"unknown surface {surface!r}", None

    if surface == "structural":
        # A structural fix is code (lint/script/test/runtime check). It has no
        # leaf writer and is never auto-applied from a proposal: approving
        # arbitrary argv here would be code execution by proposal. The owner
        # implements/reviews the check as a normal code change, proves it on
        # a violating + a passing case, then route.py verify structural.
        return False, ("structural proposals are not auto-applied: implement "
                       "the lint/script/test/runtime check as a reviewed code "
                       "change, run it on a violating case (must fail) and a "
                       "passing case (must pass), then verify with "
                       "route.py verify structural <path-to-check>"), None

    if surface == "memory":
        rel = (action.get("path") or "").strip()
        base = os.path.basename(rel)
        if not rel.startswith("memory/") or ".." in rel:
            return False, f"memory path must be memory/<file>.md, got {rel!r}", None
        if not _MEM_NAME_OK.match(base):
            return False, f"memory file must be _pin_*.md or _note_*.md, got {base!r}", None
        if not (action.get("content") or "").strip():
            return False, "memory proposal carries no content", None
        target = os.path.join(_workspace_dir(), rel)
        if os.path.isfile(target):
            with open(target, encoding="utf-8", errors="replace") as fh:
                if fh.read() == action["content"]:
                    return True, f"already present: {rel}", {
                        "kind": "memory", "rel": rel,
                        "content": action["content"], "dedupe": True}
            return False, (f"{rel} already exists with different content; "
                           "never overwrite an existing memory file"), None
        hdr = _memory_rule_header(action.get("content"))
        if hdr and not data.get("rule_split_ok"):
            return False, (f"memory proposal carries a rule header {hdr!r}: a rule in "
                           "memory is never loaded when needed. Split it -- rule to "
                           "structural/cron/hook/skill/root, the fact half stays here -- or set "
                           "\"rule_split_ok\": true with the reason in the argument"), None
        return True, f"write {rel}", {"kind": "memory", "rel": rel,
                                      "content": action["content"]}

    # Archive is its own verb, deliberately NOT skill_tool.py remove. MEASURED
    # 2026-10-22: `remove` calls shutil.rmtree, and its _backup() resolves to
    # <ws>/../../scripts/file-backup.sh which does not exist on this layout, so
    # the backup silently no-ops. A curator that said "reversible" while calling
    # that would be lying to the owner. Archive MOVES the directory instead, so
    # reversibility is a property of the operation, not of a backup that may or
    # may not have run.
    if surface == "skill" and action.get("archive"):
        name = str(action["archive"]).strip()
        if not name or "/" in name or name.startswith(".") or ".." in name:
            return False, f"illegal skill name {name!r}", None
        src = os.path.join(_workspace_dir(), "skills", name)
        if not os.path.isdir(src):
            return False, f"skill not found: skills/{name}", None
        return True, f"archive skills/{name} -> skills/.archive/{name}", {
            "kind": "archive", "name": name, "src": src}

    tool, confirm_flag = LEAF_TOOLS[surface]
    argv = action.get("argv")
    if not isinstance(argv, list) or not all(isinstance(a, str) for a in argv):
        return False, "action.argv must be a list of strings", None
    if any(a == "--confirmed" for a in argv):
        # The owner's approval IS the confirmation. A pre-confirmed proposal
        # would let the authoring model grant its own approval.
        return False, "proposal must not pre-set --confirmed", None
    for forbidden in SCHEMA["forbidden_write_targets"]:
        if forbidden in argv:
            return False, f"{forbidden} is a FORBIDDEN write target", None
    tool_path = os.path.join(_workspace_dir(), "tools", tool)
    if not os.path.isfile(tool_path):
        return False, f"leaf writer missing: {tool_path}", None
    cmd = [sys.executable, tool_path] + argv + ([confirm_flag] if confirm_flag else [])
    return True, " ".join([tool] + argv), {"kind": "leaf", "cmd": cmd}


# ── lessons-not-logs linter ───────────────────────────────────────────────
# A durable rule has to stand WITHOUT the story behind it. The failure mode this
# catches is an agent pasting its own incident narration into a skill: it reads
# like evidence, but a future session cannot act on "then I tried X and it
# failed on 2026-10-22". ADVISORY by design (same contract as `dup`): a linter
# that blocks writes gets worked around, and the judgement here is heuristic.
_LINT_NARRATION = re.compile(
    r"\b(then I tried|I then|next I|first I tried|turned out|it failed|"
    r"as it happened|after that I|at first|eventually I)\b", re.I)
_LINT_DATE = re.compile(r"\b20\d{2}-\d{2}-\d{2}\b")
_LINT_TICKET = re.compile(r"(?:\bPR\s*#?\d+|\bissue\s*#?\d+|(?<![\w/])#\d{2,})", re.I)
_LINT_CHATQUOTE = re.compile(r'^\s*(?:>|"|user:|assistant:)', re.I | re.M)
LINT_BODY_MAX = 24000   # skill_view loads the whole file and it stays in context


# Fences are matched with OPTIONAL leading whitespace: a code block nested in a
# numbered list is indented, and anchoring at column 0 silently stripped nothing
# (measured on this repo's own auto-improve skill: 4736 chars in, 4736 out, and
# a JSON example then produced 9 bogus quoted-chat findings).
_LINT_FENCE = re.compile(r"^[ \t]*```.*?^[ \t]*```", re.S | re.M)
# Inline code spans are stripped for the same reason as fences: a doc that
# TEACHES this rule has to be able to quote the bad pattern as an anti-example.
# Without this, the linter flags its own instruction manual — measured here, the
# only surviving findings on the auto-improve skill were its anti-example line.
_LINT_INLINE = re.compile(r"`[^`\n]+`")


def _lint_strip(text):
    """Remove what a linter must NOT judge: fenced code and indented examples.

    WHY: a JSON payload or a shell snippet legitimately starts lines with quotes
    and contains dates/ids. Flagging those makes the linter fire on every
    well-written doc, and a linter that cries wolf gets ignored — which costs
    more than having no linter. Measured on this repo's own auto-improve skill:
    9 of 11 findings came from a JSON example block.
    """
    return _LINT_INLINE.sub("", _LINT_FENCE.sub("", text))


def _lint_text(text, name="<stdin>"):
    """Advisory shape check for a durable rule. -> (clean, findings[])."""
    raw_len = len(text)
    text = _lint_strip(text)
    findings = []

    def hit(rule, pat, why):
        m = pat.findall(text)
        if m:
            sample = str(m[0])[:60]
            findings.append({"rule": rule, "count": len(m),
                             "sample": sample, "why": why})

    hit("incident-narration", _LINT_NARRATION,
        "story, not rule. State the rule + one clause of WHY; drop the retelling.")
    hit("dated-event", _LINT_DATE,
        "a date pins a rule to one incident. Keep it only as a measurement stamp.")
    hit("ticket-reference", _LINT_TICKET,
        "PR/issue numbers are not procedure; a future reader cannot resolve them.")
    hit("quoted-chat", _LINT_CHATQUOTE,
        "quoted conversation is a log. Generalise it into the rule it implies.")
    if raw_len > LINT_BODY_MAX:
        findings.append({"rule": "oversized-body", "count": raw_len,
                         "sample": f"{raw_len} chars",
                         "why": f"over {LINT_BODY_MAX}: loaded whole and held in "
                                "context for the rest of the session. Split into references/."})
    return (not findings), findings


def _op_lint(target, as_json=False):
    """Lint a drafted rule body. `-` reads stdin so a draft can be piped in
    before it is ever written to disk."""
    if target == "-":
        text, name = sys.stdin.read(), "<stdin>"
    else:
        try:
            with open(target, encoding="utf-8") as fh:
                text = fh.read()
        except Exception as exc:
            print(f"cannot read {target}: {exc}", file=sys.stderr)
            return 2
        name = os.path.basename(target)
    clean, findings = _lint_text(text, name)
    if as_json:
        print(json.dumps({"file": name, "clean": clean, "findings": findings}, indent=2))
    elif clean:
        print(f"LINT: CLEAN {name} (lessons-not-logs)")
    else:
        print(f"LINT: ADVISORY {name} — {len(findings)} finding(s)")
        for f in findings:
            print(f"  - {f['rule']} (x{f['count']}): {f['sample']!r}")
            print(f"      {f['why']}")
    return 0 if clean else 1


def _first_sentence(text, limit=220):
    """Opening claim of a proposal's argument, for the review listing.

    A proposal is only reviewable if the owner can see WHY it exists without
    opening a file, so the listing carries one line of the argument. Cut on a
    sentence end when one is close enough, else on a word boundary -- never
    mid-word, which is what made the old 60-char title slice unreadable.
    """
    flat = " ".join(str(text or "").split())
    if not flat:
        return ""
    if len(flat) <= limit:
        return flat
    window = flat[:limit]
    cut = max(window.rfind(". "), window.rfind("? "), window.rfind("! "))
    if cut < limit // 2:                     # no sentence end worth using
        cut = window.rfind(" ")
    else:
        cut += 1                             # keep the terminator itself
    return (window[:cut] if cut > 0 else window).rstrip(" ,;:-") + " ..."


# A proposal is still OPEN when the owner has not decided ("pending"), or when
# they decided yes but the leaf writer refused the write ("failed" -- approved
# by the owner, not landed on disk). Both are unfinished business.
# "approved" and "rejected" are CLOSED and must drop out of the listing: the
# weekly digest announces whatever this prints, so leaving settled items in it
# re-announces finished work every week, and a gate that cries wolf is a gate
# the owner stops reading -- the exact failure the digest exists to prevent.
# The files stay on disk either way; this filters the VIEW, never the record.
_OPEN_STATUSES = ("pending", "failed")


def _op_pending(as_json=False, show_all=False):
    items = _pending_items()
    # Titles are NOT truncated here. This listing is the only view most owners
    # ever see (it is what the weekly digest pipes to chat), so a title cut at
    # 60 chars silently hid the actual proposal -- the reader could not tell a
    # skill rewrite from a one-line rule. Full title + one line of argument.
    rows = [{"id": d.get("id"), "status": d.get("status", "pending"),
             "surface": d.get("surface"), "title": d.get("title", ""),
             "why": _first_sentence(d.get("argument", "")),
             "source": d.get("source_candidate", "")} for _, d in items]
    closed = 0
    if not show_all:
        kept = [r for r in rows if r["status"] in _OPEN_STATUSES]
        closed = len(rows) - len(kept)
        rows = kept
    if as_json:
        print(json.dumps({"ok": True, "count": len(rows), "items": rows}, indent=2))
    else:
        print(f"pending proposals: {len(rows)}  ({_pending_dir()})")
        for i, r in enumerate(rows, 1):
            print(f"\n{i}. [{r['surface']}] {r['title']}")
            if r["why"]:
                print(f"   why: {r['why']}")
            print(f"   id : {r['id']}  ({r['status']})")
        if rows:
            # Absolute path: this output is read in a CHAT client, far from a
            # shell whose cwd happens to be the workspace. A bare "route.py"
            # is not a runnable command there.
            tool = os.path.join(_workspace_dir(), "tools", "route.py")
            print(f"\nreview: {tool} diff <id>")
            print(f"apply : {tool} approve <id>")
            print(f"drop  : {tool} reject <id>")
            # The reader of this listing is usually in a chat, not a shell --
            # the digest gate announces it to a channel. Asking the agent by
            # number is the path they can actually take from there, and it
            # runs the SAME gated commands above. Stated in words rather than
            # rendered as buttons on purpose: interactive controls are a
            # per-channel capability (measured: they silently render as
            # NOTHING on a channel that has them disabled, leaving an owner
            # staring at an instruction to press a control that is not there),
            # while a sentence degrades to a sentence everywhere.
            print("\nRoutine surfaces auto-apply by default; what is listed here is gated "
                  "(structural/cron/hook), invalid, or auto-apply is off. "
                  "Ask by number (\"approve 2\") to apply one anyway.")
        if closed:
            # Named, not hidden: an owner who remembers filing six proposals
            # must be able to see that the missing ones were settled rather
            # than lost.
            print(f"\n({closed} already settled -- see them with: "
                  f"{os.path.join(_workspace_dir(), 'tools', 'route.py')} pending --all)")
    return 0 if rows else 1


def _op_diff(pid):
    """Show EXACTLY what would run, plus the gate verdict, before any approval.

    The verdict is printed even when it is a refusal: an owner must be able to
    see that a proposal is unapprovable without having to try approving it.
    """
    _, data = _pending_find(pid)
    if not data:
        print(f"no pending proposal {pid!r}", file=sys.stderr)
        return 1
    ok, detail, plan = _validate_action(data)
    print(f"PROPOSAL {data.get('id')}")
    print(f"surface  : {data.get('surface')}")
    print(f"title    : {data.get('title','')}")
    print(f"evidence : {data.get('evidence_ref','(none)')}")
    print("\n--- ARGUMENT (why the agent proposes this) ---")
    print(data.get("argument", "(none given)"))
    body = (data.get("action") or {}).get("content")
    if body:
        print("\n--- CONTENT ---")
        print(body)
    print("\n--- WOULD RUN ---")
    print(detail if ok else f"REFUSED: {detail}")
    if ok and plan and plan["kind"] == "leaf":
        print("  " + " ".join(plan["cmd"][1:]))
    return 0 if ok else 1


def _apply_proposal(path, data, actor="owner"):
    """Apply one validated proposal through its leaf writer. -> (rc, out)."""
    import subprocess
    if data.get("status") == "approved":
        return 1, f"{data['id']} already approved"
    ok, detail, plan = _validate_action(data)
    if not ok:
        # Record the refusal so auto-apply does not retry it every run;
        # status stays visible in `pending` for owner review/fix.
        data["status"] = "failed"
        data["applied_by"] = actor
        data["apply_output"] = detail[-2000:]
        with open(path, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False, indent=2)
        _route_log("auto_apply" if actor == "auto" else "approve",
                   surface=data.get("surface"), needle=data.get("id"),
                   ok=False, extra={"actor": actor, "error": detail[:200]})
        return 1, json.dumps({"ok": False, "error": detail}, indent=2)

    if plan["kind"] == "archive":
        import shutil
        dest_dir = os.path.join(_workspace_dir(), "skills", ".archive")
        os.makedirs(dest_dir, exist_ok=True)
        dest = os.path.join(dest_dir, plan["name"])
        if os.path.exists(dest):  # never clobber an earlier archive of the same name
            dest = f"{dest}.{int(__import__('time').time())}"
        shutil.move(plan["src"], dest)
        out = (f"archived skills/{plan['name']} -> {os.path.relpath(dest, _workspace_dir())}"
               f"\nrestore with: mv {dest} {plan['src']}")
        rc = 0
    elif plan["kind"] == "memory":
        target = os.path.join(_workspace_dir(), plan["rel"])
        if plan.get("dedupe"):
            out, rc = f"already present (dedupe, no write): {plan['rel']}", 0
        else:
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with open(target, "w", encoding="utf-8") as fh:
                fh.write(plan["content"])
            out, rc = f"wrote {plan['rel']}", 0
    else:
        proc = subprocess.run(plan["cmd"], capture_output=True, text=True, timeout=120)
        out, rc = (proc.stdout or "") + (proc.stderr or ""), proc.returncode

    data["status"] = "approved" if rc == 0 else "failed"
    data["applied_at"] = int(__import__("time").time())
    data["applied_by"] = actor
    data["apply_output"] = out[-2000:]
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(data, fh, ensure_ascii=False, indent=2)
    _route_log("auto_apply" if actor == "auto" else "approve",
               surface=data.get("surface"), needle=data.get("id"),
               ok=(rc == 0), extra={"actor": actor})
    return rc, out.strip() or detail


def _op_approve(pid):
    """Apply a proposal THROUGH the existing leaf writer (never a new path)."""
    path, data = _pending_find(pid)
    if not path:
        print(f"no pending proposal {pid!r}", file=sys.stderr)
        return 1
    rc, out = _apply_proposal(path, data, actor="owner")
    print(out, file=sys.stderr if rc else sys.stdout)
    if rc == 0:
        print(f"\nAPPROVED {data['id']} -> {data.get('surface')}. "
              "Now VERIFY it landed: route.py verify <surface> <needle> [--file F]")
    return rc


def _op_auto_apply(max_n=None, as_json=False):
    """Auto-apply routine pending proposals; gated surfaces stay pending.

    Default-on (DINOMEM_AUTO_APPLY=1). Caps applies per run
    (DINOMEM_AUTO_APPLY_MAX, default 5); invalid or gated proposals are left
    pending with their reason, never guessed at."""
    if not _auto_apply_enabled():
        msg = {"ok": True, "enabled": False, "applied": [], "gated": [],
               "reason": "DINOMEM_AUTO_APPLY=0"}
        print(json.dumps(msg, indent=2) if as_json
              else "auto-apply disabled (DINOMEM_AUTO_APPLY=0); proposals stay pending")
        return 0
    cap = max_n if max_n else _auto_apply_max()
    applied, gated, failed = [], [], []
    for path, data in _pending_items():
        if data.get("status", "pending") != "pending":
            continue  # failed stays for owner review; auto never retries blind
        surface = (data.get("surface") or "").strip().lower()
        if surface not in AUTO_APPLY_SURFACES:
            gated.append({"id": data["id"], "surface": surface,
                          "reason": "consequential/runtime surface; owner approval"})
            continue
        if len(applied) >= cap:
            gated.append({"id": data["id"], "surface": surface,
                          "reason": f"per-run cap {cap} reached"})
            continue
        rc, out = _apply_proposal(path, data, actor="auto")
        row = {"id": data["id"], "surface": surface, "output": out[-500:]}
        (applied if rc == 0 else failed).append(row)
    result = {"ok": not failed, "enabled": True, "applied": applied,
              "gated": gated, "failed": failed}
    if as_json:
        print(json.dumps(result, indent=2))
    else:
        print(f"auto-applied: {len(applied)}")
        for r in applied:
            print(f"  applied [{r['surface']}] {r['id']}")
        for r in gated:
            print(f"  gated   [{r['surface']}] {r['id']} ({r['reason']})")
        for r in failed:
            print(f"  failed  [{r['surface']}] {r['id']}: {r['output']}")
    return 0 if not failed else 1


def _op_reject(pid, why=""):
    path, data = _pending_find(pid)
    if not path:
        print(f"no pending proposal {pid!r}", file=sys.stderr)
        return 1
    data["status"] = "rejected"
    data["rejected_reason"] = why
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(data, fh, ensure_ascii=False, indent=2)
    _route_log("reject", surface=data.get("surface"), needle=data.get("id"), ok=True)
    print(f"rejected {data['id']}" + (f": {why}" if why else ""))
    return 0


def main():
    p = argparse.ArgumentParser(description="Surface arbiter for dinomem self-modification intents")
    sub = p.add_subparsers(dest="cmd")
    sub.add_parser("classify")
    sub.add_parser("surfaces")
    v = sub.add_parser("verify", help="confirm a routed write actually landed on its surface (exit 0=present, 1=missing)")
    v.add_argument("surface", help="structural|cron|hook|memory|skill|root")
    v.add_argument("needle", help="check path (structural), job name/id, hook/skill dir name, or content substring")
    v.add_argument("--file", dest="file", default=None, help="root target file (AGENTS.md/SOUL.md/IDENTITY.md)")
    ln = sub.add_parser("lint", help="advisory lessons-not-logs check on a drafted rule (exit 0=clean, 1=advisory)")
    ln.add_argument("file", help="path to the draft, or - for stdin")
    ln.add_argument("--json", dest="as_json", action="store_true")
    pend = sub.add_parser("pending", help="list proposals still pending (gated surfaces, or auto-apply off)")
    pend.add_argument("--json", dest="as_json", action="store_true")
    pend.add_argument("--all", dest="show_all", action="store_true",
                      help="include already-approved/rejected proposals (audit view)")
    df = sub.add_parser("diff", help="show a proposal's argument + EXACTLY what would run")
    df.add_argument("id", help="proposal id (prefix ok)")
    aa = sub.add_parser("auto-apply", help="auto-apply routine pending proposals (memory/skill/root; default-on, DINOMEM_AUTO_APPLY=0 disables)")
    aa.add_argument("--max", type=int, default=None, help="cap applies this run (default DINOMEM_AUTO_APPLY_MAX or 5)")
    aa.add_argument("--json", dest="as_json", action="store_true")
    ap_ = sub.add_parser("approve", help="apply a proposal THROUGH its existing leaf writer")
    ap_.add_argument("id", help="proposal id (prefix ok)")
    rj = sub.add_parser("reject", help="drop a proposal")
    rj.add_argument("id", help="proposal id (prefix ok)")
    rj.add_argument("--why", default="", help="reason recorded on the proposal")
    d = sub.add_parser("dup", help="advisory copy-paste scan of a just-built script (build-quality DRY floor; exit 0=clean, 1=dup)")
    d.add_argument("file", help="path to the script/file you just built")
    d.add_argument("--min-run", dest="min_run", type=int, default=5, help="min consecutive repeated lines to flag (default 5)")
    args = p.parse_args()
    if args.cmd == "lint":
        raise SystemExit(_op_lint(args.file, args.as_json))
    elif args.cmd == "pending":
        raise SystemExit(_op_pending(args.as_json, args.show_all))
    elif args.cmd == "diff":
        raise SystemExit(_op_diff(args.id))
    elif args.cmd == "auto-apply":
        raise SystemExit(_op_auto_apply(args.max, args.as_json))
    elif args.cmd == "approve":
        raise SystemExit(_op_approve(args.id))
    elif args.cmd == "reject":
        raise SystemExit(_op_reject(args.id, args.why))
    elif args.cmd == "surfaces":
        print(json.dumps(SURFACES, indent=2))
    elif args.cmd == "verify":
        ok, detail = _verify(args.surface, args.needle, args.file)
        _route_log("verify", surface=args.surface, needle=args.needle, ok=ok)
        print(json.dumps({"surface": args.surface, "needle": args.needle, "ok": ok, "detail": detail}, indent=2))
        raise SystemExit(0 if ok else 1)
    elif args.cmd == "dup":
        clean, detail = _dup_scan(args.file, args.min_run)
        print(json.dumps({"file": args.file, "clean": clean, "detail": detail}, indent=2))
        raise SystemExit(0 if clean else 1)
    else:
        # classify = the door was OPENED. The surface is NOT decided yet at this
        # point, so this row is deliberately surface-less; the matching `verify`
        # row carries the outcome. classify-without-verify = abandoned route.
        _route_log("classify")
        print(json.dumps(SCHEMA, indent=2))

if __name__ == "__main__":
    main()
