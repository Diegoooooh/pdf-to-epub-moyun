import React, { useState } from "react";
import { BookChapter, TypesettingSettings } from "../types";
import { renderKindleInlineHTML } from "../utils/mathRenderer";

interface Props {
  bookTitle: string;
  chapter: BookChapter;
  isVertical: boolean;
  isEnglish: boolean;
  typesetting: TypesettingSettings;
  onUpdateTypesetting: (patch: Partial<TypesettingSettings>) => void;
  onToggleVertical: () => void;
}

export const RightKindlePreview: React.FC<Props> = ({
  bookTitle,
  chapter,
  isVertical,
  isEnglish,
  typesetting,
  onUpdateTypesetting,
  onToggleVertical
}) => {
  const [activeFootnote, setActiveFootnote] = useState<{ marker: string; text: string } | null>(
    null
  );

  const themeBg =
    typesetting.paperTheme === "night"
      ? "#181c1b"
      : typesetting.paperTheme === "sepia"
        ? "#f4ecd8"
        : "#faf6ed";
  const themeFg = typesetting.paperTheme === "night" ? "#d6dedc" : "#1d1e1c";

  function renderWithFootnotes(text: string): string {
    let h = renderKindleInlineHTML(text);
    if (isVertical) {
      h = h.replace(/“/g, "﹁").replace(/”/g, "﹂").replace(/‘/g, "﹃").replace(/’/g, "﹄");
    }
    h = h.replace(/\[\[fn:([^\]]+)\]\]/g, (_, mk) => {
      return `<button class="preview-fn-btn" data-fn="${mk}">[${mk}]</button>`;
    });
    return h;
  }

  return (
    <aside className="col-right">
      <div className="preview-toolbar">
        <span style={{ fontSize: 12, fontWeight: 700, color: "var(--ink)" }}>
          Kindle 实时仿真
        </span>
        <div style={{ display: "flex", gap: 6, alignItems: "center" }}>
          <button className="btn btn-sm" onClick={onToggleVertical}>
            {isVertical ? "竖排" : "横排"}
          </button>
          <select
            className="fluent-select"
            value={typesetting.paperTheme}
            onChange={(e) =>
              onUpdateTypesetting({
                paperTheme: e.target.value as TypesettingSettings["paperTheme"]
              })
            }
          >
            <option value="paper">纸白</option>
            <option value="sepia">护眼黄</option>
            <option value="night">夜间</option>
          </select>
          <button
            className="icon-btn"
            onClick={() =>
              onUpdateTypesetting({ fontSizePx: Math.max(12, typesetting.fontSizePx - 1) })
            }
          >
            A-
          </button>
          <span style={{ fontSize: 11 }}>{typesetting.fontSizePx}</span>
          <button
            className="icon-btn"
            onClick={() =>
              onUpdateTypesetting({ fontSizePx: Math.min(24, typesetting.fontSizePx + 1) })
            }
          >
            A+
          </button>
        </div>
      </div>

      <div
        className={`kindle-frame ${isVertical ? "vertical" : ""} ${isEnglish ? "english" : ""}`}
        style={{
          background: themeBg,
          color: themeFg,
          fontSize: `${typesetting.fontSizePx}px`,
          lineHeight: typesetting.lineHeight
        }}
        onClick={(e) => {
          const target = e.target as HTMLElement;
          const mk = target.getAttribute("data-fn");
          if (mk) {
            const found = chapter.footnotes.find((f) => String(f.marker) === mk);
            if (found) setActiveFootnote({ marker: found.marker, text: found.text });
          }
        }}
      >
        <div className="kindle-running-head">
          <span>{bookTitle}</span>
          <span>Kindle EPUB 3</span>
        </div>
        <h1>{chapter.title}</h1>
        {chapter.blocks.map((b) => {
          const htmlStr = renderWithFootnotes(b.text);
          if (b.kind === "heading2") {
            return <h2 key={b.id} dangerouslySetInnerHTML={{ __html: htmlStr }} />;
          }
          if (b.kind === "heading3") {
            return <h3 key={b.id} dangerouslySetInnerHTML={{ __html: htmlStr }} />;
          }
          if (b.kind === "kaitiQuote" || b.kind === "kaitiLetter") {
            return <blockquote key={b.id} dangerouslySetInnerHTML={{ __html: htmlStr }} />;
          }
          if (b.kind === "divider") {
            return (
              <div key={b.id} style={{ textAlign: "center", margin: "14px 0", opacity: 0.5 }}>
                ❖ ❖ ❖
              </div>
            );
          }
          return (
            <p
              key={b.id}
              style={{ textIndent: `${typesetting.firstLineIndentEm}em` }}
              dangerouslySetInnerHTML={{ __html: htmlStr }}
            />
          );
        })}

        {activeFootnote && (
          <div className="kindle-fn-popup">
            <div style={{ display: "flex", justifyContent: "space-between", marginBottom: 6 }}>
              <strong style={{ color: "#1d6b87" }}>Kindle 弹窗脚注预览</strong>
              <button className="btn btn-sm" onClick={() => setActiveFootnote(null)}>
                关闭
              </button>
            </div>
            <div>
              [{activeFootnote.marker}] {activeFootnote.text}
            </div>
          </div>
        )}
      </div>

      <div className="preview-footer">
        点击上标 [1] 预览弹窗脚注 · {isEnglish ? "Times New Roman 锁定" : "思源宋体 + 楷体子集"}
      </div>
    </aside>
  );
};
