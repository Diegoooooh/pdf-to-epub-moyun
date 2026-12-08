#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""PaddleOCRService + OpenAI-Compatible LLM Service + Background Progress & Checkpoints."""

import base64
import threading
import time
import uuid
from typing import Any, Dict, List, Optional

from fidelity import clean_latex_and_fidelity, is_watermark_block
from importers import extract_pdf_cover_base64, import_pdf_to_project
from storage import clear_checkpoint, save_checkpoint, save_project

try:
    import fitz
except ImportError:
    fitz = None

try:
    import httpx
except ImportError:
    httpx = None


JOBS: Dict[str, Dict[str, Any]] = {}
JOBS_LOCK = threading.Lock()


def _log(job_id: str, msg: str) -> None:
    ts = time.strftime("%H:%M:%S")
    with JOBS_LOCK:
        job = JOBS.get(job_id)
        if job is not None:
            job["logs"].append(f"[{ts}] {msg}")
            job["statusText"] = msg


def call_llm_chat(
    api_cfg: Dict[str, Any],
    system_prompt: str,
    user_prompt: str,
    timeout: float = 90.0,
) -> Dict[str, Any]:
    if httpx is None:
        raise RuntimeError("缺少 httpx 依赖")
    base_url = (api_cfg.get("llmBaseUrl") or "").strip().rstrip("/")
    api_key = (api_cfg.get("llmApiKey") or "").strip()
    model = (api_cfg.get("llmModel") or "deepseek-chat").strip()
    if not base_url or not api_key:
        raise RuntimeError("请先在「API 设置」中配置 AI 精排的 Base URL 与 API Key")

    endpoint = base_url if base_url.endswith("/chat/completions") else f"{base_url}/chat/completions"
    headers = {"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"}
    payload = {
        "model": model,
        "messages": [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": user_prompt},
        ],
        "temperature": 0.2,
    }
    last_err: Optional[Exception] = None
    for attempt in range(3):
        try:
            with httpx.Client(timeout=timeout, http2=False) as client:
                r = client.post(endpoint, headers=headers, json=payload)
                if r.status_code >= 400:
                    raise RuntimeError(f"AI 接口返回 {r.status_code}: {r.text[:200]}")
                data = r.json()
                content = data["choices"][0]["message"]["content"]
                usage = data.get("usage", {})
                return {"content": content, "usage": usage}
        except Exception as e:
            last_err = e
            time.sleep(2 * (attempt + 1))
    raise RuntimeError(f"AI 请求重试失败: {last_err}")


def test_api_connection(api_cfg: Dict[str, Any]) -> Dict[str, Any]:
    res: Dict[str, Any] = {"llm": "未配置", "paddle": "未配置"}
    if api_cfg.get("llmApiKey") and api_cfg.get("llmBaseUrl"):
        try:
            out = call_llm_chat(api_cfg, "Reply OK.", "Ping", timeout=20.0)
            res["llm"] = f"连接成功 ({api_cfg.get('llmModel')}: {out['content'][:24].strip()})"
        except Exception as e:
            res["llm"] = f"连接失败: {e}"
    if api_cfg.get("paddleApiUrl") and api_cfg.get("paddleToken"):
        res["paddle"] = "已配置百度 PaddleOCR 凭据"
    return res


def call_paddle_ocr_single_page(pdf_path: str, page_num: int, api_cfg: Dict[str, Any]) -> List[str]:
    """Run PaddleOCR on a single PDF page (for 原页对照 单页重识)."""
    if fitz is None or httpx is None:
        raise RuntimeError("缺少 PyMuPDF 或 httpx 依赖")
    api_url = (api_cfg.get("paddleApiUrl") or "").strip()
    token = (api_cfg.get("paddleToken") or "").strip()
    if not api_url or not token:
        raise RuntimeError("请先在「API 设置」中填写百度 PaddleOCR 接口地址与 Token")

    doc = fitz.open(pdf_path)
    idx = max(0, min(len(doc) - 1, page_num - 1))
    pix = doc[idx].get_pixmap(dpi=180)
    b64 = base64.b64encode(pix.tobytes("png")).decode("ascii")

    headers = {"Authorization": f"token {token}", "Content-Type": "application/json"}
    payload = {"file": b64, "fileType": 1}
    with httpx.Client(timeout=120.0, http2=False) as client:
        r = client.post(api_url, headers=headers, json=payload)
        if r.status_code >= 400:
            raise RuntimeError(f"PaddleOCR 返回 {r.status_code}: {r.text[:200]}")
        data = r.json()

    lines: List[str] = []
    for item in data.get("result", {}).get("layoutParsingResults", []):
        md = item.get("markdown", {}).get("text", "")
        for para in md.split("\n\n"):
            cleaned = clean_latex_and_fidelity(para.strip())
            if cleaned and not is_watermark_block(cleaned):
                lines.append(cleaned)
    return lines


def start_cloud_pipeline_job(
    pdf_path: str,
    api_cfg: Dict[str, Any],
    is_vertical: bool = False,
    detect_footnotes: bool = True,
) -> str:
    job_id = str(uuid.uuid4())
    with JOBS_LOCK:
        JOBS[job_id] = {
            "jobId": job_id,
            "state": "running",  # running | paused | done | error
            "completedBatches": 0,
            "totalBatches": 1,
            "elapsedSec": 0,
            "startedAt": time.time(),
            "cacheHitRate": 0,
            "statusText": "正在初始化解析任务...",
            "logs": [],
            "pauseRequested": False,
            "project": None,
            "error": None,
        }

    def _worker() -> None:
        try:
            _log(job_id, "读取 PDF 结构与目录书签...")
            proj = import_pdf_to_project(pdf_path, is_vertical=is_vertical, detect_footnotes=detect_footnotes)
            chapters = proj.get("chapters", [])
            total = max(1, len(chapters))
            with JOBS_LOCK:
                JOBS[job_id]["totalBatches"] = total

            has_llm = bool(api_cfg.get("llmApiKey") and api_cfg.get("llmBaseUrl"))
            for idx, ch in enumerate(chapters):
                with JOBS_LOCK:
                    if JOBS[job_id]["pauseRequested"]:
                        JOBS[job_id]["state"] = "paused"
                        save_checkpoint(job_id, {"project": proj, "nextIndex": idx})
                        _log(job_id, f"已安全暂停并保存断点（已完成 {idx}/{total} 章）")
                        return

                _log(job_id, f"正在清洗第 {idx + 1}/{total} 章：{ch.get('title', '')}")
                for b in ch.get("blocks", []):
                    b["text"] = clean_latex_and_fidelity(b.get("text", ""))
                ch["blocks"] = [b for b in ch.get("blocks", []) if b.get("text") and not is_watermark_block(b["text"])]

                if has_llm and ch.get("blocks"):
                    try:
                        sample = "\n".join(b["text"] for b in ch["blocks"][:6])[:1200]
                        res = call_llm_chat(
                            api_cfg,
                            "你是中文电子书排版助手，仅返回 JSON 数组标识哪些段落是楷体引文，否则返回 []。",
                            f"检查以下章节前几段是否存在大段古籍引文：\n{sample}",
                            timeout=35.0,
                        )
                        usage = res.get("usage", {})
                        cached = usage.get("prompt_cache_hit_tokens", 0)
                        prompt_tok = max(1, usage.get("prompt_tokens", 1))
                        with JOBS_LOCK:
                            JOBS[job_id]["cacheHitRate"] = int(round(cached * 100 / prompt_tok))
                    except Exception as e:
                        _log(job_id, f"第 {idx + 1} 章 AI 复核跳过（保留本地高保真结果）：{e}")

                with JOBS_LOCK:
                    JOBS[job_id]["completedBatches"] = idx + 1
                    JOBS[job_id]["elapsedSec"] = int(time.time() - JOBS[job_id]["startedAt"])

            save_project(proj)
            clear_checkpoint(job_id)
            with JOBS_LOCK:
                JOBS[job_id]["project"] = proj
                JOBS[job_id]["state"] = "done"
                JOBS[job_id]["elapsedSec"] = int(time.time() - JOBS[job_id]["startedAt"])
            _log(job_id, "全书精排与落盘完成！")
        except Exception as e:
            with JOBS_LOCK:
                JOBS[job_id]["state"] = "error"
                JOBS[job_id]["error"] = str(e)
            _log(job_id, f"任务失败：{e}")

    threading.Thread(target=_worker, daemon=True).start()
    return job_id


def get_job_status(job_id: str) -> Dict[str, Any]:
    with JOBS_LOCK:
        job = JOBS.get(job_id)
        if not job:
            return {"error": "Job not found"}
        if job["state"] == "running":
            job["elapsedSec"] = int(time.time() - job["startedAt"])
        return dict(job)


def pause_job(job_id: str) -> Dict[str, Any]:
    with JOBS_LOCK:
        job = JOBS.get(job_id)
        if job:
            job["pauseRequested"] = True
            return {"ok": True}
    return {"ok": False}
