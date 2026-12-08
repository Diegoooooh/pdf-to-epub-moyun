#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""TextFidelityEngine + ClutterCleaner + ScriptConverter (v2.2 full port)."""

import re
from collections import Counter
from typing import Any, Dict, List, Tuple

try:
    from opencc import OpenCC
    _CC_T2S = OpenCC("t2s")
    _CC_S2T = OpenCC("s2t")
except Exception:
    _CC_T2S = None
    _CC_S2T = None


SUB_MAP = str.maketrans(
    "0123456789+-=()aehijklmnoprstuvx",
    "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ",
)
SUP_MAP = str.maketrans("0123456789+-=()ni", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ")
REV_SUB_SUP = str.maketrans(
    "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ",
    "0123456789+-=()aehijklmnoprstuvx0123456789+-=()ni",
)

LATEX_SYMBOLS: List[Tuple[str, str]] = [
    (r"\\(?:ldots|cdots|dots)\b", "……"),
    (r"\\(?:cdot|bullet)\b", "·"),
    (r"\\times\b", "×"),
    (r"\\div\b", "÷"),
    (r"\\pm\b", "±"),
    (r"\\mp\b", "∓"),
    (r"\\(?:leq|le)\b", "≤"),
    (r"\\(?:geq|ge)\b", "≥"),
    (r"\\(?:neq|ne)\b", "≠"),
    (r"\\approx\b", "≈"),
    (r"\\equiv\b", "≡"),
    (r"\\propto\b", "∝"),
    (r"\\infty\b", "∞"),
    (r"\\sum\b", "∑"),
    (r"\\prod\b", "∏"),
    (r"\\int\b", "∫"),
    (r"\\partial\b", "∂"),
    (r"\\nabla\b", "∇"),
    (r"\\forall\b", "∀"),
    (r"\\exists\b", "∃"),
    (r"\\notin\b", "∉"),
    (r"\\in\b", "∈"),
    (r"\\subseteq\b", "⊆"),
    (r"\\subset\b", "⊂"),
    (r"\\cup\b", "∪"),
    (r"\\cap\b", "∩"),
    (r"\\emptyset\b", "∅"),
    (r"\\(?:Leftrightarrow|iff)\b", "⇔"),
    (r"\\Rightarrow\b", "⇒"),
    (r"\\Leftarrow\b", "⇐"),
    (r"\\leftrightarrow\b", "↔"),
    (r"\\(?:rightarrow|to)\b", "→"),
    (r"\\leftarrow\b", "←"),
    (r"\\uparrow\b", "↑"),
    (r"\\downarrow\b", "↓"),
    (r"\\angle\b", "∠"),
    (r"\\perp\b", "⊥"),
    (r"\\parallel\b", "∥"),
    (r"\^\s*\{?\s*\\circ\s*\}?", "°"),
    (r"\\degree\b", "°"),
    (r"\\prime\b", "′"),
    (r"\\sim\b", "～"),
    (r"\\circ\b", "○"),
    (r"\\alpha\b", "α"), (r"\\beta\b", "β"), (r"\\gamma\b", "γ"), (r"\\delta\b", "δ"),
    (r"\\(?:varepsilon|epsilon)\b", "ε"), (r"\\zeta\b", "ζ"), (r"\\eta\b", "η"),
    (r"\\(?:vartheta|theta)\b", "θ"), (r"\\iota\b", "ι"), (r"\\kappa\b", "κ"),
    (r"\\lambda\b", "λ"), (r"\\mu\b", "μ"), (r"\\nu\b", "ν"), (r"\\xi\b", "ξ"),
    (r"\\pi\b", "π"), (r"\\rho\b", "ρ"), (r"\\sigma\b", "σ"), (r"\\tau\b", "τ"),
    (r"\\upsilon\b", "υ"), (r"\\(?:varphi|phi)\b", "φ"), (r"\\chi\b", "χ"),
    (r"\\psi\b", "ψ"), (r"\\omega\b", "ω"),
    (r"\\Gamma\b", "Γ"), (r"\\Delta\b", "Δ"), (r"\\Theta\b", "Θ"), (r"\\Lambda\b", "Λ"),
    (r"\\Xi\b", "Ξ"), (r"\\Pi\b", "Π"), (r"\\Sigma\b", "Σ"), (r"\\Phi\b", "Φ"),
    (r"\\Psi\b", "Ψ"), (r"\\Omega\b", "Ω"),
    (r"\\(?:quad|qquad|enspace|thinspace)\b", " "),
    (r"\\[,;:!]", ""),
]

HISTORICAL_OCR_FIXES: List[Tuple[str, str]] = [
    ("陈余丛考", "陔余丛考"),
    ("陈馀丛考", "陔馀丛考"),
    ("廿二史札记", "廿二史劄记"),
]

WATERMARK_STANDALONE_RE = re.compile(
    r"^(?:[“\"'「『]?(?:小红书|红书)(?:号\s*[:：]?\s*[A-Za-z0-9_\-]+)?|小红书号\s*[:：]?\s*[A-Za-z0-9_\-]+|"
    r"扫描全能王|CamScanner|Z-?Library|微信读书|京东读书|得到电子书|由.{0,8}扫描生成)$",
    re.IGNORECASE,
)
WATERMARK_TRAILING_RE = re.compile(
    r"(?:\s*[“\"'「『]?(?:小红书|红书)\s*(?:\n|\s)*)?小红书号\s*[:：]?\s*[A-Za-z0-9_\-]+[，,。；;\s]*",
    re.IGNORECASE,
)


def convert_script(text: str, mode: str) -> str:
    if not text or mode == "original":
        return text
    if mode == "simplified" and _CC_T2S is not None:
        return _CC_T2S.convert(text)
    if mode == "traditional" and _CC_S2T is not None:
        return _CC_S2T.convert(text)
    return text


def _format_math_inner(raw_inner: str) -> str:
    m = raw_inner.strip()

    def _sub_rep(match: re.Match) -> str:
        val = (match.group(1) or match.group(2) or "").replace(" ", "")
        if val and all(c in "0123456789+-=()aehijklmnoprstuvx" for c in val):
            return val.translate(SUB_MAP)
        return match.group(0)

    def _sup_rep(match: re.Match) -> str:
        val = (match.group(1) or match.group(2) or "").replace(" ", "")
        if val and all(c in "0123456789+-=()ni" for c in val):
            return val.translate(SUP_MAP)
        return match.group(0)

    m = re.sub(r"_\{\s*([^{}]{1,8}?)\s*\}|_([0-9aehijklmnoprstuvx])", _sub_rep, m)
    m = re.sub(r"\^\{\s*([^{}]{1,8}?)\s*\}|\^([0-9ni+\-])", _sup_rep, m)
    return m


def clean_latex_and_fidelity(raw: str) -> str:
    if not raw:
        return ""
    s = raw.replace("\ufffd", "")
    # 1. Underline inside 《》 vs standalone [[u:...]]
    s = re.sub(r"《\s*\$\$?\s*\\underline\s*\{\s*([^{}$]{1,80}?)\s*\}\s*\$\$?\s*》", r"《\1》", s)
    s = re.sub(r"《\s*\\underline\s*\{\s*([^{}$]{1,80}?)\s*\}\s*》", r"《\1》", s)
    s = re.sub(r"\$\$?\s*\\underline\s*\{\s*([^{}$]{1,80}?)\s*\}\s*\$\$?", r"[[u:\1]]", s)
    s = re.sub(r"\\underline\s*\{\s*([^{}$]{1,80}?)\s*\}", r"[[u:\1]]", s)

    # 2. Semantic accents
    for pat, mark in [
        (r"\\(?:overline|bar)\s*\{\s*([^{}$]{1,12}?)\s*\}", "\u0304"),
        (r"\\(?:widehat|hat)\s*\{\s*([^{}$]{1,12}?)\s*\}", "\u0302"),
        (r"\\(?:widetilde|tilde)\s*\{\s*([^{}$]{1,12}?)\s*\}", "\u0303"),
        (r"\\vec\s*\{\s*([^{}$]{1,12}?)\s*\}", "\u20d7"),
    ]:
        s = re.sub(
            pat,
            lambda m: "".join(ch if ch.isspace() else f"{ch}{mark}" for ch in m.group(1).strip()),
            s,
        )

    # 3. Symbols & Greek (run BEFORE \frac so \Delta Q -> ΔQ cleanly!)
    for pat, repl in LATEX_SYMBOLS:
        s = re.sub(pat, repl, s)
    s = re.sub(r"([Δδ∂∇])\s+([A-Za-z])", r"\1\2", s)

    # 4. Fractions & square roots
    for _ in range(2):
        prev = s
        s = re.sub(
            r"\\(?:d?frac|tfrac)\s*\{\s*([^{}$]{1,48}?)\s*\}\s*\{\s*([^{}$]{1,48}?)\s*\}",
            lambda m: f"{m.group(1).strip().replace(' ', '')}\u2044{m.group(2).strip().replace(' ', '')}",
            s,
        )
        s = re.sub(
            r"\\sqrt\s*\{\s*([^{}$]{1,48}?)\s*\}",
            lambda m: f"√{m.group(1).strip()}" if len(m.group(1).strip()) <= 2 else f"√({m.group(1).strip()})",
            s,
        )
        if s == prev:
            break

    # 5. Plain-text LaTeX shells
    shell_re = re.compile(
        r"\\(?:text|textrm|textsf|texttt|textit|textbf|emph|mathrm|mathbf|mathit|mathbb|mathcal|mathsf|mathfrak|operatorname|rm|bf|it|mbox|hbox|boxed|cancel|textcircled|dot|ddot|check|breve)\s*\{\s*([^{}$]{1,96}?)\s*\}"
    )
    for _ in range(3):
        prev = s
        s = shell_re.sub(r"\1", s)
        s = re.sub(r"\\(?:left|right)(?=[\(\)\[\]\{\}\|\.])", "", s)
        if s == prev:
            break

    # 6. Currency-safe $$ ... $$ and $ ... $ unwrapping
    s = re.sub(r"\$\$([^$\n]{1,240}?)\$\$", lambda m: _format_math_inner(m.group(1)), s)
    currency_prose_re = re.compile(
        r"^\d[\d,\.]*\s+(?:to|and|or|per|for|of|in|by|at|from|million|billion|trillion|thousand|hundred)\b",
        re.IGNORECASE,
    )
    math_signal_re = re.compile(r"[=<>+×÷±≤≥≠≈≡∑∏∫∂∇√⁄_\^\u0304\u0302\u0303\u20d7α-ωΑ-Ω₀-₉⁰-⁹\u3400-\u9fff]")
    short_var_re = re.compile(r"^[A-Za-z][A-Za-z0-9'′]{0,3}$")

    def _inline_rep(m: re.Match) -> str:
        inner = m.group(1).strip()
        if not inner:
            return ""
        if currency_prose_re.search(inner):
            return m.group(0)
        if math_signal_re.search(inner) or short_var_re.match(inner):
            return _format_math_inner(inner)
        return m.group(0)

    s = re.sub(r"\$([^$\n]{1,160}?)\$", _inline_rep, s)
    s = WATERMARK_TRAILING_RE.sub("", s).strip()

    for wrong, right in HISTORICAL_OCR_FIXES:
        s = s.replace(wrong, right)
    return s


def is_watermark_block(text: str) -> bool:
    t = text.strip()
    return len(t) <= 45 and bool(WATERMARK_STANDALONE_RE.match(t))


def detect_clutter_candidates(project: Dict[str, Any]) -> List[Dict[str, Any]]:
    """Detect repeated running headers/footers, isolated page numbers, and watermarks."""
    counts: Counter = Counter()
    samples: Dict[str, str] = {}
    for ch in project.get("chapters", []):
        for b in ch.get("blocks", []):
            txt = (b.get("text") or "").strip()
            if not txt or len(txt) > 42:
                continue
            norm = re.sub(r"\d+", "#", txt)
            counts[norm] += 1
            samples.setdefault(norm, txt)

    candidates = []
    for norm, cnt in counts.most_common(30):
        sample = samples[norm]
        is_page_num = bool(re.match(r"^(?:第?\s*#+\s*页?|[-—·\s]*#+[-—·\s]*)$", norm))
        is_wm = is_watermark_block(sample)
        if cnt >= 2 or is_page_num or is_wm:
            reason = "社交/扫描水印" if is_wm else ("疑似页码" if is_page_num else f"重复出现 {cnt} 次（疑似页眉/页脚）")
            candidates.append({"pattern": norm, "sample": sample, "count": cnt, "reason": reason})
    return candidates


def remove_clutter_patterns(project: Dict[str, Any], patterns: List[str]) -> Tuple[Dict[str, Any], int]:
    pat_set = set(patterns)
    removed = 0
    for ch in project.get("chapters", []):
        kept = []
        for b in ch.get("blocks", []):
            txt = (b.get("text") or "").strip()
            norm = re.sub(r"\d+", "#", txt)
            if len(txt) <= 42 and norm in pat_set:
                removed += 1
                continue
            kept.append(b)
        ch["blocks"] = kept
    return project, removed


def run_quality_check(project: Dict[str, Any]) -> List[Dict[str, Any]]:
    """Scan full book for empty chapters, residual LaTeX/watermarks, and unanchored footnotes."""
    issues: List[Dict[str, Any]] = []
    for ch in project.get("chapters", []):
        cid = ch.get("id", "")
        ctitle = ch.get("title", "")
        blocks = ch.get("blocks", [])
        if not blocks:
            issues.append({
                "category": "empty_chapter",
                "chapterID": cid,
                "chapterTitle": ctitle,
                "summary": "该章节正文为空，建议删除或合并",
            })
        full_text = "\n".join(b.get("text", "") for b in blocks)
        for b in blocks:
            txt = b.get("text", "")
            if re.search(r"\\(?:underline|overline|frac|text|mathrm)\{", txt) or re.search(r"\$[^$\n]{1,40}\$", txt):
                issues.append({
                    "category": "residual_latex",
                    "chapterID": cid,
                    "blockID": b.get("id"),
                    "chapterTitle": ctitle,
                    "page": b.get("sourcePage"),
                    "summary": f"疑似残留 LaTeX 公式外壳：{txt[:40]}",
                })
            if is_watermark_block(txt):
                issues.append({
                    "category": "watermark",
                    "chapterID": cid,
                    "blockID": b.get("id"),
                    "chapterTitle": ctitle,
                    "page": b.get("sourcePage"),
                    "summary": f"疑似残留水印行：{txt[:30]}",
                })
        for fn in ch.get("footnotes", []):
            marker = str(fn.get("marker", ""))
            if marker and f"[[fn:{marker}]]" not in full_text:
                issues.append({
                    "category": "unanchored_footnote",
                    "chapterID": cid,
                    "chapterTitle": ctitle,
                    "summary": f"脚注 [{marker}] 尚未在正文中找到上标锚点",
                })
    return issues
