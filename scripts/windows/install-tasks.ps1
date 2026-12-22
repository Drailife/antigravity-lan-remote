<#
.SYNOPSIS
  Installs Windows Task Scheduler background logon tasks for Antigravity LAN Remote Bridge
  and (optionally) a persistent SSH reverse tunnel to your VPS.
.EXAMPLE
  # Bridge only (LAN HTTPS):
  powershell -ExecutionPolicy Bypass -File .\scripts\windows\install-tasks.ps1

  # Bridge + VPS SSH reverse tunnel (use a distinct RemotePort like 18767 if sharing one VPS with a Mac):
  powershell -ExecutionPolicy Bypass -File .\scripts\windows\install-tasks.ps1 `
    -VpsHost "203.0.113.10" -VpsUser "agy-tunnel" -SshKeyPath "$env:USERPROFILE\.ssh\agy_remote_win_ed25519" `
    -LocalRemotePort 18766 -VpsTunnelPort 18767
#>
param(
  [string]$VpsHost = "",
  [string]$VpsUser = "agy-tunnel",
  [string]$SshKeyPath = "",
  [int]$LocalRemotePort = 18766,
  [int]$VpsTunnelPort = 18767,
  [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$BridgeTask = "AntigravityLANRemoteBridge"
$TunnelTask = "AntigravityLANRemoteTunnel"

if ($Uninstall) {
  Unregister-ScheduledTask -TaskName $BridgeTask -Confirm:$false -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $TunnelTask -Confirm:$false -ErrorAction SilentlyContinue
  Write-Host "Unregistered scheduled tasks." -ForegroundColor Yellow
  exit 0
}

$StartScript = Resolve-Path (Join-Path $PSScriptRoot "start-bridge.ps1")
$RelayScript = Join-Path $PSScriptRoot "install-relay.ps1"
if (Test-Path $RelayScript) {
  & $RelayScript
}
$Trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)

$BridgeAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$StartScript`""
Register-ScheduledTask -TaskName $BridgeTask -Action $BridgeAction -Trigger $Trigger -Settings $Settings -Force | Out-Null
Start-ScheduledTask -TaskName $BridgeTask
Write-Host "[OK] Registered & started task: $BridgeTask (LAN HTTPS on port 18765)" -ForegroundColor Green

if ($VpsHost -and $SshKeyPath) {
  $SshExe = (Get-Command ssh.exe -ErrorAction Stop).Source
  $SshArgs = "-N -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -i `"$SshKeyPath`" -R 127.0.0.1:${VpsTunnelPort}:127.0.0.1:${LocalRemotePort} ${VpsUser}@${VpsHost}"
  $TunnelAction = New-ScheduledTaskAction -Execute $SshExe -Argument $SshArgs
  Register-ScheduledTask -TaskName $TunnelTask -Action $TunnelAction -Trigger $Trigger -Settings $Settings -Force | Out-Null
  Start-ScheduledTask -TaskName $TunnelTask
  Write-Host "[OK] Registered & started task: $TunnelTask (127.0.0.1:$VpsTunnelPort -> 127.0.0.1:$LocalRemotePort)" -ForegroundColor Green
}
