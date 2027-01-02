# dinomem schedules (Hermes Agent (Nous Research); host-side, installer creates none)

**Where schedules live:** create them on the dinomem workspace host (the
machine/VPS where the workspace lives), in the host scheduler (crontab or
systemd timer). Never register them on an ephemeral harness timer — a
schedule that dies with the session/VM silently stops memory upkeep.
The Hermes Agent (Nous Research) installer registers no cron jobs anywhere. Judgment jobs
keep host-side triggers; the agent supervises over SSH/local shell.
One operator per job: cut over per job and disable the old harness's copy
so output never duplicates.

Judgment jobs only — plumbing (extraction, dedup, review, cleanup, backup)
stays on the workspace host under its existing scheduler.

| Job | Suggested cadence | What it does |
|---|---|---|
| Open-notes check | Daily | List open `_note_` items past `stale_after` or with met `done_when`; report only on real state change, silence otherwise |
| Memory health glance | Weekly | Run the workspace health/verify tooling over SSH/local and summarize counts; no writes |

Create these on the workspace host, pointing at the workspace in
`config.json`.

Autonomy: routine memory operations (extraction, review, dedup, cleanup,
self-improvement memory/skill/root proposals, skill archives) auto-apply by
default (`DINOMEM_AUTO_APPLY=1`, cap `DINOMEM_AUTO_APPLY_MAX=5`); structural,
cron, and hook changes wait for owner approval. Report state changes after;
no per-run approval is needed.
