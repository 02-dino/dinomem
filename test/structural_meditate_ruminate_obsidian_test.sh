#!/usr/bin/env bash
# structural_meditate_ruminate_obsidian_test.sh -- structural-enforcement
# route, meditate early exit, ruminate bootstrap gate, Obsidian export.
# Fully sandboxed in mktemp; no LLM, no network.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; failn=0
t() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; failn=$((failn+1)); fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
WS="$T/workspace"; mkdir -p "$WS/memory/peers" "$WS/tools"
printf '#!/bin/sh\nexit 1\n' > "$WS/tools/check.sh"

# --- structural route ---
t "classify carries structural precheck" \
  'DINOMEM_WORKSPACE="$WS" python3 "$R/tools/route.py" classify > "$T/schema.json" && grep -q structural_precheck "$T/schema.json" && grep -q second_write_trigger "$T/schema.json" && grep -q "different task" "$T/schema.json"'
t "verify structural present" \
  'DINOMEM_WORKSPACE="$WS" python3 "$R/tools/route.py" verify structural tools/check.sh >/dev/null'
t "verify structural missing fails" \
  '! DINOMEM_WORKSPACE="$WS" python3 "$R/tools/route.py" verify structural tools/nope.sh >/dev/null 2>&1'
t "structural proposal never auto-applies" \
  'python3 -c "
import importlib.util, sys
spec = importlib.util.spec_from_file_location(\"route\", \"$R/tools/route.py\")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
ok, detail, plan = m._validate_action({\"surface\": \"structural\", \"action\": {\"argv\": [\"rm\", \"-rf\", \"/\"]}})
assert not ok and plan is None and \"not auto-applied\" in detail, detail
"'

# --- meditate early exit: 2 due files, deep review skipped, nothing marked ---
OLD="$(python3 -c 'from datetime import datetime,timedelta,timezone; print((datetime.now(timezone.utc)-timedelta(days=40)).strftime("%Y-%m-%d"))')"
printf -- '- [fact] alpha\n' > "$WS/memory/${OLD}_fact_alpha.md"
printf -- '- [fact] beta\n' > "$WS/memory/${OLD}_fact_beta.md"
t "meditate early-exits below 3 actionable" \
  'MEMORY_REVIEW_WORKSPACE="$WS" python3 "$R/procedures/memory_review.py" > "$T/review.out" 2>&1 && grep -q "early exit" "$T/review.out" && grep -q "2 actionable" "$T/review.out"'
t "early exit marks nothing reviewed" \
  '[ ! -f "$WS/memory/.review_tracker.json" ] && grep -q alpha "$WS/memory/${OLD}_fact_alpha.md"'
t "meditate quality bar in prompt" \
  'grep -q "FREQUENCY or IMPACT" "$R/procedures/memory_review.py" && grep -q "SIGNAL" "$R/procedures/memory_review.py" && grep -q "CURRENCY" "$R/procedures/memory_review.py"'

# --- ruminate bootstrap: dry-run, approval gate, one-shot apply ---
HIST="$T/history"; mkdir -p "$HIST"
cat > "$HIST/a.md" <<'EOF'
I prefer concise answers with the strongest number first.
Never push to production without asking me first.
The weather was nice today and lunch was fine.
EOF
cat > "$HIST/b.md" <<'EOF'
I prefer concise answers with the strongest number first please.
Never push to production without asking me first ever.
EOF
t "ruminate dry-run prints approval table with quotes" \
  'python3 "$R/procedures/ruminate_bootstrap.py" --workspace "$WS" --source "$HIST" --plan-out "$T/plan.json" > "$T/ruminate.out" && grep -q "Approval\|Approve" "$T/ruminate.out" && grep -q "concise answers" "$T/ruminate.out" && grep -q "Dry-run" "$T/ruminate.out"'
t "ruminate dry-run ingests nothing" \
  '[ -z "$(ls "$WS/memory/_pin_ruminate-"* 2>/dev/null)" ]'
t "ruminate plan rows start unapproved with evidence" \
  'python3 -c "
import json
plan = json.load(open(\"$T/plan.json\"))
assert plan[\"candidates\"], plan
assert all(not c[\"approved\"] for c in plan[\"candidates\"])
assert all(c[\"evidence\"] and c[\"evidence\"][0][\"quote\"] for c in plan[\"candidates\"])
assert any(c[\"destination\"] == \"govern\" for c in plan[\"candidates\"])
assert any(c[\"destination\"] == \"memory\" for c in plan[\"candidates\"])
"'
t "apply with nothing approved refuses" \
  '! python3 "$R/procedures/ruminate_bootstrap.py" --workspace "$WS" --apply --plan "$T/plan.json" >/dev/null 2>&1'
python3 -c "
import json
plan = json.load(open('$T/plan.json'))
for c in plan['candidates']:
    c['approved'] = True
json.dump(plan, open('$T/plan.json', 'w'), indent=2)
"
t "apply writes approved memory pin, govern row routed not written" \
  'python3 "$R/procedures/ruminate_bootstrap.py" --workspace "$WS" --apply --plan "$T/plan.json" > "$T/apply.out" && ls "$WS/memory/_pin_ruminate-"*.md >/dev/null && grep -q "govern (not written" "$T/apply.out" && grep -rq "concise answers" "$WS/memory/_pin_ruminate-"*.md'
t "second apply refused (one-shot)" \
  '! python3 "$R/procedures/ruminate_bootstrap.py" --workspace "$WS" --apply --plan "$T/plan.json" >/dev/null 2>&1'

# --- Obsidian export ---
printf '# Coffee preference\n\n- prefers espresso\n' > "$WS/memory/_pin_coffee.md"
printf '# Ship it\n\nstatus: pending\n' > "$WS/memory/_note_ship.md"
printf '# Peer rep\n\n- likes tea\n' > "$WS/memory/peers/test_1.md"
printf '{"x":1}\n' > "$WS/memory/.review_tracker.json"
t "obsidian export writes vault + wikilink index" \
  'python3 "$R/procedures/obsidian_export.py" --workspace "$WS" --out "$T/vault" >/dev/null && [ -f "$T/vault/index.md" ] && [ -f "$T/vault/memory/_pin_coffee.md" ] && [ -f "$T/vault/memory/peers/test_1.md" ] && [ -f "$T/vault/.obsidian/app.json" ] && grep -q "\[\[memory/_pin_coffee|Coffee preference\]\]" "$T/vault/index.md"'
t "obsidian export skips dotfiles" '[ ! -e "$T/vault/memory/.review_tracker.json" ]'
t "obsidian export refuses non-empty out" \
  '! python3 "$R/procedures/obsidian_export.py" --workspace "$WS" --out "$T/vault" >/dev/null 2>&1'
t "obsidian markdown index option" \
  'python3 "$R/procedures/obsidian_export.py" --workspace "$WS" --out "$T/vault2" --index-format markdown >/dev/null && grep -q "\[Coffee preference\](memory/_pin_coffee.md)" "$T/vault2/index.md"'
t "obsidian symlink mode" \
  'python3 "$R/procedures/obsidian_export.py" --workspace "$WS" --out "$T/vault3" --link-mode symlink >/dev/null && [ -L "$T/vault3/memory/_pin_coffee.md" ]'

echo "passed=$pass failed=$failn"
[ "$failn" -eq 0 ]
