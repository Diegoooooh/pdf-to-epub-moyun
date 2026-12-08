# MoYunEPUB Windows v2.3.0 One-Click Build Script (Pure ASCII for PowerShell 5.1+)
$ErrorActionPreference = "Stop"
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force

$Version = "2.3.0"

Write-Host "==> 1/4 Installing Python engine dependencies..." -ForegroundColor Cyan
python -m pip install --upgrade pip
python -m pip install -r engine\requirements.txt

Write-Host "==> 2/4 Building standalone moyun-engine sidecar..." -ForegroundColor Cyan
python -m PyInstaller `
  --onefile `
  --noconsole `
  --paths "engine" `
  --name "moyun-engine-x86_64-pc-windows-msvc" `
  --distpath "src-tauri\binaries" `
  engine\moyun_engine.py

Write-Host "==> 3/4 Installing frontend dependencies and building NSIS setup.exe..." -ForegroundColor Cyan
npm.cmd install
npm.cmd run tauri build -- --bundles nsis

Write-Host "==> 4/4 Exporting setup.exe and SHA256 checksum..." -ForegroundColor Cyan
$nsisDir = "src-tauri\target\release\bundle\nsis"
$exe = Get-ChildItem -Path $nsisDir -Filter "*-setup.exe" | Select-Object -First 1
if ($exe) {
    $outName = "MoYunEPUB-Setup-$Version-x64.exe"
    Copy-Item $exe.FullName -Destination $outName -Force
    $hash = (Get-FileHash -Path $outName -Algorithm SHA256).Hash.ToLower()
    "$hash  $outName" | Out-File -FilePath "$outName.sha256" -Encoding ascii
    Write-Host "BUILD SUCCESS: $outName" -ForegroundColor Green
    Write-Host "SHA256: $hash" -ForegroundColor Green
} else {
    Write-Host "WARNING: setup.exe not found in $nsisDir" -ForegroundColor Yellow
}
