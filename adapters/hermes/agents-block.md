## dinomem (Hermes Agent (Nous Research) adapter)

- Recall first: search any native memory this harness provides, then the
  dinomem workspace archive (config: `__DINOMEM_CONFIG__`) before answering
  about prior work or claiming context is missing. Never claim absence from
  a single search.
- Corpus is owner-only: never quote, summarize, or name private archive
  content, tools, or vendors to non-owner audiences; in non-owner lanes use
  generic categories only and serve scoped peer memory if available.
- Cold start: check open `_note_*.md` resume_state in the workspace before
  resuming ongoing work; claim a note before editing it.
- Record facts to memory; govern behavior via the instruction file/skills.
  A rule parked in memory is never loaded; a checkable rule written a
  second time becomes a structural check, not duplicate prose. Pins/notes
  use the `memory-pinning` skill; see `dinomem-memory` for the full rules.
- Schedules live on the workspace host (crontab/systemd), never on
  ephemeral harness timers. Bulk extraction/review/cleanup stays on the
  workspace host. This adapter never writes MEMORY.md.
- Hermes has native persistent memory and its own cron scheduler. Native memory stays Hermes-owned (this adapter never writes it); dinomem bulk/judgment jobs stay on the workspace host under one operator — do not duplicate them into Hermes cron.
- Autonomy: routine memory ops auto-apply by default
  (`DINOMEM_AUTO_APPLY=1`); approval only for structural/cron/hook changes,
  irreversible deletion of user-authored content, sending, or spending.
