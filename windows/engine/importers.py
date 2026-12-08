#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""PDFExtractionEngine & Multi-Encoding EPUBImporter."""

import base64
import html
import re
import uuid
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Tuple

from fidelity import clean_latex_and_fidelity, is_watermark_block

try:
    import fitz  # PyMuPDF
except ImportError:
    fitz = None

try:
    import chardet
except ImportError:
    chardet = None


def render_pdf_page_png_base64(pdf_path: str, page_num: int, dpi: int = 135) -> str:
    if fitz is None:
        return ""
    doc = fitz.open(pdf_path)
    idx = max(0, min(len(doc) - 1, page_num - 1))
    pix = doc[idx].get_pixmap(dpi=dpi)
    return base64.b64encode(pix.tobytes("png")).decode("ascii")


def extract_pdf_cover_base64(pdf_path: str) -> str:
    try:
        return render_pdf_page_png_base64(pdf_path, 1, dpi=72)
    except Exception:
        return ""


def _extract_blocks_for_pages(
    doc: Any,
    start_page: int,
    end_page: int,
    h2_map: Dict[int, List[Tuple[int, str]]],
) -> List[Dict[str, Any]]:
    blocks: List[Dict[str, Any]] = []
    for pno in range(start_page, end_page + 1):
        if pno in h2_map:
            for lvl, sub_title in h2_map[pno]:
                blocks.append({
                    "id": str(uuid.uuid4()),
                    "kind": "heading2" if lvl == 2 else "heading3",
                    "text": clean_latex_and_fidelity(sub_title),
                    "sourcePage": pno,
                    "isFromOCR": False,
                })
        page = doc[pno - 1]
        for b in page.get_text("blocks"):
            if len(b) < 5 or (len(b) >= 7 and b[6] != 0):
                continue
            txt = clean_latex_and_fidelity(re.sub(r"(?<!\n)\n(?!\n)", "", b[4]).strip())
            if not txt or is_watermark_block(txt):
                continue
            blocks.append({
                "id": str(uuid.uuid4()),
                "kind": "paragraph",
                "text": txt,
                "sourcePage": pno,
                "isFromOCR": False,
            })
    return blocks


def import_pdf_to_project(
    pdf_path: str,
    is_vertical: bool = False,
    detect_footnotes: bool = True,
) -> Dict[str, Any]:
    if fitz is None:
        raise RuntimeError("缺少 PyMuPDF (fitz) 依赖，请先安装 requirements.txt")

    doc = fitz.open(pdf_path)
    title = (doc.metadata.get("title") or "").strip() or Path(pdf_path).stem
    author = (doc.metadata.get("author") or "").strip() or "佚名"

    toc = doc.get_toc(simple=True)
    h1_entries = [(t.strip(), max(1, p)) for lvl, t, p in toc if lvl == 1 and t.strip()]
    h2_map: Dict[int, List[Tuple[int, str]]] = {}
    for lvl, t, p in toc:
        if lvl in (2, 3) and t.strip():
            h2_map.setdefault(max(1, p), []).append((lvl, t.strip()))

    chapters: List[Dict[str, Any]] = []
    if h1_entries:
        for idx, (ch_title, start_page) in enumerate(h1_entries):
            end_page = (h1_entries[idx + 1][1] - 1) if idx + 1 < len(h1_entries) else len(doc)
            end_page = max(start_page, min(end_page, len(doc)))
            blocks = _extract_blocks_for_pages(doc, start_page, end_page, h2_map)
            chapters.append({
                "id": str(uuid.uuid4()),
                "title": clean_latex_and_fidelity(ch_title),
                "blocks": blocks,
                "footnotes": [],
            })
    else:
        blocks = _extract_blocks_for_pages(doc, 1, len(doc), {})
        chapters.append({
            "id": str(uuid.uuid4()),
            "title": title,
            "blocks": blocks,
            "footnotes": [],
        })

    sample_text = "".join(b.get("text", "") for b in chapters[0].get("blocks", [])[:15])
    cjk_count = sum(1 for c in sample_text if "\u4e00" <= c <= "\u9fff")
    latin_count = sum(1 for c in sample_text if "a" <= c.lower() <= "z")
    is_english = latin_count > cjk_count * 2 and latin_count > 40

    return {
        "id": str(uuid.uuid4()),
        "title": title,
        "author": author,
        "publisher": "",
        "language": "en" if is_english else "zh",
        "isbn": "",
        "sourcePath": pdf_path,
        "pageCount": len(doc),
        "isVertical": is_vertical,
        "isEnglish": is_english,
        "detectFootnotes": detect_footnotes,
        "coverBase64": extract_pdf_cover_base64(pdf_path),
        "description": "",
        "chapters": chapters,
    }


def decode_bytes_multi_encoding(data: bytes) -> str:
    for enc in ("utf-8-sig", "utf-8", "utf-16"):
        try:
            return data.decode(enc)
        except UnicodeDecodeError:
            pass
    if chardet is not None:
        guess = chardet.detect(data)
        if guess and guess.get("encoding"):
            try:
                return data.decode(guess["encoding"], errors="replace")
            except Exception:
                pass
    for enc in ("gb18030", "big5", "latin-1"):
        try:
            return data.decode(enc)
        except UnicodeDecodeError:
            pass
    return data.decode("utf-8", errors="replace")


def import_epub_to_project(epub_path: str, is_vertical: bool = False) -> Dict[str, Any]:
    title = Path(epub_path).stem
    chapters: List[Dict[str, Any]] = []
    with zipfile.ZipFile(epub_path, "r") as zf:
        html_files = sorted(
            [n for n in zf.namelist() if n.lower().endswith((".xhtml", ".html", ".htm")) and "nav" not in n.lower()]
        )
        for idx, name in enumerate(html_files, 1):
            raw = decode_bytes_multi_encoding(zf.read(name))
            h1_m = re.search(r"<h1[^>]*>(.*?)</h1>", raw, re.I | re.S)
            ch_title = clean_latex_and_fidelity(re.sub(r"<[^>]+>", "", h1_m.group(1)).strip()) if h1_m else f"第 {idx} 章"
            paras = re.findall(r"<(p|h2|h3|blockquote)[^>]*>(.*?)</\1>", raw, re.I | re.S)
            blocks = []
            for tag, inner in paras:
                txt = clean_latex_and_fidelity(html.unescape(re.sub(r"<[^>]+>", "", inner)).strip())
                if not txt or is_watermark_block(txt):
                    continue
                t_low = tag.lower()
                kind = (
                    "heading2" if t_low == "h2"
                    else ("heading3" if t_low == "h3" else ("kaitiQuote" if t_low == "blockquote" else "paragraph"))
                )
                blocks.append({
                    "id": str(uuid.uuid4()),
                    "kind": kind,
                    "text": txt,
                    "sourcePage": idx,
                    "isFromOCR": False,
                })
            if blocks:
                chapters.append({"id": str(uuid.uuid4()), "title": ch_title, "blocks": blocks, "footnotes": []})

    return {
        "id": str(uuid.uuid4()),
        "title": title,
        "author": "佚名",
        "publisher": "",
        "language": "zh",
        "isbn": "",
        "sourcePath": epub_path,
        "pageCount": len(chapters),
        "isVertical": is_vertical,
        "isEnglish": False,
        "detectFootnotes": True,
        "coverBase64": "",
        "description": "",
        "chapters": chapters,
    }
