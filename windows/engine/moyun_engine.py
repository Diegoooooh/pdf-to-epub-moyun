#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MoYunEPUB Windows Engine HTTP Server (v2.3.0)."""

import argparse
import json
import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict

from ai_pipeline import (
    call_paddle_ocr_single_page,
    fetch_llm_models,
    fetch_paddle_models,
    get_job_status,
    pause_job,
    start_cloud_pipeline_job,
    test_api_connection,
    test_llm_connection,
    test_paddle_connection,
)
from epub_builder import export_project_to_epub, resolve_fonts_dir
from fidelity import (
    clean_latex_and_fidelity,
    detect_clutter_candidates,
    remove_clutter_patterns,
    run_quality_check,
)
from footnotes import (
    auto_anchor_chapter_footnotes,
    convert_block_to_footnote,
    renumber_chapter_footnotes,
)
from importers import import_epub_to_project, import_pdf_to_project, render_pdf_page_png_base64
from storage import (
    create_folder,
    delete_folder,
    delete_project,
    load_folders,
    load_library,
    load_project,
    load_settings,
    save_project,
    save_settings,
    update_library_entry,
)
from toc_engine import export_project_toc_outline, resplit_project_by_toc_outline
from workbench_chat import run_workbench_ai_chat

ENGINE_VERSION = "2.3.0"
FONTS_DIR = Path("src-tauri/resources/fonts")

_UPDATER_LOCK = threading.Lock()
_UPDATER_STATE: Dict[str, Any] = {
    "state": "idle",       # idle | downloading | launching | error
    "percent": 0,
    "downloadedMB": 0.0,
    "totalMB": 0.0,
    "filePath": "",
    "error": "",
}


def _download_and_launch_installer(download_url: str, asset_name: str) -> None:
    import httpx

    with _UPDATER_LOCK:
        _UPDATER_STATE.update({
            "state": "downloading",
            "percent": 0,
            "downloadedMB": 0.0,
            "totalMB": 0.0,
            "filePath": "",
            "error": "",
        })

    safe_name = os.path.basename(asset_name or "MoYunEPUB-Setup-Latest.exe")
    if not safe_name.lower().endswith(".exe"):
        safe_name += ".exe"
    target_dir = Path(tempfile.gettempdir()) / "MoYunEPUB-Update"
    target_dir.mkdir(parents=True, exist_ok=True)
    target_path = target_dir / safe_name

    try:
        with httpx.Client(follow_redirects=True, timeout=httpx.Timeout(30.0, read=120.0)) as client:
            with client.stream("GET", download_url) as resp:
                resp.raise_for_status()
                total = int(resp.headers.get("Content-Length") or 0)
                downloaded = 0
                with open(target_path, "wb") as f:
                    for chunk in resp.iter_bytes(chunk_size=131072):
                        if not chunk:
                            continue
                        f.write(chunk)
                        downloaded += len(chunk)
                        pct = int(min(99, (downloaded * 100) / total)) if total > 0 else 0
                        with _UPDATER_LOCK:
                            _UPDATER_STATE["percent"] = pct
                            _UPDATER_STATE["downloadedMB"] = round(downloaded / (1024 * 1024), 2)
                            _UPDATER_STATE["totalMB"] = round(total / (1024 * 1024), 2) if total > 0 else 0.0

        # Verify PE header ('MZ') and non-trivial file size
        if not target_path.exists() or target_path.stat().st_size < 1024 * 512:
            raise RuntimeError("下载的安装包不完整，请重试或改用浏览器下载。")
        with open(target_path, "rb") as vf:
            if vf.read(2) != b"MZ":
                raise RuntimeError("下载文件校验失败（非有效 Windows 安装程序）。")

        with _UPDATER_LOCK:
            _UPDATER_STATE["percent"] = 100
            _UPDATER_STATE["filePath"] = str(target_path)
            _UPDATER_STATE["state"] = "launching"

        if sys.platform == "win32":
            os.startfile(str(target_path))  # type: ignore[attr-defined]
        else:
            subprocess.Popen([str(target_path)], start_new_session=True)
    except Exception as e:
        with _UPDATER_LOCK:
            _UPDATER_STATE["state"] = "error"
            _UPDATER_STATE["error"] = str(e)


class EngineHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args: Any) -> None:
        pass

    def _send_json(self, code: int, payload: Any) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self) -> None:
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()

    def do_GET(self) -> None:
        if self.path in ("/health", "/api/health"):
            self._send_json(200, {
                "status": "ok",
                "version": ENGINE_VERSION,
                "fontsDir": str(FONTS_DIR),
            })
        elif self.path == "/api/bootstrap":
            self._send_json(200, {
                "settings": load_settings(),
                "folders": load_folders(),
                "library": load_library(),
            })
        elif self.path == "/api/updater/status":
            with _UPDATER_LOCK:
                self._send_json(200, dict(_UPDATER_STATE))
        elif self.path.startswith("/api/job/"):
            job_id = self.path.split("/api/job/", 1)[1]
            self._send_json(200, get_job_status(job_id))
        else:
            self._send_json(404, {"error": "Not found"})

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            data = json.loads(raw.decode("utf-8"))
        except Exception as e:
            self._send_json(400, {"error": f"Invalid JSON: {e}"})
            return

        try:
            p = self.path
            if p == "/api/settings/save":
                self._send_json(200, save_settings(data))
            elif p == "/api/settings/test":
                self._send_json(200, test_api_connection(data.get("api", {})))
            elif p == "/api/settings/fetch_paddle_models":
                self._send_json(200, fetch_paddle_models(data.get("api", {})))
            elif p == "/api/settings/test_paddle":
                self._send_json(200, test_paddle_connection(data.get("api", {})))
            elif p == "/api/settings/fetch_llm_models":
                self._send_json(200, fetch_llm_models(data.get("api", {})))
            elif p == "/api/settings/test_llm":
                self._send_json(200, test_llm_connection(data.get("api", {})))
            elif p == "/api/folders/create":
                self._send_json(200, create_folder(data.get("name", ""), data.get("color", "teal")))
            elif p == "/api/folders/delete":
                delete_folder(data["id"])
                self._send_json(200, {"ok": True})
            elif p == "/api/library/load_project":
                proj = load_project(data["id"])
                if not proj:
                    self._send_json(404, {"error": "项目不存在"})
                else:
                    self._send_json(200, proj)
            elif p == "/api/library/save_project":
                self._send_json(200, save_project(data["project"]))
            elif p == "/api/library/update_entry":
                self._send_json(200, update_library_entry(data["id"], data.get("patch", {})) or {})
            elif p == "/api/library/delete_project":
                delete_project(data["id"])
                self._send_json(200, {"ok": True})
            elif p == "/api/import_pdf":
                proj = import_pdf_to_project(
                    data["path"],
                    is_vertical=bool(data.get("isVertical", False)),
                    detect_footnotes=bool(data.get("detectFootnotes", True)),
                )
                save_project(proj)
                self._send_json(200, proj)
            elif p == "/api/import_pdf_cloud":
                cfg = load_settings()["api"]
                job_id = start_cloud_pipeline_job(
                    data["path"],
                    cfg,
                    is_vertical=bool(data.get("isVertical", False)),
                    detect_footnotes=bool(data.get("detectFootnotes", True)),
                )
                self._send_json(200, {"jobId": job_id})
            elif p == "/api/job/pause":
                self._send_json(200, pause_job(data["jobId"]))
            elif p == "/api/import_epub":
                proj = import_epub_to_project(data["path"], is_vertical=bool(data.get("isVertical", False)))
                save_project(proj)
                self._send_json(200, proj)
            elif p == "/api/page_image":
                b64 = render_pdf_page_png_base64(data["path"], int(data.get("page", 1)), int(data.get("dpi", 135)))
                self._send_json(200, {"pngBase64": b64})
            elif p == "/api/page_ocr":
                cfg = load_settings()["api"]
                lines = call_paddle_ocr_single_page(data["path"], int(data.get("page", 1)), cfg)
                self._send_json(200, {"lines": lines})
            elif p == "/api/clean_text":
                self._send_json(200, {"text": clean_latex_and_fidelity(data.get("text", ""))})
            elif p == "/api/toc/export_outline":
                self._send_json(200, {"outline": export_project_toc_outline(data["project"])})
            elif p == "/api/toc/resplit":
                self._send_json(200, resplit_project_by_toc_outline(data["project"], data.get("outline", "")))
            elif p == "/api/clutter/detect":
                self._send_json(200, {"candidates": detect_clutter_candidates(data["project"])})
            elif p == "/api/clutter/remove":
                proj, removed = remove_clutter_patterns(data["project"], data.get("patterns", []))
                self._send_json(200, {"project": proj, "removed": removed})
            elif p == "/api/quality/check":
                self._send_json(200, {"issues": run_quality_check(data["project"])})
            elif p == "/api/footnotes/renumber":
                self._send_json(200, renumber_chapter_footnotes(data["chapter"]))
            elif p == "/api/footnotes/auto_anchor":
                self._send_json(200, auto_anchor_chapter_footnotes(data["chapter"]))
            elif p == "/api/footnotes/from_block":
                self._send_json(200, convert_block_to_footnote(data["chapter"], data["blockID"]))
            elif p == "/api/workbench_chat":
                cfg = load_settings()["api"]
                res = run_workbench_ai_chat(
                    cfg,
                    data.get("instruction", ""),
                    data.get("scope", "chapter"),
                    data["chapter"],
                    data.get("selectedBlockID", ""),
                )
                self._send_json(200, res)
            elif p == "/api/export_epub":
                ts = data.get("typesetting") or load_settings()["typesetting"]
                res = export_project_to_epub(data["project"], ts, FONTS_DIR, data["outputPath"])
                if data["project"].get("id"):
                    update_library_entry(data["project"]["id"], {"lastExportedEPUBPath": data["outputPath"]})
                self._send_json(200, res)
            elif p == "/api/updater/download_and_launch":
                url = data.get("downloadUrl", "").strip()
                asset_name = data.get("assetName", "MoYunEPUB-Setup.exe")
                if not url:
                    self._send_json(400, {"error": "缺少下载链接"})
                    return
                t = threading.Thread(
                    target=_download_and_launch_installer,
                    args=(url, asset_name),
                    daemon=True,
                )
                t.start()
                self._send_json(200, {"ok": True})
            else:
                self._send_json(404, {"error": "Unknown endpoint"})
        except Exception as e:
            self._send_json(500, {"error": str(e)})


def main() -> None:
    global FONTS_DIR
    parser = argparse.ArgumentParser(description="MoYunEPUB Windows Engine")
    parser.add_argument("--port", type=int, default=18421)
    parser.add_argument("--fonts-dir", type=str, default="src-tauri/resources/fonts")
    args = parser.parse_args()
    FONTS_DIR = resolve_fonts_dir(Path(args.fonts_dir))

    server = ThreadingHTTPServer(("localhost", args.port), EngineHandler)
    print(f"MoYunEPUB Engine v{ENGINE_VERSION} listening on port {args.port} (fonts: {FONTS_DIR})", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
