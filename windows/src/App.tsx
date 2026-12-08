import React, { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { open, save } from "@tauri-apps/plugin-dialog";
import {
  CheckCircle2,
  Download,
  Eraser,
  Home,
  KeyRound,
  Redo2,
  RefreshCw,
  Search,
  SlidersHorizontal,
  Undo2
} from "lucide-react";
import {
  APISettings,
  AppSettings,
  BlockKind,
  BookFolder,
  BookProject,
  ClutterCandidate,
  ContentBlock,
  LibraryEntry,
  PipelineJobStatus,
  QualityIssue,
  TypesettingSettings,
  UpdateInfo
} from "./types";
import { engineGet, enginePost } from "./utils/api";
import { LaunchSplash } from "./components/LaunchSplash";
import { WelcomeLibrary } from "./components/WelcomeLibrary";
import { LeftSidebar } from "./components/LeftSidebar";
import { CenterEditor } from "./components/CenterEditor";
import { RightKindlePreview } from "./components/RightKindlePreview";
import { APISettingsModal } from "./components/APISettingsModal";
import { TypesettingModal } from "./components/TypesettingModal";
import {
  ClutterCleanupModal,
  GlobalFindReplaceModal,
  ProgressModal,
  QualityCheckModal,
  TOCResplitModal,
  UpdateModal
} from "./components/WorkbenchModals";

const DEFAULT_SETTINGS: AppSettings = {
  api: {
    paddleApiUrl: "",
    paddleToken: "",
    paddleModel: "PaddleOCR-VL-1.6",
    paddleConcurrency: 1,
    paddlePagesPerBatch: 10,
    paddleBypassSystemProxy: true,
    llmProvider: "deepseek",
    llmBaseUrl: "",
    llmApiKey: "",
    llmModel: "deepseek-chat",
    llmBypassSystemProxy: false,
    llmConcurrency: 3,
    llmPagesPerBatch: 12,
    textPolishTokenMode: "minimalStructure",
    enableAutoTOCSplitting: true,
    enableOCRCorrection: true,
    enableFootnoteExtraction: true,
    enableKaitiDetection: true,
    enableClutterRemoval: true
  },
  typesetting: {
    template: "academic",
    paperTheme: "paper",
    fontSizePx: 16,
    lineHeight: 1.8,
    firstLineIndentEm: 2.0,
    scriptMode: "original",
    isVertical: false,
    detectFootnotes: true,
    lockKaitiFont: true,
    customBodyFontPath: "",
    customKaitiFontPath: ""
  }
};

function compareSemver(a: string, b: string): number {
  const pa = a.replace(/^v/i, "").split(".").map((n) => parseInt(n, 10) || 0);
  const pb = b.replace(/^v/i, "").split(".").map((n) => parseInt(n, 10) || 0);
  for (let i = 0; i < 3; i++) {
    if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) - (pb[i] || 0);
  }
  return 0;
}

export default function App() {
  const [engineBase, setEngineBase] = useState("http://localhost:18421");
  const [currentVersion, setCurrentVersion] = useState("2.3.0");
  const [settings, setSettings] = useState<AppSettings>(DEFAULT_SETTINGS);
  const [library, setLibrary] = useState<LibraryEntry[]>([]);
  const [folders, setFolders] = useState<BookFolder[]>([]);

  const [project, setProject] = useState<BookProject | null>(null);
  const [undoStack, setUndoStack] = useState<BookProject[]>([]);
  const [redoStack, setRedoStack] = useState<BookProject[]>([]);
  const [chapterIdx, setChapterIdx] = useState(0);
  const [selectedBlockID, setSelectedBlockID] = useState<string | null>(null);
  const [leftTab, setLeftTab] = useState<"toc" | "page">("toc");
  const [pagePreviewB64, setPagePreviewB64] = useState("");
  const [currentPageNum, setCurrentPageNum] = useState(1);
  const [statusMsg, setStatusMsg] = useState("");

  // Modals
  const [showAPIModal, setShowAPIModal] = useState(false);
  const [showTypesettingModal, setShowTypesettingModal] = useState(false);
  const [showFindModal, setShowFindModal] = useState(false);
  const [qualityIssues, setQualityIssues] = useState<QualityIssue[] | null>(null);
  const [clutterCandidates, setClutterCandidates] = useState<ClutterCandidate[] | null>(null);
  const [tocOutlineDraft, setTocOutlineDraft] = useState<string | null>(null);
  const [activeJob, setActiveJob] = useState<PipelineJobStatus | null>(null);
  const [updateInfo, setUpdateInfo] = useState<UpdateInfo | null>(null);

  async function refreshBootstrap(base = engineBase) {
    for (let attempt = 0; attempt < 8; attempt++) {
      try {
        const boot = await engineGet<{
          settings: AppSettings;
          folders: BookFolder[];
          library: LibraryEntry[];
        }>(base, "/api/bootstrap");
        setSettings(boot.settings);
        setFolders(boot.folders);
        setLibrary(boot.library);
        return;
      } catch {
        await new Promise((r) => setTimeout(r, 450));
      }
    }
  }

  useEffect(() => {
    invoke<{ current_version: string; engine_port: number }>("get_app_info")
      .then((info) => {
        const base = `http://localhost:${info.engine_port}`;
        setCurrentVersion(info.current_version);
        setEngineBase(base);
        refreshBootstrap(base);
      })
      .catch(() => refreshBootstrap());

    const t = setTimeout(() => handleCheckUpdate(true), 2400);
    return () => clearTimeout(t);
  }, []);

  // Global Ctrl+Z / Ctrl+Y Undo & Redo (outside native text editing)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (!(e.ctrlKey || e.metaKey)) return;
      const tag = (e.target as HTMLElement | null)?.tagName;
      if (tag === "INPUT" || tag === "TEXTAREA") return;
      if (e.key.toLowerCase() === "z" && !e.shiftKey) {
        e.preventDefault();
        handleUndo();
      } else if (e.key.toLowerCase() === "y" || (e.key.toLowerCase() === "z" && e.shiftKey)) {
        e.preventDefault();
        handleRedo();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [undoStack, redoStack, project]);

  // Poll active cloud pipeline job
  useEffect(() => {
    if (!activeJob || activeJob.state !== "running") return;
    const timer = setInterval(async () => {
      try {
        const st = await engineGet<PipelineJobStatus>(engineBase, `/api/job/${activeJob.jobId}`);
        setActiveJob(st);
        if (st.state === "done" && st.project) {
          setProject(st.project);
          setChapterIdx(0);
          refreshBootstrap();
        }
      } catch {}
    }, 900);
    return () => clearInterval(timer);
  }, [activeJob, engineBase]);

  async function handleCheckUpdate(silent = false) {
    try {
      const cfgResp = await fetch("/update-config.json");
      const cfg = await cfgResp.json();
      const owner = cfg.repoOwner || "Diegoooooh";
      const repo = cfg.repoName || "pdf-to-epub-moyun";
      const apiUrl = ["https://api.", "github.com/repos/", owner, "/", repo, "/releases/latest"].join("");
      const releasePage = ["https://", "github.com/", owner, "/", repo, "/releases/latest"].join("");
      const resp = await fetch(apiUrl, { headers: { Accept: "application/vnd.github+json" } });
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      const data = await resp.json();
      const latestTag: string = data.tag_name || `v${currentVersion}`;
      const exeAsset = (data.assets || []).find((a: { name?: string }) =>
        (a.name || "").toLowerCase().endsWith(".exe")
      );
      const skippedVer = localStorage.getItem("moyun_skipped_version") || "";
      if (compareSemver(latestTag, currentVersion) > 0) {
        if (silent && skippedVer === latestTag) return;
        setUpdateInfo({
          has_update: true,
          current_version: currentVersion,
          latest_version: latestTag,
          release_notes: data.body || "包含稳定性与排版体验优化。",
          download_url: exeAsset?.browser_download_url || data.html_url || releasePage,
          release_page_url: data.html_url || releasePage,
          asset_name: exeAsset?.name || ""
        });
      } else if (!silent) {
        setStatusMsg(`当前已是最新版本 v${currentVersion}`);
      }
    } catch (err) {
      if (!silent) setStatusMsg(`检查更新失败：${String(err)}`);
    }
  }

  function commitProject(next: BookProject) {
    if (project) {
      setUndoStack((prev) => [...prev.slice(-49), project]);
      setRedoStack([]);
    }
    setProject(next);
    enginePost(engineBase, "/api/library/save_project", { project: next })
      .then(() => refreshBootstrap())
      .catch(() => {});
  }

  function handleUndo() {
    if (undoStack.length === 0 || !project) return;
    const prev = undoStack[undoStack.length - 1];
    setUndoStack((s) => s.slice(0, -1));
    setRedoStack((s) => [...s, project]);
    setProject(prev);
  }

  function handleRedo() {
    if (redoStack.length === 0 || !project) return;
    const next = redoStack[redoStack.length - 1];
    setRedoStack((s) => s.slice(0, -1));
    setUndoStack((s) => [...s, project]);
    setProject(next);
  }

  async function saveAPISettings(api: APISettings) {
    const updated = await enginePost<AppSettings>(engineBase, "/api/settings/save", { api });
    setSettings(updated);
    setStatusMsg("API 配置已保存至本机");
  }

  async function updateTypesetting(patch: Partial<TypesettingSettings>) {
    const merged = { ...settings.typesetting, ...patch };
    const updated = await enginePost<AppSettings>(engineBase, "/api/settings/save", {
      typesetting: merged
    });
    setSettings(updated);
  }

  async function handleImportPDF(cloudMode: boolean) {
    try {
      const selected = await open({
        multiple: false,
        filters: [{ name: "PDF 文档", extensions: ["pdf"] }]
      });
      if (!selected || Array.isArray(selected)) return;
      if (cloudMode) {
        if (!settings.api.paddleToken.trim()) {
          setShowAPIModal(true);
          setStatusMsg("请先在「API 设置 → OCR 接口」填写百度 PaddleOCR 访问令牌");
          return;
        }
        const res = await enginePost<{ jobId: string }>(engineBase, "/api/import_pdf_cloud", {
          path: selected,
          isVertical: settings.typesetting.isVertical,
          detectFootnotes: settings.typesetting.detectFootnotes
        });
        const st = await engineGet<PipelineJobStatus>(engineBase, `/api/job/${res.jobId}`);
        setActiveJob(st);
      } else {
        setStatusMsg("正在纯离线解析 PDF 并清洗数学符号与水印...");
        const proj = await enginePost<BookProject>(engineBase, "/api/import_pdf", {
          path: selected,
          isVertical: settings.typesetting.isVertical,
          detectFootnotes: settings.typesetting.detectFootnotes
        });
        setProject(proj);
        setChapterIdx(0);
        setUndoStack([]);
        setRedoStack([]);
        setPagePreviewB64("");
        setCurrentPageNum(1);
        refreshBootstrap();
        const totalBlks = proj.chapters.reduce((acc, c) => acc + c.blocks.length, 0);
        setStatusMsg(
          totalBlks === 0
            ? "纯离线未提取到文字层（疑似扫描版 PDF），请返回首页点击「云端 PaddleOCR + AI 精排」导入"
            : `离线导入完成：共 ${proj.chapters.length} 章，${totalBlks} 段`
        );
      }
    } catch (err) {
      setStatusMsg(`导入失败：${String(err)}`);
    }
  }

  async function handleImportEPUB() {
    try {
      const selected = await open({
        multiple: false,
        filters: [{ name: "EPUB 电子书", extensions: ["epub"] }]
      });
      if (!selected || Array.isArray(selected)) return;
      setStatusMsg("正在以多编码探测导入 EPUB...");
      const proj = await enginePost<BookProject>(engineBase, "/api/import_epub", {
        path: selected,
        isVertical: settings.typesetting.isVertical
      });
      setProject(proj);
      setChapterIdx(0);
      setUndoStack([]);
      setRedoStack([]);
      refreshBootstrap();
      setStatusMsg(`导入完成：共 ${proj.chapters.length} 章`);
    } catch (err) {
      setStatusMsg(`导入失败：${String(err)}`);
    }
  }

  async function handleOpenSavedProject(id: string) {
    try {
      const proj = await enginePost<BookProject>(engineBase, "/api/library/load_project", { id });
      setProject(proj);
      setChapterIdx(0);
      setUndoStack([]);
      setRedoStack([]);
    } catch (err) {
      setStatusMsg(`打开书库工程失败：${String(err)}`);
    }
  }

  async function handleExportEPUB() {
    if (!project) return;
    try {
      const outPath = await save({
        defaultPath: `${project.title}.epub`,
        filters: [{ name: "EPUB 3.0 电子书", extensions: ["epub"] }]
      });
      if (!outPath) return;
      setStatusMsg("正在裁剪字体子集并导出 EPUB 3.0...");
      const res = await enginePost<{ ok: boolean; path: string; rareFallbackEmbedded: boolean }>(
        engineBase,
        "/api/export_epub",
        { project, typesetting: settings.typesetting, outputPath: outPath }
      );
      refreshBootstrap();
      setStatusMsg(
        `导出成功：${res.path}${res.rareFallbackEmbedded ? "（已自动嵌入补字子集）" : ""}`
      );
    } catch (err) {
      setStatusMsg(`导出失败：${String(err)}`);
    }
  }

  async function loadPagePreview(pageNum: number) {
    setCurrentPageNum(pageNum);
    if (!project || !project.sourcePath.toLowerCase().endsWith(".pdf")) return;
    try {
      const res = await enginePost<{ pngBase64: string }>(engineBase, "/api/page_image", {
        path: project.sourcePath,
        page: pageNum
      });
      if (res.pngBase64) setPagePreviewB64(res.pngBase64);
    } catch {}
  }

  const currentChapter = project?.chapters[chapterIdx] ?? null;

  return (
    <div className="app-shell">
      <LaunchSplash />

      {/* Win11 Fluent Top Command Bar */}
      <header className="topbar">
        <div className="brand-row">
          {project && (
            <button
              className="icon-btn"
              title="返回书库启动页"
              onClick={() => setProject(null)}
            >
              <Home size={15} />
            </button>
          )}
          <img src="/assets/logo-light.png" alt="Logo" />
          <span>墨韵EPUB</span>
          <span className="ver-tag">v{currentVersion}</span>
          <button className="icon-btn" title="API 与云端设置" onClick={() => setShowAPIModal(true)}>
            <KeyRound size={15} />
          </button>
          {statusMsg && (
            <span
              className="status-inline"
              title={statusMsg}
              style={{ cursor: "pointer", userSelect: "text" }}
              onClick={() => {
                navigator.clipboard?.writeText(statusMsg).catch(() => {});
                window.alert(statusMsg);
              }}
            >
              {statusMsg}
            </span>
          )}
        </div>

        <div className="topbar-actions">
          {project && (
            <>
              <button className="icon-btn" onClick={handleUndo} disabled={undoStack.length === 0} title="撤回">
                <Undo2 size={15} />
              </button>
              <button className="icon-btn" onClick={handleRedo} disabled={redoStack.length === 0} title="重做">
                <Redo2 size={15} />
              </button>
              <button className="btn btn-sm" onClick={() => setShowFindModal(true)} title="全局查找替换">
                <Search size={13} /> 查找替换
              </button>
              <button
                className="btn btn-sm"
                onClick={async () => {
                  const res = await enginePost<{ candidates: ClutterCandidate[] }>(
                    engineBase,
                    "/api/clutter/detect",
                    { project }
                  );
                  setClutterCandidates(res.candidates);
                }}
              >
                <Eraser size={13} /> 清杂项
              </button>
              <button
                className="btn btn-sm"
                onClick={async () => {
                  const res = await enginePost<{ issues: QualityIssue[] }>(
                    engineBase,
                    "/api/quality/check",
                    { project }
                  );
                  setQualityIssues(res.issues);
                }}
              >
                <CheckCircle2 size={13} /> 质检
              </button>
              <button className="btn btn-sm" onClick={() => setShowTypesettingModal(true)}>
                <SlidersHorizontal size={13} /> 排版设置
              </button>
              <button className="btn btn-primary btn-sm" onClick={handleExportEPUB}>
                <Download size={13} /> 导出 EPUB 3
              </button>
            </>
          )}
          <button className="btn btn-sm" onClick={() => handleCheckUpdate(false)}>
            <RefreshCw size={13} /> 检查更新
          </button>
        </div>
      </header>

      {!project || !currentChapter ? (
        <WelcomeLibrary
          library={library}
          folders={folders}
          apiSettings={settings.api}
          typesetting={settings.typesetting}
          onUpdateTypesetting={updateTypesetting}
          onImportPDF={handleImportPDF}
          onImportEPUB={handleImportEPUB}
          onOpenProject={handleOpenSavedProject}
          onDeleteProject={async (id) => {
            await enginePost(engineBase, "/api/library/delete_project", { id });
            refreshBootstrap();
          }}
          onUpdateEntry={async (id, patch) => {
            await enginePost(engineBase, "/api/library/update_entry", { id, patch });
            refreshBootstrap();
          }}
          onCreateFolder={async (name, color) => {
            await enginePost(engineBase, "/api/folders/create", { name, color });
            refreshBootstrap();
          }}
          onDeleteFolder={async (id) => {
            await enginePost(engineBase, "/api/folders/delete", { id });
            refreshBootstrap();
          }}
          onOpenAPISettings={() => setShowAPIModal(true)}
        />
      ) : (
        <div className="workbench">
          <LeftSidebar
            project={project}
            chapterIdx={chapterIdx}
            leftTab={leftTab}
            onChangeLeftTab={setLeftTab}
            onSelectChapter={(idx) => setChapterIdx(idx)}
            onSelectBlock={(bid) => setSelectedBlockID(bid)}
            onUpdateProjectMeta={(patch) => commitProject({ ...project, ...patch })}
            onOpenTOCResplit={async () => {
              const res = await enginePost<{ outline: string }>(
                engineBase,
                "/api/toc/export_outline",
                { project }
              );
              setTocOutlineDraft(res.outline);
            }}
            pagePreviewB64={pagePreviewB64}
            currentPageNum={currentPageNum}
            onChangePageNum={(pno) => loadPagePreview(pno)}
            onReOCRSinglePage={async (pno) => {
              try {
                setStatusMsg(`正在调用 PaddleOCR 重识第 ${pno} 页...`);
                const res = await enginePost<{ lines: string[] }>(engineBase, "/api/page_ocr", {
                  path: project.sourcePath,
                  page: pno
                });
                if (res.lines.length > 0) {
                  const newBlocks: ContentBlock[] = res.lines.map((t) => ({
                    id: crypto.randomUUID(),
                    kind: "paragraph",
                    text: t,
                    sourcePage: pno,
                    isFromOCR: true
                  }));
                  const ch = project.chapters[chapterIdx];
                  const kept = ch.blocks.filter((b) => b.sourcePage !== pno);
                  const next = {
                    ...project,
                    chapters: project.chapters.map((c, i) =>
                      i === chapterIdx ? { ...c, blocks: [...kept, ...newBlocks] } : c
                    )
                  };
                  commitProject(next);
                  setStatusMsg(`第 ${pno} 页重识完成，替换 ${newBlocks.length} 段`);
                }
              } catch (err) {
                setStatusMsg(`单页重识失败：${String(err)}`);
              }
            }}
          />

          <CenterEditor
            chapter={currentChapter}
            selectedBlockID={selectedBlockID}
            onSelectBlock={(blk) => {
              setSelectedBlockID(blk.id);
              if (leftTab === "page") loadPagePreview(blk.sourcePage);
            }}
            onUpdateChapterTitle={(title) =>
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) => (i === chapterIdx ? { ...c, title } : c))
              })
            }
            onUpdateBlock={(blockID, patch) =>
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) =>
                  i === chapterIdx
                    ? {
                        ...c,
                        blocks: c.blocks.map((b) => (b.id === blockID ? { ...b, ...patch } : b))
                      }
                    : c
                )
              })
            }
            onUpdateBlockSourcePage={(blockID, newPage, shiftFollowing) => {
              const idx = currentChapter.blocks.findIndex((b) => b.id === blockID);
              if (idx < 0) return;
              const oldPage = currentChapter.blocks[idx].sourcePage || 1;
              const delta = newPage - oldPage;
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) =>
                  i === chapterIdx
                    ? {
                        ...c,
                        blocks: c.blocks.map((b, bi) => {
                          if (bi === idx) return { ...b, sourcePage: newPage };
                          if (shiftFollowing && bi > idx) {
                            return { ...b, sourcePage: Math.max(1, (b.sourcePage || 1) + delta) };
                          }
                          return b;
                        })
                      }
                    : c
                )
              });
              if (leftTab === "page") loadPagePreview(newPage);
              setStatusMsg(
                shiftFollowing && delta !== 0
                  ? `已将本段页码调整为 P.${newPage}，并顺延本章后续段落 (${delta > 0 ? `+${delta}` : delta})`
                  : `已将本段原书页码调整为 P.${newPage}`
              );
            }}
            onMergeWithNext={(blockID) => {
              const i = currentChapter.blocks.findIndex((b) => b.id === blockID);
              if (i < 0 || i >= currentChapter.blocks.length - 1) return;
              const merged = {
                ...currentChapter.blocks[i],
                text: currentChapter.blocks[i].text + currentChapter.blocks[i + 1].text
              };
              const nextBlocks = [
                ...currentChapter.blocks.slice(0, i),
                merged,
                ...currentChapter.blocks.slice(i + 2)
              ];
              commitProject({
                ...project,
                chapters: project.chapters.map((c, idx) =>
                  idx === chapterIdx ? { ...c, blocks: nextBlocks } : c
                )
              });
            }}
            onSplitBlockAtSelection={(blockID, start, end) => {
              const i = currentChapter.blocks.findIndex((b) => b.id === blockID);
              if (i < 0) return;
              const blk = currentChapter.blocks[i];
              const txt = blk.text;
              let parts: string[] = [];
              if (start === end) {
                if (start <= 0 || start >= txt.length) return;
                parts = [txt.slice(0, start).trim(), txt.slice(start).trim()];
              } else {
                parts = [txt.slice(0, start).trim(), txt.slice(start, end).trim(), txt.slice(end).trim()].filter(Boolean);
              }
              if (parts.length < 2) return;
              const created: ContentBlock[] = parts.map((p, idx) => ({
                ...blk,
                id: idx === 0 ? blk.id : crypto.randomUUID(),
                text: p
              }));
              const nextBlocks = [
                ...currentChapter.blocks.slice(0, i),
                ...created,
                ...currentChapter.blocks.slice(i + 1)
              ];
              commitProject({
                ...project,
                chapters: project.chapters.map((c, idx) =>
                  idx === chapterIdx ? { ...c, blocks: nextBlocks } : c
                )
              });
            }}
            onInsertBlockAfter={(afterID, kind: BlockKind) => {
              const nb: ContentBlock = {
                id: crypto.randomUUID(),
                kind,
                text: kind === "divider" ? "---" : "",
                sourcePage: currentPageNum,
                isFromOCR: false
              };
              const list = [...currentChapter.blocks];
              const idx = afterID ? list.findIndex((b) => b.id === afterID) : list.length - 1;
              list.splice(idx + 1, 0, nb);
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) => (i === chapterIdx ? { ...c, blocks: list } : c))
              });
              setSelectedBlockID(nb.id);
            }}
            onDeleteBlock={(blockID) =>
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) =>
                  i === chapterIdx ? { ...c, blocks: c.blocks.filter((b) => b.id !== blockID) } : c
                )
              })
            }
            onConvertBlockToFootnote={async (blockID) => {
              const updatedCh = await enginePost<typeof currentChapter>(
                engineBase,
                "/api/footnotes/from_block",
                { chapter: currentChapter, blockID }
              );
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) => (i === chapterIdx ? updatedCh : c))
              });
            }}
            onSplitChapterAtBlock={(blockID) => {
              const i = currentChapter.blocks.findIndex((b) => b.id === blockID);
              if (i <= 0) return;
              const headCh = { ...currentChapter, blocks: currentChapter.blocks.slice(0, i) };
              const newCh = {
                id: crypto.randomUUID(),
                title: currentChapter.blocks[i].text.slice(0, 28) || "新拆分章节",
                blocks: currentChapter.blocks.slice(i),
                footnotes: []
              };
              const nextChs = [
                ...project.chapters.slice(0, chapterIdx),
                headCh,
                newCh,
                ...project.chapters.slice(chapterIdx + 1)
              ];
              commitProject({ ...project, chapters: nextChs });
              setChapterIdx(chapterIdx + 1);
            }}
            onAutoAnchorFootnotes={async () => {
              const res = await enginePost<{
                chapter: typeof currentChapter;
                anchoredCount: number;
                remainingUnanchored: string[];
              }>(engineBase, "/api/footnotes/auto_anchor", { chapter: currentChapter });
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) => (i === chapterIdx ? res.chapter : c))
              });
              setStatusMsg(`已自动补定位 ${res.anchoredCount} 条脚注`);
            }}
            onRenumberFootnotes={async () => {
              const updatedCh = await enginePost<typeof currentChapter>(
                engineBase,
                "/api/footnotes/renumber",
                { chapter: currentChapter }
              );
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) => (i === chapterIdx ? updatedCh : c))
              });
            }}
            onAddFootnote={() => {
              const nextFn = {
                id: crypto.randomUUID(),
                marker: String(currentChapter.footnotes.length + 1),
                text: ""
              };
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) =>
                  i === chapterIdx ? { ...c, footnotes: [...c.footnotes, nextFn] } : c
                )
              });
            }}
            onUpdateFootnote={(fnID, text) =>
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) =>
                  i === chapterIdx
                    ? {
                        ...c,
                        footnotes: c.footnotes.map((f) => (f.id === fnID ? { ...f, text } : f))
                      }
                    : c
                )
              })
            }
            onDeleteFootnote={(fnID) =>
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) =>
                  i === chapterIdx
                    ? { ...c, footnotes: c.footnotes.filter((f) => f.id !== fnID) }
                    : c
                )
              })
            }
            onRunAIChat={async (instruction, scope) => {
              const res = await enginePost<{
                reply: string;
                edits: { id: string; kind?: BlockKind; text?: string }[];
              }>(engineBase, "/api/workbench_chat", {
                instruction,
                scope,
                chapter: currentChapter,
                selectedBlockID: selectedBlockID || ""
              });
              if (res.edits.length > 0) {
                const editMap = new Map(res.edits.map((e) => [e.id, e]));
                commitProject({
                  ...project,
                  chapters: project.chapters.map((c, i) =>
                    i === chapterIdx
                      ? {
                          ...c,
                          blocks: c.blocks.map((b) => {
                            const ed = editMap.get(b.id);
                            if (!ed) return b;
                            return {
                              ...b,
                              kind: ed.kind ?? b.kind,
                              text: ed.text ?? b.text
                            };
                          })
                        }
                      : c
                  )
                });
              }
              return res.reply;
            }}
            onBatchCleanLaTeX={async () => {
              const cleaned = await Promise.all(
                currentChapter.blocks.map(async (b) => {
                  const r = await enginePost<{ text: string }>(engineBase, "/api/clean_text", {
                    text: b.text
                  });
                  return { ...b, text: r.text };
                })
              );
              commitProject({
                ...project,
                chapters: project.chapters.map((c, i) =>
                  i === chapterIdx ? { ...c, blocks: cleaned } : c
                )
              });
              setStatusMsg("已完成本章数学公式外壳与水印清洗");
            }}
          />

          <RightKindlePreview
            bookTitle={project.title}
            chapter={currentChapter}
            isVertical={project.isVertical}
            isEnglish={project.isEnglish}
            typesetting={settings.typesetting}
            onUpdateTypesetting={updateTypesetting}
            onToggleVertical={() => commitProject({ ...project, isVertical: !project.isVertical })}
          />
        </div>
      )}

      {/* MODALS */}
      {showAPIModal && (
        <APISettingsModal
          api={settings.api}
          engineBase={engineBase}
          onSave={saveAPISettings}
          onClose={() => setShowAPIModal(false)}
        />
      )}
      {showTypesettingModal && (
        <TypesettingModal
          settings={settings.typesetting}
          onSave={async (ts) => {
            await updateTypesetting(ts);
            setStatusMsg("排版与字体设置已保存");
          }}
          onClose={() => setShowTypesettingModal(false)}
        />
      )}
      {showFindModal && project && (
        <GlobalFindReplaceModal
          onApply={(find, replace, wholeBook) => {
            let hits = 0;
            const next = {
              ...project,
              chapters: project.chapters.map((c, i) => {
                if (!wholeBook && i !== chapterIdx) return c;
                return {
                  ...c,
                  blocks: c.blocks.map((b) => {
                    if (!b.text.includes(find)) return b;
                    hits++;
                    return { ...b, text: b.text.split(find).join(replace) };
                  })
                };
              })
            };
            commitProject(next);
            return hits;
          }}
          onClose={() => setShowFindModal(false)}
        />
      )}
      {qualityIssues && project && (
        <QualityCheckModal
          issues={qualityIssues}
          onJump={(cid, bid) => {
            const idx = project.chapters.findIndex((c) => c.id === cid);
            if (idx >= 0) setChapterIdx(idx);
            if (bid) setSelectedBlockID(bid);
          }}
          onClose={() => setQualityIssues(null)}
        />
      )}
      {clutterCandidates && project && (
        <ClutterCleanupModal
          candidates={clutterCandidates}
          onRemove={async (patterns) => {
            const res = await enginePost<{ project: BookProject; removed: number }>(
              engineBase,
              "/api/clutter/remove",
              { project, patterns }
            );
            commitProject(res.project);
            setStatusMsg(`已批量清理 ${res.removed} 条杂项/水印`);
          }}
          onClose={() => setClutterCandidates(null)}
        />
      )}
      {tocOutlineDraft !== null && project && (
        <TOCResplitModal
          initialOutline={tocOutlineDraft}
          onApply={async (outline) => {
            const res = await enginePost<BookProject>(engineBase, "/api/toc/resplit", {
              project,
              outline
            });
            commitProject(res);
            setChapterIdx(0);
            setStatusMsg(`已按目录重分全书，共 ${res.chapters.length} 章`);
          }}
          onClose={() => setTocOutlineDraft(null)}
        />
      )}
      {activeJob && (
        <ProgressModal
          job={activeJob}
          onPause={() => enginePost(engineBase, "/api/job/pause", { jobId: activeJob.jobId })}
          onClose={() => setActiveJob(null)}
        />
      )}
      {updateInfo && (
        <UpdateModal
          info={updateInfo}
          engineBase={engineBase}
          onSkipVersion={(ver) => {
            localStorage.setItem("moyun_skipped_version", ver);
            setStatusMsg(`已跳过 ${ver} 版本提示`);
          }}
          onClose={() => setUpdateInfo(null)}
        />
      )}
    </div>
  );
}
