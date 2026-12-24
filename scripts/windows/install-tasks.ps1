<#
.SYNOPSIS
  Installs Windows Task Scheduler background logon tasks for Antigravity LAN Remote Bridge
  and (optionally) a persistent SSH reverse tunnel to your VPS.
.EXAMPLE
  # Upgrade an existing reverse tunnel without touching the bridge or replacing its SSH settings:
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\windows\install-tasks.ps1 -EnableTunnelReconnect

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
  [switch]$EnableTunnelReconnect,
  [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$BridgeTask = "AntigravityLANRemoteBridge"
$TunnelTask = "AntigravityLANRemoteTunnel"

function New-TunnelRetryTrigger {
  # A clean SSH exit does not trigger RestartOnFailure. Repeat indefinitely even after exit code 0.
  $retry = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
  $retry.Repetition.StopAtDurationEnd = $false
  return $retry
}

if ($EnableTunnelReconnect) {
  if ($Uninstall) { throw "Choose either -EnableTunnelReconnect or -Uninstall." }
  $task = Get-ScheduledTask -TaskName $TunnelTask -TaskPath "\"
  $action = $task.Actions[0]
  if ($task.Actions.Count -ne 1 -or (Split-Path $action.Execute -Leaf) -ne 'ssh.exe' -or
      $action.Arguments -notmatch ' -R 127\.0\.0\.1:\d+:127\.0\.0\.1:\d+ ') {
    throw "Expected the existing LAN Remote SSH reverse tunnel. No changes made."
  }
  if (!$task.Settings.Enabled) { throw "The tunnel task is disabled. No changes made." }
  $triggers = @($task.Triggers)
  $retry = $triggers | Where-Object {
    $_.CimClass.CimClassName -eq 'MSFT_TaskTimeTrigger' -and $_.Enabled -and
    $_.Repetition.Interval -eq 'PT1M' -and !$_.Repetition.Duration -and !$_.EndBoundary
  }
  if (!$retry) { $triggers += New-TunnelRetryTrigger }
  $task.Settings.MultipleInstances = 'IgnoreNew'
  $task.Settings.StartWhenAvailable = $true
  if ($action.Arguments -notmatch '(?i)\bConnectTimeout\b') {
    $action.Arguments = '-o ConnectTimeout=15 ' + $action.Arguments
  }
  $updated = Set-ScheduledTask -TaskName $TunnelTask -TaskPath "\" -Action $action -Trigger $triggers -Settings $task.Settings
  if ($updated.State -eq 'Ready') { Start-ScheduledTask -TaskName $TunnelTask }
  Write-Host "[OK] Enabled automatic reconnect for $TunnelTask."
  return
}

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
  $SshArgs = "-N -T -o ConnectTimeout=15 -o BatchMode=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -i `"$SshKeyPath`" -R 127.0.0.1:${VpsTunnelPort}:127.0.0.1:${LocalRemotePort} ${VpsUser}@${VpsHost}"
  $TunnelAction = New-ScheduledTaskAction -Execute $SshExe -Argument $SshArgs
  $TunnelSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable
  Register-ScheduledTask -TaskName $TunnelTask -Action $TunnelAction -Trigger @($Trigger, (New-TunnelRetryTrigger)) -Settings $TunnelSettings -Force | Out-Null
  Start-ScheduledTask -TaskName $TunnelTask
  Write-Host "[OK] Registered & started task: $TunnelTask (127.0.0.1:$VpsTunnelPort -> 127.0.0.1:$LocalRemotePort)" -ForegroundColor Green
}
