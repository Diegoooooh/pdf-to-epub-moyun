(function () {
  const cfg = window.MOYUN_SITE_CONFIG || {};
  const repoOwner = cfg.repoOwner || "Diegoooooh";
  const repoName = cfg.repoName || "pdf-to-epub-moyun";
  const fallbackVer = cfg.fallbackVersion || "v3.0.1";
  const repoBase = "https://github.com/" + repoOwner + "/" + repoName;
  const releasesUrl = repoBase + "/releases";
  const latestUrl = releasesUrl + "/latest";
  const issuesUrl = repoBase + "/issues";
  const sideloadlyUrl = cfg.sideloadlyUrl || "https://sideloadly.io/";
  const macCmdText = cfg.macUnblockCmd || "xattr -cr /Applications/墨韵EPUB.app";

  const rootMount = document.getElementById("app-root");
  if (!rootMount) return;

  rootMount.innerHTML = [
    '<header class="site-nav">',
    '  <div class="container nav-inner">',
    '    <a href="#top" class="brand">',
    '      <img src="./assets/logo-light.png" alt="墨韵EPUB" class="brand-logo brand-logo-light" />',
    '      <img src="./assets/logo-dark.png" alt="墨韵EPUB" class="brand-logo brand-logo-dark" />',
    '      <span>墨韵EPUB</span>',
    '      <span class="version-pill" id="nav-version-badge">' + fallbackVer.toUpperCase() + '</span>',
    '    </a>',
    '    <nav class="nav-links" aria-label="主导航">',
    '      <a href="#download">下载中心</a>',
    '      <a href="#simulator">实机体验</a>',
    '      <a href="#features">核心特性</a>',
    '      <a href="#gallery">图集预览</a>',
    '      <a href="#install">安装与日志</a>',
    '    </nav>',
    '    <div class="nav-actions">',
    '      <a class="icon-btn" href="' + repoBase + '" target="_blank" rel="noopener">GitHub</a>',
    '      <button class="icon-btn" id="theme-toggle" type="button" aria-label="切换浅色或深色主题">深色</button>',
    '    </div>',
    '  </div>',
    '</header>',

    '<main id="top">',
    '  <section class="hero" id="download">',
    '    <div class="container">',
    '      <div class="hero-header">',
    '        <div class="hero-eyebrow"><span class="dot"></span><span>V3.0.1 全端更新 · macOS / iOS / iPadOS</span></div>',
    '        <h1>把厚重学术 PDF，<br />精排成真正好读的 EPUB。</h1>',
    '        <p class="hero-subtitle">专为古籍、人文社科专著与外文文献打造的全端精排工作台。开源免费，支持中英文横排标点自动规范、传统竖排右翻、Kindle 弹窗脚注、原生 HarfBuzz 字体子集化与 <code>.moyun</code> 跨端续编。</p>',
    '      </div>',

    '      <div class="download-hub">',
    '        <div class="hub-top">',
    '          <div class="hub-title-group">',
    '            <h2 class="hub-title">全端统一下载入口</h2>',
    '            <span class="version-pill" id="hub-version-tag">' + fallbackVer + '</span>',
    '            <span class="hub-meta" id="hub-release-meta">正在同步 GitHub Release 最新版本信息…</span>',
    '          </div>',
    '          <a class="hub-release-link" href="' + releasesUrl + '" target="_blank" rel="noopener">查看全部版本与校验 →</a>',
    '        </div>',

    '        <div class="dl-grid">',
    '          <div class="dl-card primary">',
    '            <div>',
    '              <div class="dl-card-head">',
    '                <div class="dl-icon" aria-hidden="true"><svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="3" y="4" width="18" height="12" rx="2"/><path d="M2 20h20"/></svg></div>',
    '                <span class="dl-badge" id="dmg-meta-badge">macOS 14+</span>',
    '              </div>',
    '              <h3 class="dl-name">macOS 桌面端</h3>',
    '              <p class="dl-desc">Apple Silicon (M1–M4) 原生 <code>.dmg</code>，三栏精排、原页对照与批量导出。</p>',
    '            </div>',
    '            <a class="dl-cta" id="btn-download-dmg" href="' + latestUrl + '" target="_blank" rel="noopener">下载 .dmg 安装包</a>',
    '          </div>',

    '          <div class="dl-card primary">',
    '            <div>',
    '              <div class="dl-card-head">',
    '                <div class="dl-icon" aria-hidden="true"><svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="5" y="2" width="14" height="20" rx="3"/><line x1="12" y1="18" x2="12.01" y2="18"/></svg></div>',
    '                <span class="dl-badge" id="ipa-meta-badge">iOS / iPadOS 17+</span>',
    '              </div>',
    '              <h3 class="dl-name">iOS &amp; iPadOS 通用版</h3>',
    '              <p class="dl-desc">原版 <code>.ipa</code>，含灵动岛实时活动、后台保活、断点续传与全功能精排。</p>',
    '            </div>',
    '            <a class="dl-cta" id="btn-download-ipa" href="' + latestUrl + '" target="_blank" rel="noopener">下载 .ipa 安装包</a>',
    '          </div>',

    '          <div class="dl-card">',
    '            <div>',
    '              <div class="dl-card-head">',
    '                <div class="dl-icon" aria-hidden="true"><svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 2v12"/><path d="m7 9 5 5 5-5"/><rect x="4" y="16" width="16" height="5" rx="2"/></svg></div>',
    '                <span class="dl-badge">Win / Mac 通用</span>',
    '              </div>',
    '              <h3 class="dl-name">Sideloadly 签名工具</h3>',
    '              <p class="dl-desc">免费将 <code>.ipa</code> 安装至 iPhone / iPad，支持 Wi-Fi 自动续签，不强制使用 Mac。</p>',
    '            </div>',
    '            <a class="dl-cta" href="' + sideloadlyUrl + '" target="_blank" rel="noopener">前往 Sideloadly 官网</a>',
    '          </div>',

    '          <div class="dl-card">',
    '            <div>',
    '              <div class="dl-card-head">',
    '                <div class="dl-icon" aria-hidden="true"><svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z"/></svg></div>',
    '                <span class="dl-badge">备用加速</span>',
    '              </div>',
    '              <h3 class="dl-name">国内网盘分流</h3>',
    '              <p class="dl-desc" id="mirror-desc">适合 GitHub 直连较慢时使用，与官方 Release 保持同步更新。</p>',
    '            </div>',
    '            <a class="dl-cta" id="btn-download-mirror" href="' + releasesUrl + '" target="_blank" rel="noopener">国内网盘备用通道</a>',
    '          </div>',
    '        </div>',

    '        <div class="hub-foot">',
    '          <span>macOS 首次打开若提示「已损坏」，拖入「应用程序」后在终端执行：</span>',
    '          <div class="xattr-pill">',
    '            <code id="mac-cmd"></code>',
    '            <button class="copy-mini-btn" id="copy-mac-btn" type="button">复制命令</button>',
    '          </div>',
    '        </div>',
    '      </div>',
    '    </div>',
    '  </section>',

    '  <section class="section section-subtle" id="simulator">',
    '    <div class="container">',
    '      <div class="section-head">',
    '        <div class="section-kicker">Interactive Preview</div>',
    '        <h2>所见即所得的 Kindle 排版体验</h2>',
    '        <p>切换 4 种真实成书场景，亲自点按弹窗脚注、调节字号与纸张底色，感受内嵌思源宋体与楷体_GB2312 的阅读质感。</p>',
    '      </div>',
    '      <div class="sim-layout">',
    '        <div class="sim-controls">',
    '          <div>',
    '            <div class="sim-group-label">切换排版场景</div>',
    '            <div class="mode-pills" role="tablist">',
    '              <button class="mode-pill active" type="button" data-mode="kaiti">现代横排 · 楷体引文<small>正文思源宋体 + 锁定楷体史料引文</small></button>',
    '              <button class="mode-pill" type="button" data-mode="vertical">传统竖排 · 古籍右翻<small>原生竖排流式布局，保持原有竖排标点规则</small></button>',
    '              <button class="mode-pill" type="button" data-mode="footnote">EPUB 3 原生弹窗脚注<small>点击正文角标，原地弹出考据注释</small></button>',
    '              <button class="mode-pill" type="button" data-mode="punct">V3.0.1 横排标点自动规范<small>中英文自动识别，横排全角/半角一键统一</small></button>',
    '            </div>',
    '          </div>',
    '          <div>',
    '            <div class="sim-group-label">字号与纸张底色</div>',
    '            <div class="sim-toolbar-row">',
    '              <div class="size-controls"><button type="button" id="sim-font-dec" aria-label="减小字号">A-</button><button type="button" id="sim-font-inc" aria-label="增大字号">A+</button></div>',
    '              <div class="paper-dots"><button type="button" class="paper-dot active" data-paper="warm" aria-label="羊皮暖黄"></button><button type="button" class="paper-dot" data-paper="white" aria-label="纯白墨水"></button><button type="button" class="paper-dot" data-paper="night" aria-label="护眼暗夜"></button></div>',
    '            </div>',
    '          </div>',
    '        </div>',
    '        <div class="kindle-device">',
    '          <div class="kindle-screen paper-warm" id="kindle-screen">',
    '            <div class="kindle-topbar"><span id="sim-book-title">《唐代士族与文献考论》</span><span id="sim-mode-indicator">现代横排 · 思源宋体 + 楷体</span></div>',
    '            <div class="kindle-body" id="sim-content" style="font-size: 16px;"></div>',
    '            <div class="fn-popup" id="sim-fn-popup" role="dialog" aria-live="polite"><div class="fn-popup-head"><span id="sim-fn-title">注释 [1]</span><button type="button" class="fn-popup-close" id="sim-fn-close" aria-label="关闭注释">×</button></div><div id="sim-fn-text"></div></div>',
    '          </div>',
    '          <div class="kindle-chin">Kindle Paperwhite · EPUB 3.0</div>',
    '        </div>',
    '      </div>',
    '    </div>',
    '  </section>',

    '  <section class="section" id="features">',
    '    <div class="container">',
    '      <div class="section-head">',
    '        <div class="section-kicker">What\'s New &amp; Core Architecture</div>',
    '        <h2>V3.0.1 速度、兼容与排版全面进化</h2>',
    '        <p>每一项底层升级都来自真实学术读书与跨端精排场景，兼顾速度、还原度与零门槛使用。</p>',
    '      </div>',
    '      <div class="bento-grid">',
    '        <article class="bento-card span-2"><span class="bento-tag">V3.0.1 核心修复与提速</span><h3>彻底修复移动端 EPUB 导入，iPad 解析速度大幅提升</h3><p>重写 ZIP/ZIP64 解压与 OPF 探测引擎，全面兼容 GBK/Big5 中文路径、反斜杠与非标准压缩包，彻底解决「未找到有效的 content.opf」报错；同时引入 PDFKit 零重绘切片、动态轮询（1.5s 起步）、6 路并发插图下载与灵动岛节流，显著加速 iPad 上传与云端解析。</p></article>',
    '        <article class="bento-card"><span class="bento-tag">V3.0.1 智能标点</span><h3>中英文横排标点自动规范</h3><p>导入 PDF / EPUB 时自动判定中英文书稿：中文横排智能规范全角标点并保护小数、网址与脚注标记；英文横排清理误入的中文符号；并提供设置开关与一键全书规范按钮。严格限定现代横排，传统竖排保持原有标点规则。</p></article>',
    '        <article class="bento-card"><span class="bento-tag">全端联动</span><h3>.moyun 工程包 &amp; 扫码同步</h3><p>Mac 端重度精排与 iPad / iPhone 碎片校对通过 <code>.moyun</code> 单文件工程包隔空投送无缝接力；API 密钥支持加密二维码或相册截图一键导入系统 Keychain。</p></article>',
    '        <article class="bento-card"><span class="bento-tag">云端 + 离线双擎</span><h3>PaddleOCR + AI 精排与断点续传</h3><p>内置 Apple Vision 纯离线识别，也支持百度 PaddleOCR-VL 搭配 DeepSeek / Gemini / OpenAI 精排；全端自带分段断点续传，iOS / iPadOS 支持静音后台保活与灵动岛进度显示。</p></article>',
    '        <article class="bento-card"><span class="bento-tag">原生 C++17 引擎</span><h3>HarfBuzz 离线字体子集化</h3><p>导出时直接按全书实际用字裁剪思源宋体与楷体_GB2312，整本字库仅增 1–3 MB，彻底解决 Kindle 与微信读书换字导致楷体引文丢失的问题。</p></article>',
    '      </div>',
    '    </div>',
    '  </section>',

    '  <section class="section section-subtle" id="gallery">',
    '    <div class="container">',
    '      <div class="section-head">',
    '        <div class="section-kicker">Visual Showcase</div>',
    '        <h2>全端宣传图与真实界面一览</h2>',
    '        <p>左右滑动浏览，点击任意卡片可放大全屏查看细节。</p>',
    '      </div>',
    '      <div class="gallery-bar">',
    '        <div class="gallery-tabs" role="tablist">',
    '          <button class="gallery-tab active" type="button" data-gallery="mac">Mac 宣传图 (6张)</button>',
    '          <button class="gallery-tab" type="button" data-gallery="mobile">iOS &amp; iPadOS 图解 (10张)</button>',
    '          <button class="gallery-tab" type="button" data-gallery="ui">真实软件界面 (2张)</button>',
    '        </div>',
    '        <div class="carousel-nav"><button class="carousel-arrow" id="carousel-prev" type="button" aria-label="上一张">←</button><button class="carousel-arrow" id="carousel-next" type="button" aria-label="下一张">→</button></div>',
    '      </div>',
    '      <div class="carousel-track" id="carousel-track" aria-live="polite"></div>',
    '    </div>',
    '  </section>',

    '  <section class="section" id="install">',
    '    <div class="container">',
    '      <div class="section-head">',
    '        <div class="section-kicker">iOS &amp; iPadOS Installation</div>',
    '        <h2>4 步通过 Sideloadly 安装 iPhone / iPad 版</h2>',
    '        <p>无需 Apple 开发者年费，Windows 与 Mac 均可操作，装好后与 Xcode 直装效果完全一致。</p>',
    '      </div>',
    '      <div class="steps-grid">',
    '        <div class="step-card"><div class="step-num">01</div><h3>准备安装包与工具</h3><p>在上方统一下载中心获取最新的 <code>MoYunEPUB-v3.0.1-iOS-iPadOS.ipa</code>，并在电脑安装官方 Sideloadly。</p></div>',
    '        <div class="step-card"><div class="step-num">02</div><h3>连接设备并一键签名</h3><p>数据线连接 iPhone / iPad，打开 Sideloadly 拖入 <code>.ipa</code>，输入任意普通 Apple ID 并点击 <strong>Start</strong> 等待写入。</p></div>',
    '        <div class="step-card"><div class="step-num">03</div><h3>信任证书与开发者模式</h3><p>在设备进入「设置 → 通用 → VPN 与设备管理」信任个人证书；首次自签需在「隐私与安全性」底部开启「开发者模式」并重启。</p></div>',
    '        <div class="step-card"><div class="step-num">04</div><h3>开启 Wi-Fi 自动续签</h3><p>免费个人证书有效期为 7 天。同一局域网下电脑开启 Sideloadly 后台即可 Wi-Fi 自动无感续签，书库数据永久保留。</p></div>',
    '      </div>',
    '      <div class="install-notes">',
    '        <div class="note-box warn"><strong>Windows 用户必看：</strong>请务必从苹果官网下载安装<strong>网页版 iTunes 与 iCloud</strong>，切勿使用微软商店（Microsoft Store）版本，否则 Sideloadly 无法识别设备或完成验证。</div>',
    '        <div class="note-box teal"><strong>保留灵动岛提示：</strong>在 Sideloadly 展开 <em>Advanced Options</em> 时，请<strong>切勿勾选 Remove Extensions</strong>，以完整保留灵动岛与锁屏实时活动组件。</div>',
    '      </div>',
    '    </div>',
    '  </section>',

    '  <section class="section section-subtle" id="changelog">',
    '    <div class="container">',
    '      <div class="section-head">',
    '        <div class="section-kicker">Release Notes</div>',
    '        <h2>更新日志</h2>',
    '        <p>默认展示最新版本变动，过往版本可按需展开查阅。</p>',
    '      </div>',
    '      <div class="changelog-latest">',
    '        <div class="changelog-head"><h3>V3.0.1 · 移动端导入修复、iPad 极速解析与中英文横排标点规范</h3><span class="changelog-date">2026-12 · 全端同步更新</span></div>',
    '        <ul class="changelog-list">',
    '          <li><strong>修复移动端 EPUB 导入报错</strong>：升级 <code>EPUBZipArchive</code> 与 <code>EPUBImporter</code>，支持 ZIP64、GBK/Big5 文件名、反斜杠路径及不规范 <code>container.xml</code> 兜底扫描，彻底解决「未找到有效的 content.opf」。</li>',
    '          <li><strong>iPad 上传与解析大幅提速</strong>：采用 PDFKit 零重绘抽页切片、默认 20 页/段 + 3 路并发、动态轮询（1.5s 起步）、插图 6 路并发下载及灵动岛 IPC 节流。</li>',
    '          <li><strong>中英文横排标点自动规范</strong>：导入时自动识别书稿语言，中文横排统一全角标点并保护小数/网址/脚注，英文横排清理误入中文标点；排版设置新增开关与「一键规范全书横排标点」按钮（严格限定现代横排，竖排维持既有规则）。</li>',
    '          <li><strong>工程细节优化</strong>：消除 Xcode <code>UNUserNotificationCenter</code> 并发编译警告，同步升级官网至纯白极简全端统一下载中心。</li>',
    '        </ul>',
    '      </div>',
    '      <div class="accordion-group">',
    '        <details class="accordion"><summary>V3.0.0 · 跨平台 iOS / iPadOS 原生客户端与 HarfBuzz 离线字体子集化</summary><div class="accordion-body"><ul><li>推出原生 iOS / iPadOS 通用客户端，支持三栏 iPad 精排、灵动岛实时活动、后台静音保活与断点续传。</li><li>新增 <code>.moyun</code> 单文件跨端工程包与二维码 / 相册截图一键同步 API 密钥至系统 Keychain。</li><li>全端内置 HarfBuzz C++17 离线字体子集裁剪，导出 EPUB 3.0 完美锁定正文宋体与楷体引文。</li></ul></div></details>',
    '        <details class="accordion"><summary>V2.4.0 / V2.3.0 · 多行脚注卡片抽屉、剪贴板贴图与原页页码平移</summary><div class="accordion-body"><ul><li>升级脚注管理器与双端逐段原页对照，支持修改某段原书页码并一键顺延本章后续段落。</li><li>支持剪贴板直接粘贴封面与插图、相邻段落一键并入插图注解、漏页补扫与 AI 零改写补标点。</li></ul></div></details>',
    '        <details class="accordion"><summary>V2.2.0 / V2.1.0 · 古籍竖排右翻、三线表与标准目录重构</summary><div class="accordion-body"><ul><li>支持影印古籍竖排转横排与传统竖排右翻导出、复杂表格高清截图与简单表格三线表渲染。</li><li>引入自由分段、一键清理页眉页脚杂乱信息、按标准目录重分全书与 50 步撤回历史。</li></ul></div></details>',
    '      </div>',
    '    </div>',
    '  </section>',

    '  <section class="section" id="faq">',
    '    <div class="container">',
    '      <div class="section-head"><div class="section-kicker">FAQ</div><h2>常见问题</h2></div>',
    '      <div class="accordion-group">',
    '        <details class="accordion"><summary>macOS 打开提示「软件已损坏，无法打开」怎么办？</summary><div class="accordion-body">因为个人开源项目未购买每年 99 美元的 Apple 开发者公证签名，macOS 会默认拦截。把 <code>墨韵EPUB.app</code> 拖进「应用程序」后，在终端执行首屏一键复制的解除隔离命令即可正常打开。</div></details>',
    '        <details class="accordion"><summary>为什么「中英文标点规范」仅适用于现代横排，不作用于传统竖排？</summary><div class="accordion-body">古籍与传统竖排对直角引号（「」『』）、专名号、破折号及顿号有专门的竖排排布规范，因此墨韵EPUB 严格将自动标点规范限定在「现代横排」模式，切换至「传统竖排」时自动跳过，完全保留竖排既有规则。</div></details>',
    '        <details class="accordion"><summary>移动端导入大部头 PDF 中途切后台或断网会白跑吗？</summary><div class="accordion-body">不会。解析期间自动开启低功耗静音混合保活（不打断音乐或视频）并在灵动岛实时显示进度；每一分段完成后都会写入本地断点缓存，即便中断也可下次从断点无缝续传。</div></details>',
    '        <details class="accordion"><summary>我的 API Key 安全吗？会上传到第三方服务器吗？</summary><div class="accordion-body">全部 API Key 仅存储在你本机的系统钥匙串（Keychain）中，请求直接发往你配置的百度 AI Studio 或大模型服务商官方接口，墨韵EPUB 不设任何中转服务器。</div></details>',
    '      </div>',
    '    </div>',
    '  </section>',
    '</main>',

    '<footer class="site-footer">',
    '  <div class="container footer-grid">',
    '    <div class="footer-meta">',
    '      <div class="brand"><img src="./assets/logo-light.png" alt="墨韵EPUB" class="brand-logo brand-logo-light" /><img src="./assets/logo-dark.png" alt="墨韵EPUB" class="brand-logo brand-logo-dark" /><span>墨韵EPUB</span></div>',
    '      <div id="footer-contact">开源免费 · ' + (cfg.contactHint || "小红书同名账号 / GitHub Issues 反馈") + '</div>',
    '      <div class="footer-links">',
    '        <a href="' + repoBase + '" target="_blank" rel="noopener">GitHub 仓库</a>',
    '        <a href="' + releasesUrl + '" target="_blank" rel="noopener">历史版本</a>',
    '        <a href="' + issuesUrl + '" target="_blank" rel="noopener">问题反馈</a>',
    '        <a href="' + sideloadlyUrl + '" target="_blank" rel="noopener">Sideloadly</a>',
    '      </div>',
    '    </div>',
    '    <div class="sponsor-card">',
    '      <img src="' + (cfg.sponsorImagePath || "./sponsor.png") + '" alt="赞赏支持作者" class="sponsor-qr" id="sponsor-qr-img" />',
    '      <div class="sponsor-text"><h4>请作者喝杯咖啡</h4><p id="sponsor-caption">' + (cfg.sponsorCaption || "若墨韵EPUB 为你的学术阅读节省了时间，欢迎请作者喝杯咖啡") + '</p></div>',
    '    </div>',
    '  </div>',
    '</footer>',

    '<div class="lightbox" id="lightbox" role="dialog" aria-modal="true" aria-label="图片放大预览">',
    '  <div class="lightbox-inner">',
    '    <img class="lightbox-img" id="lightbox-img" src="" alt="" />',
    '    <div class="lightbox-bar">',
    '      <button class="lightbox-btn" id="lb-prev" type="button">← 上一张</button>',
    '      <span id="lb-caption"></span>',
    '      <button class="lightbox-btn" id="lb-next" type="button">下一张 →</button>',
    '      <button class="lightbox-btn" id="lb-close" type="button">关闭 (ESC)</button>',
    '    </div>',
    '  </div>',
    '</div>'
  ].join("\n");

  /* 1. Light / Dark Theme Toggle (Default Pure White Light-First) */
  const root = document.documentElement;
  const themeBtn = document.getElementById("theme-toggle");
  function applyTheme(theme) {
    if (theme === "dark") {
      root.setAttribute("data-theme", "dark");
      themeBtn.textContent = "浅色";
    } else {
      root.removeAttribute("data-theme");
      themeBtn.textContent = "深色";
    }
  }
  if (localStorage.getItem("moyun_site_theme") === "dark") applyTheme("dark");
  themeBtn.addEventListener("click", function () {
    const next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
    localStorage.setItem("moyun_site_theme", next);
    applyTheme(next);
  });

  /* 2. Apply Mirror Config */
  const mirrorBtn = document.getElementById("btn-download-mirror");
  const mirrorDesc = document.getElementById("mirror-desc");
  if (cfg.mirrorDownloadUrl) {
    mirrorBtn.href = cfg.mirrorDownloadUrl;
    mirrorBtn.textContent = cfg.mirrorDownloadLabel || "打开国内网盘下载";
  } else {
    mirrorBtn.href = releasesUrl;
    mirrorBtn.textContent = "前往 Releases 分流页";
    mirrorDesc.textContent = "暂未配置第三方网盘链接，可先通过 GitHub Releases 高速节点下载。";
  }

  /* 3. Dynamic GitHub Release Sync */
  function formatBytes(bytes) {
    if (!bytes || bytes <= 0) return "";
    const mb = bytes / (1024 * 1024);
    return mb >= 1 ? mb.toFixed(1) + " MB" : Math.round(bytes / 1024) + " KB";
  }

  async function syncLatestRelease() {
    const navBadge = document.getElementById("nav-version-badge");
    const hubTag = document.getElementById("hub-version-tag");
    const hubMeta = document.getElementById("hub-release-meta");
    const dmgBtn = document.getElementById("btn-download-dmg");
    const ipaBtn = document.getElementById("btn-download-ipa");
    const dmgBadge = document.getElementById("dmg-meta-badge");
    const ipaBadge = document.getElementById("ipa-meta-badge");

    try {
      const res = await fetch("https://api.github.com/repos/" + repoOwner + "/" + repoName + "/releases/latest", {
        headers: { Accept: "application/vnd.github+json" }
      });
      if (!res.ok) throw new Error("HTTP " + res.status);
      const rel = await res.json();
      const tag = rel.tag_name || fallbackVer;
      const pubDate = rel.published_at ? rel.published_at.slice(0, 10) : "";

      navBadge.textContent = tag.toUpperCase();
      hubTag.textContent = tag;
      hubMeta.textContent = pubDate ? "更新于 " + pubDate + " · 官方 GitHub Releases 直链" : "官方 GitHub Releases 直链";

      const assets = Array.isArray(rel.assets) ? rel.assets : [];
      const dmg = assets.find(function (a) { return /\.dmg$/i.test(a.name); });
      const ipa = assets.find(function (a) { return /\.ipa$/i.test(a.name); });

      if (dmg && dmg.browser_download_url) {
        dmgBtn.href = dmg.browser_download_url;
        const sz = formatBytes(dmg.size);
        if (sz) dmgBadge.textContent = "macOS 14+ · " + sz;
      }
      if (ipa && ipa.browser_download_url) {
        ipaBtn.href = ipa.browser_download_url;
        const sz = formatBytes(ipa.size);
        if (sz) ipaBadge.textContent = "iOS/iPadOS · " + sz;
      }
    } catch (_) {
      navBadge.textContent = fallbackVer.toUpperCase();
      hubTag.textContent = fallbackVer;
      hubMeta.textContent = "点击下方入口直达最新 Release 下载";
    }
  }
  syncLatestRelease();

  /* 4. Copy macOS unblock command */
  const copyBtn = document.getElementById("copy-mac-btn");
  const macCmdEl = document.getElementById("mac-cmd");
  if (macCmdEl) macCmdEl.textContent = macCmdText;
  if (copyBtn) {
    copyBtn.addEventListener("click", async function () {
      try {
        await navigator.clipboard.writeText(macCmdText);
        copyBtn.textContent = "已复制 ✓";
        setTimeout(function () { copyBtn.textContent = "复制命令"; }, 1800);
      } catch (_) {
        copyBtn.textContent = "请手动复制";
      }
    });
  }

  /* 5. Compact 4-Mode Interactive Kindle Simulator */
  const simScreen = document.getElementById("kindle-screen");
  const simContent = document.getElementById("sim-content");
  const simTitle = document.getElementById("sim-book-title");
  const simIndicator = document.getElementById("sim-mode-indicator");
  const fnPopup = document.getElementById("sim-fn-popup");
  const fnTitle = document.getElementById("sim-fn-title");
  const fnText = document.getElementById("sim-fn-text");

  const SIM_MODES = {
    kaiti: {
      title: "《唐代士族与文献考论》",
      indicator: "现代横排 · 思源宋体 + 楷体",
      vertical: false,
      html: '<p>唐初修史，于关东旧族谱牒多所参稽。颜氏自北齐入隋唐，历代皆以儒学、书艺见称于世，其家训与碑铭互为表里。</p><div class="kaiti-quote">“夫圣贤之书，教人诚孝，慎言检迹，立身扬名，亦已备矣。魏晋以来，所著诸子，理重事复，递相模效。”——《颜氏家训·序致》</div><p>墨韵EPUB 在识别 PDF 版面时，会自动区分正文宋体与引文楷体，并通过 HarfBuzz 离线裁剪嵌入子集字体，在 Kindle 换字时依旧牢牢锁定楷体引文。</p>'
    },
    vertical: {
      title: "《颜氏家训集解》（竖排右翻）",
      indicator: "传统竖排 · 保持原有竖排标点",
      vertical: true,
      html: "<p>夫同言而信，信其所亲；同命而行，行其所服。禁童子之暴谑，则师友之诫，不如傅婢之指挥；止凡人之斗阋，则尧舜之道，不如寡妻之诲谕。</p><p>传统竖排模式下，墨韵EPUB 严格遵循既有竖排与直角引号规范，绝不套用现代横排标点替换规则，还原线装书般的纵行阅读韵律。</p>"
    },
    footnote: {
      title: "《敦煌文书校注示例》",
      indicator: "EPUB 3 原生弹窗脚注（点击蓝绿角标）",
      vertical: false,
      html: '<p>按敦煌写本伯三三一一号所载唐代官文书格式<span class="fn-trigger" data-fn="1">[1]</span>，凡涉及州县呈报者，皆于卷尾署判官与长史衔名，与传世石刻互证，颇可补两《唐书》职官志之阙<span class="fn-trigger" data-fn="2">[2]</span>。</p><p>点击上方任意编号即可体验 Kindle / Apple Books 原生 EPUB 3 弹窗脚注效果，无需反复翻跳至章末。</p>'
    },
    punct: {
      title: "V3.0.1 中英文横排标点自动规范",
      indicator: "自动检测语种 · 仅限现代横排",
      vertical: false,
      html: '<div class="punct-compare"><div class="punct-box"><h4>中文横排 · 自动统一全角</h4><div>导入原稿：史料记载,公元643年(贞观十七年),图画功臣于凌烟阁!详见 https://example.com 与第 3.14 节.</div><div style="margin-top:8px;color:var(--accent);font-weight:700;">规范输出：史料记载，公元643年（贞观十七年），图画功臣于凌烟阁！详见 https://example.com 与第 3.14 节。</div></div><div class="punct-box"><h4>英文横排 · 清理误入全角</h4><div>Raw OCR：In 1998，the archive（Vol. 2）was digitized；see Section 4.2！</div><div style="margin-top:8px;color:var(--accent);font-weight:700;">Normalized：In 1998, the archive (Vol. 2) was digitized; see Section 4.2!</div></div></div>'
    }
  };

  const FOOTNOTES = {
    "1": "伯三三一一号（P.3311）现藏法国国家图书馆，卷背存唐代公文草稿数件，字体兼具行楷笔意。",
    "2": "参《旧唐书》卷四十四《职官志三》及严耕望《唐仆尚丞郎表》相关考证。"
  };

  let simFontSize = 16;
  function renderSim(modeKey) {
    const m = SIM_MODES[modeKey] || SIM_MODES.kaiti;
    fnPopup.classList.remove("open");
    simTitle.textContent = m.title;
    simIndicator.textContent = m.indicator;
    simContent.classList.toggle("vertical-mode", m.vertical);
    simContent.innerHTML = m.html;
    simContent.querySelectorAll(".fn-trigger").forEach(function (el) {
      el.addEventListener("click", function () {
        const id = el.getAttribute("data-fn");
        fnTitle.textContent = "注释 [" + id + "]";
        fnText.textContent = FOOTNOTES[id] || "";
        fnPopup.classList.add("open");
      });
    });
  }

  document.querySelectorAll(".mode-pill").forEach(function (btn) {
    btn.addEventListener("click", function () {
      document.querySelectorAll(".mode-pill").forEach(function (b) { b.classList.remove("active"); });
      btn.classList.add("active");
      renderSim(btn.getAttribute("data-mode"));
    });
  });

  document.getElementById("sim-fn-close").addEventListener("click", function () { fnPopup.classList.remove("open"); });
  document.getElementById("sim-font-dec").addEventListener("click", function () {
    simFontSize = Math.max(13, simFontSize - 1);
    simContent.style.fontSize = simFontSize + "px";
  });
  document.getElementById("sim-font-inc").addEventListener("click", function () {
    simFontSize = Math.min(22, simFontSize + 1);
    simContent.style.fontSize = simFontSize + "px";
  });
  document.querySelectorAll(".paper-dot").forEach(function (dot) {
    dot.addEventListener("click", function () {
      document.querySelectorAll(".paper-dot").forEach(function (d) { d.classList.remove("active"); });
      dot.classList.add("active");
      simScreen.className = "kindle-screen paper-" + dot.getAttribute("data-paper");
    });
  });
  renderSim("kaiti");

  /* 6. Tabbed Horizontal Carousel + Full-Screen Lightbox */
  const GALLERIES = {
    mac: [
      { src: "./promo-v3.0/v3.0-01-hero.png", title: "V3.0 全端发布总览", tag: "01 / 06", portrait: false },
      { src: "./promo-v3.0/v3.0-02-core.png", title: "双擎 OCR 与 HarfBuzz 核心架构", tag: "02 / 06", portrait: false },
      { src: "./promo-v3.0/v3.0-03-workbench.png", title: "Mac 三栏精排工作台", tag: "03 / 06", portrait: false },
      { src: "./promo-v3.0/v3.0-04-clipboard.png", title: "剪贴板插图与封面快捷处理", tag: "04 / 06", portrait: false },
      { src: "./promo-v3.0/v3.0-05-academic.png", title: "古籍竖排、三线表与弹窗脚注", tag: "05 / 06", portrait: false },
      { src: "./promo-v3.0/v3.0-06-ecosystem.png", title: "Mac + iOS / iPadOS 全端生态", tag: "06 / 06", portrait: false }
    ],
    mobile: [
      { src: "./promo-mobile-v3.0/mobile-01-cover.png", title: "iOS / iPadOS 移动端总览", tag: "01 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-02-library.png", title: "移动端书库与断点续传", tag: "02 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-03-workbench.png", title: "iPad 三栏与手机精排界面", tag: "03 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-04-island.png", title: "灵动岛与后台静音保活", tag: "04 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-05-mac-sync.png", title: "扫码同步密钥与 .moyun 续编", tag: "05 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-06-engine.png", title: "离线 Vision 与云端双引擎", tag: "06 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-07-install1.png", title: "安装教程 1：准备工作", tag: "07 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-08-install2.png", title: "安装教程 2：Sideloadly 签名", tag: "08 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-09-install3.png", title: "安装教程 3：设备信任与开发者模式", tag: "09 / 10", portrait: true },
      { src: "./promo-mobile-v3.0/mobile-10-install4.png", title: "安装教程 4：Wi-Fi 自动续签", tag: "10 / 10", portrait: true }
    ],
    ui: [
      { src: "./screenshots/welcome-import.png", title: "欢迎页书库与多模式导入", tag: "真实界面 01", wide: true },
      { src: "./screenshots/workbench-vertical.png", title: "三栏工作台：古籍竖排实时预览", tag: "真实界面 02", wide: true }
    ]
  };

  const track = document.getElementById("carousel-track");
  let lightboxItems = [];
  let lightboxIndex = 0;

  function renderGallery(key) {
    const items = GALLERIES[key] || [];
    track.innerHTML = "";
    track.scrollLeft = 0;
    items.forEach(function (item, idx) {
      const card = document.createElement("div");
      card.className = "slide-card" + (item.portrait ? " portrait" : "") + (item.wide ? " wide" : "");
      card.innerHTML = '<img class="slide-thumb" src="' + item.src + '" alt="' + item.title + '" loading="lazy" /><div class="slide-caption">' + item.title + "<span>" + item.tag + "</span></div>";
      card.addEventListener("click", function () { openLightbox(items, idx); });
      track.appendChild(card);
    });
  }

  document.querySelectorAll(".gallery-tab").forEach(function (tab) {
    tab.addEventListener("click", function () {
      document.querySelectorAll(".gallery-tab").forEach(function (t) { t.classList.remove("active"); });
      tab.classList.add("active");
      renderGallery(tab.getAttribute("data-gallery"));
    });
  });

  document.getElementById("carousel-prev").addEventListener("click", function () {
    track.scrollBy({ left: -380, behavior: "smooth" });
  });
  document.getElementById("carousel-next").addEventListener("click", function () {
    track.scrollBy({ left: 380, behavior: "smooth" });
  });

  /* Lightbox */
  const lb = document.getElementById("lightbox");
  const lbImg = document.getElementById("lightbox-img");
  const lbCap = document.getElementById("lb-caption");
  const lbPrev = document.getElementById("lb-prev");
  const lbNext = document.getElementById("lb-next");

  function showLightboxItem() {
    const cur = lightboxItems[lightboxIndex];
    if (!cur) return;
    lbImg.src = cur.src;
    lbImg.alt = cur.title;
    lbCap.textContent = cur.title + (cur.tag ? " · " + cur.tag : "");
    const multi = lightboxItems.length > 1;
    lbPrev.style.display = multi ? "" : "none";
    lbNext.style.display = multi ? "" : "none";
  }

  function openLightbox(items, index) {
    lightboxItems = items;
    lightboxIndex = index;
    showLightboxItem();
    lb.classList.add("open");
  }

  function closeLightbox() {
    lb.classList.remove("open");
  }

  lbPrev.addEventListener("click", function () {
    lightboxIndex = (lightboxIndex - 1 + lightboxItems.length) % lightboxItems.length;
    showLightboxItem();
  });
  lbNext.addEventListener("click", function () {
    lightboxIndex = (lightboxIndex + 1) % lightboxItems.length;
    showLightboxItem();
  });
  document.getElementById("lb-close").addEventListener("click", closeLightbox);
  lb.addEventListener("click", function (e) {
    if (e.target === lb) closeLightbox();
  });
  document.addEventListener("keydown", function (e) {
    if (!lb.classList.contains("open")) return;
    if (e.key === "Escape") closeLightbox();
    if (e.key === "ArrowLeft" && lightboxItems.length > 1) lbPrev.click();
    if (e.key === "ArrowRight" && lightboxItems.length > 1) lbNext.click();
  });

  document.getElementById("sponsor-qr-img").addEventListener("click", function () {
    openLightbox([{ src: cfg.sponsorImagePath || "./sponsor.png", title: "赞赏支持墨韵EPUB 持续开源维护", tag: "" }], 0);
  });

  renderGallery("mac");
})();
