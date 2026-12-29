## dinomem (Muse adapter)

- Recall first: search Muse memory, then the dinomem workspace archive
  (config: `~/workspace/custom-skills/dinomem-muse/config.json`) before
  answering about prior work or claiming context is missing.
- Cold start: check open `_note_*.md` resume_state in the workspace before
  resuming ongoing work; claim a note before editing it.
- Record facts to memory; govern behavior via AGENTS.md/skills. Pins/notes
  use the `memory-pinning` skill; see `dinomem-memory` for the full rules.
- Bulk extraction/review/cleanup jobs stay on the workspace host. This
  adapter never writes MEMORY.md.
