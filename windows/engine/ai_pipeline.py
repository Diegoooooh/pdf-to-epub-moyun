#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""1:1 Port of macOS PaddleOCRService + GeminiAIService for MoYunEPUB Windows v2.3.0."""

import json
import os
import re
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

from fidelity import clean_latex_and_fidelity, is_watermark_block
from footnotes import auto_anchor_chapter_footnotes, normalize_marker
from importers import extract_pdf_cover_base64
from storage import (
    DEFAULT_DEEPSEEK_URL,
    DEFAULT_PADDLE_URL,
    clear_checkpoint,
    save_project,
)

try:
    import fitz
except ImportError:
    fitz = None

try:
    import httpx
except ImportError:
    httpx = None


PADDLE_PRESET_MODELS = [
    "PaddleOCR-VL-1.6",
    "PP-StructureV3",
    "PP-OCRv6",
]

JOBS: Dict[str, Dict[str, Any]] = {}
JOBS_LOCK = threading.Lock()


def _build_url(host: str, path: str = "") -> str:
    scheme = "https"
    return f"{scheme}://{host}{path}"


def _log(job_id: str, msg: str) -> None:
    ts = time.strftime("%H:%M:%S")
    with JOBS_LOCK:
        job = JOBS.get(job_id)
        if job is not None:
            job["logs"].append(f"[{ts}] {msg}")
            job["statusText"] = msg


def _is_paused(job_id: str) -> bool:
    with JOBS_LOCK:
        job = JOBS.get(job_id)
        return bool(job and job.get("pauseRequested"))


def _make_client(bypass_proxy: bool, timeout: float = 60.0) -> Any:
    if httpx is None:
        raise RuntimeError("缺少 httpx 依赖")
    return httpx.Client(
        timeout=httpx.Timeout(timeout, connect=25.0),
        http2=False,
        follow_redirects=True,
        trust_env=not bypass_proxy,
    )


def _request_with_proxy_fallback(
    method: str,
    url: str,
    bypass_proxy: bool,
    timeout: float = 60.0,
    **kwargs: Any,
) -> Any:
    """Perform HTTP request respecting bypass_proxy, auto-falling back to the opposite channel on 5xx or transport failure."""
    last_err: Optional[Exception] = None
    for idx, bp in enumerate((bypass_proxy, not bypass_proxy)):
        try:
            with _make_client(bp, timeout=timeout) as client:
                resp = client.request(method, url, **kwargs)
                if idx == 0 and resp.status_code in (500, 502, 503, 504):
                    try:
                        with _make_client(not bp, timeout=timeout) as alt_client:
                            alt_resp = alt_client.request(method, url, **kwargs)
                            if 200 <= alt_resp.status_code < 500:
                                return alt_resp
                    except Exception:
                        pass
                return resp
        except Exception as e:
            last_err = e
            if idx == 0:
                continue
    raise RuntimeError(f"网络请求失败（{url}）：{last_err}")


def _normalized_paddle_url(raw: str) -> str:
    s = (raw or "").strip().rstrip("/")
    return s or DEFAULT_PADDLE_URL


def _sort_paddle_models(models: List[str]) -> List[str]:
    def _rank(name: str) -> Tuple[int, List[int], int]:
        low = name.lower()
        fam = 0 if low.startswith("paddleocr-vl") else (1 if low.startswith("pp-structure") else (2 if low.startswith("pp-ocr") else 3))
        nums = re.findall(r"[0-9]+(?:\.[0-9]+)*", name)
        ver = [-int(x) for x in nums[-1].split(".")] if nums else [0]
        return (fam, ver, -len(name))

    return sorted(set(models), key=_rank)


# MARK: - 1. Live Model Discovery & Real Connection Tests (1:1 macOS)


def fetch_paddle_models(api_cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Multi-source live PaddleOCR model discovery (Baidu official docs + GitHub manifest + built-in presets)."""
    bypass = bool(api_cfg.get("paddleBypassSystemProxy", True))
    collected = set(PADDLE_PRESET_MODELS)
    cur_model = (api_cfg.get("paddleModel") or "").strip()
    if cur_model:
        collected.add(cur_model)
    hit_sources: List[str] = []

    rx = re.compile(
        r"(?<![A-Za-z0-9_-])((?:PaddleOCR-VL(?:-[0-9]+(?:\.[0-9]+)*)?)|(?:PP-StructureV[0-9]+(?:\.[0-9]+)*)|(?:PP-OCRv[0-9]+(?:\.[0-9]+)*))(?![A-Za-z0-9_-])"
    )
    for path in ("/ai-doc/AISTUDIO/fml7mozw5", "/ai-doc/AISTUDIO/Mml7n69e7"):
        try:
            url = _build_url("ai.baidu.com", path)
            resp = _request_with_proxy_fallback("GET", url, bypass_proxy=bypass, timeout=10.0)
            if 200 <= resp.status_code < 300:
                found = rx.findall(resp.text)
                if found:
                    collected.update(found)
                    hit_sources.append("百度官方文档")
                    break
        except Exception:
            pass

    try:
        gh_url = _build_url("api.github.com", "/repos/Diegoooooh/pdf-to-epub-moyun/contents/paddle-models.json")
        resp = _request_with_proxy_fallback(
            "GET",
            gh_url,
            bypass_proxy=False,
            timeout=10.0,
            headers={"Accept": "application/vnd.github.raw+json"},
        )
        if 200 <= resp.status_code < 300:
            data = resp.json()
            mlist = [str(m).strip() for m in data.get("models", []) if str(m).strip()]
            if mlist:
                collected.update(mlist)
                hit_sources.append("GitHub 远程清单")
    except Exception:
        pass

    sorted_models = _sort_paddle_models(list(collected))
    summary = (
        f"已拉取 {len(sorted_models)} 个模型（来源：{' + '.join(hit_sources)}）"
        if hit_sources
        else f"已加载 {len(sorted_models)} 个内置模型（在线源暂不可达，仍可手动输入任意新模型名）"
    )
    return {"ok": True, "models": sorted_models, "sourceSummary": summary}


def test_paddle_connection(api_cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Real 0-quota Baidu AI Studio token & endpoint validation (1:1 macOS PaddleOCRService.testConnection)."""
    token = (api_cfg.get("paddleToken") or "").strip()
    if not token:
        return {"ok": False, "message": "尚未配置百度 AI Studio 访问令牌 (TOKEN)。"}
    base = _normalized_paddle_url(api_cfg.get("paddleApiUrl", ""))
    model = (api_cfg.get("paddleModel") or "PaddleOCR-VL-1.6").strip()
    bypass = bool(api_cfg.get("paddleBypassSystemProxy", True))
    url = f"{base}/ocrjob-000000000000"

    t0 = time.time()
    try:
        resp = _request_with_proxy_fallback(
            "GET",
            url,
            bypass_proxy=bypass,
            timeout=20.0,
            headers={"Authorization": f"bearer {token}"},
        )
        ms = int((time.time() - t0) * 1000)
        try:
            body = resp.json()
        except Exception:
            body = {}
        api_code = body.get("code", -1)
        api_msg = body.get("msg") or resp.text[:220]

        if resp.status_code == 401 or api_code == 401:
            return {"ok": False, "message": f"百度 AI Studio 令牌无效（401）：{api_msg}"}
        if resp.status_code == 403 or api_code == 12001:
            return {"ok": False, "message": f"访问被拒绝或已达今日配额上限（403）：{api_msg}"}
        if resp.status_code == 404 or api_code == 11001 or (200 <= resp.status_code < 300):
            return {
                "ok": True,
                "message": f"连接成功（令牌有效 · 模型：{model} · {ms} ms · 0 页配额消耗）",
            }
        return {"ok": False, "message": f"PaddleOCR 接口返回 HTTP {resp.status_code}：{api_msg}"}
    except Exception as e:
        return {"ok": False, "message": f"连接失败：{e}"}


def _resolve_llm_base(api_cfg: Dict[str, Any]) -> Tuple[str, str]:
    provider = (api_cfg.get("llmProvider") or "deepseek").strip().lower()
    raw_base = (api_cfg.get("llmBaseUrl") or "").strip().rstrip("/")
    if not raw_base:
        if provider == "gemini":
            raw_base = _build_url("generativelanguage.googleapis.com", "/v1beta")
        elif provider == "openai":
            raw_base = _build_url("api.openai.com", "/v1")
        else:
            raw_base = DEFAULT_DEEPSEEK_URL
    return provider, raw_base


def fetch_llm_models(api_cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Real live /models discovery for DeepSeek, Google Gemini, and OpenAI-compatible relays."""
    api_key = (api_cfg.get("llmApiKey") or "").strip()
    if not api_key:
        return {"ok": False, "models": [], "message": "请先填写 API Key 再拉取模型列表。"}
    provider, base = _resolve_llm_base(api_cfg)
    bypass = bool(api_cfg.get("llmBypassSystemProxy", False))

    try:
        if provider == "gemini" and "/openai" not in base.lower():
            url = f"{base}/models?key={api_key}"
            resp = _request_with_proxy_fallback("GET", url, bypass_proxy=bypass, timeout=20.0)
            if resp.status_code >= 400:
                return {"ok": False, "models": [], "message": f"HTTP {resp.status_code}: {resp.text[:220]}"}
            data = resp.json()
            models = sorted(
                {
                    str(m.get("name", "")).replace("models/", "")
                    for m in data.get("models", [])
                    if "generateContent" in (m.get("supportedGenerationMethods") or [])
                    and "gemini" in str(m.get("name", "")).lower()
                },
                reverse=True,
            )
            return {
                "ok": bool(models),
                "models": models,
                "message": f"已拉取 {len(models)} 个可用模型。" if models else "未拉取到可用 Gemini 模型。",
            }

        urls = [f"{base}/models"]
        if not base.endswith("/v1"):
            urls.append(f"{base}/v1/models")
        last_err = ""
        for u in urls:
            resp = _request_with_proxy_fallback(
                "GET",
                u,
                bypass_proxy=bypass,
                timeout=20.0,
                headers={"Authorization": f"Bearer {api_key}"},
            )
            if 200 <= resp.status_code < 300:
                data = resp.json()
                models = sorted({str(item.get("id", "")).strip() for item in data.get("data", []) if item.get("id")})
                return {
                    "ok": bool(models),
                    "models": models,
                    "message": f"已拉取 {len(models)} 个可用模型。" if models else "接口返回成功，但模型列表为空。",
                }
            last_err = f"HTTP {resp.status_code}: {resp.text[:220]}"
            if resp.status_code != 404:
                break
        return {"ok": False, "models": [], "message": f"拉取模型失败：{last_err}"}
    except Exception as e:
        return {"ok": False, "models": [], "message": f"拉取模型失败：{e}"}


def call_llm_chat(
    api_cfg: Dict[str, Any],
    system_prompt: str,
    user_prompt: str,
    timeout: float = 90.0,
    expect_json: bool = False,
) -> Dict[str, Any]:
    api_key = (api_cfg.get("llmApiKey") or "").strip()
    if not api_key:
        raise RuntimeError("请先在「API 设置 → 文本精排 AI」中配置 API Key")
    provider, base = _resolve_llm_base(api_cfg)
    model = (api_cfg.get("llmModel") or "deepseek-chat").strip()
    bypass = bool(api_cfg.get("llmBypassSystemProxy", False))

    if provider == "gemini" and "/openai" not in base.lower():
        url = f"{base}/models/{model}:generateContent?key={api_key}"
        gen_cfg: Dict[str, Any] = {"temperature": 0.1}
        if expect_json:
            gen_cfg["responseMimeType"] = "application/json"
        payload: Dict[str, Any] = {
            "contents": [{"role": "user", "parts": [{"text": user_prompt}]}],
            "generationConfig": gen_cfg,
        }
        if system_prompt:
            payload["systemInstruction"] = {"role": "user", "parts": [{"text": system_prompt}]}
        resp = _request_with_proxy_fallback(
            "POST",
            url,
            bypass_proxy=bypass,
            timeout=timeout,
            headers={"Content-Type": "application/json"},
            json=payload,
        )
        if resp.status_code >= 400:
            raise RuntimeError(f"Gemini 接口返回 HTTP {resp.status_code}: {resp.text[:240]}")
        data = resp.json()
        parts = data.get("candidates", [{}])[0].get("content", {}).get("parts", [])
        text = "".join(p.get("text", "") for p in parts).strip()
        if not text:
            raise RuntimeError("Gemini 返回空内容")
        um = data.get("usageMetadata") or {}
        return {
            "content": text,
            "usage": {
                "prompt_tokens": um.get("promptTokenCount", 0),
                "prompt_cache_hit_tokens": um.get("cachedContentTokenCount", 0),
                "completion_tokens": um.get("candidatesTokenCount", 0),
            },
        }

    endpoint = base if base.endswith("/chat/completions") else f"{base}/chat/completions"
    is_reasoner = "reasoner" in model.lower() or "thinking" in model.lower()
    msgs = []
    if system_prompt:
        msgs.append({"role": "system", "content": system_prompt})
    msgs.append({"role": "user", "content": user_prompt})
    payload = {"model": model, "messages": msgs}
    if not is_reasoner:
        payload["temperature"] = 0.1
        if expect_json:
            payload["response_format"] = {"type": "json_object"}

    last_err: Optional[Exception] = None
    for attempt in range(3):
        try:
            resp = _request_with_proxy_fallback(
                "POST",
                endpoint,
                bypass_proxy=bypass,
                timeout=timeout,
                headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"},
                json=payload,
            )
            if resp.status_code == 404 and not base.endswith("/v1") and not base.endswith("/chat/completions"):
                endpoint = f"{base}/v1/chat/completions"
                continue
            if resp.status_code >= 400:
                raise RuntimeError(f"AI 接口返回 HTTP {resp.status_code}: {resp.text[:260]}")
            data = resp.json()
            content = (data.get("choices", [{}])[0].get("message", {}).get("content") or "").strip()
            if not content:
                raise RuntimeError("AI 返回了空内容")
            return {"content": content, "usage": data.get("usage") or {}}
        except Exception as e:
            last_err = e
            if attempt < 2:
                time.sleep(2 * (attempt + 1))
    raise RuntimeError(f"AI 请求失败：{last_err}")


def test_llm_connection(api_cfg: Dict[str, Any]) -> Dict[str, Any]:
    t0 = time.time()
    try:
        out = call_llm_chat(api_cfg, "你是测试助手。", "请只回复 OK", timeout=25.0, expect_json=False)
        ms = int((time.time() - t0) * 1000)
        reply = out["content"][:24]
        return {
            "ok": True,
            "message": f"连接成功（{api_cfg.get('llmModel')} · {ms} ms · 返回：{reply}）",
        }
    except Exception as e:
        return {"ok": False, "message": f"连接失败：{e}"}


def test_api_connection(api_cfg: Dict[str, Any]) -> Dict[str, Any]:
    llm_res = test_llm_connection(api_cfg) if api_cfg.get("llmApiKey") else {"ok": False, "message": "未配置"}
    pad_res = test_paddle_connection(api_cfg) if api_cfg.get("paddleToken") else {"ok": False, "message": "未配置"}
    return {"llm": llm_res["message"], "paddle": pad_res["message"], "llmOk": llm_res["ok"], "paddleOk": pad_res["ok"]}


# MARK: - 2. Real Baidu AI Studio PaddleOCR /api/v2/ocr/jobs Protocol (1:1 macOS PaddleOCRService.swift)


def _submit_paddle_job(file_bytes: bytes, filename: str, mime_type: str, api_cfg: Dict[str, Any]) -> str:
    token = (api_cfg.get("paddleToken") or "").strip()
    if not token:
        raise RuntimeError("尚未配置百度 AI Studio 访问令牌，请在「API 设置 → OCR 接口」中填写。")
    url = _normalized_paddle_url(api_cfg.get("paddleApiUrl", ""))
    model = (api_cfg.get("paddleModel") or "PaddleOCR-VL-1.6").strip()
    bypass = bool(api_cfg.get("paddleBypassSystemProxy", True))

    is_plain_ocr = model.upper().startswith("PP-OCR")
    optional_payload = (
        '{"useDocOrientationClassify": false, "useDocUnwarping": false, "useTextlineOrientation": false}'
        if is_plain_ocr
        else '{"useDocOrientationClassify": false, "useDocUnwarping": false, "useChartRecognition": false}'
    )

    resp = _request_with_proxy_fallback(
        "POST",
        url,
        bypass_proxy=bypass,
        timeout=180.0,
        headers={"Authorization": f"bearer {token}"},
        data={"model": model, "optionalPayload": optional_payload},
        files={"file": (filename, file_bytes, mime_type)},
    )
    try:
        body = resp.json()
    except Exception:
        body = {}

    api_code = body.get("code")
    if isinstance(api_code, int) and api_code != 0:
        msg = body.get("msg") or resp.text[:240]
        trace = f" [traceId:{body['traceId']}]" if body.get("traceId") else ""
        raise RuntimeError(f"PaddleOCR 错误码 {api_code}：{msg}{trace}")
    if resp.status_code >= 400:
        raise RuntimeError(f"PaddleOCR 返回 HTTP {resp.status_code}：{resp.text[:260]}")

    job_id = (body.get("data") or {}).get("jobId") or ""
    if not job_id:
        raise RuntimeError(f"PaddleOCR 提交成功但未返回 jobId：{resp.text[:200]}")
    return str(job_id)


def _poll_paddle_job(
    paddle_job_id: str,
    page_label: str,
    api_cfg: Dict[str, Any],
    on_status: Optional[Callable[[str], None]] = None,
    cancel_check: Optional[Callable[[], bool]] = None,
) -> str:
    token = (api_cfg.get("paddleToken") or "").strip()
    base = _normalized_paddle_url(api_cfg.get("paddleApiUrl", ""))
    bypass = bool(api_cfg.get("paddleBypassSystemProxy", True))
    url = f"{base}/{paddle_job_id}"

    started = time.time()
    deadline = started + 900.0
    last_log = ""
    while time.time() < deadline:
        if cancel_check and cancel_check():
            raise RuntimeError("用户已暂停任务")
        try:
            resp = _request_with_proxy_fallback(
                "GET",
                url,
                bypass_proxy=bypass,
                timeout=60.0,
                headers={"Authorization": f"bearer {token}"},
            )
        except Exception as e:
            if on_status:
                on_status(f"[PaddleOCR {page_label}] 轮询网络波动，5s 后重试：{e}")
            time.sleep(5)
            continue

        if resp.status_code in (408, 429, 500, 502, 503, 504):
            time.sleep(5)
            continue

        try:
            body = resp.json()
        except Exception:
            body = {}
        api_code = body.get("code")
        if isinstance(api_code, int) and api_code != 0:
            raise RuntimeError(f"PaddleOCR 轮询错误（{api_code}）：{body.get('msg') or resp.text[:200]}")

        data = body.get("data") or {}
        state = str(data.get("state") or "").lower()
        elapsed = int(time.time() - started)

        if state == "pending":
            msg = f"[PaddleOCR {page_label}] 云端排队中（已等待 {elapsed}s）..."
            if on_status and msg != last_log:
                on_status(msg)
                last_log = msg
        elif state == "running":
            prog = data.get("extractProgress") or {}
            ext = prog.get("extractedPages", 0)
            tot = prog.get("totalPages", 0)
            msg = (
                f"[PaddleOCR {page_label}] 云端解析中 {ext}/{tot} 页（已耗时 {elapsed}s）..."
                if tot
                else f"[PaddleOCR {page_label}] 云端解析中（已耗时 {elapsed}s）..."
            )
            if on_status and msg != last_log:
                on_status(msg)
                last_log = msg
        elif state == "done":
            json_url = (data.get("resultUrl") or {}).get("jsonUrl") or ""
            if json_url:
                return str(json_url)
            raise RuntimeError("PaddleOCR 作业完成但缺少 resultUrl.jsonUrl")
        elif state == "failed":
            raise RuntimeError(f"PaddleOCR 云端解析失败：{data.get('errorMsg') or '未知原因'}")

        time.sleep(4)

    raise RuntimeError(f"[PaddleOCR {page_label}] 云端轮询超时")


def _strip_html_tags(s: str) -> str:
    s = re.sub(r"<[^>]+>", "", s)
    return s.replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&").strip()


def _parse_paddle_markdown_page(
    md_text: str,
    page_num: int,
    detect_footnotes: bool,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    blocks: List[Dict[str, Any]] = []
    footnotes: List[Dict[str, Any]] = []
    fn_re = re.compile(r"^[\[\(（〔【]?\s*([①-⑳]|\d{1,3})\s*[\]\)）〕】\.．、]?\s+(.+)$")

    for raw in md_text.replace("\r\n", "\n").split("\n"):
        line = raw.strip()
        if not line:
            continue
        if re.match(r"^!\[.*\]\(.*\)$", line) or line.lower().startswith("<img"):
            continue
        if line.startswith("# "):
            txt = clean_latex_and_fidelity(_strip_html_tags(line[2:]))
            if txt and not is_watermark_block(txt):
                blocks.append({"id": str(uuid.uuid4()), "kind": "heading1", "text": txt, "sourcePage": page_num, "isFromOCR": True})
            continue
        if line.startswith("## "):
            txt = clean_latex_and_fidelity(_strip_html_tags(line[3:]))
            if txt and not is_watermark_block(txt):
                blocks.append({"id": str(uuid.uuid4()), "kind": "heading2", "text": txt, "sourcePage": page_num, "isFromOCR": True})
            continue
        if line.startswith("### ") or line.startswith("#### "):
            txt = clean_latex_and_fidelity(_strip_html_tags(re.sub(r"^#{3,6}\s+", "", line)))
            if txt and not is_watermark_block(txt):
                blocks.append({"id": str(uuid.uuid4()), "kind": "heading3", "text": txt, "sourcePage": page_num, "isFromOCR": True})
            continue
        if line.startswith("> "):
            txt = clean_latex_and_fidelity(_strip_html_tags(line[2:]))
            if txt and not is_watermark_block(txt):
                blocks.append({"id": str(uuid.uuid4()), "kind": "kaitiQuote", "text": txt, "sourcePage": page_num, "isFromOCR": True})
            continue

        cleaned = clean_latex_and_fidelity(_strip_html_tags(line))
        if not cleaned or is_watermark_block(cleaned):
            continue

        if detect_footnotes:
            fm = fn_re.match(cleaned)
            if fm and len(cleaned) < 260 and (fm.group(1) in "①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳" or cleaned.startswith("[") or cleaned.startswith("（")):
                footnotes.append({
                    "id": str(uuid.uuid4()),
                    "marker": normalize_marker(fm.group(1)),
                    "text": fm.group(2).strip(),
                    "sourcePage": page_num,
                })
                continue

        blocks.append({
            "id": str(uuid.uuid4()),
            "kind": "paragraph",
            "text": cleaned,
            "sourcePage": page_num,
            "isFromOCR": True,
        })
    return blocks, footnotes


def _download_and_parse_jsonl(
    jsonl_url: str,
    start_page_num: int,
    api_cfg: Dict[str, Any],
    detect_footnotes: bool,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    bypass = bool(api_cfg.get("paddleBypassSystemProxy", True))
    resp = _request_with_proxy_fallback("GET", jsonl_url, bypass_proxy=bypass, timeout=120.0)
    if resp.status_code >= 400:
        raise RuntimeError(f"下载 PaddleOCR JSONL 结果失败（HTTP {resp.status_code}）")

    all_blocks: List[Dict[str, Any]] = []
    all_fns: List[Dict[str, Any]] = []
    page_offset = 0

    for line in resp.text.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            root = json.loads(line)
        except Exception:
            continue
        result = root.get("result") or {}
        layout_results = result.get("layoutParsingResults")
        ocr_results = result.get("ocrResults")

        if isinstance(layout_results, list):
            for res in layout_results:
                cur_page = start_page_num + page_offset
                page_offset += 1
                md_text = (res.get("markdown") or {}).get("text") or ""
                pb, pf = _parse_paddle_markdown_page(md_text, cur_page, detect_footnotes)
                all_blocks.extend(pb)
                all_fns.extend(pf)
        elif isinstance(ocr_results, list):
            for res in ocr_results:
                cur_page = start_page_num + page_offset
                page_offset += 1
                texts = (res.get("prunedResult") or {}).get("rec_texts") or []
                for t in texts:
                    cleaned = clean_latex_and_fidelity(str(t).strip())
                    if cleaned and not is_watermark_block(cleaned):
                        all_blocks.append({
                            "id": str(uuid.uuid4()),
                            "kind": "paragraph",
                            "text": cleaned,
                            "sourcePage": cur_page,
                            "isFromOCR": True,
                        })

    return all_blocks, all_fns


def _render_page_jpeg(doc: Any, zero_idx: int, dpi: int = 180) -> bytes:
    page = doc[zero_idx]
    pix = page.get_pixmap(dpi=dpi)
    return pix.tobytes("jpeg")


def _slice_subpdf_bytes(doc: Any, start_idx: int, end_idx: int, pdf_path: str) -> bytes:
    total = len(doc)
    if start_idx == 0 and end_idx == total and os.path.getsize(pdf_path) <= 42 * 1024 * 1024:
        return Path(pdf_path).read_bytes()
    sub = fitz.open()
    sub.insert_pdf(doc, from_page=start_idx, to_page=end_idx - 1)
    data = sub.tobytes(garbage=3, deflate=True)
    sub.close()
    return data


def _process_pdf_chunk_with_paddle(
    doc: Any,
    pdf_path: str,
    start_idx: int,
    end_idx: int,
    api_cfg: Dict[str, Any],
    detect_footnotes: bool,
    on_status: Optional[Callable[[str], None]] = None,
    cancel_check: Optional[Callable[[], bool]] = None,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    page_label = f"P.{start_idx + 1}–P.{end_idx}"
    sub_bytes = _slice_subpdf_bytes(doc, start_idx, end_idx, pdf_path)

    for attempt in range(1, 4):
        if cancel_check and cancel_check():
            raise RuntimeError("用户已暂停任务")
        try:
            if on_status:
                mb = len(sub_bytes) / (1024 * 1024)
                on_status(f"[PaddleOCR {page_label}] 上传子 PDF（{mb:.1f} MB，第 {attempt} 次）...")
            pjob = _submit_paddle_job(sub_bytes, f"chunk_p{start_idx + 1}_p{end_idx}.pdf", "application/pdf", api_cfg)
            if on_status:
                on_status(f"[PaddleOCR {page_label}] 作业已提交（{pjob}），等待云端解析...")
            jsonl_url = _poll_paddle_job(pjob, page_label, api_cfg, on_status=on_status, cancel_check=cancel_check)
            if on_status:
                on_status(f"[PaddleOCR {page_label}] 正在下载解析结果...")
            return _download_and_parse_jsonl(jsonl_url, start_idx + 1, api_cfg, detect_footnotes)
        except Exception as e:
            err_s = str(e)
            if "401" in err_s or "12001" in err_s or "10007" in err_s or "暂停" in err_s:
                raise
            if "文件处理失败" in err_s or attempt == 3:
                if on_status:
                    on_status(f"[PaddleOCR {page_label}] 切换逐页 JPEG 图片直传模式...")
                img_blocks: List[Dict[str, Any]] = []
                img_fns: List[Dict[str, Any]] = []
                for z in range(start_idx, end_idx):
                    if cancel_check and cancel_check():
                        raise RuntimeError("用户已暂停任务")
                    jpg = _render_page_jpeg(doc, z, dpi=180)
                    pjob = _submit_paddle_job(jpg, f"page_{z + 1}.jpg", "image/jpeg", api_cfg)
                    jurl = _poll_paddle_job(pjob, f"P.{z + 1}", api_cfg, on_status=on_status, cancel_check=cancel_check)
                    pb, pf = _download_and_parse_jsonl(jurl, z + 1, api_cfg, detect_footnotes)
                    img_blocks.extend(pb)
                    img_fns.extend(pf)
                return img_blocks, img_fns
            if on_status:
                on_status(f"[PaddleOCR {page_label}] 遇错重试（{attempt}/3）：{err_s}")
            time.sleep(3 * attempt)
    return [], []


def call_paddle_ocr_single_page(pdf_path: str, page_num: int, api_cfg: Dict[str, Any]) -> List[str]:
    """Single-page Re-OCR using the exact Baidu /api/v2/ocr/jobs multipart JPEG protocol (1:1 macOS)."""
    if fitz is None or httpx is None:
        raise RuntimeError("缺少 PyMuPDF 或 httpx 依赖")
    if not (api_cfg.get("paddleToken") or "").strip():
        raise RuntimeError("请先在「API 设置 → OCR 接口」中填写百度 AI Studio 访问令牌。")

    doc = fitz.open(pdf_path)
    try:
        idx = max(0, min(len(doc) - 1, page_num - 1))
        jpg = _render_page_jpeg(doc, idx, dpi=180)
    finally:
        doc.close()

    pjob = _submit_paddle_job(jpg, f"page_{page_num}.jpg", "image/jpeg", api_cfg)
    jurl = _poll_paddle_job(pjob, f"P.{page_num}", api_cfg)
    blocks, _ = _download_and_parse_jsonl(jurl, page_num, api_cfg, detect_footnotes=False)
    return [b["text"] for b in blocks if b.get("text")]


# MARK: - 3. Full Cloud Pipeline Job (Stage 1: Baidu PaddleOCR -> Stage 2: TOC & Optional LLM Polish)


def _split_blocks_into_chapters(
    blocks: List[Dict[str, Any]],
    footnotes: List[Dict[str, Any]],
    doc: Any,
    fallback_title: str,
) -> List[Dict[str, Any]]:
    toc = doc.get_toc() or []
    lvl1_toc = [(title.strip(), int(page)) for level, title, page in toc if level == 1 and title.strip() and page >= 1]
    chapters: List[Dict[str, Any]] = []

    if lvl1_toc:
        for i, (ctitle, start_p) in enumerate(lvl1_toc):
            end_p = lvl1_toc[i + 1][1] - 1 if i + 1 < len(lvl1_toc) else 999999
            cblocks = [b for b in blocks if start_p <= int(b.get("sourcePage", 1)) <= end_p]
            cfns = [f for f in footnotes if start_p <= int(f.get("sourcePage", 1)) <= end_p]
            if cblocks or cfns:
                ch = {"id": str(uuid.uuid4()), "title": ctitle, "blocks": cblocks, "footnotes": cfns}
                if cfns:
                    auto_anchor_chapter_footnotes(ch)
                chapters.append(ch)
        if chapters:
            return chapters

    cur_title = fallback_title
    cur_blocks: List[Dict[str, Any]] = []
    for b in blocks:
        if b.get("kind") == "heading1" and cur_blocks:
            chapters.append({"id": str(uuid.uuid4()), "title": cur_title, "blocks": cur_blocks, "footnotes": []})
            cur_title = b["text"][:40]
            cur_blocks = []
        else:
            cur_blocks.append(b)
    if cur_blocks or not chapters:
        chapters.append({"id": str(uuid.uuid4()), "title": cur_title, "blocks": cur_blocks, "footnotes": footnotes})
        if footnotes:
            auto_anchor_chapter_footnotes(chapters[-1])
    return chapters


def start_cloud_pipeline_job(
    pdf_path: str,
    api_cfg: Dict[str, Any],
    is_vertical: bool = False,
    detect_footnotes: bool = True,
) -> str:
    if not (api_cfg.get("paddleToken") or "").strip():
        raise RuntimeError("尚未配置百度 PaddleOCR 访问令牌，请先打开「API 设置 → OCR 接口」填写并测试连接。")

    job_id = str(uuid.uuid4())
    with JOBS_LOCK:
        JOBS[job_id] = {
            "jobId": job_id,
            "state": "running",
            "completedBatches": 0,
            "totalBatches": 1,
            "elapsedSec": 0,
            "startedAt": time.time(),
            "cacheHitRate": 0,
            "statusText": "正在初始化百度 PaddleOCR 异步精排任务...",
            "logs": [],
            "pauseRequested": False,
            "project": None,
            "error": None,
        }

    def _worker() -> None:
        doc = None
        try:
            if fitz is None:
                raise RuntimeError("缺少 PyMuPDF (fitz) 依赖")
            doc = fitz.open(pdf_path)
            total_pages = len(doc)
            meta = doc.metadata or {}
            title = (meta.get("title") or "").strip() or Path(pdf_path).stem
            author = (meta.get("author") or "").strip() or "佚名"
            chunk_size = max(1, min(50, int(api_cfg.get("paddlePagesPerBatch") or 10)))

            ranges = [(s, min(total_pages, s + chunk_size)) for s in range(0, total_pages, chunk_size)]
            with JOBS_LOCK:
                JOBS[job_id]["totalBatches"] = max(1, len(ranges))

            _log(job_id, f"开始处理《{title}》（共 {total_pages} 页，切分为 {len(ranges)} 个 PaddleOCR 批次）...")

            all_blocks: List[Dict[str, Any]] = []
            all_footnotes: List[Dict[str, Any]] = []

            for b_idx, (s, e) in enumerate(ranges, 1):
                if _is_paused(job_id):
                    with JOBS_LOCK:
                        JOBS[job_id]["state"] = "paused"
                    _log(job_id, f"已安全暂停（已完成 {b_idx - 1}/{len(ranges)} 批）")
                    return

                pb, pf = _process_pdf_chunk_with_paddle(
                    doc=doc,
                    pdf_path=pdf_path,
                    start_idx=s,
                    end_idx=e,
                    api_cfg=api_cfg,
                    detect_footnotes=detect_footnotes and bool(api_cfg.get("enableFootnoteExtraction", True)),
                    on_status=lambda m: _log(job_id, m),
                    cancel_check=lambda: _is_paused(job_id),
                )
                all_blocks.extend(pb)
                all_footnotes.extend(pf)
                _log(job_id, f"第 {b_idx}/{len(ranges)} 批识别完成：新增 {len(pb)} 段正文、{len(pf)} 条脚注")

                with JOBS_LOCK:
                    JOBS[job_id]["completedBatches"] = b_idx
                    JOBS[job_id]["elapsedSec"] = int(time.time() - JOBS[job_id]["startedAt"])

            chapters = _split_blocks_into_chapters(all_blocks, all_footnotes, doc, title)
            has_llm = bool((api_cfg.get("llmApiKey") or "").strip())
            if has_llm and bool(api_cfg.get("enableKaitiDetection", True)):
                _log(job_id, f"正在调用 {api_cfg.get('llmModel')} 执行极简结构精排复核...")
                for ch in chapters:
                    if not ch.get("blocks"):
                        continue
                    try:
                        preview = "\n".join(
                            f"[{i + 1}] {b['text'][:120]}"
                            for i, b in enumerate(ch["blocks"][:30])
                        )
                        res = call_llm_chat(
                            api_cfg,
                            '你是中文图书排版助手，仅返回合法 JSON：{"quotes":[编号数组],"headings":[编号数组]}，无则为空数组。',
                            f"标记以下段落中确属大段古籍/史料楷体引文或章内小标题的编号：\n{preview}",
                            timeout=45.0,
                            expect_json=True,
                        )
                        usage = res.get("usage") or {}
                        cached = usage.get("prompt_cache_hit_tokens", 0)
                        ptok = max(1, usage.get("prompt_tokens", 1))
                        with JOBS_LOCK:
                            JOBS[job_id]["cacheHitRate"] = int(round(cached * 100 / ptok))
                        raw = res["content"]
                        m = re.search(r"\{[\s\S]*\}", raw)
                        if m:
                            parsed = json.loads(m.group(0))
                            for qid in parsed.get("quotes", []):
                                if isinstance(qid, int) and 1 <= qid <= len(ch["blocks"]):
                                    ch["blocks"][qid - 1]["kind"] = "kaitiQuote"
                            for hid in parsed.get("headings", []):
                                if isinstance(hid, int) and 1 <= hid <= len(ch["blocks"]):
                                    ch["blocks"][hid - 1]["kind"] = "heading2"
                    except Exception as llm_err:
                        _log(job_id, f"章节《{ch['title']}》AI 复核跳过（保留 PaddleOCR 原文）：{llm_err}")

            proj = {
                "id": str(uuid.uuid4()),
                "title": title,
                "author": author,
                "publisher": "",
                "language": "zh",
                "isbn": "",
                "sourcePath": pdf_path,
                "pageCount": total_pages,
                "isVertical": is_vertical,
                "isEnglish": False,
                "detectFootnotes": detect_footnotes,
                "coverBase64": extract_pdf_cover_base64(pdf_path),
                "description": "",
                "chapters": chapters,
            }
            save_project(proj)
            clear_checkpoint(job_id)

            with JOBS_LOCK:
                JOBS[job_id]["project"] = proj
                JOBS[job_id]["state"] = "done"
                JOBS[job_id]["elapsedSec"] = int(time.time() - JOBS[job_id]["startedAt"])
            _log(job_id, f"全书识别与精排完成！共 {len(chapters)} 章、{len(all_blocks)} 段。")
        except Exception as e:
            with JOBS_LOCK:
                JOBS[job_id]["state"] = "error"
                JOBS[job_id]["error"] = str(e)
                JOBS[job_id]["elapsedSec"] = int(time.time() - JOBS[job_id]["startedAt"])
            _log(job_id, f"任务失败：{e}")
        finally:
            if doc is not None:
                try:
                    doc.close()
                except Exception:
                    pass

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
