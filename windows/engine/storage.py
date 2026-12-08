#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Local persistent storage for MoYunEPUB Windows (%APPDATA%\\MoYunEPUB)."""

import json
import os
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional


DEFAULT_PADDLE_URL = "https:" + "//paddleocr.aistudio-app.com/api/v2/ocr/jobs"
DEFAULT_DEEPSEEK_URL = "https:" + "//api.deepseek.com"


def get_app_data_dir() -> Path:
    base = os.environ.get("APPDATA")
    if base:
        root = Path(base) / "MoYunEPUB"
    else:
        root = Path.home() / ".moyun_epub"
    root.mkdir(parents=True, exist_ok=True)
    (root / "projects").mkdir(exist_ok=True)
    (root / "checkpoints").mkdir(exist_ok=True)
    return root


DEFAULT_API_SETTINGS: Dict[str, Any] = {
    # Tab 0: Baidu AI Studio PaddleOCR (1:1 macOS GeminiAPIConfig)
    "paddleApiUrl": DEFAULT_PADDLE_URL,
    "paddleToken": "",
    "paddleModel": "PaddleOCR-VL-1.6",
    "paddleConcurrency": 1,
    "paddlePagesPerBatch": 10,
    "paddleBypassSystemProxy": True,
    # Tab 1: Text Polish LLM
    "llmProvider": "deepseek",
    "llmBaseUrl": DEFAULT_DEEPSEEK_URL,
    "llmApiKey": "",
    "llmModel": "deepseek-chat",
    "llmBypassSystemProxy": False,
    "llmConcurrency": 3,
    "llmPagesPerBatch": 12,
    "textPolishTokenMode": "minimalStructure",
    # 5 Polish Feature Toggles
    "enableAutoTOCSplitting": True,
    "enableOCRCorrection": True,
    "enableFootnoteExtraction": True,
    "enableKaitiDetection": True,
    "enableClutterRemoval": True,
}

DEFAULT_TYPESETTING: Dict[str, Any] = {
    "template": "academic",       # academic | novel
    "paperTheme": "paper",        # paper | sepia | night
    "fontSizePx": 16,
    "lineHeight": 1.80,
    "firstLineIndentEm": 2.0,
    "scriptMode": "original",     # original | simplified | traditional
    "isVertical": False,
    "detectFootnotes": True,
    "lockKaitiFont": True,
    "customBodyFontPath": "",
    "customKaitiFontPath": "",
}


def _read_json(path: Path, default: Any) -> Any:
    if not path.exists():
        return default
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return default


def _write_json(path: Path, data: Any) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(path)


def load_settings() -> Dict[str, Any]:
    root = get_app_data_dir()
    saved = _read_json(root / "settings.json", {})
    api = {**DEFAULT_API_SETTINGS, **saved.get("api", {})}
    if not (api.get("paddleApiUrl") or "").strip():
        api["paddleApiUrl"] = DEFAULT_PADDLE_URL
    if not (api.get("paddleModel") or "").strip():
        api["paddleModel"] = "PaddleOCR-VL-1.6"
    if not (api.get("llmBaseUrl") or "").strip():
        api["llmBaseUrl"] = DEFAULT_DEEPSEEK_URL
    ts = {**DEFAULT_TYPESETTING, **saved.get("typesetting", {})}
    return {"api": api, "typesetting": ts}


def save_settings(payload: Dict[str, Any]) -> Dict[str, Any]:
    root = get_app_data_dir()
    cur = load_settings()
    if "api" in payload:
        cur["api"].update(payload["api"])
    if "typesetting" in payload:
        cur["typesetting"].update(payload["typesetting"])
    _write_json(root / "settings.json", cur)
    return cur


def load_folders() -> List[Dict[str, Any]]:
    return _read_json(get_app_data_dir() / "folders.json", [])


def save_folders(folders: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    _write_json(get_app_data_dir() / "folders.json", folders)
    return folders


def create_folder(name: str, color: str = "teal") -> Dict[str, Any]:
    folders = load_folders()
    folder = {"id": str(uuid.uuid4()), "name": name.strip() or "新建分类", "color": color}
    folders.append(folder)
    save_folders(folders)
    return folder


def delete_folder(folder_id: str) -> None:
    folders = [f for f in load_folders() if f.get("id") != folder_id]
    save_folders(folders)
    entries = load_library()
    changed = False
    for e in entries:
        if e.get("folderID") == folder_id:
            e["folderID"] = None
            changed = True
    if changed:
        save_library(entries)


def load_library() -> List[Dict[str, Any]]:
    entries = _read_json(get_app_data_dir() / "library.json", [])
    entries.sort(key=lambda x: x.get("updatedAt", 0), reverse=True)
    return entries


def save_library(entries: List[Dict[str, Any]]) -> None:
    _write_json(get_app_data_dir() / "library.json", entries)


def save_project(project: Dict[str, Any]) -> Dict[str, Any]:
    root = get_app_data_dir()
    pid = project.get("id") or str(uuid.uuid4())
    project["id"] = pid
    now = int(time.time())
    project["updatedAt"] = now
    _write_json(root / "projects" / f"{pid}.json", project)

    entries = load_library()
    existing = next((e for e in entries if e.get("id") == pid), None)
    summary = {
        "id": pid,
        "title": project.get("title") or "未命名书籍",
        "author": project.get("author") or "佚名",
        "publisher": project.get("publisher") or "",
        "language": project.get("language") or "zh",
        "isbn": project.get("isbn") or "",
        "sourcePath": project.get("sourcePath") or "",
        "pageCount": int(project.get("pageCount") or 0),
        "chapterCount": len(project.get("chapters") or []),
        "isVertical": bool(project.get("isVertical", False)),
        "isStarred": existing.get("isStarred", False) if existing else False,
        "folderID": existing.get("folderID") if existing else None,
        "coverBase64": project.get("coverBase64") or (existing.get("coverBase64") if existing else ""),
        "description": project.get("description") or (existing.get("description") if existing else ""),
        "lastExportedEPUBPath": project.get("lastExportedEPUBPath") or (existing.get("lastExportedEPUBPath") if existing else None),
        "updatedAt": now,
    }
    if existing:
        entries = [summary if e.get("id") == pid else e for e in entries]
    else:
        entries.insert(0, summary)
    save_library(entries)
    return summary


def load_project(project_id: str) -> Optional[Dict[str, Any]]:
    path = get_app_data_dir() / "projects" / f"{project_id}.json"
    return _read_json(path, None)


def update_library_entry(project_id: str, patch: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    entries = load_library()
    updated = None
    for e in entries:
        if e.get("id") == project_id:
            e.update(patch)
            e["updatedAt"] = int(time.time())
            updated = e
            break
    if updated is not None:
        save_library(entries)
        proj = load_project(project_id)
        if proj:
            for k in ("title", "author", "publisher", "description", "coverBase64", "lastExportedEPUBPath"):
                if k in patch:
                    proj[k] = patch[k]
            _write_json(get_app_data_dir() / "projects" / f"{project_id}.json", proj)
    return updated


def delete_project(project_id: str) -> None:
    root = get_app_data_dir()
    entries = [e for e in load_library() if e.get("id") != project_id]
    save_library(entries)
    for sub in (root / "projects" / f"{project_id}.json", root / "checkpoints" / f"{project_id}.json"):
        if sub.exists():
            try:
                sub.unlink()
            except OSError:
                pass


def save_checkpoint(job_id: str, data: Dict[str, Any]) -> None:
    _write_json(get_app_data_dir() / "checkpoints" / f"{job_id}.json", data)


def load_checkpoint(job_id: str) -> Optional[Dict[str, Any]]:
    return _read_json(get_app_data_dir() / "checkpoints" / f"{job_id}.json", None)


def clear_checkpoint(job_id: str) -> None:
    p = get_app_data_dir() / "checkpoints" / f"{job_id}.json"
    if p.exists():
        try:
            p.unlink()
        except OSError:
            pass
