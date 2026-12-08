import React, { useState } from "react";
import { APISettings } from "../types";

interface Props {
  api: APISettings;
  onSave: (api: APISettings) => Promise<void>;
  onTest: (api: APISettings) => Promise<{ llm: string; paddle: string }>;
  onClose: () => void;
}

const PROVIDER_PRESETS: Record<string, { baseUrl: string; model: string }> = {
  deepseek: { baseUrl: "https://api.deepseek.com/v1", model: "deepseek-chat" },
  gemini: { baseUrl: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash" },
  openai: { baseUrl: "https://api.openai.com/v1", model: "gpt-4o-mini" }
};

export const APISettingsModal: React.FC<Props> = ({ api, onSave, onTest, onClose }) => {
  const [form, setForm] = useState<APISettings>({ ...api });
  const [testing, setTesting] = useState(false);
  const [testResult, setTestResult] = useState<string>("");

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card modal-wide" onClick={(e) => e.stopPropagation()}>
        <h2>API 与云端精排设置</h2>
        <p className="modal-sub">所有密钥仅保存在本机 %APPDATA%\MoYunEPUB，绝不上传第三方服务器。</p>

        <div className="form-section">
          <h3>1. 百度 PaddleOCR（复杂扫描书与单页重识）</h3>
          <label className="form-field">
            <span>PaddleOCR 接口地址 (API URL)</span>
            <input
              value={form.paddleApiUrl}
              onChange={(e) => setForm({ ...form, paddleApiUrl: e.target.value })}
              placeholder="粘贴你的百度 AI Studio PaddleOCR-VL 接口地址"
            />
          </label>
          <label className="form-field">
            <span>Access Token</span>
            <input
              type="password"
              value={form.paddleToken}
              onChange={(e) => setForm({ ...form, paddleToken: e.target.value })}
              placeholder="粘贴你的百度 PaddleOCR Token"
            />
          </label>
          <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 10 }}>
            <label className="form-field">
              <span>并发数（推荐 2）</span>
              <input
                type="number"
                min={1}
                max={5}
                value={form.paddleConcurrency}
                onChange={(e) => setForm({ ...form, paddleConcurrency: Number(e.target.value) || 2 })}
              />
            </label>
            <label className="form-field">
              <span>每批页数（推荐 10）</span>
              <input
                type="number"
                min={5}
                max={20}
                value={form.paddlePagesPerBatch}
                onChange={(e) => setForm({ ...form, paddlePagesPerBatch: Number(e.target.value) || 10 })}
              />
            </label>
          </div>
        </div>

        <div className="form-section">
          <h3>2. AI 结构精排与对话微调（DeepSeek / Gemini / OpenAI 兼容）</h3>
          <div style={{ display: "flex", gap: 8, marginBottom: 10 }}>
            {(["deepseek", "gemini", "openai"] as const).map((p) => (
              <button
                key={p}
                className={`btn btn-sm ${form.llmProvider === p ? "btn-primary" : ""}`}
                onClick={() =>
                  setForm({
                    ...form,
                    llmProvider: p,
                    llmBaseUrl: PROVIDER_PRESETS[p].baseUrl,
                    llmModel: PROVIDER_PRESETS[p].model
                  })
                }
              >
                {p.toUpperCase()}
              </button>
            ))}
          </div>
          <label className="form-field">
            <span>API Base URL</span>
            <input
              value={form.llmBaseUrl}
              onChange={(e) => setForm({ ...form, llmBaseUrl: e.target.value })}
              placeholder="如 https://api.deepseek.com/v1"
            />
          </label>
          <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 10 }}>
            <label className="form-field">
              <span>API Key</span>
              <input
                type="password"
                value={form.llmApiKey}
                onChange={(e) => setForm({ ...form, llmApiKey: e.target.value })}
                placeholder="sk-..."
              />
            </label>
            <label className="form-field">
              <span>模型名称</span>
              <input
                value={form.llmModel}
                onChange={(e) => setForm({ ...form, llmModel: e.target.value })}
                placeholder="deepseek-chat"
              />
            </label>
          </div>
        </div>

        {testResult && <div className="test-banner">{testResult}</div>}

        <div className="modal-actions">
          <button
            className="btn"
            disabled={testing}
            onClick={async () => {
              setTesting(true);
              setTestResult("正在测试连通性...");
              try {
                const r = await onTest(form);
                setTestResult(`AI：${r.llm} ｜ OCR：${r.paddle}`);
              } catch (err) {
                setTestResult(`测试失败：${String(err)}`);
              } finally {
                setTesting(false);
              }
            }}
          >
            测试连通性
          </button>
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
            保存配置
          </button>
        </div>
      </div>
    </div>
  );
};
