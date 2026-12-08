#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""EPUB 3.0 Exporter + Native HTML/CSS Math + Font Subsetting & Custom Font Embedding."""

import html
import os
import re
import tempfile
import uuid
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Optional

from fidelity import REV_SUB_SUP, clean_latex_and_fidelity, convert_script

try:
    from fontTools import subset as ft_subset
    from fontTools.ttLib import TTCollection, TTFont
except ImportError:
    ft_subset = None
    TTCollection = None
    TTFont = None


def render_inline_html(raw_text: str, script_mode: str = "original", is_vertical: bool = False) -> str:
    clean = convert_script(clean_latex_and_fidelity(raw_text), script_mode)
    if is_vertical:
        clean = clean.replace("“", "﹁").replace("”", "﹂").replace("‘", "﹃").replace("’", "﹄")
    out = html.escape(clean)
    out = re.sub(r"\[\[u:([^\]]+)\]\]", r"<u>\1</u>", out)
    out = re.sub(r"([A-Za-zα-ωΑ-Ω])\u0304", r'<span class="math-bar">\1</span>', out)
    out = re.sub(
        r"([A-Za-zα-ωΑ-Ω])([₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ]+)",
        lambda m: f'<i class="math-var">{m.group(1)}</i><sub class="math-sub">{m.group(2).translate(REV_SUB_SUP)}</sub>',
        out,
    )
    out = re.sub(
        r"([A-Za-z0-9α-ωΑ-Ω\)])([⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ]+)",
        lambda m: (
            f'<i class="math-var">{m.group(1)}</i><sup class="math-sup">{m.group(2).translate(REV_SUB_SUP)}</sup>'
            if m.group(1).isalpha()
            else f'{m.group(1)}<sup class="math-sup">{m.group(2).translate(REV_SUB_SUP)}</sup>'
        ),
        out,
    )
    out = re.sub(
        r"([^\s，。、；：（）()=+\-×÷<>,]{1,36})\u2044([^\s，。、；：（）()=+\-×÷<>,]{1,36})",
        r'<span class="math-frac"><span class="math-num">\1</span><span class="math-den">\2</span></span>',
        out,
    )
    if is_vertical:
        out = re.sub(r"(?<![0-9])(\d{1,2})(?![0-9])", r'<span class="tcy">\1</span>', out)
    return out


def resolve_fonts_dir(preferred: Path) -> Path:
    """Resolve bundled fonts directory across dev mode and installed NSIS Tauri app."""
    import sys

    candidates = [preferred]
    exe_dir = Path(sys.executable).resolve().parent
    candidates.extend([
        exe_dir / "resources" / "fonts",
        exe_dir.parent / "resources" / "fonts",
        exe_dir / "fonts",
        Path(__file__).resolve().parent.parent / "src-tauri" / "resources" / "fonts",
        Path("src-tauri/resources/fonts"),
        Path("resources/fonts"),
    ])
    meipass = getattr(sys, "_MEIPASS", None)
    if meipass:
        candidates.append(Path(meipass) / "resources" / "fonts")

    for c in candidates:
        if c.is_dir() and any(c.glob("*.[ot]tf")):
            return c
    return preferred


def _get_font_cmap(font_path: Path) -> Dict[int, str]:
    if TTFont is None or not font_path.exists():
        return {}
    try:
        if font_path.suffix.lower() == ".ttc" and TTCollection is not None:
            ttc = TTCollection(str(font_path))
            return (ttc.fonts[0].getBestCmap() or {}) if ttc.fonts else {}
        return TTFont(str(font_path)).getBestCmap() or {}
    except Exception:
        return {}


def _subset_font(src_font: Path, text: str, out_path: Path) -> bool:
    if ft_subset is None or not src_font.exists():
        return False
    chars = "".join(sorted(set(text)))
    if not chars:
        return False
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", delete=False, suffix=".txt") as tf:
        tf.write(chars)
        txt_path = tf.name
    try:
        args = [
            str(src_font),
            f"--text-file={txt_path}",
            f"--output-file={out_path}",
            "--layout-features=*",
            "--notdef-outline",
        ]
        if src_font.suffix.lower() == ".ttc":
            args.append("--font-number=0")
        ft_subset.main(args)
        return out_path.exists() and out_path.stat().st_size > 100
    except Exception:
        return False
    finally:
        try:
            os.remove(txt_path)
        except OSError:
            pass


def _build_rare_fallback(used_text: str, primary_fonts: List[Path], fonts_dir: Path, out_path: Path) -> bool:
    if ft_subset is None or TTFont is None:
        return False
    codepoints = sorted({ord(c) for c in used_text if ord(c) >= 0x80})
    if not codepoints:
        return False

    missing = set()
    for pf in primary_fonts:
        if pf.exists():
            cm = _get_font_cmap(pf)
            if cm:
                for cp in codepoints:
                    if cp not in cm:
                        missing.add(cp)
    if not missing:
        return False

    win_fonts = Path(os.environ.get("WINDIR", "C:/Windows")) / "Fonts"
    candidates = [
        fonts_dir / "SourceHanSerifSC-Regular.otf",
        fonts_dir / "KaiTi_GB2312.ttf",
        fonts_dir / "times.ttf",
        win_fonts / "simsunb.ttf",
        win_fonts / "simsun.ttc",
        win_fonts / "mingliub.ttc",
        win_fonts / "msyh.ttc",
        win_fonts / "seguisym.ttf",
        win_fonts / "arialuni.ttf",
    ]
    best_font: Optional[Path] = None
    best_hits: set = set()
    for cpath in candidates:
        if not cpath.exists():
            continue
        cm = _get_font_cmap(cpath)
        if not cm:
            continue
        hits = {cp for cp in missing if cp in cm}
        if len(hits) > len(best_hits):
            best_hits, best_font = hits, cpath
    if not best_font or not best_hits:
        return False
    return _subset_font(best_font, "".join(chr(cp) for cp in sorted(best_hits)), out_path)


def export_project_to_epub(
    project: Dict[str, Any],
    typesetting: Dict[str, Any],
    fonts_dir: Path,
    out_epub_path: str,
) -> Dict[str, Any]:
    script_mode = typesetting.get("scriptMode", "original")
    title = convert_script(project.get("title") or "未命名书籍", script_mode)
    author = convert_script(project.get("author") or "佚名", script_mode)
    is_vertical = bool(project.get("isVertical", typesetting.get("isVertical", False)))
    is_english = bool(project.get("isEnglish", False))
    line_height = float(typesetting.get("lineHeight", 1.8))
    indent_em = float(typesetting.get("firstLineIndentEm", 2.0))
    chapters = project.get("chapters", [])
    book_uuid = f"urn:uuid:{uuid.uuid4()}"

    all_text = title + author + "".join(
        ch.get("title", "")
        + "".join(b.get("text", "") for b in ch.get("blocks", []))
        + "".join(f.get("text", "") for f in ch.get("footnotes", []))
        for ch in chapters
    )

    body_font_src = Path(typesetting.get("customBodyFontPath") or "")
    if not body_font_src.is_file():
        body_font_src = fonts_dir / ("times.ttf" if is_english else "SourceHanSerifSC-Regular.otf")
    kaiti_font_src = Path(typesetting.get("customKaitiFontPath") or "")
    if not kaiti_font_src.is_file():
        kaiti_font_src = fonts_dir / "KaiTi_GB2312.ttf"

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        font_faces = []
        manifest_items = ['<item id="css" href="Styles/main.css" media-type="text/css"/>']
        embedded_files: List[tuple] = []

        body_out = tmp / f"MoYunBody{body_font_src.suffix or '.otf'}"
        if _subset_font(body_font_src, all_text, body_out):
            mtype = "font/otf" if body_out.suffix.lower() == ".otf" else "font/ttf"
            font_faces.append(f'@font-face {{ font-family: "MoYunBody"; src: url("../Fonts/{body_out.name}"); }}')
            manifest_items.append(f'<item id="bodyfont" href="Fonts/{body_out.name}" media-type="{mtype}"/>')
            embedded_files.append((body_out, f"OEBPS/Fonts/{body_out.name}"))

        kaiti_out = tmp / f"MoYunKaiti{kaiti_font_src.suffix or '.ttf'}"
        if _subset_font(kaiti_font_src, all_text, kaiti_out):
            mtype = "font/otf" if kaiti_out.suffix.lower() == ".otf" else "font/ttf"
            font_faces.append(f'@font-face {{ font-family: "MoYunKaiti"; src: url("../Fonts/{kaiti_out.name}"); }}')
            manifest_items.append(f'<item id="kaitifont" href="Fonts/{kaiti_out.name}" media-type="{mtype}"/>')
            embedded_files.append((kaiti_out, f"OEBPS/Fonts/{kaiti_out.name}"))

        rare_out = tmp / "MoYunRareFallback.ttf"
        has_rare = _build_rare_fallback(all_text, [body_font_src, kaiti_font_src], fonts_dir, rare_out)
        if has_rare:
            font_faces.append('@font-face { font-family: "MoYunRareFallback"; src: url("../Fonts/MoYunRareFallback.ttf"); }')
            manifest_items.append('<item id="rarefont" href="Fonts/MoYunRareFallback.ttf" media-type="font/ttf"/>')
            embedded_files.append((rare_out, "OEBPS/Fonts/MoYunRareFallback.ttf"))

        vertical_css = (
            "html, body { writing-mode: vertical-rl; -webkit-writing-mode: vertical-rl; } "
            ".tcy { text-combine-upright: all; -webkit-text-combine: horizontal; }"
            if is_vertical
            else ""
        )
        base_family = (
            '"Times New Roman", "MoYunBody", Georgia, serif'
            if is_english
            else '"MoYunBody", "MoYunRareFallback", "Songti SC", "SimSun", serif'
        )
        css = "\n".join(font_faces) + f"""
        body {{ font-family: {base_family}; line-height: {line_height}; margin: 0 2%; }}
        h1.chapter-title {{ font-size: 1.45em; margin: 1.2em 0 0.8em; }}
        h2.section-title {{ font-size: 1.18em; margin: 1.1em 0 0.5em; }}
        h3.subsection-title {{ font-size: 1.05em; margin: 0.9em 0 0.4em; }}
        p.body-p {{ text-indent: {indent_em}em; margin: 0.35em 0; }}
        blockquote.kaiti-quote {{ font-family: "MoYunKaiti", "MoYunRareFallback", "KaiTi", cursive; margin: 0.8em 1.2em; padding-left: 0.8em; border-left: 3px solid #14b8a6; text-indent: {indent_em}em; }}
        a.noteref {{ font-size: 0.72em; vertical-align: super; color: #1d6b87; text-decoration: none; }}
        section.footnotes {{ margin-top: 2em; padding-top: 0.8em; border-top: 1px solid #ccc; font-size: 0.88em; }}
        span.math-bar {{ display: inline-block; border-top: 1px solid currentColor; line-height: 1.05; padding-top: 0.04em; font-style: italic; }}
        i.math-var {{ font-style: italic; font-family: "Times New Roman", Georgia, serif; }}
        sub.math-sub, sup.math-sup {{ font-size: 0.72em; line-height: 0; position: relative; vertical-align: baseline; }}
        sub.math-sub {{ bottom: -0.22em; }} sup.math-sup {{ top: -0.42em; }}
        span.math-frac {{ display: inline-table; vertical-align: middle; text-align: center; font-size: 0.86em; line-height: 1.1; margin: 0 0.14em; }}
        span.math-frac > span.math-num {{ display: table-row; border-bottom: 1px solid currentColor; padding: 0 0.15em; }}
        span.math-frac > span.math-den {{ display: table-row; padding: 0 0.15em; }}
        {vertical_css}
        """

        spine_items: List[str] = []
        nav_lis: List[str] = []
        ncx_points: List[str] = []
        play_order = 1

        with zipfile.ZipFile(out_epub_path, "w") as zf:
            zf.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
            zf.writestr(
                "META-INF/container.xml",
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>'
                "</container>",
                compress_type=zipfile.ZIP_DEFLATED,
            )
            zf.writestr("OEBPS/Styles/main.css", css, compress_type=zipfile.ZIP_DEFLATED)
            for src_p, arc_p in embedded_files:
                zf.write(src_p, arc_p, compress_type=zipfile.ZIP_DEFLATED)

            for c_idx, ch in enumerate(chapters, 1):
                fname = f"ch{c_idx:03d}.xhtml"
                ch_title = html.escape(convert_script(clean_latex_and_fidelity(ch.get("title", f"第 {c_idx} 章")), script_mode))
                body_parts = [f'<h1 class="chapter-title">{ch_title}</h1>']
                sub_navs = []
                sec_count = 0
                fn_map = {str(f.get("marker", "")): f for f in ch.get("footnotes", [])}

                def _replace_fn_tokens(rendered_html: str) -> str:
                    def _rep(m: re.Match) -> str:
                        mk = m.group(1)
                        if mk in fn_map:
                            return f'<a epub:type="noteref" class="noteref" id="ref-{c_idx}-{mk}" href="#fn-{c_idx}-{mk}">[{mk}]</a>'
                        return ""
                    return re.sub(r"\[\[fn:([^\]]+)\]\]", _rep, rendered_html)

                for b in ch.get("blocks", []):
                    kind = b.get("kind", "paragraph")
                    txt = b.get("text", "")
                    if not txt.strip():
                        continue
                    inline = _replace_fn_tokens(render_inline_html(txt, script_mode=script_mode, is_vertical=is_vertical))
                    if kind == "heading2":
                        sec_count += 1
                        aid = f"sec-{sec_count}"
                        body_parts.append(f'<h2 id="{aid}" class="section-title">{inline}</h2>')
                        sub_navs.append((aid, html.escape(convert_script(clean_latex_and_fidelity(txt), script_mode))))
                    elif kind == "heading3":
                        sec_count += 1
                        aid = f"sec-{sec_count}"
                        body_parts.append(f'<h3 id="{aid}" class="subsection-title">{inline}</h3>')
                        sub_navs.append((aid, html.escape(convert_script(clean_latex_and_fidelity(txt), script_mode))))
                    elif kind in ("kaitiQuote", "kaitiLetter"):
                        body_parts.append(f'<blockquote class="kaiti-quote">{inline}</blockquote>')
                    else:
                        body_parts.append(f'<p class="body-p">{inline}</p>')

                if ch.get("footnotes"):
                    fn_asides = []
                    for fn in ch["footnotes"]:
                        mk = html.escape(str(fn.get("marker", "")))
                        ft = render_inline_html(fn.get("text", ""), script_mode=script_mode, is_vertical=is_vertical)
                        fn_asides.append(f'<aside epub:type="footnote" id="fn-{c_idx}-{mk}"><p>[{mk}] {ft}</p></aside>')
                    body_parts.append(f'<section class="footnotes">{"".join(fn_asides)}</section>')

                xhtml = (
                    '<?xml version="1.0" encoding="utf-8"?><!DOCTYPE html>'
                    '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN">'
                    f'<head><title>{ch_title}</title><link rel="stylesheet" type="text/css" href="../Styles/main.css"/></head>'
                    f'<body>{"".join(body_parts)}</body></html>'
                )
                zf.writestr(f"OEBPS/Text/{fname}", xhtml, compress_type=zipfile.ZIP_DEFLATED)
                manifest_items.append(f'<item id="ch{c_idx}" href="Text/{fname}" media-type="application/xhtml+xml"/>')
                spine_items.append(f'<itemref idref="ch{c_idx}"/>')

                if sub_navs:
                    sub_html = "".join(f'<li><a href="Text/{fname}#{aid}">{st}</a></li>' for aid, st in sub_navs)
                    nav_lis.append(f'<li><a href="Text/{fname}">{ch_title}</a><ol>{sub_html}</ol></li>')
                else:
                    nav_lis.append(f'<li><a href="Text/{fname}">{ch_title}</a></li>')

                ncx_points.append(
                    f'<navPoint id="np-{play_order}" playOrder="{play_order}">'
                    f'<navLabel><text>{ch_title}</text></navLabel>'
                    f'<content src="Text/{fname}"/></navPoint>'
                )
                play_order += 1

            nav_xhtml = (
                '<?xml version="1.0" encoding="utf-8"?><!DOCTYPE html>'
                '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
                '<head><title>目录</title></head>'
                f'<body><nav epub:type="toc" id="toc"><h1>目录</h1><ol>{"".join(nav_lis)}</ol></nav></body></html>'
            )
            toc_ncx = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
                f'<head><meta name="dtb:uid" content="{book_uuid}"/></head>'
                f'<docTitle><text>{html.escape(title)}</text></docTitle>'
                f'<navMap>{"".join(ncx_points)}</navMap></ncx>'
            )
            zf.writestr("OEBPS/nav.xhtml", nav_xhtml, compress_type=zipfile.ZIP_DEFLATED)
            zf.writestr("OEBPS/toc.ncx", toc_ncx, compress_type=zipfile.ZIP_DEFLATED)
            manifest_items.append('<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>')
            manifest_items.append('<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>')

            ppd = ' page-progression-direction="rtl"' if is_vertical else ""
            opf = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">'
                '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
                f'<dc:identifier id="uid">{book_uuid}</dc:identifier>'
                f'<dc:title>{html.escape(title)}</dc:title>'
                f'<dc:creator>{html.escape(author)}</dc:creator>'
                '<dc:language>zh-CN</dc:language>'
                + ('<meta name="primary-writing-mode" content="vertical-rl"/>' if is_vertical else "")
                + "</metadata>"
                f'<manifest>{"".join(manifest_items)}</manifest>'
                f'<spine toc="ncx"{ppd}>{"".join(spine_items)}</spine></package>'
            )
            zf.writestr("OEBPS/content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)

    return {"ok": True, "path": out_epub_path, "rareFallbackEmbedded": has_rare}
