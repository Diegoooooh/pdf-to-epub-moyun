import React, { useState } from "react";
import {
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  ListTree,
  RefreshCw,
  ZoomIn,
  ZoomOut
} from "lucide-react";
import { BookProject } from "../types";

interface Props {
  project: BookProject;
  chapterIdx: number;
  leftTab: "toc" | "page";
  onChangeLeftTab: (tab: "toc" | "page") => void;
  onSelectChapter: (idx: number) => void;
  onSelectBlock: (blockID: string) => void;
  onUpdateProjectMeta: (patch: Partial<BookProject>) => void;
  onOpenTOCResplit: () => void;
  pagePreviewB64: string;
  currentPageNum: number;
  onChangePageNum: (pageNum: number) => void;
  onReOCRSinglePage: (pageNum: number) => void;
}

export const LeftSidebar: React.FC<Props> = ({
  project,
  chapterIdx,
  leftTab,
  onChangeLeftTab,
  onSelectChapter,
  onSelectBlock,
  onUpdateProjectMeta,
  onOpenTOCResplit,
  pagePreviewB64,
  currentPageNum,
  onChangePageNum,
  onReOCRSinglePage
}) => {
  const [collapsed, setCollapsed] = useState<Record<string, boolean>>({});
  const [zoom, setZoom] = useState<number>(1.0);
  const totalPages = Math.max(1, project.pageCount || 1);

  return (
    <aside className="col-left">
      <div className="meta-box">
        <input
          className="meta-input title"
          value={project.title}
          onChange={(e) => onUpdateProjectMeta({ title: e.target.value })}
          placeholder="书名"
        />
        <input
          className="meta-input"
          value={project.author}
          onChange={(e) => onUpdateProjectMeta({ author: e.target.value })}
          placeholder="作者"
        />
        <div style={{ display: "grid", gridTemplateColumns: "1fr 78px", gap: 6 }}>
          <input
            className="meta-input"
            value={project.publisher}
            onChange={(e) => onUpdateProjectMeta({ publisher: e.target.value })}
            placeholder="出版社"
          />
          <select
            className="meta-input"
            value={project.language}
            onChange={(e) =>
              onUpdateProjectMeta({
                language: e.target.value as "zh" | "en",
                isEnglish: e.target.value === "en"
              })
            }
          >
            <option value="zh">中文</option>
            <option value="en">英文</option>
          </select>
        </div>
        <div className="meta-stats">
          <span>{project.pageCount} 页 · {project.chapters.length} 章</span>
          <button className="link-btn" onClick={onOpenTOCResplit} title="0 Token 按目录大纲重分全书">
            <ListTree size={12} /> 按目录重分
          </button>
        </div>
      </div>

      <div className="left-tabs">
        <button
          className={`left-tab ${leftTab === "toc" ? "active" : ""}`}
          onClick={() => onChangeLeftTab("toc")}
        >
          目录 ({project.chapters.length})
        </button>
        <button
          className={`left-tab ${leftTab === "page" ? "active" : ""}`}
          onClick={() => {
            onChangeLeftTab("page");
            onChangePageNum(currentPageNum || 1);
          }}
        >
          原页对照
        </button>
      </div>

      {leftTab === "toc" ? (
        <div className="toc-list">
          {project.chapters.map((ch, idx) => {
            const subs = ch.blocks.filter((b) => b.kind === "heading2" || b.kind === "heading3");
            const isCollapsed = Boolean(collapsed[ch.id]);
            return (
              <div key={ch.id}>
                <div
                  className={`toc-item ${idx === chapterIdx ? "active" : ""}`}
                  onClick={() => onSelectChapter(idx)}
                >
                  <div style={{ display: "flex", alignItems: "center", gap: 4, minWidth: 0, flex: 1 }}>
                    {subs.length > 0 && (
                      <button
                        type="button"
                        className="toc-toggle-btn"
                        title={isCollapsed ? "展开章内小节" : "收起章内小节"}
                        onClick={(e) => {
                          e.stopPropagation();
                          setCollapsed((p) => ({ ...p, [ch.id]: !p[ch.id] }));
                        }}
                      >
                        {isCollapsed ? <ChevronRight size={14} /> : <ChevronDown size={14} />}
                      </button>
                    )}
                    <span className="toc-title-txt">{ch.title}</span>
                  </div>
                  <div style={{ display: "flex", alignItems: "center", gap: 6, flexShrink: 0 }}>
                    {subs.length > 0 && (
                      <button
                        type="button"
                        className="toc-sub-pill"
                        onClick={(e) => {
                          e.stopPropagation();
                          setCollapsed((p) => ({ ...p, [ch.id]: !p[ch.id] }));
                        }}
                      >
                        · {subs.length} 节
                      </button>
                    )}
                    <span style={{ fontSize: 11, opacity: 0.7 }}>{ch.blocks.length}</span>
                  </div>
                </div>
                {!isCollapsed &&
                  subs.map((sub) => (
                    <div
                      key={sub.id}
                      className={`toc-sub ${sub.kind === "heading3" ? "lvl3" : ""}`}
                      onClick={() => {
                        onSelectChapter(idx);
                        onSelectBlock(sub.id);
                      }}
                    >
                      <span className="toc-sub-tag">{sub.kind === "heading2" ? "H2" : "H3"}</span>
                      <span className="toc-title-txt">{sub.text}</span>
                    </div>
                  ))}
              </div>
            );
          })}
        </div>
      ) : (
        <div className="page-preview-box">
          <div className="page-preview-toolbar">
            <div style={{ display: "flex", alignItems: "center", gap: 2 }}>
              <button
                className="icon-btn"
                disabled={currentPageNum <= 1}
                title="上一页"
                onClick={() => onChangePageNum(Math.max(1, currentPageNum - 1))}
              >
                <ChevronLeft size={14} />
              </button>
              <span style={{ fontSize: 12, fontWeight: 600, minWidth: 54, textAlign: "center" }}>
                {currentPageNum} / {totalPages}
              </span>
              <button
                className="icon-btn"
                disabled={currentPageNum >= totalPages}
                title="下一页"
                onClick={() => onChangePageNum(Math.min(totalPages, currentPageNum + 1))}
              >
                <ChevronRight size={14} />
              </button>
            </div>
            <div style={{ display: "flex", gap: 3, alignItems: "center" }}>
              <button className="icon-btn" title="缩小" onClick={() => setZoom((z) => Math.max(0.6, z - 0.15))}>
                <ZoomOut size={13} />
              </button>
              <button className="icon-btn" title="放大" onClick={() => setZoom((z) => Math.min(2.2, z + 0.15))}>
                <ZoomIn size={13} />
              </button>
              <button
                className="btn btn-sm"
                title="调用百度 PaddleOCR 单独重识本页（0 LLM Token）"
                onClick={() => onReOCRSinglePage(currentPageNum)}
              >
                <RefreshCw size={12} /> 重识本页
              </button>
            </div>
          </div>
          <div className="page-preview-scroll">
            {pagePreviewB64 ? (
              <img
                src={`data:image/png;base64,${pagePreviewB64}`}
                style={{ width: `${Math.round(zoom * 100)}%` }}
                alt={`PDF 第 ${currentPageNum} 页`}
              />
            ) : (
              <p style={{ fontSize: 12.5, color: "var(--muted)", marginTop: 32 }}>
                {project.sourcePath.toLowerCase().endsWith(".pdf")
                  ? "正在加载 PDF 原页图像..."
                  : "当前工程为 EPUB 导入，无原始 PDF 页面"}
              </p>
            )}
          </div>
        </div>
      )}
    </aside>
  );
};
