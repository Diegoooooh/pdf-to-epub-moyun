import React, { useMemo, useState } from "react";
import {
  BookOpen,
  Cloud,
  FileUp,
  Folder,
  FolderPlus,
  KeyRound,
  Search,
  Star,
  Trash2
} from "lucide-react";
import { APISettings, BookFolder, LibraryEntry, TypesettingSettings } from "../types";

interface Props {
  library: LibraryEntry[];
  folders: BookFolder[];
  apiSettings: APISettings;
  typesetting: TypesettingSettings;
  onUpdateTypesetting: (patch: Partial<TypesettingSettings>) => void;
  onImportPDF: (cloudMode: boolean) => void;
  onImportEPUB: () => void;
  onOpenProject: (id: string) => void;
  onDeleteProject: (id: string) => void;
  onUpdateEntry: (id: string, patch: Partial<LibraryEntry>) => void;
  onCreateFolder: (name: string, color: string) => void;
  onDeleteFolder: (id: string) => void;
  onOpenAPISettings: () => void;
}

const FOLDER_COLORS = [
  { id: "teal", hex: "#0d9488" },
  { id: "blue", hex: "#0284c7" },
  { id: "indigo", hex: "#4f46e5" },
  { id: "orange", hex: "#d97706" },
  { id: "pink", hex: "#db2777" }
];

export const WelcomeLibrary: React.FC<Props> = ({
  library,
  folders,
  apiSettings,
  typesetting,
  onUpdateTypesetting,
  onImportPDF,
  onImportEPUB,
  onOpenProject,
  onDeleteProject,
  onUpdateEntry,
  onCreateFolder,
  onDeleteFolder,
  onOpenAPISettings
}) => {
  const [category, setCategory] = useState<string>("all");
  const [search, setSearch] = useState("");
  const [selectedID, setSelectedID] = useState<string | null>(null);
  const [addingFolder, setAddingFolder] = useState(false);
  const [newFolderName, setNewFolderName] = useState("");
  const [newFolderColor, setNewFolderColor] = useState("teal");

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return library.filter((e) => {
      if (category === "starred" && !e.isStarred) return false;
      if (category === "drafts" && e.lastExportedEPUBPath) return false;
      if (category === "exported" && !e.lastExportedEPUBPath) return false;
      if (category.startsWith("folder:") && e.folderID !== category.slice(7)) return false;
      if (!q) return true;
      return (
        e.title.toLowerCase().includes(q) ||
        e.author.toLowerCase().includes(q)
      );
    });
  }, [library, category, search]);

  const selectedEntry = library.find((e) => e.id === selectedID) ?? null;
  const hasCloudReady = Boolean(apiSettings.llmApiKey);

  return (
    <main className="welcome-split">
      {/* LEFT: Win11 Fluent / Mica Book Library Sidebar */}
      <aside className="fluent-panel lib-sidebar">
        <div className="lib-header">
          <div style={{ display: "flex", alignItems: "center", gap: 8, fontWeight: 700, fontSize: 14 }}>
            <img src="/assets/logo-light.png" style={{ width: 22, height: 22, borderRadius: 5 }} alt="" />
            <span>我的精排书库</span>
          </div>
          <button
            className="icon-btn"
            title="新建书库分类文件夹"
            onClick={() => setAddingFolder((v) => !v)}
          >
            <FolderPlus size={14} />
          </button>
        </div>

        <div className="search-box">
          <Search size={13} color="var(--muted)" />
          <input
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="搜索书名、作者..."
          />
        </div>

        <div className="lib-cats">
          {[
            { id: "all", label: `全部 (${library.length})` },
            { id: "starred", label: `标星 (${library.filter((x) => x.isStarred).length})` },
            { id: "drafts", label: "精修草稿" },
            { id: "exported", label: "已导出" }
          ].map((c) => (
            <button
              key={c.id}
              className={`lib-cat-btn ${category === c.id ? "active" : ""}`}
              onClick={() => setCategory(c.id)}
            >
              {c.label}
            </button>
          ))}
        </div>

        {addingFolder && (
          <div className="folder-create-row">
            <input
              value={newFolderName}
              onChange={(e) => setNewFolderName(e.target.value)}
              placeholder="文件夹名称..."
              onKeyDown={(e) => {
                if (e.key === "Enter" && newFolderName.trim()) {
                  onCreateFolder(newFolderName.trim(), newFolderColor);
                  setNewFolderName("");
                  setAddingFolder(false);
                }
              }}
            />
            <div style={{ display: "flex", gap: 4 }}>
              {FOLDER_COLORS.map((c) => (
                <span
                  key={c.id}
                  onClick={() => setNewFolderColor(c.id)}
                  style={{
                    width: 14,
                    height: 14,
                    borderRadius: "50%",
                    background: c.hex,
                    cursor: "pointer",
                    outline: newFolderColor === c.id ? "2px solid #0f1c1b" : "none"
                  }}
                />
              ))}
            </div>
            <button
              className="btn btn-sm btn-primary"
              onClick={() => {
                if (!newFolderName.trim()) return;
                onCreateFolder(newFolderName.trim(), newFolderColor);
                setNewFolderName("");
                setAddingFolder(false);
              }}
            >
              创建
            </button>
          </div>
        )}

        {folders.length > 0 && (
          <div className="folder-chips">
            {folders.map((f) => {
              const hex = FOLDER_COLORS.find((c) => c.id === f.color)?.hex ?? "#0d9488";
              const key = `folder:${f.id}`;
              return (
                <div
                  key={f.id}
                  className={`folder-chip ${category === key ? "active" : ""}`}
                  onClick={() => setCategory(key)}
                >
                  <Folder size={12} color={hex} />
                  <span>{f.name}</span>
                  <span
                    className="folder-del"
                    onClick={(e) => {
                      e.stopPropagation();
                      onDeleteFolder(f.id);
                      if (category === key) setCategory("all");
                    }}
                  >
                    ×
                  </span>
                </div>
              );
            })}
          </div>
        )}

        <div className="lib-list">
          {filtered.length === 0 ? (
            <div className="lib-empty">
              暂无匹配书籍，在右侧导入 PDF 或 EPUB 后将自动保存在本地书库
            </div>
          ) : (
            filtered.map((entry) => (
              <div
                key={entry.id}
                className={`lib-book ${selectedID === entry.id ? "selected" : ""}`}
                onClick={() => setSelectedID(entry.id)}
                onDoubleClick={() => onOpenProject(entry.id)}
              >
                <div className="lib-cover">
                  {entry.coverBase64 ? (
                    <img src={`data:image/png;base64,${entry.coverBase64}`} alt="" />
                  ) : (
                    <BookOpen size={18} color="var(--teal)" />
                  )}
                </div>
                <div style={{ flex: 1, minWidth: 0 }}>
                  <div className="lib-book-title">{entry.title}</div>
                  <div className="lib-book-meta">
                    {entry.author} · {entry.chapterCount} 章 · {entry.isVertical ? "竖排" : "横排"}
                  </div>
                </div>
                <div style={{ display: "flex", gap: 4 }}>
                  <button
                    className="icon-btn"
                    title="标星收藏"
                    onClick={(e) => {
                      e.stopPropagation();
                      onUpdateEntry(entry.id, { isStarred: !entry.isStarred });
                    }}
                  >
                    <Star
                      size={13}
                      fill={entry.isStarred ? "#f59e0b" : "none"}
                      color={entry.isStarred ? "#f59e0b" : "var(--muted)"}
                    />
                  </button>
                  <button
                    className="icon-btn"
                    title="删除存档"
                    onClick={(e) => {
                      e.stopPropagation();
                      if (selectedID === entry.id) setSelectedID(null);
                      onDeleteProject(entry.id);
                    }}
                  >
                    <Trash2 size={13} />
                  </button>
                </div>
              </div>
            ))
          )}
        </div>
      </aside>

      {/* RIGHT: Import Workspace OR Selected Book Detail Card */}
      <section className="fluent-panel import-workspace">
        {selectedEntry ? (
          <div className="detail-card">
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 16 }}>
              <button className="btn btn-sm" onClick={() => setSelectedID(null)}>
                ← 返回导入新书
              </button>
              <button className="btn btn-primary" onClick={() => onOpenProject(selectedEntry.id)}>
                进入三栏精修 →
              </button>
            </div>
            <div style={{ display: "flex", gap: 20, alignItems: "flex-start" }}>
              <div className="detail-cover">
                {selectedEntry.coverBase64 ? (
                  <img src={`data:image/png;base64,${selectedEntry.coverBase64}`} alt="" />
                ) : (
                  <BookOpen size={36} color="var(--teal)" />
                )}
              </div>
              <div style={{ flex: 1 }}>
                <h2 style={{ fontSize: 22, marginBottom: 6 }}>{selectedEntry.title}</h2>
                <p style={{ fontSize: 13, color: "var(--muted)", marginBottom: 12 }}>
                  作者：{selectedEntry.author} · {selectedEntry.pageCount} 页 · {selectedEntry.chapterCount} 章
                </p>
                {folders.length > 0 && (
                  <div style={{ marginBottom: 12, fontSize: 13 }}>
                    归属文件夹：
                    <select
                      className="fluent-select"
                      value={selectedEntry.folderID ?? ""}
                      onChange={(e) =>
                        onUpdateEntry(selectedEntry.id, { folderID: e.target.value || null })
                      }
                    >
                      <option value="">未分类</option>
                      {folders.map((f) => (
                        <option key={f.id} value={f.id}>
                          {f.name}
                        </option>
                      ))}
                    </select>
                  </div>
                )}
                <textarea
                  className="fluent-textarea"
                  rows={4}
                  placeholder="添加读书笔记或书籍简介..."
                  value={selectedEntry.description || ""}
                  onChange={(e) =>
                    onUpdateEntry(selectedEntry.id, { description: e.target.value })
                  }
                />
                {selectedEntry.lastExportedEPUBPath && (
                  <div style={{ marginTop: 10, fontSize: 12, color: "var(--teal)" }}>
                    最近导出：{selectedEntry.lastExportedEPUBPath}
                  </div>
                )}
              </div>
            </div>
          </div>
        ) : (
          <div className="import-center">
            <div className="drop-zone">
              <img className="welcome-logo" src="/assets/logo-light.png" alt="墨韵EPUB" />
              <h1 style={{ fontSize: 22, marginBottom: 6 }}>开始导入与出版级精排</h1>
              <p style={{ fontSize: 13, color: "var(--muted)", marginBottom: 20 }}>
                目录白名单分章 · 数学公式 HTML/CSS 无损排版 · 自由分段 · 全学科按需补字子集
              </p>
              <div className="welcome-btns">
                <button className="btn btn-primary" onClick={() => onImportPDF(true)}>
                  <Cloud size={15} /> 云端 PaddleOCR + AI 精排
                </button>
                <button className="btn" onClick={() => onImportPDF(false)}>
                  <FileUp size={15} /> 纯离线极速导入 PDF
                </button>
                <button className="btn" onClick={onImportEPUB}>
                  <BookOpen size={15} /> 导入已有 EPUB
                </button>
              </div>
            </div>

            <div className="opt-grid">
              <label className="opt-card">
                <span>识别脚注（Kindle 弹窗脚注）</span>
                <input
                  type="checkbox"
                  checked={typesetting.detectFootnotes}
                  onChange={(e) => onUpdateTypesetting({ detectFootnotes: e.target.checked })}
                />
              </label>
              <label className="opt-card">
                <span>输出竖排（RTL 古籍右起）</span>
                <input
                  type="checkbox"
                  checked={typesetting.isVertical}
                  onChange={(e) => onUpdateTypesetting({ isVertical: e.target.checked })}
                />
              </label>
            </div>

            <div className="api-status-strip">
              <div>
                <strong>当前云端引擎：</strong>
                <span>
                  {apiSettings.paddleToken
                    ? `百度 PaddleOCR · ${apiSettings.paddleModel || "PaddleOCR-VL-1.6"}`
                    : "PaddleOCR 未配置"}{" "}
                  ·{" "}
                  {hasCloudReady
                    ? `${apiSettings.llmProvider.toUpperCase()} · ${apiSettings.llmModel}`
                    : "文本 AI 未配置"}
                </span>
              </div>
              <button className="btn btn-sm" onClick={onOpenAPISettings}>
                <KeyRound size={13} /> 配置 API
              </button>
            </div>
          </div>
        )}
      </section>
    </main>
  );
};
