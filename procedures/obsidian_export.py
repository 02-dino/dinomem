#!/usr/bin/env python3
"""
obsidian_export.py — export dinomem memory as an Obsidian vault.

The memory store is already plain markdown; this export makes it
vault-openable without touching the source:

    <out>/
      index.md            generated index (wikilinks by default)
      memory/             copies of memory/**/*.md, layout preserved
        _pin_*.md  _note_*.md  YYYY-MM-DD_*.md  peers/*.md
      .obsidian/app.json  wikilink settings for the vault

Open <out> as a vault in Obsidian: the index links every note, the graph
view works off the wikilinks, and frontmatter is preserved as-is. The
export is a snapshot — re-run it to refresh; dinomem never reads the
vault back, so editing the vault does not edit memory.

Usage:
  python3 procedures/obsidian_export.py --out ~/dinomem-vault
  python3 procedures/obsidian_export.py --out ~/dinomem-vault --index-format markdown
  python3 procedures/obsidian_export.py --out ~/dinomem-vault --link-mode symlink

Refuses a non-empty --out unless --force (which overwrites exported paths
only and deletes nothing), and refuses an --out inside the workspace
memory dir. Dotfiles and dot-directories (trackers, cursors) are skipped.
"""

import argparse
import json
import os
import shutil
import sys
from pathlib import Path


def _workspace(arg):
    if arg:
        return Path(arg).expanduser()
    env = os.environ.get("DINOMEM_WORKSPACE")
    if env:
        return Path(env).expanduser()
    return Path(__file__).resolve().parent.parent


def _title(path):
    try:
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            line = line.strip()
            if line.startswith("# "):
                return line[2:].strip()
            if line:
                break
    except Exception:
        pass
    return path.stem


def _group(rel):
    parts = rel.parts
    if len(parts) > 1 and parts[0] == "peers":
        return "Peers"
    name = rel.name
    if name.startswith("_pin_"):
        return "Pins"
    if name.startswith("_note_"):
        return "Notes"
    return "Dated memory"


def export(workspace, out, index_format="wikilink", link_mode="copy",
           force=False):
    memory_dir = workspace / "memory"
    if not memory_dir.is_dir():
        print(f"no memory/ dir under {workspace}", file=sys.stderr)
        return 2
    out = out.expanduser()
    try:
        out.resolve().relative_to(memory_dir.resolve())
        print("--out must not be inside the workspace memory dir",
              file=sys.stderr)
        return 2
    except ValueError:
        pass
    if out.exists() and any(out.iterdir()) and not force:
        print(f"--out is not empty (use --force to overwrite exported "
              f"paths): {out}", file=sys.stderr)
        return 2

    notes = sorted(
        p for p in memory_dir.rglob("*.md")
        if not any(part.startswith(".") for part in p.relative_to(memory_dir).parts))
    groups = {}
    for src in notes:
        rel = src.relative_to(memory_dir)
        dst = out / "memory" / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        if link_mode == "symlink":
            if dst.exists() or dst.is_symlink():
                dst.unlink()
            dst.symlink_to(src.resolve())
        else:
            shutil.copyfile(src, dst)
        groups.setdefault(_group(rel), []).append((rel, _title(src)))

    lines = ["# dinomem memory index", ""]
    for group in ("Pins", "Notes", "Peers", "Dated memory"):
        entries = groups.get(group)
        if not entries:
            continue
        lines.append(f"## {group}")
        lines.append("")
        for rel, title in entries:
            target = "memory/" + rel.with_suffix("").as_posix()
            label = title.replace("|", "\\|").replace("]", "\\]")
            if index_format == "wikilink":
                lines.append(f"- [[{target}|{label}]]")
            else:
                lines.append(f"- [{label}]({target}.md)")
        lines.append("")
    out.mkdir(parents=True, exist_ok=True)
    (out / "index.md").write_text("\n".join(lines), encoding="utf-8")

    obsidian_dir = out / ".obsidian"
    obsidian_dir.mkdir(parents=True, exist_ok=True)
    (obsidian_dir / "app.json").write_text(json.dumps({
        "useMarkdownLinks": index_format != "wikilink",
        "newLinkFormat": "relative",
        "alwaysUpdateLinks": True,
    }, indent=2) + "\n", encoding="utf-8")

    print(f"exported {len(notes)} note(s) to {out} "
          f"(index: {index_format}, link-mode: {link_mode})")
    print("Open that folder as a vault in Obsidian; index.md is the entry point.")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="Export dinomem memory as an Obsidian-openable vault "
                    "with a wikilink index")
    ap.add_argument("--workspace", default=None,
                    help="dinomem workspace (default: parent of procedures/)")
    ap.add_argument("--out", required=True, help="vault directory to write")
    ap.add_argument("--index-format", choices=("wikilink", "markdown"),
                    default="wikilink",
                    help="index link style (default wikilink)")
    ap.add_argument("--link-mode", choices=("copy", "symlink"), default="copy",
                    help="copy notes (snapshot) or symlink them (live view)")
    ap.add_argument("--force", action="store_true",
                    help="overwrite exported paths in a non-empty --out")
    args = ap.parse_args(argv)
    return export(_workspace(args.workspace), Path(args.out),
                  args.index_format, args.link_mode, args.force)


if __name__ == "__main__":
    sys.exit(main())
