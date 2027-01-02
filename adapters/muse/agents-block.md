## dinomem (Muse adapter)

- Recall first: search Muse memory, then the dinomem workspace archive
  (config: `~/workspace/custom-skills/dinomem-muse/config.json`) before
  answering about prior work or claiming context is missing.
- Cold start: check open `_note_*.md` resume_state in the workspace before
  resuming ongoing work; claim a note before editing it.
- Record facts to memory; govern behavior via AGENTS.md/skills. A checkable
  rule written a second time becomes a structural check, not duplicate
  prose. Pins/notes use the `memory-pinning` skill; see `dinomem-memory`.
- Bulk extraction/review/cleanup jobs stay on the workspace host. This
  adapter never writes MEMORY.md.
- Autonomy: routine memory ops auto-apply by default
  (`DINOMEM_AUTO_APPLY=1`); approval only for structural/cron/hook changes,
  irreversible deletion of user-authored content, sending, or spending.
