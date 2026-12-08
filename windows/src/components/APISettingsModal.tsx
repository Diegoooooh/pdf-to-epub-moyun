import React, { useState } from "react";
import { Eye, EyeOff, KeyRound, Network, RefreshCw } from "lucide-react";
import { APISettings } from "../types";

interface Props {
  api: APISettings;
  engineBase: string;
  initialTab?: 0 | 1;
  onSave: (api: APISettings) => Promise<void>;
  onClose: () => void;
}

const PADDLE_PRESETS = [
  { id: "PaddleOCR-VL-1.6", label: "PaddleOCR-VL-1.6（推荐）" },
  { id: "PP-StructureV3", label: "PP-StructureV3（版面/目录稳）" },
  { id: "PP-OCRv6", label: "PP-OCRv6（纯文字极速）" }
];

const LLM_PROVIDER_META: Record<
  APISettings["llmProvider"],
  { label: string; defaultModel: string; keyPlaceholder: string; presets: string[] }
> = {
  deepseek: {
    label: "DeepSeek（推荐）",
    defaultModel: "deepseek-chat",
    keyPlaceholder: "输入 DeepSeek API Key",
    presets: ["deepseek-chat", "deepseek-reasoner"]
  },
  gemini: {
    label: "Google Gemini",
    defaultModel: "gemini-2.5-flash",
    keyPlaceholder: "输入 Google Gemini API Key",
    presets: ["gemini-2.5-flash", "gemini-2.5-pro"]
  },
  openai: {
    label: "其他 OpenAI 兼容接口",
    defaultModel: "gpt-4o-mini",
    keyPlaceholder: "输入 OpenAI 兼容 API Key",
    presets: ["deepseek-chat", "qwen-plus", "gpt-4o-mini"]
  }
};

export const APISettingsModal: React.FC<Props> = ({
  api,
  engineBase,
  initialTab = 0,
  onSave,
  onClose
}) => {
  const [activeTab, setActiveTab] = useState<0 | 1>(initialTab);
  const [form, setForm] = useState<APISettings>({ ...api });
  const [revealPaddle, setRevealPaddle] = useState(false);
  const [revealLLM, setRevealLLM] = useState(false);

  const [fetchingModels, setFetchingModels] = useState(false);
  const [liveModels, setLiveModels] = useState<string[]>([]);
  const [testing, setTesting] = useState(false);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);
  const [statusOk, setStatusOk] = useState<boolean>(false);

  function switchTab(nextTab: 0 | 1) {
    setActiveTab(nextTab);
    setLiveModels([]);
    setStatusMsg(null);
  }

  async function postEngine<T>(path: string, payload: unknown): Promise<T> {
    const resp = await fetch(`${engineBase}${path}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload)
    });
    const data = await resp.json();
    if (!resp.ok) throw new Error(data.error || `HTTP ${resp.status}`);
    return data as T;
  }

  async function handleFetchPaddleModels() {
    await onSave(form);
    setFetchingModels(true);
    setStatusOk(false);
    setStatusMsg("正在从百度官方文档与远程清单拉取最新模型...");
    try {
      const res = await postEngine<{ ok: boolean; models: string[]; sourceSummary: string }>(
        "/api/settings/fetch_paddle_models",
        { api: form }
      );
      setLiveModels(res.models || []);
      setStatusOk(true);
      setStatusMsg(res.sourceSummary);
    } catch (e) {
      setStatusOk(false);
      setStatusMsg(`拉取失败：${String(e)}`);
    } finally {
      setFetchingModels(false);
    }
  }

  async function handleTestPaddle() {
    await onSave(form);
    setTesting(true);
    setStatusOk(false);
    setStatusMsg("正在校验 AI Studio 访问令牌（0 额度消耗）...");
    try {
      const res = await postEngine<{ ok: boolean; message: string }>("/api/settings/test_paddle", {
        api: form
      });
      setStatusOk(Boolean(res.ok));
      setStatusMsg(res.message);
    } catch (e) {
      setStatusOk(false);
      setStatusMsg(`测试失败：${String(e)}`);
    } finally {
      setTesting(false);
    }
  }

  async function handleFetchLLMModels() {
    await onSave(form);
    setFetchingModels(true);
    setStatusOk(false);
    setStatusMsg("正在拉取远程可用模型列表...");
    try {
      const res = await postEngine<{ ok: boolean; models: string[]; message: string }>(
        "/api/settings/fetch_llm_models",
        { api: form }
      );
      setLiveModels(res.models || []);
      setStatusOk(Boolean(res.ok));
      setStatusMsg(res.message);
    } catch (e) {
      setStatusOk(false);
      setStatusMsg(`拉取模型失败：${String(e)}`);
    } finally {
      setFetchingModels(false);
    }
  }

  async function handleTestLLM() {
    await onSave(form);
    setTesting(true);
    setStatusOk(false);
    setStatusMsg("正在测试文本接口连接...");
    try {
      const res = await postEngine<{ ok: boolean; message: string }>("/api/settings/test_llm", {
        api: form
      });
      setStatusOk(Boolean(res.ok));
      setStatusMsg(res.message);
    } catch (e) {
      setStatusOk(false);
      setStatusMsg(`连接测试失败：${String(e)}`);
    } finally {
      setTesting(false);
    }
  }

  const providerMeta = LLM_PROVIDER_META[form.llmProvider] || LLM_PROVIDER_META.deepseek;

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card modal-api-mac" onClick={(e) => e.stopPropagation()}>
        <div className="api-mac-header">
          <div style={{ display: "flex", alignItems: "center", gap: 6, fontWeight: 700, fontSize: 15 }}>
            <KeyRound size={16} color="var(--teal)" />
            <span>API 设置</span>
          </div>

          <div className="segmented-control">
            <button
              type="button"
              className={activeTab === 0 ? "active" : ""}
              onClick={() => switchTab(0)}
            >
              OCR 接口（百度 PaddleOCR）
            </button>
            <button
              type="button"
              className={activeTab === 1 ? "active" : ""}
              onClick={() => switchTab(1)}
            >
              文本精排 AI
            </button>
          </div>

          <button
            type="button"
            className="btn btn-primary btn-sm"
            onClick={async () => {
              await onSave(form);
              onClose();
            }}
          >
            保存并关闭
          </button>
        </div>

        <div className="api-mac-body">
          {activeTab === 0 ? (
            <>
              <div className="mac-group-card">
                <div className="mac-group-title">百度 AI Studio 访问令牌与接口</div>
                <div className="mac-field-row">
                  <input
                    className="mac-input mono"
                    type={revealPaddle ? "text" : "password"}
                    value={form.paddleToken}
                    onChange={(e) => setForm({ ...form, paddleToken: e.target.value })}
                    placeholder="粘贴 AI Studio 访问令牌 (TOKEN)"
                  />
                  <button
                    type="button"
                    className="icon-btn"
                    title={revealPaddle ? "隐藏令牌" : "显示令牌"}
                    onClick={() => setRevealPaddle((v) => !v)}
                  >
                    {revealPaddle ? <EyeOff size={15} /> : <Eye size={15} />}
                  </button>
                  {form.paddleToken && (
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => {
                        setForm({ ...form, paddleToken: "" });
                        setStatusMsg(null);
                      }}
                    >
                      清空
                    </button>
                  )}
                </div>

                <div className="mac-field-row">
                  <span className="mac-field-label">Job URL</span>
                  <input
                    className="mac-input mono"
                    value={form.paddleApiUrl}
                    onChange={(e) => setForm({ ...form, paddleApiUrl: e.target.value })}
                    placeholder="留空自动使用百度 AI Studio 官方 Job URL"
                  />
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setForm({ ...form, paddleApiUrl: "" })}
                  >
                    默认
                  </button>
                </div>

                <label className="mac-toggle-row">
                  <span>强制直连（忽略系统代理，国内直连百度更稳定）</span>
                  <input
                    type="checkbox"
                    checked={form.paddleBypassSystemProxy}
                    onChange={(e) => setForm({ ...form, paddleBypassSystemProxy: e.target.checked })}
                  />
                </label>
              </div>

              <div className="mac-group-card">
                <div className="mac-group-title">解析模型与自动分段</div>
                <div className="mac-field-row">
                  <span className="mac-field-label">模型名</span>
                  <input
                    className="mac-input mono"
                    value={form.paddleModel}
                    onChange={(e) => setForm({ ...form, paddleModel: e.target.value })}
                    placeholder="PaddleOCR-VL-1.6"
                  />
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={fetchingModels}
                    onClick={handleFetchPaddleModels}
                  >
                    <RefreshCw size={12} /> {fetchingModels ? "拉取中..." : "拉取列表"}
                  </button>
                </div>

                {liveModels.length > 0 ? (
                  <div className="mac-field-row">
                    <span className="mac-field-label">可用模型</span>
                    <select
                      className="mac-input"
                      value={form.paddleModel}
                      onChange={(e) => setForm({ ...form, paddleModel: e.target.value })}
                    >
                      {liveModels.map((m) => (
                        <option key={m} value={m}>
                          {m}
                        </option>
                      ))}
                    </select>
                  </div>
                ) : (
                  <div className="preset-chip-row">
                    <span style={{ fontSize: 12, color: "var(--muted)" }}>模型快选：</span>
                    {PADDLE_PRESETS.map((p) => (
                      <button
                        key={p.id}
                        type="button"
                        className={`preset-chip ${form.paddleModel === p.id ? "active" : ""}`}
                        onClick={() => setForm({ ...form, paddleModel: p.id })}
                      >
                        {p.label}
                      </button>
                    ))}
                  </div>
                )}

                <div className="mac-two-col">
                  <label className="mac-select-field">
                    <span>每段切分页数</span>
                    <select
                      className="mac-input"
                      value={form.paddlePagesPerBatch}
                      onChange={(e) => setForm({ ...form, paddlePagesPerBatch: Number(e.target.value) })}
                    >
                      <option value={5}>5 页 / 段（最快出结果）</option>
                      <option value={10}>10 页 / 段（推荐）</option>
                      <option value={15}>15 页 / 段</option>
                      <option value={20}>20 页 / 段</option>
                      <option value={50}>50 页 / 段</option>
                    </select>
                  </label>
                  <label className="mac-select-field">
                    <span>云端并发作业数</span>
                    <select
                      className="mac-input"
                      value={form.paddleConcurrency}
                      onChange={(e) => setForm({ ...form, paddleConcurrency: Number(e.target.value) })}
                    >
                      <option value={1}>1 路（推荐，防 500）</option>
                      <option value={2}>2 路</option>
                      <option value={3}>3 路</option>
                    </select>
                  </label>
                </div>

                <div className="mac-test-row">
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    disabled={testing || !form.paddleToken.trim()}
                    onClick={handleTestPaddle}
                  >
                    <Network size={13} /> {testing ? "校验中..." : "测试令牌与连接（0 额度消耗）"}
                  </button>
                </div>

                {statusMsg && (
                  <div className={`mac-status-banner ${statusOk ? "ok" : "err"}`}>
                    {statusMsg}
                  </div>
                )}
              </div>
            </>
          ) : (
            <>
              <div className="mac-group-card">
                <div className="mac-group-title">文本精排接口（分章 / 楷体 / 弹窗脚注）</div>
                <div className="mac-field-row">
                  <span className="mac-field-label">服务商</span>
                  <select
                    className="mac-input"
                    value={form.llmProvider}
                    onChange={(e) => {
                      const nextP = e.target.value as APISettings["llmProvider"];
                      const meta = LLM_PROVIDER_META[nextP];
                      setForm({
                        ...form,
                        llmProvider: nextP,
                        llmBaseUrl: "",
                        llmModel: meta.defaultModel
                      });
                      setLiveModels([]);
                      setStatusMsg(null);
                    }}
                  >
                    <option value="deepseek">DeepSeek（推荐）</option>
                    <option value="gemini">Google Gemini</option>
                    <option value="openai">其他 OpenAI 兼容接口</option>
                  </select>
                </div>

                <div className="mac-field-row">
                  <input
                    className="mac-input mono"
                    type={revealLLM ? "text" : "password"}
                    value={form.llmApiKey}
                    onChange={(e) => setForm({ ...form, llmApiKey: e.target.value })}
                    placeholder={providerMeta.keyPlaceholder}
                  />
                  <button
                    type="button"
                    className="icon-btn"
                    title={revealLLM ? "隐藏密钥" : "显示密钥"}
                    onClick={() => setRevealLLM((v) => !v)}
                  >
                    {revealLLM ? <EyeOff size={15} /> : <Eye size={15} />}
                  </button>
                  {form.llmApiKey && (
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => {
                        setForm({ ...form, llmApiKey: "" });
                        setLiveModels([]);
                        setStatusMsg(null);
                      }}
                    >
                      清空
                    </button>
                  )}
                </div>

                <div className="mac-field-row">
                  <span className="mac-field-label">Base URL</span>
                  <input
                    className="mac-input mono"
                    value={form.llmBaseUrl}
                    onChange={(e) => setForm({ ...form, llmBaseUrl: e.target.value })}
                    placeholder="留空自动使用当前服务商官方 Base URL，或填自定义中转站地址"
                  />
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setForm({ ...form, llmBaseUrl: "" })}
                  >
                    恢复默认
                  </button>
                </div>

                <label className="mac-toggle-row">
                  <span>强制直连（忽略系统代理）</span>
                  <input
                    type="checkbox"
                    checked={form.llmBypassSystemProxy}
                    onChange={(e) => setForm({ ...form, llmBypassSystemProxy: e.target.checked })}
                  />
                </label>

                <div className="mac-two-col">
                  <label className="mac-select-field">
                    <span>精排并发数</span>
                    <select
                      className="mac-input"
                      value={form.llmConcurrency}
                      onChange={(e) => setForm({ ...form, llmConcurrency: Number(e.target.value) })}
                    >
                      <option value={1}>1 路</option>
                      <option value={2}>2 路</option>
                      <option value={3}>3 路（推荐）</option>
                      <option value={4}>4 路</option>
                      <option value={5}>5 路</option>
                    </select>
                  </label>
                  <label className="mac-select-field">
                    <span>Token 策略</span>
                    <select
                      className="mac-input"
                      value={form.textPolishTokenMode}
                      onChange={(e) =>
                        setForm({
                          ...form,
                          textPolishTokenMode: e.target.value as APISettings["textPolishTokenMode"]
                        })
                      }
                    >
                      <option value="minimalStructure">极简结构模式（省约 85% Token，推荐）</option>
                      <option value="fullTextProofread">全文校对模式（含逐段错字纠错）</option>
                    </select>
                  </label>
                </div>
              </div>

              <div className="mac-group-card">
                <div className="mac-group-title">文本模型</div>
                <div className="mac-field-row">
                  <span className="mac-field-label">模型 ID</span>
                  <input
                    className="mac-input mono"
                    value={form.llmModel}
                    onChange={(e) => setForm({ ...form, llmModel: e.target.value })}
                    placeholder="例如 deepseek-chat"
                  />
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={fetchingModels || !form.llmApiKey.trim()}
                    onClick={handleFetchLLMModels}
                  >
                    <RefreshCw size={12} /> {fetchingModels ? "拉取中..." : "拉取列表"}
                  </button>
                </div>

                {liveModels.length > 0 ? (
                  <div className="mac-field-row">
                    <span className="mac-field-label">可用模型</span>
                    <select
                      className="mac-input"
                      value={form.llmModel}
                      onChange={(e) => setForm({ ...form, llmModel: e.target.value })}
                    >
                      {!liveModels.includes(form.llmModel) && form.llmModel && (
                        <option value={form.llmModel}>{form.llmModel}</option>
                      )}
                      {liveModels.map((m) => (
                        <option key={m} value={m}>
                          {m}
                        </option>
                      ))}
                    </select>
                  </div>
                ) : (
                  <div className="preset-chip-row">
                    <span style={{ fontSize: 12, color: "var(--muted)" }}>快选：</span>
                    {providerMeta.presets.map((m) => (
                      <button
                        key={m}
                        type="button"
                        className={`preset-chip ${form.llmModel === m ? "active" : ""}`}
                        onClick={() => setForm({ ...form, llmModel: m })}
                      >
                        {m}
                      </button>
                    ))}
                  </div>
                )}

                <div className="mac-test-row">
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    disabled={testing || !form.llmApiKey.trim()}
                    onClick={handleTestLLM}
                  >
                    <Network size={13} /> {testing ? "测试中..." : "测试文本接口连接"}
                  </button>
                </div>

                {statusMsg && (
                  <div className={`mac-status-banner ${statusOk ? "ok" : "err"}`}>
                    {statusMsg}
                  </div>
                )}
              </div>

              <div className="mac-group-card">
                <div className="mac-group-title">精修项</div>
                <div className="mac-switches-grid">
                  <label className="mac-toggle-row">
                    <span>自动分目录</span>
                    <input
                      type="checkbox"
                      checked={form.enableAutoTOCSplitting}
                      onChange={(e) => setForm({ ...form, enableAutoTOCSplitting: e.target.checked })}
                    />
                  </label>
                  <label className="mac-toggle-row">
                    <span>OCR 纠错与断行合并</span>
                    <input
                      type="checkbox"
                      checked={form.enableOCRCorrection}
                      onChange={(e) => setForm({ ...form, enableOCRCorrection: e.target.checked })}
                    />
                  </label>
                  <label className="mac-toggle-row">
                    <span>提取 Kindle 弹窗脚注</span>
                    <input
                      type="checkbox"
                      checked={form.enableFootnoteExtraction}
                      onChange={(e) => setForm({ ...form, enableFootnoteExtraction: e.target.checked })}
                    />
                  </label>
                  <label className="mac-toggle-row">
                    <span>识别楷体引文与书信</span>
                    <input
                      type="checkbox"
                      checked={form.enableKaitiDetection}
                      onChange={(e) => setForm({ ...form, enableKaitiDetection: e.target.checked })}
                    />
                  </label>
                  <label className="mac-toggle-row">
                    <span>清除页眉页脚与水印</span>
                    <input
                      type="checkbox"
                      checked={form.enableClutterRemoval}
                      onChange={(e) => setForm({ ...form, enableClutterRemoval: e.target.checked })}
                    />
                  </label>
                </div>
              </div>
            </>
          )}
        </div>
      </div>
    </div>
  );
};
