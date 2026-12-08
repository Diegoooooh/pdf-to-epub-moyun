#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""FootnoteEngine: local 0-Token anchor matching, renumbering, and block-to-footnote."""

import re
import uuid
from typing import Any, Dict, List


CIRCLED_MAP = {
    "①": "1", "②": "2", "③": "3", "④": "4", "⑤": "5",
    "⑥": "6", "⑦": "7", "⑧": "8", "⑨": "9", "⑩": "10",
    "⑪": "11", "⑫": "12", "⑬": "13", "⑭": "14", "⑮": "15",
    "⑯": "16", "⑰": "17", "⑱": "18", "⑲": "19", "⑳": "20",
}


def normalize_marker(raw: str) -> str:
    s = raw.strip()
    return CIRCLED_MAP.get(s, re.sub(r"[^0-9A-Za-z]", "", s) or "1")


def renumber_chapter_footnotes(chapter: Dict[str, Any]) -> Dict[str, Any]:
    """Renumber footnotes 1..N in reading order and update [[fn:N]] tokens in body blocks."""
    fns: List[Dict[str, Any]] = chapter.get("footnotes", [])
    if not fns:
        return chapter

    mapping: Dict[str, str] = {}
    new_fns: List[Dict[str, Any]] = []
    for idx, fn in enumerate(fns, 1):
        old_m = str(fn.get("marker", idx))
        new_m = str(idx)
        mapping[old_m] = new_m
        new_fns.append({**fn, "marker": new_m})

    def _repl(m: re.Match) -> str:
        old = m.group(1)
        return f"[[fn:{mapping.get(old, old)}]]"

    for b in chapter.get("blocks", []):
        if b.get("text"):
            b["text"] = re.sub(r"\[\[fn:([^\]]+)\]\]", _repl, b["text"])

    chapter["footnotes"] = new_fns
    return chapter


def convert_block_to_footnote(chapter: Dict[str, Any], block_id: str) -> Dict[str, Any]:
    """Move a body block into chapter footnotes as a new Kindle popup footnote."""
    blocks = chapter.get("blocks", [])
    target = next((b for b in blocks if b.get("id") == block_id), None)
    if not target:
        return chapter

    txt = (target.get("text") or "").strip()
    m = re.match(r"^[\[\(（〔【]?\s*([①-⑳]|\d{1,3})\s*[\]\)）〕】\.．、]?\s*(.*)$", txt, re.S)
    fns = chapter.get("footnotes", [])
    if m and m.group(2).strip():
        marker = normalize_marker(m.group(1))
        body = m.group(2).strip()
    else:
        marker = str(len(fns) + 1)
        body = txt

    fns.append({
        "id": str(uuid.uuid4()),
        "marker": marker,
        "text": body,
        "sourcePage": target.get("sourcePage", 1),
    })
    chapter["footnotes"] = fns
    chapter["blocks"] = [b for b in blocks if b.get("id") != block_id]
    return chapter


def unanchored_footnote_ids(chapter: Dict[str, Any]) -> List[str]:
    full_text = "\n".join(b.get("text", "") for b in chapter.get("blocks", []))
    missing = []
    for fn in chapter.get("footnotes", []):
        marker = str(fn.get("marker", ""))
        if marker and f"[[fn:{marker}]]" not in full_text:
            missing.append(marker)
    return missing


def auto_anchor_chapter_footnotes(chapter: Dict[str, Any]) -> Dict[str, Any]:
    """Local 0-Token auto-anchoring for unanchored footnotes in a chapter."""
    blocks = chapter.get("blocks", [])
    fns = chapter.get("footnotes", [])
    if not blocks or not fns:
        return {"chapter": chapter, "anchoredCount": 0, "remainingUnanchored": []}

    rev_circled = {v: k for k, v in CIRCLED_MAP.items()}
    missing = unanchored_footnote_ids(chapter)
    anchored = 0

    for fn in fns:
        marker = str(fn.get("marker", "")).strip()
        if not marker or marker not in missing:
            continue
        token = f"[[fn:{marker}]]"
        circled = rev_circled.get(marker, "")
        patterns = [
            re.escape(f"[{marker}]"),
            re.escape(f"（{marker}）"),
            re.escape(f"({marker})"),
            re.escape(f"〔{marker}〕"),
        ]
        if circled:
            patterns.insert(0, re.escape(circled))
        rx = re.compile("|".join(patterns))

        placed = False
        for blk in blocks:
            txt = blk.get("text", "")
            if rx.search(txt):
                blk["text"] = rx.sub(token, txt, count=1)
                placed = True
                anchored += 1
                break

        if not placed:
            fn_page = fn.get("sourcePage")
            target_blk = None
            if fn_page:
                same_page = [b for b in blocks if b.get("sourcePage") == fn_page and b.get("kind") == "paragraph"]
                if same_page:
                    target_blk = same_page[-1]
            if target_blk is None:
                paras = [b for b in blocks if b.get("kind") == "paragraph"]
                target_blk = paras[-1] if paras else blocks[-1]
            target_blk["text"] = (target_blk.get("text") or "").rstrip() + token
            anchored += 1

    remaining = unanchored_footnote_ids(chapter)
    return {
        "chapter": chapter,
        "anchoredCount": anchored,
        "remainingUnanchored": remaining,
    }
