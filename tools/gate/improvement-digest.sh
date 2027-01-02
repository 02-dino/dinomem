#!/bin/sh
# gate/improvement-digest.sh [workspace]
# T1 weekly backstop for the auto self-improvement lane.
#
# CONTRACT: prints ONLY when something is actually waiting. Empty stdout = no
# work = zero model spend, same as every other gate/ template.
#
# WHY A WEEKLY DIGEST EXISTS AT ALL: the daily lane announces a proposal once,
# when it is created. If that one message is missed, the proposal waits forever
# and the queue silently grows -- which is how a review gate stops being read.
# This is the catch-up: it re-surfaces whatever is still unanswered.
#
# It also runs the skill curator first, then auto-applies routine proposals
# (memory/skill/root, reversible; DINOMEM_AUTO_APPLY=0 disables). Only gated
# proposals (structural/cron/hook) or an auto-apply summary reach the owner.
set -eu

ws="${1:-${DINOMEM_WORKSPACE:-}}"
[ -n "$ws" ] || { echo "usage: improvement-digest.sh <workspace>" >&2; exit 2; }
[ -d "$ws" ] || { echo "workspace not found: $ws" >&2; exit 2; }

py="${DINOMEM_PY:-python3}"
export DINOMEM_WORKSPACE="$ws"

# 1. Skill curator. Zero LLM. Fail-closed internally (no usage data or an
#    unreadable cron list -> proposes nothing), so it is safe to run blind.
"$py" "$ws/procedures/skill_curator.py" propose >/dev/null 2>&1 || true

# 2. Auto-apply routine proposals (default-on). Capture the summary; a run
#    that applied something is a state change worth one line, silence else.
applied=$("$py" "$ws/tools/route.py" auto-apply 2>/dev/null) || true
applied_n=$(printf '%s\n' "$applied" | sed -n 's/^auto-applied: //p' | head -n 1)

# 3. Anything gated still awaiting a decision? rc!=0 means the queue is empty.
pending=$("$py" "$ws/tools/route.py" pending 2>/dev/null) || pending=""
if [ -z "$pending" ]; then
  if [ -n "$applied_n" ] && [ "$applied_n" != "0" ]; then
    printf '[auto-improve] Auto-applied %s routine proposal(s); nothing needs your decision.\n\n%s\n' "$applied_n" "$applied"
  fi
  exit 0
fi

# Deliberately language-NEUTRAL scaffolding. Owner-facing PROSE is written by
# the model (the skill tells it to match the owner's own language, read from the
# session); this file is shared by every install, so hardcoding one human
# language here would be the same mistake as hardcoding one chat channel.
# `route.py pending` already prints its own command hints, so this adds only
# what it cannot know: that nothing has happened yet and a no is a valid answer.
cat <<EOF
[auto-improve] Gated proposals are waiting for your decision.

$pending

Routine proposals auto-apply; these are structural/cron/hook (or auto-apply
is off), so nothing here changes until you approve.
EOF
