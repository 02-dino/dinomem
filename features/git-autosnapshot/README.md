# git-autosnapshot

Automatic, local git **changelog** of your agent workspace (any harness; examples use OpenClaw paths) — `git log` reads as a why-history of what changed and when, that runs itself.

Every N minutes it commits changes to your agent's own workspace files (edits **and** brand-new files) **plus a secret-masked copy of the `openclaw.json` that governs it** so config drift is on the record too. Local-only by default: no remote, nothing leaves the box.

**This is a changelog, not a backup/recovery system.** dinomem already ships that: [`procedures/workspace_backup.py`](../../procedures/workspace_backup.py) (periodic full-workspace tar.gz snapshots, keep-N, restore CLI) is the supported way to recover a lost/broken file. git-autosnapshot exists to answer *"what changed, and why"* — not *"disaster struck, get my files back"*. See [`skills/backup-restore/SKILL.md`](../../skills/backup-restore/SKILL.md) for the full recovery order. Byte-exact recovery of an individual tracked file (`git show <sha>:<path>`) is a natural *side effect* of real git history and still works — it's just not the primary purpose.

## What you get

- **Changelog commit on a timer** (systemd timer, or cron fallback). Default every 15 min.
- **Curated scope, not the whole box** — one isolated `.dinomem-snap.git` git-dir *per workspace*, addressed via `--git-dir`/`--work-tree` so your own repo (if any) is never touched. The existing ignore rules already exclude vector DBs, sessions, logs, caches, sqlite, models — so the store tracks source-ish text (memory, config, skills, hooks, procedures) and stays small by construction.
- **Simple size guard** (default 10 MB) — an oversized new/grown file is just skipped that tick (stays on disk, untracked). No LFS, no allowlist matrix: the point of a curated text scope is that a legitimately huge file shouldn't be in this store's path at all.
- **Full permanent history** — no retention/collapse. Because scope stays small by construction (curated text/config only), keeping every tick forever is cheap; `git log` is a complete record, not a rolling window.
- **Scale config** — enables `core.fsmonitor`, `core.untrackedcache`, `feature.manyFiles` so staging stays fast.
- **Two-tier commit subjects** — the actual point of this feature. `git log --oneline` reads as a why-changelog instead of noise:
  - **Semantic** (Tier 1) — when a **meaningful** memory write happens (a pattern graduates/demotes, a fact is superseded, a done-note resolves, a cross-head dedup-merge), the caller hands the already-computed reason to the changelog writer, producing subjects like `promote: graduate "…" (3 reinforce, conf 0.82)`, `supersede: dino.location old → new`, `resolve: note <slug> done_when met @<sha>`, `dedup-merge: <peer> ← world-fact`.
  - **Structural** (Tier 2) — a blind timer tick genuinely has no *why*, so it keeps the machine-scannable fallback `auto-snapshot <ts> · +A ~M -D · <topdir> (N file(s))`.
  - **Zero new cost:** the reason is an f-string over values the caller already held — no LLM, no model call per tick. The mechanism is a fail-open reason-hint file (`.dinomem-commit-reason`) that the writer reads-then-clears; if it's absent/stale, the structural subject is used. Callers stay entirely git-free (one writer, `procedures/commit_reason.py` on the caller side).

## Install

```bash
bash features/git-autosnapshot/install.sh --repo ~/.openclaw
```

Options:

| Flag | Default | Meaning |
|---|---|---|
| `--repo DIR` | `$OPENCLAW_HOME` or `~/.openclaw` | workspace to changelog |
| `--interval-min N` | `15` | tick interval |
| `--max-mb N` | `10` | per-file ceiling for auto-added NEW/grown files — no LFS, oversized files are just skipped that tick |
| `--config-path PATH` | auto-resolved (see below) | the openclaw.json to snapshot (secret-masked) into `configs/openclaw.json`. Override only when auto-resolution picks nothing or the wrong file |
| `--no-config-snapshot` | | opt out of the default config snapshot |
| `--config-snapshot SRC:DST` (repeatable) | | explicit pair(s); replaces the default pair |
| `--force` | | overwrite existing units/scripts |
| `--dry-run` | | preview only, write nothing |
| `--uninstall` | | remove timer/cron (keeps commits, scripts, ignore rules) |
| `--all-workspaces` | | install one isolated store PER `workspace-*` dir under `--repo`; each store resolves its OWN config (a box-wide `--config-path` is not forwarded; `--no-config-snapshot` is) |
| `--include-only <glob>` (repeatable) | | scope the changelog to only these repo-relative pathspecs (used by the root-level store for `agents/**`/`shared/**`) |

## Config changelog (secret-masked, ON by default)

`openclaw.json` is the highest-value file to keep change-history on — one bad comma crash-loops the gateway — but it's dense with live secrets (`apiKey`, `botToken`, gateway auth token, `env` creds), so it is never committed raw. Each tick, [`config-redact.sh`](config-redact.sh) writes a **structure-preserving, secret-masked** copy to `configs/openclaw.json` inside the workspace's own store, so `git log -p configs/openclaw.json` shows which key/route/model changed and when.

**Which config?** [`resolve-config.sh`](resolve-config.sh) `<workspace>` picks it at install time. Candidates: `$OPENCLAW_DIR/openclaw.json` (`$OPENCLAW_DIR` = parent of the workspace) and every sibling profile `$OPENCLAW_DIR-*/openclaw.json` (multi-profile boxes: `~/.openclaw-<id>/openclaw.json`, workspaces under `~/.openclaw/workspace-<id>`). First pass with exactly one hit wins:

1. a config whose `agents.list[].workspace` equals the workspace (a profile holding two agents claims both workspaces);
2. a config with an `agents.list[]` entry whose `id` is `<id>` of `workspace-<id>` and that sets no `workspace` (OpenClaw's implicit default);
3. a config whose `agents.defaults.workspace` equals the workspace;
4. single-gateway fallback: no sibling profiles exist → `$OPENCLAW_DIR/openclaw.json`.

Two configs claiming the same workspace = ambiguous → skipped, never guessed. Nothing resolved → skipped with a note; pass `--config-path`. Preview with `--dry-run` (with `--all-workspaces` it prints the resolved config per workspace). The scoped root store (`--include-only agents/** shared/**`) gets no default config snapshot, since `configs/` is outside its pathspecs.

The value lands in the unit as `Environment="AUTOSNAP_CONFIG_SNAPSHOT=<src>:configs/openclaw.json"`. A legacy hand-written `<unit>.service.d/config-snapshot.conf` drop-in is **removed** on reinstall — a drop-in's `Environment=` overrides the unit's, so leaving it would silently freeze the old value; the unit becomes the single source.

```bash
bash features/git-autosnapshot/install.sh --repo ~/.openclaw/workspace-analyst            # auto-resolve
bash features/git-autosnapshot/install.sh --repo ~/.openclaw/workspace-analyst \
  --config-path ~/.openclaw-analyst/openclaw.json                                        # explicit
bash features/git-autosnapshot/install.sh --repo ~/.openclaw/workspace-analyst --no-config-snapshot
```

- **Whole file, not agent-sliced.** The store tracks the entire (redacted) file. On a profile that holds two agents, both workspaces track the same file, so an edit to one agent's block shows up in both logs. Slicing to a single agent was considered and deliberately not built: unsliced is honest and simple, and the duplication is cheap text.
- `--config-snapshot <src:dst>` (repeatable) is the general form and replaces the default pair, e.g. to track a config into a different path.
- Redaction masks by **key name** (case-insensitive substring: `apikey`/`token`/`secret`/`password`/`credential`/…), recursive, arrays included. Numeric tuning knobs that merely contain "token" (`maxTokens`, `keepRecentTokens`, …) are explicitly **not** masked.
- **Fail-open + fail-safe:** invalid/half-written src is skipped (never overwrites a good redacted snapshot); a missing src, missing redactor, or `jq`-less host just skips config snapshotting for that tick; identical redacted output isn't rewritten (no phantom churn on a static config).
- **Restore** is structural only — you recover the config *shape/values* minus secrets. Re-inject secrets from your keystore.

## Honest limits

- **Local-only = no durability.** A changelog protects against *"what changed and why did I lose track"*, not disk failure. If the disk dies, history dies with it. For durability, add a remote you push to.
- **Not a disaster-recovery system.** Use `procedures/workspace_backup.py` for that — see `skills/backup-restore/SKILL.md` for the full recovery order.
- **No retention window.** Full history is kept forever; this is a feature (complete record), but it does mean the store grows monotonically over the life of the workspace — bounded by how much text/config actually changes, which for a curated scope is small.

## Uninstall

```bash
bash features/git-autosnapshot/install.sh --repo ~/.openclaw --uninstall
```

Removes the timer/cron only. Your commits, the installed scripts, and ignore rules stay put.

## Logs

`<repo>/logs/git-autosnapshot.log` — recovery events (stale lock removal), timestamped.
