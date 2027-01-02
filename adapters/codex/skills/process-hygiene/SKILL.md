---
name: process-hygiene
description: Agent leftover-process discipline — clean up dev servers, headless browsers, tunnels and background jobs you started, and operate the dinomem leftover-proc-reaper sweeper (dry-run by default, --kill only on explicit owner approval). Read before backgrounding a long-lived process, when a port is unexpectedly in use, or when reviewing leftover/reaper logs.
version: 1
---

# process-hygiene

Agents leave things running: a dev server for a screenshot, an
`http.server` for a preview, a headless browser, a quick tunnel. The next
session does not remember starting them. Two halves fix this — your own
cleanup discipline, and a deterministic sweeper for when discipline fails.

## Your half: own what you start

- Background only what the task needs, with a bounded lifetime where the
  tool allows it (timeout, `--max-time`, a stop command you actually run).
- Before ending work that started a server/browser/tunnel, stop it and
  verify it is gone (port free, pid dead) — do not report "cleaned up"
  from memory.
- Port already in use at task start: check whether it is a leftover from
  earlier agent work before picking another port or killing anything.
  Identify owner/age/argv first; an unknown long-lived process is
  reported, not killed.

## Sweeper half: leftover-proc-reaper

dinomem ships `features/process-hygiene/leftover-proc-reaper.sh`, an
hourly zero-LLM sweep on the workspace host. It finds processes that
escaped their gateway unit (in the unit's cgroup but no longer a
descendant of its MainPID — backgrounded exec processes reparent to the
user systemd, so `ppid=1` tests miss them) and classifies them:

- known leftover pattern + older than the age floor (default 120m) →
  TERM/KILL **only in `--kill` mode**;
- unknown pattern → `REPORT-ONLY`, never killed;
- still owned by the gateway, or in another unit → never touched.

A browser lane stops a gateway-managed Chromium that has had no real page
for the idle bar (default 30m); tab cleanup alone leaves Chromium running.

Rules:

- **Dry-run is the default** for the script and for the installed cron.
  Enabling `--kill` (script flag or `install.sh --kill`) requires explicit
  owner approval after reviewing the dry-run log
  (`~/.openclaw/logs/leftover-proc-reaper.log` on the host).
- Review `REPORT-ONLY` lines as a queue: add a pattern only for an
  unambiguous dev/test leftover; anything that should live long-term
  belongs in a real service, not agent exec.
- Never widen patterns to generic interpreters/shells, and never touch
  systemd-owned services through this lane.
- One manual preview sweep: `bash ~/.openclaw/scripts/leftover-proc-reaper.sh`
  (kills nothing without `--kill`).
