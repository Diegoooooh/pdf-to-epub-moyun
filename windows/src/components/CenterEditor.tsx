import React, { useMemo, useState } from "react";
import {
  ArrowDownToLine,
  ChevronDown,
  LocateFixed,
  MoreHorizontal,
  Plus,
  Scissors,
  Search,
  Send,
  Sparkles,
  Trash2
} from "lucide-react";
import { BlockKind, BookChapter, ContentBlock } from "../types";

interface Props {
  chapter: BookChapter;
  selectedBlockID: string | null;
  onSelectBlock: (block: ContentBlock) => void;
  onUpdateChapterTitle: (title: string) => void;
  onUpdateBlock: (blockID: string, patch: Partial<ContentBlock>) => void;
  onUpdateBlockSourcePage: (blockID: string, newPage: number, shiftFollowing: boolean) => void;
  onMergeWithNext: (blockID: string) => void;
  onSplitBlockAtSelection: (blockID: string, start: number, end: number) => void;
  onInsertBlockAfter: (afterID: string | null, kind: BlockKind) => void;
  onDeleteBlock: (blockID: string) => void;
  onConvertBlockToFootnote: (blockID: string) => void;
  onSplitChapterAtBlock: (blockID: string) => void;
  onAutoAnchorFootnotes: () => void;
  onRenumberFootnotes: () => void;
  onAddFootnote: () => void;
  onUpdateFootnote: (fnID: string, text: string) => void;
  onDeleteFootnote: (fnID: string) => void;
  onRunAIChat: (instruction: string, scope: string) => Promise<string>;
  onBatchCleanLaTeX: () => void;
}

const KIND_LABELS: Record<BlockKind, string> = {
  paragraph: "正文",
  heading1: "H1 标题",
  heading2: "H2 小节",
  heading3: "H3 子节",
  kaitiQuote: "楷引",
  kaitiLetter: "楷信",
  divider: "分隔"
};

interface ContextMenuState {
  blockID: string;
  idx: number;
  x: number;
  y: number;
  selStart: number;
  selEnd: number;
}

export const CenterEditor: React.FC<Props> = ({
  chapter,
  selectedBlockID,
  onSelectBlock,
  onUpdateChapterTitle,
  onUpdateBlock,
  onUpdateBlockSourcePage,
  onMergeWithNext,
  onSplitBlockAtSelection,
  onInsertBlockAfter,
  onDeleteBlock,
  onConvertBlockToFootnote,
  onSplitChapterAtBlock,
  onAutoAnchorFootnotes,
  onRenumberFootnotes,
  onAddFootnote,
  onUpdateFootnote,
  onDeleteFootnote,
  onRunAIChat,
  onBatchCleanLaTeX
}) => {
  const [filterText, setFilterText] = useState("");
  const [filterKind, setFilterKind] = useState<string>("all");
  const [openMenuBlockID, setOpenMenuBlockID] = useState<string | null>(null);
  const [ctxMenu, setCtxMenu] = useState<ContextMenuState | null>(null);

  // Source PDF page editor popover (v2.3.0 parity)
  const [pageEditBlockID, setPageEditBlockID] = useState<string | null>(null);
  const [pageDraft, setPageDraft] = useState<number>(1);
  const [shiftFollowing, setShiftFollowing] = useState<boolean>(false);

  const [drawerOpen, setDrawerOpen] = useState(false);
  const [drawerTab, setDrawerTab] = useState<"ai" | "footnotes">("ai");
  const [aiScope, setAiScope] = useState<"selection" | "chapter" | "book_toc" | "book_body">("chapter");
  const [aiInput, setAiInput] = useState("");
  const [aiSending, setAiSending] = useState(false);
  const [aiLogs, setAiLogs] = useState<{ role: "user" | "ai"; text: string }[]>([]);

  const visibleBlocks = useMemo(() => {
    const q = filterText.trim().toLowerCase();
    return chapter.blocks.filter((b) => {
      if (filterKind !== "all" && b.kind !== filterKind) return false;
      if (q && !b.text.toLowerCase().includes(q)) return false;
      return true;
    });
  }, [chapter.blocks, filterText, filterKind]);

  const unanchoredCount = useMemo(() => {
    const joined = chapter.blocks.map((b) => b.text).join("\n");
    return chapter.footnotes.filter((f) => f.marker && !joined.includes(`[[fn:${f.marker}]]`)).length;
  }, [chapter.blocks, chapter.footnotes]);

  async function handleSendAI() {
    if (!aiInput.trim() || aiSending) return;
    const prompt = aiInput.trim();
    setAiInput("");
    setAiLogs((prev) => [...prev, { role: "user", text: prompt }]);
    setAiSending(true);
    try {
      const reply = await onRunAIChat(prompt, aiScope);
      setAiLogs((prev) => [...prev, { role: "ai", text: reply }]);
    } catch (err) {
      setAiLogs((prev) => [...prev, { role: "ai", text: `执行失败：${String(err)}` }]);
    } finally {
      setAiSending(false);
    }
  }

  function closeAllPopovers() {
    setOpenMenuBlockID(null);
    setPageEditBlockID(null);
    setCtxMenu(null);
  }

  const ctxBlock = ctxMenu ? chapter.blocks.find((b) => b.id === ctxMenu.blockID) : null;

  return (
    <section className="col-center" onClick={closeAllPopovers}>
      {/* Chapter Header Bar */}
      <div className="editor-topbar">
        <input
          className="chapter-title-input"
          value={chapter.title}
          onChange={(e) => onUpdateChapterTitle(e.target.value)}
          placeholder="章节标题"
        />
        <button className="btn btn-sm" onClick={onBatchCleanLaTeX} title="一键清洗本章数学公式外壳与水印">
          <Sparkles size={13} /> 批量清洗
        </button>
        <span style={{ fontSize: 12, color: "var(--muted)", whiteSpace: "nowrap" }}>
          {chapter.blocks.length} 块
        </span>
      </div>

      {/* Filter Bar */}
      <div className="editor-filterbar">
        <div className="search-box" style={{ flex: 1 }}>
          <Search size={13} color="var(--muted)" />
          <input
            value={filterText}
            onChange={(e) => setFilterText(e.target.value)}
            placeholder="筛选本章内容..."
          />
        </div>
        <select
          className="fluent-select"
          value={filterKind}
          onChange={(e) => setFilterKind(e.target.value)}
        >
          <option value="all">全部类型</option>
          {(Object.keys(KIND_LABELS) as BlockKind[]).map((k) => (
            <option key={k} value={k}>
              {KIND_LABELS[k]}
            </option>
          ))}
        </select>
      </div>

      {/* Minimalist Single-Layer Flat Block List */}
      <div className="block-scroll">
        {visibleBlocks.map((blk, idx) => {
          const isSelected = selectedBlockID === blk.id;
          const isKaiti = blk.kind === "kaitiQuote" || blk.kind === "kaitiLetter";
          const isHeading =
            blk.kind === "heading1" || blk.kind === "heading2" || blk.kind === "heading3";
          return (
            <div
              key={blk.id}
              className={`block-card ${isSelected ? "selected" : ""} ${isKaiti ? "kaiti" : ""} ${isHeading ? "heading" : ""}`}
              onClick={() => onSelectBlock(blk)}
            >
              <div className="block-head">
                <div className="block-badges">
                  <select
                    className={`kind-pill-select ${isKaiti ? "kaiti" : ""} ${isHeading ? "heading" : ""}`}
                    value={blk.kind}
                    onClick={(e) => e.stopPropagation()}
                    onChange={(e) =>
                      onUpdateBlock(blk.id, { kind: e.target.value as BlockKind })
                    }
                  >
                    {(Object.keys(KIND_LABELS) as BlockKind[]).map((k) => (
                      <option key={k} value={k}>
                        · {KIND_LABELS[k]}
                      </option>
                    ))}
                  </select>

                  <div style={{ position: "relative" }}>
                    <button
                      type="button"
                      className="page-badge page-badge-btn"
                      title="点击微调此段落对应的原书 PDF 页码"
                      onClick={(e) => {
                        e.stopPropagation();
                        setOpenMenuBlockID(null);
                        setCtxMenu(null);
                        if (pageEditBlockID === blk.id) {
                          setPageEditBlockID(null);
                        } else {
                          setPageEditBlockID(blk.id);
                          setPageDraft(blk.sourcePage || 1);
                          setShiftFollowing(false);
                        }
                      }}
                    >
                      P.{blk.sourcePage}
                      {blk.isFromOCR ? " · OCR" : ""}
                    </button>

                    {pageEditBlockID === blk.id && (
                      <div className="page-popover" onClick={(e) => e.stopPropagation()}>
                        <div className="page-popover-title">修改原书页码</div>
                        <div className="page-stepper-row">
                          <button
                            type="button"
                            className="btn btn-sm"
                            onClick={() => setPageDraft((p) => Math.max(1, p - 1))}
                          >
                            −
                          </button>
                          <input
                            type="number"
                            min={1}
                            value={pageDraft}
                            onChange={(e) => setPageDraft(Math.max(1, parseInt(e.target.value, 10) || 1))}
                            onKeyDown={(e) => {
                              if (e.key === "Enter") {
                                onUpdateBlockSourcePage(blk.id, pageDraft, shiftFollowing);
                                setPageEditBlockID(null);
                              }
                            }}
                          />
                          <button
                            type="button"
                            className="btn btn-sm"
                            onClick={() => setPageDraft((p) => p + 1)}
                          >
                            +
                          </button>
                        </div>
                        <label className="page-shift-label">
                          <input
                            type="checkbox"
                            checked={shiftFollowing}
                            onChange={(e) => setShiftFollowing(e.target.checked)}
                          />
                          <span>同步顺延本章后续段落</span>
                        </label>
                        <div style={{ display: "flex", justifyContent: "flex-end", gap: 6, marginTop: 8 }}>
                          <button
                            type="button"
                            className="btn btn-sm"
                            onClick={() => setPageEditBlockID(null)}
                          >
                            取消
                          </button>
                          <button
                            type="button"
                            className="btn btn-primary btn-sm"
                            onClick={() => {
                              onUpdateBlockSourcePage(blk.id, pageDraft, shiftFollowing);
                              setPageEditBlockID(null);
                            }}
                          >
                            应用
                          </button>
                        </div>
                      </div>
                    )}
                  </div>
                </div>

                <div className="block-actions">
                  {idx < chapter.blocks.length - 1 && (
                    <button
                      className="icon-btn"
                      title="与下一段合并（修复断句）"
                      onClick={(e) => {
                        e.stopPropagation();
                        onMergeWithNext(blk.id);
                      }}
                    >
                      <ArrowDownToLine size={13} />
                    </button>
                  )}
                  <div style={{ position: "relative" }}>
                    <button
                      className="icon-btn"
                      title="更多段落操作"
                      onClick={(e) => {
                        e.stopPropagation();
                        setPageEditBlockID(null);
                        setCtxMenu(null);
                        setOpenMenuBlockID(openMenuBlockID === blk.id ? null : blk.id);
                      }}
                    >
                      <MoreHorizontal size={14} />
                    </button>
                    {openMenuBlockID === blk.id && (
                      <div className="block-popover" onClick={(e) => e.stopPropagation()}>
                        <button
                          onClick={() => {
                            onUpdateBlock(blk.id, {
                              kind: blk.kind === "kaitiQuote" ? "paragraph" : "kaitiQuote"
                            });
                            setOpenMenuBlockID(null);
                          }}
                        >
                          {blk.kind === "kaitiQuote" ? "恢复为正文" : "设为楷体引文（楷引）"}
                        </button>
                        <button
                          onClick={() => {
                            onUpdateBlock(blk.id, {
                              kind: blk.kind === "kaitiLetter" ? "paragraph" : "kaitiLetter"
                            });
                            setOpenMenuBlockID(null);
                          }}
                        >
                          {blk.kind === "kaitiLetter" ? "恢复为正文" : "设为楷体信件（楷信）"}
                        </button>
                        <button
                          onClick={() => {
                            const mid = Math.floor(blk.text.length / 2);
                            onSplitBlockAtSelection(blk.id, mid, mid);
                            setOpenMenuBlockID(null);
                          }}
                        >
                          <Scissors size={12} /> 自由分段（快捷键 Ctrl+Enter）
                        </button>
                        <button
                          onClick={() => {
                            onConvertBlockToFootnote(blk.id);
                            setOpenMenuBlockID(null);
                          }}
                        >
                          移入本章 Kindle 弹窗脚注
                        </button>
                        {idx > 0 && (
                          <button
                            onClick={() => {
                              onSplitChapterAtBlock(blk.id);
                              setOpenMenuBlockID(null);
                            }}
                          >
                            从本段开始拆分为新章节
                          </button>
                        )}
                        <button
                          onClick={() => {
                            onInsertBlockAfter(blk.id, "paragraph");
                            setOpenMenuBlockID(null);
                          }}
                        >
                          在下方插入新段落
                        </button>
                        <button
                          className="danger"
                          onClick={() => {
                            onDeleteBlock(blk.id);
                            setOpenMenuBlockID(null);
                          }}
                        >
                          <Trash2 size={12} /> 删除此块
                        </button>
                      </div>
                    )}
                  </div>
                </div>
              </div>

              {blk.kind === "divider" ? (
                <div style={{ textAlign: "center", color: "var(--muted)", fontSize: 12, padding: "6px 0" }}>
                  ❖ ❖ ❖ 节间装饰分隔符
                </div>
              ) : (
                <textarea
                  className="block-textarea"
                  rows={Math.max(2, Math.min(9, Math.ceil(blk.text.length / 36)))}
                  value={blk.text}
                  onChange={(e) => onUpdateBlock(blk.id, { text: e.target.value })}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    e.stopPropagation();
                    const el = e.currentTarget;
                    setOpenMenuBlockID(null);
                    setPageEditBlockID(null);
                    setCtxMenu({
                      blockID: blk.id,
                      idx,
                      x: Math.min(e.clientX, window.innerWidth - 230),
                      y: Math.min(e.clientY, window.innerHeight - 250),
                      selStart: el.selectionStart,
                      selEnd: el.selectionEnd
                    });
                  }}
                  onKeyDown={(e) => {
                    if ((e.ctrlKey || e.metaKey) && e.key === "Enter") {
                      e.preventDefault();
                      const el = e.currentTarget;
                      onSplitBlockAtSelection(blk.id, el.selectionStart, el.selectionEnd);
                    }
                  }}
                />
              )}
            </div>
          );
        })}

        <div className="add-block-bar">
          <button className="btn btn-sm" onClick={() => onInsertBlockAfter(null, "paragraph")}>
            <Plus size={12} /> 加正文
          </button>
          <button className="btn btn-sm" onClick={() => onInsertBlockAfter(null, "kaitiQuote")}>
            加楷体引文
          </button>
          <button className="btn btn-sm" onClick={() => onInsertBlockAfter(null, "kaitiLetter")}>
            加楷体信件
          </button>
          <button className="btn btn-sm" onClick={() => onInsertBlockAfter(null, "divider")}>
            加分隔符
          </button>
        </div>
      </div>

      {/* Native-feel Right-Click Context Menu for Textarea */}
      {ctxMenu && ctxBlock && (
        <div
          className="context-menu"
          style={{ left: ctxMenu.x, top: ctxMenu.y }}
          onClick={(e) => e.stopPropagation()}
        >
          <button
            onClick={() => {
              onSplitBlockAtSelection(ctxMenu.blockID, ctxMenu.selStart, ctxMenu.selEnd);
              setCtxMenu(null);
            }}
          >
            <Scissors size={12} />
            {ctxMenu.selStart === ctxMenu.selEnd
              ? "在光标处拆为 2 段 (Ctrl+Enter)"
              : "将选中句独立拆为 3 段 (Ctrl+Enter)"}
          </button>
          {ctxMenu.idx < chapter.blocks.length - 1 && (
            <button
              onClick={() => {
                onMergeWithNext(ctxMenu.blockID);
                setCtxMenu(null);
              }}
            >
              <ArrowDownToLine size={12} /> 与下一段合并
            </button>
          )}
          <button
            onClick={() => {
              onUpdateBlock(ctxMenu.blockID, {
                kind: ctxBlock.kind === "kaitiQuote" ? "paragraph" : "kaitiQuote"
              });
              setCtxMenu(null);
            }}
          >
            {ctxBlock.kind === "kaitiQuote" ? "恢复为正文" : "设为楷体引文（楷引）"}
          </button>
          <button
            onClick={() => {
              onUpdateBlock(ctxMenu.blockID, {
                kind: ctxBlock.kind === "kaitiLetter" ? "paragraph" : "kaitiLetter"
              });
              setCtxMenu(null);
            }}
          >
            {ctxBlock.kind === "kaitiLetter" ? "恢复为正文" : "设为楷体信件（楷信）"}
          </button>
          <button
            onClick={() => {
              onConvertBlockToFootnote(ctxMenu.blockID);
              setCtxMenu(null);
            }}
          >
            移入本章 Kindle 弹窗脚注
          </button>
          {ctxMenu.idx > 0 && (
            <button
              onClick={() => {
                onSplitChapterAtBlock(ctxMenu.blockID);
                setCtxMenu(null);
              }}
            >
              从本段拆分为新章节
            </button>
          )}
        </div>
      )}

      {/* Floating Bottom Capsule OR Opaque Elevated Drawer */}
      {!drawerOpen ? (
        <div className="floating-capsule">
          <button
            className="capsule-btn"
            onClick={() => {
              setDrawerTab("ai");
              setDrawerOpen(true);
            }}
          >
            <Sparkles size={12} style={{ verticalAlign: "-2px", marginRight: 4 }} />
            AI 修改
          </button>
          <div className="capsule-sep" />
          <button
            className="capsule-btn"
            style={{ color: chapter.footnotes.length > 0 ? "var(--teal)" : "var(--muted)" }}
            onClick={() => {
              setDrawerTab("footnotes");
              setDrawerOpen(true);
            }}
          >
            本章脚注 ({chapter.footnotes.length})
          </button>
        </div>
      ) : (
        <div className="bottom-drawer">
          <div className="drawer-header">
            <div style={{ display: "flex", gap: 6, flexShrink: 0 }}>
              <button
                className={`left-tab ${drawerTab === "ai" ? "active" : ""}`}
                onClick={() => setDrawerTab("ai")}
              >
                AI 修改对话
              </button>
              <button
                className={`left-tab ${drawerTab === "footnotes" ? "active" : ""}`}
                onClick={() => setDrawerTab("footnotes")}
              >
                本章脚注 ({chapter.footnotes.length})
              </button>
            </div>
            <div style={{ display: "flex", gap: 6, alignItems: "center", flexShrink: 0 }}>
              {drawerTab === "ai" ? (
                <select
                  className="fluent-select"
                  value={aiScope}
                  onChange={(e) => setAiScope(e.target.value as typeof aiScope)}
                >
                  <option value="selection">选段</option>
                  <option value="chapter">当前章</option>
                  <option value="book_toc">全书目录</option>
                  <option value="book_body">全书正文</option>
                </select>
              ) : (
                <>
                  {unanchoredCount > 0 && (
                    <button
                      className="btn btn-sm"
                      style={{ color: "var(--teal)", borderColor: "var(--mint)" }}
                      onClick={onAutoAnchorFootnotes}
                      title="本地 0 Token 自动为未锚定脚注补全正文 [[fn:N]] 标记"
                    >
                      <LocateFixed size={12} /> 补定位 ({unanchoredCount})
                    </button>
                  )}
                  <button className="btn btn-sm" onClick={onRenumberFootnotes}>
                    重排
                  </button>
                  <button className="btn btn-sm" onClick={onAddFootnote}>
                    + 新增
                  </button>
                </>
              )}
              <button className="icon-btn" onClick={() => setDrawerOpen(false)} title="收起为悬浮胶囊">
                <ChevronDown size={15} />
              </button>
            </div>
          </div>

          {drawerTab === "ai" ? (
            <div className="drawer-body">
              {aiLogs.length > 0 && (
                <div className="ai-log-box">
                  {aiLogs.map((m, i) => (
                    <div key={i} className={`ai-msg ${m.role}`}>
                      <strong>{m.role === "user" ? "你：" : "AI："}</strong>
                      {m.text}
                    </div>
                  ))}
                </div>
              )}
              <div className="ai-input-row">
                <input
                  value={aiInput}
                  onChange={(e) => setAiInput(e.target.value)}
                  placeholder="输入修改要求（如：把本章引文标楷体 / 清理错别字 / 重构小节标题）..."
                  onKeyDown={(e) => e.key === "Enter" && handleSendAI()}
                />
                <button className="btn btn-primary btn-sm" disabled={aiSending} onClick={handleSendAI}>
                  <Send size={13} /> {aiSending ? "执行中" : "执行"}
                </button>
              </div>
            </div>
          ) : (
            <div className="drawer-body fn-list">
              {chapter.footnotes.length === 0 ? (
                <div style={{ fontSize: 12.5, color: "var(--muted)", padding: 12, textAlign: "center" }}>
                  本章暂无脚注，可点击「+ 新增」或在段落右上角「⋯」移入脚注
                </div>
              ) : (
                chapter.footnotes.map((fn) => (
                  <div key={fn.id} className="fn-card">
                    <span className="fn-marker">[{fn.marker}]</span>
                    <textarea
                      rows={Math.max(1, Math.min(4, Math.ceil((fn.text || "").length / 42)))}
                      value={fn.text}
                      placeholder="输入脚注内容..."
                      onChange={(e) => onUpdateFootnote(fn.id, e.target.value)}
                    />
                    <button className="icon-btn" onClick={() => onDeleteFootnote(fn.id)} title="删除脚注">
                      <Trash2 size={12} />
                    </button>
                  </div>
                ))
              )}
            </div>
          )}
        </div>
      )}
    </section>
  );
};
