#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""AIWorkbenchChatService: 4-scope AI editing chat (selection / chapter / book_toc / book_body)."""

import json
import re
from typing import Any, Dict, List

from ai_pipeline import call_llm_chat
from fidelity import clean_latex_and_fidelity


def run_workbench_ai_chat(
    api_cfg: Dict[str, Any],
    instruction: str,
    scope: str,
    chapter: Dict[str, Any],
    selected_block_id: str = "",
) -> Dict[str, Any]:
    blocks: List[Dict[str, Any]] = chapter.get("blocks", [])
    if scope == "selection" and selected_block_id:
        target_blocks = [b for b in blocks if b.get("id") == selected_block_id]
    else:
        target_blocks = blocks[:25]

    payload_items = [
        {"id": b["id"], "kind": b.get("kind", "paragraph"), "text": b.get("text", "")}
        for b in target_blocks
    ]
    sys_prompt = (
        "你是墨韵EPUB 专业排版助手。请严格按用户要求修改给定的段落列表，"
        "并仅返回 JSON：{\"reply\":\"简短中文说明\",\"edits\":[{\"id\":\"...\",\"kind\":\"paragraph|heading2|heading3|kaitiQuote|kaitiLetter\",\"text\":\"...\"}]}。"
    )
    user_prompt = f"作用范围：{scope}\n用户指令：{instruction}\n段落数据：\n{json.dumps(payload_items, ensure_ascii=False)}"
    out = call_llm_chat(api_cfg, sys_prompt, user_prompt, timeout=60.0)
    raw = out["content"]
    m = re.search(r"\{.*\}", raw, re.S)
    if not m:
        return {"reply": raw.strip(), "edits": []}
    try:
        parsed = json.loads(m.group(0))
        edits = []
        for e in parsed.get("edits", []):
            if "id" in e:
                edits.append({
                    "id": e["id"],
                    "kind": e.get("kind"),
                    "text": clean_latex_and_fidelity(e.get("text", "")) if "text" in e else None,
                })
        return {"reply": parsed.get("reply", "已完成 AI 修改。"), "edits": edits}
    except Exception:
        return {"reply": raw.strip(), "edits": []}
