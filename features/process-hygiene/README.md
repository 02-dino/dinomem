# process-hygiene

Hourly janitor for **processes an agent started via exec and forgot**
(OpenClaw lane): dev servers, `http.server`, headless browsers, quick
tunnels. Deterministic and zero-LLM — "remember to clean up" does not
survive a new session, so a scheduled sweep does the remembering.

## The leak

An agent backgrounds a test server or browser, finishes the task, and the
process keeps running. Nothing reaps it: it is not a child anyone waits on,
and `/tmp` aging (systemd-tmpfiles) does not stop processes. Leftovers hold
ports and RAM and confuse later runs ("address already in use" from a
server nobody remembers starting).

## Detection

A backgrounded exec process is reparented to the **user systemd**, not
init, and stays in the gateway unit's cgroup — so the `ppid=1` orphan test
[worker-leak-guard](../worker-leak-guard/README.md) uses can never catch it.
"Escaped" here means:

- in a matching unit's cgroup (default `openclaw-gateway*.service`,
  `--unit-regex` to change), **and**
- no longer a descendant of that unit's MainPID.

A process still under the gateway — a live exec session, the managed
browser — is never touched. Other units (your services, cron jobs) are out
of scope by construction: wrong cgroup.

## Policy

| escaped process | action |
|---|---|
| matches a leftover pattern, older than `--min-age-min` (default 120) | TERM, then KILL after a grace period |
| unknown pattern, older than the report floor | **report only**, never killed |
| younger than the age floor | ignored |

Patterns cover unambiguous dev/test leftovers (headless Chrome/Chromium,
Playwright, `next dev`, Vite, webpack dev server, `http.server`,
`tsx watch`, nodemon, `uvicorn --reload`, Streamlit, Jupyter, cloudflared
quick tunnels, ngrok, long `sleep`). Override with `--patterns <ERE>` /
`LEFTOVER_PATTERNS`.

**Dry-run is the default everywhere.** The script reports `WOULD-KILL` /
`REPORT-ONLY` lines and stops nothing unless passed `--kill`; the cron the
installer registers is dry-run unless you install with `--kill`. Review
the log first, then enable killing deliberately.

## Browser lane

The gateway-managed Chromium is a gateway descendant, so the lane above
never touches it, and OpenClaw's `browser.tabCleanup` only closes tabs
(defaults: idle 120m, 8 per session) — Chromium stays up with zero tabs.
This lane stops a managed browser whose CDP target list has had no real
page (only newtab/`about:blank`) for `--browser-idle-min` (default 30),
via `openclaw browser stop` scoped to that gateway so its state stays
consistent; the browser tool relaunches on next use. Disable with
`--no-browser`. The lane follows the same dry-run/`--kill` switch.

## Install

```bash
bash features/process-hygiene/install.sh          # hourly dry-run cron
bash features/process-hygiene/install.sh --kill   # after log review
```

Registers one tagged cron line (`# dinomem-managed:process-hygiene`) at
minute 17 hourly. Re-running updates that line in place; it never appends
a second copy and never touches untagged jobs. An operator who runs an
equivalent reaper can rename the tag to
`dinomem-managed-disabled:process-hygiene` and re-installs will respect it.

The core installer runs this by default (dry-run cron); opt out with
`--no-process-hygiene`.

### Options

| flag | default | meaning |
|---|---|---|
| `--kill` | off | cron actually stops leftovers |
| `--min-age-min N` | `120` | leftover age floor, minutes |
| `--browser-idle-min N` | `30` | idle managed-browser bar, minutes |
| `--no-browser` | off | skip the browser lane |
| `--force` | off | overwrite an existing reaper script |
| `--dry-run` | off | preview, write nothing |
| `--uninstall` | — | remove the cron line (script stays) |

## Verify

```bash
bash ~/.openclaw/scripts/leftover-proc-reaper.sh   # one dry-run sweep
tail -f ~/.openclaw/logs/leftover-proc-reaper.log
```

Every line names pid, agent, age, RSS and argv, so the log doubles as a
leftover-rate measurement. `REPORT-ONLY` lines are the review queue:
either a pattern worth adding, or a process that should be owned by a real
service instead of an agent exec.
