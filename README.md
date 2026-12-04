# 墨韵 EPUB（MoYunEPUB）

> 专为人文社科、历史专著与扫描版中文 PDF 打造的 macOS 原生 EPUB 3.0 精排与编辑工作台。

## 核心特性

- **双模式 PDF 解析**：
  - **纯离线模式**：免费开箱即用，支持原生 PDF 提取、macOS Vision 本地 OCR、双栏自动重排、插图自动裁剪。
  - **PaddleOCR + AI 实时精排（BYOK 自带密钥）**：接入百度 PaddleOCR-VL 与 DeepSeek / 通义千问 / Gemini，采用 25 页合并批处理与差异指令（Diff/Patch），大幅降低 Token 消耗，并支持每批自动落盘断点续传。
- **出版级弹窗脚注引擎**：自动提取扫描页底脚注、合并跨页长注、按章从 `1` 重新编号，生成标准 EPUB 3.0 原生弹窗脚注（适配 Kindle / Apple Books / 微信读书），漏扫上标支持按页语义补定位。
- **楷体引文与书信精准识别**：融合本地版面特征与文本 AI 复核，自动区分正文与大段史料引文、书信、电文。
- **双字体自动嵌入 + 智能子集裁剪 + 锁定楷体**：
  - 默认内置 SIL OFL 开源出版级字体 **思源宋体（正文）** 与 **霞鹜文楷（楷体引文与书信）**，导出时自动按全书实际用字裁剪子集（仅增约 1–3 MB），在 **微信读书 / Apple Books / Kindle** 上与 Mac 预览所见即所得。
  - 支持 **锁定楷体引文与书信**：在阅读器切换正文字体时，正文、图注与脚注自由跟随切换，大段楷体引文与书信始终锁定保持楷体。
  - 支持在「排版设置」中一键替换为电脑本机的 `楷体_GB2312`、`方正楷体`、`方正书宋` 等任意 `.ttf / .otf` 字体。
- **三栏精修工作台**：支持目录拖拽与多级层级管理、封面更换（本地图片 / 拖拽 / 截取原 PDF 任意页）、全书正则查找替换、50 步全局撤回、AI 对话精修指令、现代横排 / 传统竖排（RTL）与繁简转换。

## 下载与安装（Apple Silicon Mac）

1. 前往本仓库右侧 **Releases** 页面，下载最新版 `MoYunEPUB-v1.0.0-arm64.dmg`。
2. 双击打开 DMG，将 **墨韵EPUB.app** 拖入右侧的 **Applications（应用程序）** 文件夹。

### 首次打开提示「已损坏」或「无法验证开发者」怎么办？

本软件为免费开源个人作品，未购买 Apple 年度付费开发者公证证书，macOS 首次启动时会触发系统安全拦截。请任选以下任一方式解除：

**方法一（推荐，一键命令）：**
打开「终端（Terminal）」，复制粘贴以下命令并回车：

```bash
xattr -cr /Applications/墨韵EPUB.app
```

执行完成后，直接双击「应用程序」中的 **墨韵EPUB** 即可正常打开。

**方法二（系统设置放行）：**
先双击尝试打开并关闭弹窗，随后前往「系统设置 → 隐私与安全性」，在页面底部找到被阻止的 **墨韵EPUB**，点击「仍要打开」。

## 快速上手

1. **纯离线转换**：直接将 PDF 或 EPUB 拖入窗口，选择「纯离线解析」即可在本地完成提取与精修。
2. **开启 PaddleOCR + AI 实时精排**：点击顶部钥匙图标打开「API 设置」，填写您自己的百度 AI Studio Token（PaddleOCR-VL）与 DeepSeek / 通义千问 / Gemini API Key。所有密钥与书籍存档仅保存在您的 Mac 本机，绝不上传至任何第三方服务器。
3. **替换为本机字体（如楷体_GB2312）**：在书籍编辑界面的右上角「排版设置 → 嵌入字体与楷体锁定」中点击「替换字体…」，选择 `.ttf` 或 `.otf` 文件即可实时同步预览并嵌入导出。

## 从源码自行编译

系统要求：macOS 14.0+（Apple Silicon），已安装 Xcode Command Line Tools（`xcode-select --install`）。

```bash
# 仅编译 .app（输出至 ./build/墨韵EPUB.app）
bash build.sh

# 一键编译并打包 .dmg 安装镜像（输出至 ./build/MoYunEPUB-v1.0.0-arm64.dmg）
bash build-dmg.sh 1.0.0
```

## 反馈与赞赏

- **问题反馈与建议**：欢迎在 GitHub Issues 提交。
- **赞赏支持**：上传 GitHub 后，可将您的微信/支付宝赞赏码图片放入 `docs/sponsor.png` 并在此处插入图片链接。

## 开源协议与第三方致谢

- 本项目源码采用 **GNU General Public License v3.0（GPLv3）** 开源，详见 `LICENSE`。衍生作品须以相同协议开源，禁止闭源套壳商用。
- 内置字体均遵循 **SIL Open Font License 1.1（SIL OFL）** 开源协议：
  - **思源宋体（Source Han Serif SC）** — Adobe & Google
  - **霞鹜文楷（LXGW WenKai）** — LXGW
- 内置字体子集裁剪引擎基于 **fontTools**（MIT License）。
