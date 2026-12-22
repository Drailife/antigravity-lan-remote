<#
.SYNOPSIS
  Installs the Antigravity Desktop Sidecar ("LAN Remote Agent Relay") on Windows
  into %USERPROFILE%\.gemini\config\sidecars\lan-bridge-agent\.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\windows\install-relay.ps1
#>
$ErrorActionPreference = "Stop"

$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$RelaySource = Join-Path $RepoRoot "plugin\sidecars\lan-bridge-agent\relay.mjs"
if (-not (Test-Path $RelaySource)) {
  throw "relay.mjs not found at $RelaySource"
}

$NodeExe = (Get-Command node.exe -ErrorAction Stop).Source
$TargetDir = Join-Path $env:USERPROFILE ".gemini\config\sidecars\lan-bridge-agent"
New-Item -ItemType Directory -Force -Path $TargetDir | Out-Null

Copy-Item -Force $RelaySource (Join-Path $TargetDir "relay.mjs")

$SidecarConfig = @{
  display_name   = "LAN Remote Agent Relay"
  description    = "Local authenticated relay so LAN Remote can send messages to Antigravity Desktop conversations via official agentapi."
  command        = $NodeExe
  args           = @("./relay.mjs")
  restart_policy = "always"
} | ConvertTo-Json -Depth 4

[System.IO.File]::WriteAllText(
  (Join-Path $TargetDir "sidecar.json"),
  $SidecarConfig + "`n",
  [System.Text.UTF8Encoding]::new($false)
)

Write-Host "[OK] Installed LAN Remote Agent Relay to $TargetDir" -ForegroundColor Green
Write-Host "Next step: Open Antigravity Desktop on Windows -> Automations / Sidecars -> Enable 'LAN Remote Agent Relay' (or restart Antigravity)." -ForegroundColor Cyan
