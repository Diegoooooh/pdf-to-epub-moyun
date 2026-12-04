#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
VERSION="${1:-1.0.0}"
OUT_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$OUT_DIR/墨韵EPUB.app"
DMG_STAGING="$OUT_DIR/dmg-staging"
DMG_NAME="MoYunEPUB-v${VERSION}-arm64.dmg"
DMG_PATH="$OUT_DIR/$DMG_NAME"

# 1. Build fresh .app bundle
bash "$SCRIPT_DIR/build.sh" "$OUT_DIR"

# 2. Prepare clean DMG staging directory
echo "==> Preparing DMG staging directory..."
rm -rf "$DMG_STAGING" "$DMG_PATH"
mkdir -p "$DMG_STAGING"

cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

cat > "$DMG_STAGING/首次打开必读.txt" <<'README_TXT'
感谢下载「墨韵EPUB」（macOS Apple Silicon 版）！

【安装方法】
1. 将本窗口中的「墨韵EPUB.app」拖入右侧的「Applications（应用程序）」文件夹。

【首次打开提示“已损坏”或“无法验证开发者”怎么办？】
本软件为免费开源个人作品，未购买 Apple 年度付费开发者公证证书，因此 macOS 首次启动时会触发系统安全拦截。只需执行以下任一操作即可正常打开：

方法一（推荐，一键解除拦截）：
打开「终端（Terminal）」，复制粘贴下面这行命令并按回车：

    xattr -cr /Applications/墨韵EPUB.app

完成后直接双击「应用程序」里的「墨韵EPUB」即可启动。

方法二（系统设置放行）：
1. 尝试双击打开「墨韵EPUB」，点击弹窗中的「完成/取消」。
2. 打开「系统设置 → 隐私与安全性」，向下滚动找到“已阻止使用墨韵EPUB”，点击「仍要打开」。

【使用小提示】
- 纯离线模式开箱即用，无需任何 API Key。
- 若使用「PaddleOCR + AI 实时精排」模式，请在应用右上角「API 设置」中填写您自己的百度 AI Studio Token 与 DeepSeek / 通义千问 / Gemini API Key（所有密钥仅保存在您本机，绝不上传至任何第三方服务器）。
- 默认内置开源「思源宋体」与「霞鹜文楷」，可在「排版设置」中一键替换为电脑里的「楷体_GB2312」「方正楷体」等任意 .ttf/.otf 字体。
README_TXT

# 3. Build compressed read-only UDZO DMG
echo "==> Creating DMG image: $DMG_PATH"
hdiutil create \
  -volname "墨韵EPUB" \
  -srcfolder "$DMG_STAGING" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

rm -rf "$DMG_STAGING"

echo "==> DMG build succeeded: $DMG_PATH"
ls -lh "$DMG_PATH"
