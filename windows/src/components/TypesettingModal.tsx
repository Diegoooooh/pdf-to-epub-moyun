import React, { useState } from "react";
import { open } from "@tauri-apps/plugin-dialog";
import { TypesettingSettings } from "../types";

interface Props {
  settings: TypesettingSettings;
  onSave: (ts: TypesettingSettings) => Promise<void>;
  onClose: () => void;
}

export const TypesettingModal: React.FC<Props> = ({ settings, onSave, onClose }) => {
  const [form, setForm] = useState<TypesettingSettings>({ ...settings });

  async function pickFont(field: "customBodyFontPath" | "customKaitiFontPath") {
    const selected = await open({
      multiple: false,
      filters: [{ name: "字体文件 (.ttf / .otf)", extensions: ["ttf", "otf"] }]
    });
    if (selected && !Array.isArray(selected)) {
      setForm({ ...form, [field]: selected });
    }
  }

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card modal-wide" onClick={(e) => e.stopPropagation()}>
        <h2>排版与字体设置</h2>
        <p className="modal-sub">导出 EPUB 3 时自动执行 fontTools 智能子集裁剪与 Kindle 兼容清洗。</p>

        <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 12, marginTop: 14 }}>
          <label className="form-field">
            <span>书籍模板</span>
            <select
              value={form.template}
              onChange={(e) => setForm({ ...form, template: e.target.value as "academic" | "novel" })}
            >
              <option value="academic">学术专著（标楷引文 + 弹窗脚注）</option>
              <option value="novel">文学小说（清爽段距）</option>
            </select>
          </label>
          <label className="form-field">
            <span>简繁转换输出</span>
            <select
              value={form.scriptMode}
              onChange={(e) =>
                setForm({
                  ...form,
                  scriptMode: e.target.value as TypesettingSettings["scriptMode"]
                })
              }
            >
              <option value="original">保持原字</option>
              <option value="simplified">转为简体中文</option>
              <option value="traditional">转为繁体中文</option>
            </select>
          </label>
          <label className="form-field">
            <span>行距 ({form.lineHeight.toFixed(2)})</span>
            <input
              type="range"
              min={1.4}
              max={2.2}
              step={0.05}
              value={form.lineHeight}
              onChange={(e) => setForm({ ...form, lineHeight: Number(e.target.value) })}
            />
          </label>
          <label className="form-field">
            <span>首行缩进 ({form.firstLineIndentEm} em)</span>
            <input
              type="number"
              min={0}
              max={4}
              step={0.5}
              value={form.firstLineIndentEm}
              onChange={(e) => setForm({ ...form, firstLineIndentEm: Number(e.target.value) })}
            />
          </label>
        </div>

        <div className="form-section" style={{ marginTop: 14 }}>
          <h3>自定义嵌入字体（留空则使用内置开源思源宋体 / 楷体）</h3>
          <div className="font-picker-row">
            <span>正文字体：{form.customBodyFontPath || "内置思源宋体 (SourceHanSerifSC)"}</span>
            <div style={{ display: "flex", gap: 6 }}>
              <button className="btn btn-sm" onClick={() => pickFont("customBodyFontPath")}>
                选择 .ttf/.otf
              </button>
              {form.customBodyFontPath && (
                <button className="btn btn-sm" onClick={() => setForm({ ...form, customBodyFontPath: "" })}>
                  恢复默认
                </button>
              )}
            </div>
          </div>
          <div className="font-picker-row">
            <span>楷体引文：{form.customKaitiFontPath || "内置楷体 (KaiTi_GB2312)"}</span>
            <div style={{ display: "flex", gap: 6 }}>
              <button className="btn btn-sm" onClick={() => pickFont("customKaitiFontPath")}>
                选择 .ttf/.otf
              </button>
              {form.customKaitiFontPath && (
                <button className="btn btn-sm" onClick={() => setForm({ ...form, customKaitiFontPath: "" })}>
                  恢复默认
                </button>
              )}
            </div>
          </div>
          <label style={{ display: "flex", alignItems: "center", gap: 8, fontSize: 13, marginTop: 8 }}>
            <input
              type="checkbox"
              checked={form.lockKaitiFont}
              onChange={(e) => setForm({ ...form, lockKaitiFont: e.target.checked })}
            />
            锁定引文与信件楷体字体（Kindle / Apple Books / 微信读书生效）
          </label>
        </div>

        <div className="modal-actions">
          <button className="btn" onClick={onClose}>
            取消
          </button>
          <button
            className="btn btn-primary"
            onClick={async () => {
              await onSave(form);
              onClose();
            }}
          >
            应用并保存
          </button>
        </div>
      </div>
    </div>
  );
};
