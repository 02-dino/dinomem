#!/usr/bin/env bash
# tools_md_retired_test.sh — dinomem must never route to / write TOOLS.md again.
# WHY (2026-12-20): OpenClaw retired TOOLS.md ("skills define how tools work";
# doctor --fix archives it). Tool spec = skill body, WHEN = one AGENTS.md line.
# This pins all four layers so the old habit cannot creep back in one of them:
# installer wiring, router schema, config_tool write path, legacy-block removal.
set -uo pipefail
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
rc=0
pass(){ echo "PASS $*"; }; fl(){ echo "FAIL $*"; rc=1; }

# 1. installer: no wire_managed_block into TOOLS.md, retire call present
if grep -nE 'wire_managed_block "\$TOOLS"' "$R/scripts/install.sh" >/dev/null; then fl "install.sh still wires TOOLS.md"; else pass "install.sh does not wire TOOLS.md"; fi
grep -q 'retire_tools_md_block "\$WS"' "$R/scripts/install.sh" && pass "install.sh retires legacy block" || fl "install.sh missing retire call"

# 2. router: no discriminator writes TOOLS.md; tool spec -> skill
python3 - "$R" <<'PY' && pass "route.py: tool spec -> skill, TOOLS.md retired" || { echo "FAIL route.py schema"; exit 1; }
import json, subprocess, sys
d = json.loads(subprocess.check_output([sys.executable, sys.argv[1] + "/tools/route.py", "classify"]))
assert all("TOOLS.md" not in (x.get("file") or []) for x in d["discriminators"]), "a discriminator still targets TOOLS.md"
assert next(x for x in d["discriminators"] if x["id"] == 7)["surface"] == "skill"
assert "TOOLS.md" not in d["root_intra_order"] and "TOOLS.md" in d["retired_root_files"]
PY
[ $? -eq 0 ] || rc=1

# 3. config_tool refuses TOOLS.md, still accepts AGENTS.md
T="$(mktemp -d)"
out="$(DINOMEM_WORKSPACE="$T" python3 "$R/tools/config_tool.py" append TOOLS.md "x: y" 2>&1)"
case "$out" in *'"ok": false'*retired*) pass "config_tool refuses TOOLS.md" ;; *) fl "config_tool accepted TOOLS.md: $out" ;; esac
[ -e "$T/TOOLS.md" ] && fl "config_tool created TOOLS.md" || pass "no TOOLS.md created"

# 4. retire helper: strips our block, keeps operator lines, deletes an emptied file
ok(){ :; }; warn(){ :; }; plan(){ :; }
. "$R/lib/block_guard.sh"; . "$R/lib/retire_tools_md.sh"
B="# dinomem: workspace_backup"; E="# END dinomem: workspace_backup"
printf 'mine\n%s\n  spec\n%s\n' "$B" "$E" > "$T/TOOLS.md"
retire_tools_md_block "$T" "$B" "$E" dinomem
[ "$(cat "$T/TOOLS.md")" = "mine" ] && pass "retire keeps operator content" || fl "retire result: $(cat "$T/TOOLS.md")"
printf '%s\n  spec\n%s\n' "$B" "$E" > "$T/TOOLS.md"
retire_tools_md_block "$T" "$B" "$E" dinomem
[ -e "$T/TOOLS.md" ] && fl "emptied TOOLS.md not removed" || pass "emptied TOOLS.md removed"

# 5. specs actually moved (the skill is the new home, not nowhere)
grep -q -- '--restore-crons' "$R/skills/backup-restore/SKILL.md" && pass "workspace_backup spec in backup-restore" || fl "workspace_backup spec missing"
grep -q 'config_tool.py` spec' "$R/skills/self-config/SKILL.md" && pass "config_tool spec in self-config" || fl "config_tool spec missing"
exit $rc
