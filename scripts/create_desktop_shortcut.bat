@echo off
chcp 65001 >nul
setlocal

set "APP_DIR=%~dp0"
if not exist "%APP_DIR%zako_viewer.exe" (
    echo [错误] 未在当前目录找到 zako_viewer.exe，请将此脚本放在程序根目录后双击运行。
    echo 当前目录: %APP_DIR%
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ErrorActionPreference = 'Stop';" ^
  "$OutputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false);" ^
  "$appDir = $env:APP_DIR.TrimEnd('\');" ^
  "if ($appDir -match '^[A-Za-z]:$') { $appDir += '\' };" ^
  "$exePath = Join-Path $appDir 'zako_viewer.exe';" ^
  "if (-not (Test-Path -LiteralPath $exePath)) { throw ('找不到程序: ' + $exePath) };" ^
  "$desktop = [Environment]::GetFolderPath('Desktop');" ^
  "$lnkPath = Join-Path $desktop 'ZakoViewer.lnk';" ^
  "$ws = New-Object -ComObject WScript.Shell;" ^
  "$sc = $ws.CreateShortcut($lnkPath);" ^
  "$sc.TargetPath = $exePath;" ^
  "$sc.WorkingDirectory = $appDir;" ^
  "$sc.IconLocation = ($exePath + ',0');" ^
  "$sc.Description = 'ZakoViewer';" ^
  "$sc.Save();" ^
  "try { Start-Process -FilePath 'ie4uinit.exe' -ArgumentList '-show' -WindowStyle Hidden -ErrorAction SilentlyContinue } catch {};" ^
  "Write-Host '已在桌面创建 ZakoViewer 快捷方式！';" ^
  "Start-Sleep -Seconds 2"

if errorlevel 1 (
    echo [错误] 创建桌面快捷方式失败。
    pause
    exit /b 1
)

endlocal
