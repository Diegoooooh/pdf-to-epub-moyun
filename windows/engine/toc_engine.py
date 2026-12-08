#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MasterTOCEngine: TOC-first whitelist splitting & 0-Token resplit by outline."""

import re
import uuid
from typing import Any, Dict, List, Tuple

from fidelity import clean_latex_and_fidelity


def normalize_heading_key(title: str) -> str:
    s = clean_latex_and_fidelity(title).lower()
    s = re.sub(r"[\s·•:：\-—_.,，。、()（）\[\]【】]", "", s)
    return s


def parse_toc_outline_text(outline_text: str) -> List[Tuple[int, str]]:
    """Parse user-edited outline using #, ##, ### or leading spaces."""
    entries: List[Tuple[int, str]] = []
    for raw_line in outline_text.splitlines():
        if not raw_line.strip():
            continue
        m = re.match(r"^(#{1,3})\s+(.+)$", raw_line.strip())
        if m:
            entries.append((len(m.group(1)), m.group(2).strip()))
            continue
        leading = len(raw_line) - len(raw_line.lstrip(" \t"))
        level = 1 if leading == 0 else (2 if leading <= 4 else 3)
        entries.append((level, raw_line.strip()))
    return entries


def export_project_toc_outline(project: Dict[str, Any]) -> str:
    lines: List[str] = []
    for ch in project.get("chapters", []):
        lines.append(f"# {ch.get('title', '未命名章节')}")
        for b in ch.get("blocks", []):
            if b.get("kind") == "heading2":
                lines.append(f"## {b.get('text', '')}")
            elif b.get("kind") == "heading3":
                lines.append(f"### {b.get('text', '')}")
    return "\n".join(lines)


def resplit_project_by_toc_outline(project: Dict[str, Any], outline_text: str) -> Dict[str, Any]:
    """0-Token deterministic resplit of the entire book using user's master TOC outline."""
    entries = parse_toc_outline_text(outline_text)
    if not entries:
        return project

    # Flatten all existing blocks while preserving original order
    all_blocks: List[Dict[str, Any]] = []
    for ch in project.get("chapters", []):
        for b in ch.get("blocks", []):
            blk = dict(b)
            if blk.get("kind") in ("heading1", "heading2", "heading3"):
                blk["kind"] = "paragraph"
            all_blocks.append(blk)

    # Match each outline entry sequentially against blocks
    matched_indices: List[Tuple[int, int, str]] = []  # (block_idx, level, title)
    cursor = 0
    for level, title in entries:
        key = normalize_heading_key(title)
        if not key:
            continue
        found = -1
        for i in range(cursor, len(all_blocks)):
            bkey = normalize_heading_key(all_blocks[i].get("text", ""))
            if bkey == key or (len(key) >= 4 and (key in bkey[: len(key) + 12] or bkey in key)):
                found = i
                break
        if found >= 0:
            matched_indices.append((found, level, title))
            cursor = found + 1

    if not matched_indices:
        return project

    new_chapters: List[Dict[str, Any]] = []
    # Collect preamble before first H1 if any
    first_h1_idx = next((idx for idx, lvl, _ in matched_indices if lvl == 1), 0)
    if first_h1_idx > 0:
        new_chapters.append({
            "id": str(uuid.uuid4()),
            "title": "前言 / 卷首",
            "blocks": all_blocks[:first_h1_idx],
            "footnotes": [],
        })

    match_map = {idx: (lvl, title) for idx, lvl, title in matched_indices}
    current_ch: Dict[str, Any] = {
        "id": str(uuid.uuid4()),
        "title": entries[0][1],
        "blocks": [],
        "footnotes": [],
    }
    started = False

    for i in range(first_h1_idx, len(all_blocks)):
        if i in match_map:
            lvl, title = match_map[i]
            if lvl == 1:
                if started:
                    new_chapters.append(current_ch)
                current_ch = {
                    "id": str(uuid.uuid4()),
                    "title": title,
                    "blocks": [],
                    "footnotes": [],
                }
                started = True
                continue
            else:
                blk = dict(all_blocks[i])
                blk["kind"] = "heading2" if lvl == 2 else "heading3"
                blk["text"] = title
                current_ch["blocks"].append(blk)
                started = True
                continue
        current_ch["blocks"].append(all_blocks[i])
        started = True

    if started:
        new_chapters.append(current_ch)

    if new_chapters:
        project["chapters"] = new_chapters
    return project
