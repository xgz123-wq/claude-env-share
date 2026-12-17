#requires -Version 7.0
# 把这台电脑保存的 WiFi 全部改成「手动连接」，以后新连的也自动改（2026-12-18 用户要求：断网后不许自己连上别的 WiFi）。
# Windows 没有「新 WiFi 默认手动」的总开关，所以注册计划任务「WiFi改手动连接」：每次 WiFi 连上（WLAN-AutoConfig 事件 8001）和登录时跑一次，把自动的改成手动。
# 只改连接方式：不断开当前 WiFi、不删记录、不碰密码。想让某个 WiFi 自动连，先 -Uninstall，否则勾了「自动连接」也会被改回来。
# 用法（pwsh 7）：
#   .\WiFi改手动连接.ps1              改一次（计划任务就这么调）
#   .\WiFi改手动连接.ps1 -Status      只读，看还有几条自动、计划任务在不在
#   .\WiFi改手动连接.ps1 -Install     注册计划任务（要管理员）
#   .\WiFi改手动连接.ps1 -Uninstall   删除计划任务（要管理员）
# 日志在 %LOCALAPPDATA%\ClaudeNetworkGuard\WiFi改手动连接\日志.log，只在真改了东西或失败时写。
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
  [Parameter(ParameterSetName = 'Install')][switch] $Install,
  [Parameter(ParameterSetName = 'Uninstall')][switch] $Uninstall,
  [Parameter(ParameterSetName = 'Status')][switch] $Status
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$taskName = 'WiFi改手动连接'
$stateDir = Join-Path $env:LOCALAPPDATA 'ClaudeNetworkGuard\WiFi改手动连接'
$logFile = Join-Path $stateDir '日志.log'

# 直接读系统存的配置文件，不解析 netsh 的中英文界面文字；不读密码字段。
function Get-WifiProfiles {
  foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $env:ProgramData 'Microsoft\Wlansvc\Profiles\Interfaces') -Recurse -Filter *.xml -File -ErrorAction SilentlyContinue)) {
    $doc = try { [xml](Get-Content -LiteralPath $file.FullName -Raw -Encoding utf8) } catch { $null }
    if ($doc.WLANProfile.name) { [pscustomobject]@{ Name = [string]$doc.WLANProfile.name; Mode = [string]$doc.WLANProfile.connectionMode } }
  }
}

if (($Install -or $Uninstall) -and -not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Write-Host '注册或删除计划任务要管理员权限，请在管理员 PowerShell 7 里运行。' -ForegroundColor Yellow
  exit 1
}
if ($Install) {
  $pwsh = (Get-Process -Id $PID).Path
  $user = "$env:USERDOMAIN\$env:USERNAME"
  $action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument ("--headless `"$pwsh`" -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"")
  $connected = New-CimInstance -CimClass (Get-CimClass -Namespace Root/Microsoft/Windows/TaskScheduler -ClassName MSFT_TaskEventTrigger) -ClientOnly
  $connected.Enabled = $true
  $connected.Subscription = '<QueryList><Query Id="0"><Select Path="Microsoft-Windows-WLAN-AutoConfig/Operational">*[System[EventID=8001]]</Select></Query></QueryList>'
  $settings = New-ScheduledTaskSettingsSet -MultipleInstances Queue -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
  Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($connected, (New-ScheduledTaskTrigger -AtLogOn -User $user)) -Settings $settings `
    -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited) `
    -Description "WiFi 连上或登录时，把保存的 WiFi 全部改成手动连接。脚本：$PSCommandPath" -Force | Out-Null
  Write-Host "已注册计划任务「$taskName」。" -ForegroundColor Green
  return
}
if ($Uninstall) {
  if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false; Write-Host "已删除计划任务「$taskName」；已改成手动的 WiFi 不会变回自动。" }
  else { Write-Host "没有计划任务「$taskName」，不用删。" }
  return
}

$profiles = @(Get-WifiProfiles)
$auto = @($profiles | Where-Object Mode -eq 'auto')
if ($Status) {
  $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
  Write-Host "保存的 WiFi $($profiles.Count) 条，自动连接 $($auto.Count) 条；计划任务：$(if ($task) { $task.State } else { '未注册' })"
  if ($task) { $info = $task | Get-ScheduledTaskInfo; Write-Host "上次运行 $($info.LastRunTime)（结果码 $($info.LastTaskResult)）" }
  return
}
foreach ($p in $auto) { $null = & netsh.exe wlan set profileparameter "name=$($p.Name)" connectionmode=manual 2>&1 }
$left = @(Get-WifiProfiles | Where-Object Mode -eq 'auto')
Write-Host "原来自动连接 $($auto.Count) 条，现在还剩 $($left.Count) 条。"
if ($auto) {
  New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
  Add-Content -LiteralPath $logFile -Encoding utf8 -Value ('{0:yyyy-MM-dd HH:mm:ss} 改成手动 {1} 条：{2}{3}' -f (Get-Date), ($auto.Count - $left.Count), ($auto.Name -join '、'), $(if ($left) { '；没改成：' + ($left.Name -join '、') } else { '' }))
}
exit $(if ($left) { 1 } else { 0 })
