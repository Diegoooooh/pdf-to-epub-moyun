# 墨韵EPUB Windows 版构建说明（生成 `MoYunEPUB-Setup-2.3.0-x64.exe`）

本项目采用 **Tauri v2（React + TypeScript + Rust）+ Python 独立引擎 Sidecar + NSIS 中文安装向导**，支持在 Windows 10/11 本地或 GitHub Actions 一键编译出独立 `setup.exe`（内置思源宋体、楷体、Times New Roman 与 `moyun-engine.exe`，用户安装后无需自己配置 Python）。

## 方式一：GitHub Actions 云端自动出包（推荐，Mac 上也能直接出 setup.exe）

仓库已配置 `.github/workflows/build-windows.yml`：
- 在 GitHub 仓库页面点击 **Actions → Build Windows setup.exe → Run workflow**，约 8–10 分钟即可自动产出 `MoYunEPUB-Setup-2.3.0-x64.exe` 与 `.sha256` 校验文件；
- 或者在 Mac 推送 `v*` 标签时，自动编译并上传挂载到对应 GitHub Release，官网 Windows 访问会自动切换下载。

## 方式二：Windows 电脑 / 虚拟机本地一键编译

### 1. 环境准备（仅首次需要）
1. **Node.js 20+**（LTS 安装包）
2. **Python 3.11+**（安装时勾选 `Add python.exe to PATH`）
3. **Rust + Visual Studio C++ 生成工具**（勾选「使用 C++ 的桌面开发」）

### 2. 一键生成 `MoYunEPUB-Setup-2.3.0-x64.exe`
将整个 `MoYunEPUB-Windows` 文件夹拷贝到 Windows，在文件夹内打开 **PowerShell** 执行：

```powershell
powershell -ExecutionPolicy Bypass -File .\build-windows.ps1
```

脚本会自动完成：
1. 用 PyInstaller 将 `engine/moyun_engine.py` 打包为无黑框独立引擎 `moyun-engine-x86_64-pc-windows-msvc.exe`
2. 编译 React + TypeScript 前端界面
3. 调用 Tauri v2 + NSIS 生成标准中文安装向导 **`MoYunEPUB-Setup-2.3.0-x64.exe`**（默认安装至 `%LOCALAPPDATA%\Programs\MoYunEPUB` 免管理员提权，也支持切换为所有用户安装到 `C:\Program Files`）与 **`MoYunEPUB-Setup-2.3.0-x64.exe.sha256`**

## 未签名 exe 的 SmartScreen 提示说明

首次运行未购买商业签名证书的 `setup.exe` 时，若 Windows 弹出蓝色「Windows 已保护你的电脑」提示，点击 **「更多信息」→「仍要运行」** 即可正常进入中文安装向导。软件内置自动更新检测，支持应用内带进度条下载新版并自动拉起覆盖升级（保留 `%APPDATA%\MoYunEPUB\` 全部书库与 API 配置）。
