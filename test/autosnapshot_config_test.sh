#!/usr/bin/env bash
# autosnapshot_config_test.sh — pins git-autosnapshot's DEFAULT-ON config history.  [v1]
#
# WHY: the secret-masked openclaw.json snapshot shipped in 2026-09 but nothing
# ever turned it on, and the README advertised flags that did not exist. This
# pins the 2026-11-29 contract on a FAKE multi-profile box (never the live one):
#   1. resolve-config.sh picks the governing config per workspace (sibling
#      profile, 2-agent profile, implicit id, single-gateway, ambiguous, none)
#   2. config-redact.sh: no secret VALUE survives; tuning knobs do
#   3. install.sh --dry-run: default on, --config-path, --no-config-snapshot,
#      scoped store off, --all-workspaces resolves per workspace
#   4. auto-commit.sh end-to-end: the committed snapshot holds no secret
set -uo pipefail 2>/dev/null || true
HERE="$(cd "$(dirname "$0")" && pwd)"
FD="$HERE/../features/git-autosnapshot"
RES="$FD/resolve-config.sh"; RED="$FD/config-redact.sh"; INS="$FD/install.sh"; AC="$FD/auto-commit.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0 fail=0
_eq() { # $1=label $2=got $3=want
  if [ "$2" = "$3" ]; then echo "  ok   $1"; pass=$((pass+1))
  else echo "  FAIL $1 -> got [$2] want [$3]"; fail=$((fail+1)); fi
}
_has() { # $1=label $2=haystack $3=fixed needle $4=1 must contain / 0 must NOT
  local hit=0; printf '%s' "$2" | grep -qF -- "$3" && hit=1
  if [ "$hit" -eq "$4" ]; then echo "  ok   $1"; pass=$((pass+1))
  else echo "  FAIL $1 (needle [$3] expected=$4)"; fail=$((fail+1)); fi
}
SECRETS=(sk-live-AAA111 123456:BOTTOKENxyz gw-tok-ZZZ hunter2pass)
_cfg() { # $1=file $2=agents json -> config with secrets in all the usual places
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<EOF
{"models":{"providers":{"x":{"apiKey":"${SECRETS[0]}","maxTokens":4096}}},
 "channels":{"telegram":{"botToken":"${SECRETS[1]}"}},
 "gateway":{"auth":{"token":"${SECRETS[2]}"}},
 "env":{"DB_PASSWORD":"${SECRETS[3]}"},
 "agents":$2}
EOF
}

echo "== resolve-config.sh (multi-profile box) =="
B="$TMP/box"; R="$B/.openclaw"
mkdir -p "$R"/workspace-{ana,sum,web,ads,orphan,dup}
_cfg "$R/openclaw.json"            '{"list":[{"id":"web"}]}'
_cfg "$B/.openclaw-ana/openclaw.json" "{\"list\":[{\"id\":\"ana\",\"workspace\":\"$R/workspace-ana\"},{\"id\":\"sum\",\"workspace\":\"$R/workspace-sum/\"}]}"
_cfg "$B/.openclaw-ads/openclaw.json" "{\"defaults\":{\"workspace\":\"$R/workspace-ads\"}}"
_cfg "$B/.openclaw-d1/openclaw.json"  "{\"list\":[{\"id\":\"d1\",\"workspace\":\"$R/workspace-dup\"}]}"
_cfg "$B/.openclaw-d2/openclaw.json"  "{\"list\":[{\"id\":\"d2\",\"workspace\":\"$R/workspace-dup\"}]}"
_eq "explicit workspace -> sibling profile" "$(bash "$RES" "$R/workspace-ana")" "$B/.openclaw-ana/openclaw.json"
_eq "2nd agent of same profile (trailing /)" "$(bash "$RES" "$R/workspace-sum")" "$B/.openclaw-ana/openclaw.json"
_eq "implicit id, no workspace -> root config" "$(bash "$RES" "$R/workspace-web")" "$R/openclaw.json"
_eq "agents.defaults.workspace match"        "$(bash "$RES" "$R/workspace-ads")" "$B/.openclaw-ads/openclaw.json"
_eq "unclaimed on multi-profile -> nothing"   "$(bash "$RES" "$R/workspace-orphan" 2>/dev/null)" ""
_eq "two configs claim it -> ambiguous, nothing" "$(bash "$RES" "$R/workspace-dup" 2>/dev/null)" ""
S="$TMP/single/.openclaw"; mkdir -p "$S/workspace"
_cfg "$S/openclaw.json" '{"defaults":{}}'
_eq "single-gateway fallback"                "$(bash "$RES" "$S/workspace")" "$S/openclaw.json"

echo "== config-redact.sh =="
bash "$RED" "$B/.openclaw-ana/openclaw.json" "$TMP/red.json"; out="$(cat "$TMP/red.json")"
for s in "${SECRETS[@]}"; do _has "secret $s masked" "$out" "$s" 0; done
_has "maxTokens kept (not a secret)" "$out" '4096' 1
_has "structure kept (botToken key present)" "$out" '"botToken"' 1
echo '{bad' > "$TMP/bad.json"; echo keep > "$TMP/good.json"
bash "$RED" "$TMP/bad.json" "$TMP/good.json" 2>/dev/null
_eq "invalid src never overwrites dst" "$(cat "$TMP/good.json")" "keep"

echo "== install.sh --dry-run =="
dr() { timeout 120 bash "$INS" --dry-run "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
o="$(dr --repo "$R/workspace-ana")"
_has "default ON, resolved profile config" "$o" "AUTOSNAP_CONFIG_SNAPSHOT=$B/.openclaw-ana/openclaw.json:configs/openclaw.json" 1
o="$(dr --repo "$R/workspace-ana" --no-config-snapshot)"
_has "--no-config-snapshot -> unset" "$o" "AUTOSNAP_CONFIG_SNAPSHOT=<unset>" 1
o="$(dr --repo "$R/workspace-orphan" --config-path "$R/openclaw.json")"
_has "--config-path override" "$o" "AUTOSNAP_CONFIG_SNAPSHOT=$R/openclaw.json:configs/openclaw.json" 1
o="$(dr --repo "$R/workspace-orphan")"
_has "unresolved -> skipped with note" "$o" "no openclaw.json claims" 1
o="$(dr --repo "$R/workspace-ana" --config-snapshot "/x/c.json:cfg/c.json")"
_has "explicit pair replaces default" "$o" "AUTOSNAP_CONFIG_SNAPSHOT=/x/c.json:cfg/c.json" 1
o="$(dr --repo "$R" --include-only 'agents/**')"
_has "scoped root store -> no default config" "$o" "AUTOSNAP_CONFIG_SNAPSHOT=<unset>" 1
o="$(dr --repo "$R" --all-workspaces)"
_has "fan-out: ana -> its profile"   "$o" "workspace-ana  [config: $B/.openclaw-ana/openclaw.json]" 1
_has "fan-out: sum -> same profile"  "$o" "workspace-sum  [config: $B/.openclaw-ana/openclaw.json]" 1
_has "fan-out: web -> root config"   "$o" "workspace-web  [config: $R/openclaw.json]" 1
o="$(dr --repo "$R" --all-workspaces --no-config-snapshot)"
_has "fan-out opt-out" "$o" "[config: off (--no-config-snapshot)]" 1

echo "== auto-commit.sh end-to-end =="
W="$R/workspace-ana"; GD="$W/.dinomem-snap.git"
git --git-dir="$GD" --work-tree="$W" init -q
echo x > "$W/a.md"
AUTOSNAP_REPO="$W" AUTOSNAP_GLOBAL_GC_LOCK="$TMP/gc.lock" AUTOSNAP_REASON_HINT="$TMP/none" \
  AUTOSNAP_CONFIG_SNAPSHOT="$B/.openclaw-ana/openclaw.json:configs/openclaw.json" bash "$AC" >/dev/null 2>&1
blob="$(git --git-dir="$GD" show HEAD:configs/openclaw.json 2>/dev/null)"
_has "snapshot committed" "$blob" '"botToken"' 1
for s in "${SECRETS[@]}"; do _has "no $s in git history" "$(git --git-dir="$GD" log -p --all 2>/dev/null)" "$s" 0; done

echo "auto-snapshot config: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
