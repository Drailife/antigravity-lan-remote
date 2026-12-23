<#
.SYNOPSIS
  Starts the Antigravity LAN Remote Bridge on Windows with LAN TLS enabled by default.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\windows\start-bridge.ps1
#>
param(
  [switch]$NoTLS,
  [string]$NodeBin = "node"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$BridgeDir = Join-Path $RepoRoot "plugin\sidecars\lan-bridge"
$Entry = Join-Path $BridgeDir "src\index.mjs"

if (-not (Test-Path $Entry)) {
  throw "Bridge entry not found at $Entry"
}

$nodeVersion = & $NodeBin -v 2>$null
if (-not $nodeVersion) {
  throw "Node.js 22/24+ not found on PATH. Install from https://nodejs.org/ first."
}

if (-not $NoTLS) {
  $env:AGY_REMOTE_TLS = "1"
}

# 只向独立 Codex 子进程传递当前用户已启用的本机 HTTP 代理。
if (-not $env:AGY_REMOTE_CODEX_PROXY -and -not $env:HTTPS_PROXY -and -not $env:HTTP_PROXY -and -not $env:ALL_PROXY) {
  $Internet = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
  if ($Internet.ProxyEnable -eq 1 -and $Internet.ProxyServer -match '^(127\.0\.0\.1|localhost):[0-9]{1,5}$') {
    $env:AGY_REMOTE_CODEX_PROXY = "http://$($Internet.ProxyServer)"
  }
}

# 自定义盘符安装时，从已运行的桌面程序取得 CLI 路径；保留显式配置。
if (-not $env:DSH_BIN) {
  $DesktopPaths = @(Get-Process -Name "DeepSeek Harness" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Path -Unique)
  foreach ($DesktopPath in $DesktopPaths) {
    if (-not $DesktopPath) { continue }
    $DshCandidate = Join-Path (Split-Path $DesktopPath) "resources\runtime\cli\bin\dsh.cmd"
    if (Test-Path $DshCandidate) { $env:DSH_BIN = $DshCandidate; break }
  }
}

Write-Host "[Antigravity Remote] Starting LAN bridge on Windows (Node $nodeVersion, TLS=$($env:AGY_REMOTE_TLS))..." -ForegroundColor Cyan
Set-Location $BridgeDir
& $NodeBin $Entry
