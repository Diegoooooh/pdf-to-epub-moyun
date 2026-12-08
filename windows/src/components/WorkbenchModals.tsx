import React, { useState } from "react";
import { Download } from "lucide-react";
import { open as openExternal } from "@tauri-apps/plugin-shell";
import { ClutterCandidate, PipelineJobStatus, QualityIssue, UpdateInfo } from "../types";

export const GlobalFindReplaceModal: React.FC<{
  onApply: (find: string, replace: string, wholeBook: boolean) => number;
  onClose: () => void;
}> = ({ onApply, onClose }) => {
  const [findText, setFindText] = useState("");
  const [replaceText, setReplaceText] = useState("");
  const [wholeBook, setWholeBook] = useState(true);
  const [msg, setMsg] = useState("");

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card" onClick={(e) => e.stopPropagation()}>
        <h2>全局查找与替换</h2>
        <label className="form-field" style={{ marginTop: 12 }}>
          <span>查找内容</span>
          <input value={findText} onChange={(e) => setFindText(e.target.value)} placeholder="输入要查找的词句" />
        </label>
        <label className="form-field">
          <span>替换为</span>
          <input value={replaceText} onChange={(e) => setReplaceText(e.target.value)} placeholder="留空表示删除" />
        </label>
        <label style={{ display: "flex", alignItems: "center", gap: 6, fontSize: 13, marginBottom: 12 }}>
          <input type="checkbox" checked={wholeBook} onChange={(e) => setWholeBook(e.target.checked)} />
          作用于全书所有章节（取消勾选则仅作用于当前章）
        </label>
        {msg && <div className="test-banner">{msg}</div>}
        <div className="modal-actions">
          <button className="btn" onClick={onClose}>关闭</button>
          <button
            className="btn btn-primary"
            onClick={() => {
              if (!findText) return;
              const hits = onApply(findText, replaceText, wholeBook);
              setMsg(`已完成替换，共处理 ${hits} 处段落`);
            }}
          >
            全部替换
          </button>
        </div>
      </div>
    </div>
  );
};

export const QualityCheckModal: React.FC<{
  issues: QualityIssue[];
  onJump: (chapterID: string, blockID?: string) => void;
  onClose: () => void;
}> = ({ issues, onJump, onClose }) => (
  <div className="modal-backdrop" onClick={onClose}>
    <div className="modal-card modal-wide" onClick={(e) => e.stopPropagation()}>
      <h2>全书质量体检（共发现 {issues.length} 项）</h2>
      <div className="modal-notes" style={{ maxHeight: 300 }}>
        {issues.length === 0 ? (
          <div>未发现空章、残余 LaTeX 外壳、水印或漏锚脚注，全书状态极佳！</div>
        ) : (
          issues.map((it, i) => (
            <div
              key={i}
              style={{
                padding: "8px 10px",
                borderBottom: "1px solid var(--border)",
                display: "flex",
                justifyContent: "space-between",
                alignItems: "center",
                gap: 10
              }}
            >
              <div>
                <strong>{it.chapterTitle}</strong>
                {it.page ? ` (P.${it.page})` : ""}：{it.summary}
              </div>
              <button
                className="btn btn-sm"
                onClick={() => {
                  onJump(it.chapterID, it.blockID);
                  onClose();
                }}
              >
                定位
              </button>
            </div>
          ))
        )}
      </div>
      <div className="modal-actions">
        <button className="btn btn-primary" onClick={onClose}>完成</button>
      </div>
    </div>
  </div>
);

export const ClutterCleanupModal: React.FC<{
  candidates: ClutterCandidate[];
  onRemove: (patterns: string[]) => void;
  onClose: () => void;
}> = ({ candidates, onRemove, onClose }) => {
  const [selected, setSelected] = useState<string[]>(candidates.map((c) => c.pattern));
  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card modal-wide" onClick={(e) => e.stopPropagation()}>
        <h2>页眉页脚与水印批量清理</h2>
        <div className="modal-notes" style={{ maxHeight: 280 }}>
          {candidates.length === 0 ? (
            <div>未检测到重复页眉、页脚或社交水印。</div>
          ) : (
            candidates.map((c) => (
              <label key={c.pattern} style={{ display: "flex", alignItems: "center", gap: 8, padding: "6px 0" }}>
                <input
                  type="checkbox"
                  checked={selected.includes(c.pattern)}
                  onChange={(e) =>
                    setSelected((prev) =>
                      e.target.checked ? [...prev, c.pattern] : prev.filter((x) => x !== c.pattern)
                    )
                  }
                />
                <span style={{ flex: 1 }}>「{c.sample}」</span>
                <span style={{ fontSize: 11.5, color: "var(--muted)" }}>{c.reason}</span>
              </label>
            ))
          )}
        </div>
        <div className="modal-actions">
          <button className="btn" onClick={onClose}>取消</button>
          <button
            className="btn btn-primary"
            disabled={selected.length === 0}
            onClick={() => {
              onRemove(selected);
              onClose();
            }}
          >
            清理选中项 ({selected.length})
          </button>
        </div>
      </div>
    </div>
  );
};

export const TOCResplitModal: React.FC<{
  initialOutline: string;
  onApply: (outline: string) => void;
  onClose: () => void;
}> = ({ initialOutline, onApply, onClose }) => {
  const [outline, setOutline] = useState(initialOutline);
  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card modal-wide" onClick={(e) => e.stopPropagation()}>
        <h2>0 Token 按目录重分全书</h2>
        <p className="modal-sub">
          使用 <code># 一级大章</code>、<code>## 二级小节</code>、<code>### 三级子节</code>（或缩进）编辑全书目录，点击应用即可瞬时重分。
        </p>
        <textarea
          className="fluent-textarea"
          rows={12}
          style={{ marginTop: 10, fontFamily: "Consolas, monospace" }}
          value={outline}
          onChange={(e) => setOutline(e.target.value)}
        />
        <div className="modal-actions" style={{ marginTop: 12 }}>
          <button className="btn" onClick={onClose}>取消</button>
          <button
            className="btn btn-primary"
            onClick={() => {
              onApply(outline);
              onClose();
            }}
          >
            应用新目录重分
          </button>
        </div>
      </div>
    </div>
  );
};

export const ProgressModal: React.FC<{
  job: PipelineJobStatus;
  onPause: () => void;
  onClose: () => void;
}> = ({ job, onPause, onClose }) => {
  const pct = Math.min(100, Math.round((job.completedBatches / Math.max(1, job.totalBatches)) * 100));
  return (
    <div className="modal-backdrop">
      <div className="modal-card modal-wide">
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
          <h2>墨韵精排进度</h2>
          <span style={{ fontSize: 12.5, color: "var(--muted)" }}>
            总耗时 {job.elapsedSec}s · 已完成 {job.completedBatches}/{job.totalBatches} 批
          </span>
        </div>
        <p style={{ fontSize: 13, margin: "8px 0" }}>{job.statusText}</p>
        <div className="progress-track">
          <div className="progress-fill" style={{ width: `${pct}%` }} />
        </div>
        <div style={{ fontSize: 12, color: "var(--teal)", margin: "6px 0 10px" }}>
          AI 缓存命中率：{job.cacheHitRate}% · 每完成 1 批自动落盘保存断点
        </div>
        <div className="modal-notes" style={{ maxHeight: 190 }}>
          {job.logs.join("\n")}
        </div>
        <div className="modal-actions">
          {job.state === "running" ? (
            <button className="btn" onClick={onPause}>
              暂停并保留已完成进度
            </button>
          ) : (
            <button className="btn btn-primary" onClick={onClose}>
              完成
            </button>
          )}
        </div>
      </div>
    </div>
  );
};

export const UpdateModal: React.FC<{
  info: UpdateInfo;
  engineBase: string;
  onSkipVersion: (version: string) => void;
  onClose: () => void;
}> = ({ info, engineBase, onSkipVersion, onClose }) => {
  const [downloading, setDownloading] = useState(false);
  const [percent, setPercent] = useState(0);
  const [errMsg, setErrMsg] = useState("");
  const [phaseText, setPhaseText] = useState("");

  async function handleOneClickUpdate() {
    if (!info.download_url || !info.asset_name.toLowerCase().endsWith(".exe")) {
      openExternal(info.download_url || info.release_page_url);
      onClose();
      return;
    }
    setDownloading(true);
    setErrMsg("");
    setPhaseText("正在连接 GitHub Releases 下载新版安装程序...");
    try {
      const startResp = await fetch(`${engineBase}/api/updater/download_and_launch`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          downloadUrl: info.download_url,
          assetName: info.asset_name
        })
      });
      if (!startResp.ok) throw new Error(`HTTP ${startResp.status}`);

      const poll = async () => {
        const stResp = await fetch(`${engineBase}/api/updater/status`);
        const st = await stResp.json();
        setPercent(st.percent || 0);

        if (st.state === "downloading") {
          setPhaseText(
            st.totalMB > 0
              ? `正在下载 ${info.asset_name}（${st.downloadedMB} / ${st.totalMB} MB）...`
              : `正在下载 ${info.asset_name}（已下载 ${st.downloadedMB} MB）...`
          );
          setTimeout(poll, 350);
        } else if (st.state === "launching") {
          setPercent(100);
          setPhaseText("下载校验完成，正在启动安装向导并关闭当前程序...");
          setTimeout(async () => {
            try {
              const { invoke } = await import("@tauri-apps/api/core");
              await invoke("exit_for_update");
            } catch {
              window.close();
            }
          }, 900);
        } else if (st.state === "error") {
          setDownloading(false);
          setErrMsg(st.error || "下载失败，请点击「前往下载页」手动下载。");
        }
      };
      setTimeout(poll, 400);
    } catch (e) {
      setDownloading(false);
      setErrMsg(`启动下载失败：${String(e)}`);
    }
  }

  return (
    <div className="modal-backdrop" onClick={() => !downloading && onClose()}>
      <div className="modal-card modal-wide" onClick={(e) => e.stopPropagation()}>
        <h2>发现新版本 {info.latest_version}</h2>
        <p className="modal-sub">
          当前版本：v{info.current_version} → 最新版本：{info.latest_version}（升级将保留所有本地书库与 API 配置）
        </p>
        <div className="modal-notes">{info.release_notes}</div>

        {downloading && (
          <div style={{ marginBottom: 12 }}>
            <div style={{ display: "flex", justifyContent: "space-between", fontSize: 12, color: "var(--teal)", marginBottom: 6 }}>
              <span>{phaseText}</span>
              <strong>{percent}%</strong>
            </div>
            <div className="progress-track">
              <div className="progress-fill" style={{ width: `${percent}%` }} />
            </div>
          </div>
        )}

        {errMsg && (
          <div className="test-banner" style={{ color: "#b91c1c", background: "rgba(220, 38, 38, 0.08)" }}>
            {errMsg}
          </div>
        )}

        <div className="modal-actions" style={{ justifyContent: "space-between" }}>
          <button
            className="btn btn-sm"
            disabled={downloading}
            onClick={() => {
              onSkipVersion(info.latest_version);
              onClose();
            }}
          >
            跳过此版本
          </button>
          <div style={{ display: "flex", gap: 8 }}>
            <button
              className="btn"
              disabled={downloading}
              onClick={() => {
                openExternal(info.release_page_url);
              }}
            >
              前往下载页
            </button>
            <button
              className="btn btn-primary"
              disabled={downloading}
              onClick={handleOneClickUpdate}
            >
              <Download size={14} /> {downloading ? "下载中..." : "立即更新"}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
};
