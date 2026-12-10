#requires -Version 7.0
# TUN 开机自检：登录后盯一会儿，Clash 的 TUN 开机没起来时，替用户做一次「打开 TUN」。
# 背景（2026-11-28 内核日志查实）：开机后 Clash 内核起 TUN 时常报 `Start TUN listening error: configure tun interface: set ipv4 address: Element not found.`，
# 之后不会自己重试，Clash 界面里 TUN 开关却照样显示开着；全局断网开关只放行 TUN，于是整机没外网，Windows 还会自己把 WiFi 断开。
# 用户在 Clash 里关开一次 TUN 后 1 秒就起来了（11-27、11-28 两次）。本脚本做的就是这一下，只是自动做。
#
# 怎么认出「TUN 没起来」：mihomo 起 TUN 失败时会把自己记的 TUN 状态改成关（源码 listener.ReCreateTun 失败分支 tunConf.Enable = false），
# 所以「界面设置要 TUN（verge.yaml enable_tun_mode: true）」而「内核 /configs 里 tun.enable 为 false，或 TUN 地址不在任何网卡上」就是没起来。
# 怎么补：经内核命名管道 PATCH /configs {"tun":{"enable":true}}（内核已记成开、只是地址不在时，先发 false 再发 true）。
# 只动 TUN 开关：不重载规则、不改端口、不重启 Clash、不碰断网开关；规则和 Script.js 结果都不变。
# 补开前先看内核里有没有 ACCOUNT-US 出口组（2026-12-11 攻防演练加）：开机那次 Clash 配置校验失败时，Clash Verge 2.5.9 会换成自带的基础配置
# （没有规则、没有 43866/43867、不开 TUN），这时补开 TUN 会让 43865 和整机直连。没有这个组就不补、弹一次窗，宁可断网；修好配置重载后组回来了再照常补。
#
# 什么时候才动手（全部满足）：界面设置要 TUN；内核接口连得上；TUN 没起来；已经有一张真实网卡带默认路由（WiFi 连上了，
# 11-27、11-28 成功的那两次都是 WiFi 连着时）；这个状态连续 5 秒以上（避开用户自己正在点；内核正常起 TUN 只要约 1 秒）。Windows 在 WiFi 连上约 32 秒时会因没外网断开，所以等待要短。
# 补完 1 秒一看、最多看 5 秒，并把成没成写进日志（PATCH 返回 204 不代表 TUN 起来了：11-28 14:21:18 那次返回成功，TUN 照样没起来）。
# 没起来且 WiFi 还连着，隔 2 秒再补，不再重等 5 秒——Windows 约 32 秒就断 WiFi，要在这之前多试几次（11-28 14:21 原来等 15 秒复查，第 2 次赶在断 WiFi 之后）。
# WiFi 断了就停手，等它再连上、稳 5 秒再补。登录后最多盯 15 分钟，TUN 起来就退出；第一次补开 2 分钟后仍没起来就弹一次窗，请用户按断网急救手动处理，脚本继续补到盯满为止（最多 30 次）。
# 结果和日志在 %LOCALAPPDATA%\ClaudeNetworkGuard\TUN开机自检\（日志.log 留最近 2000 行，最近结果.json 是上一轮）。
#
# 用法（pwsh，在 工具 目录下）：
#   .\TUN开机自检.ps1                 盯一轮（计划任务就这么调）
#   .\TUN开机自检.ps1 -DryRun         只看不动：判断和日志照常，到要补的时候只记「本该补」，不发 PATCH
#   .\TUN开机自检.ps1 -Once -DryRun   只看一眼现状就退出
#   .\TUN开机自检.ps1 -DryRun -SimulateDown   假装 TUN 没起来，验证判断走到「本该补」（必须和 -DryRun 一起用，什么都不改）
#   .\TUN开机自检.ps1 -DryRun -SimulateDown -SimulateNoGroup   再假装内核里没有 ACCOUNT-US 组，验证判断走到「不补」
#   .\TUN开机自检.ps1 -Install        注册计划任务「ClaudeTUN开机自检」（登录时跑；要管理员，普通窗口会打印提权命令）
#   .\TUN开机自检.ps1 -Uninstall      删除这个计划任务（同样要管理员）
#   .\TUN开机自检.ps1 -Status         看计划任务和最近一次结果
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
  [Parameter(ParameterSetName = 'Install')][switch] $Install,
  [Parameter(ParameterSetName = 'Uninstall')][switch] $Uninstall,
  [Parameter(ParameterSetName = 'Status')][switch] $Status,
  [Parameter(ParameterSetName = 'Run')][switch] $DryRun,
  [Parameter(ParameterSetName = 'Run')][switch] $Once,
  [Parameter(ParameterSetName = 'Run')][switch] $SimulateDown,
  [Parameter(ParameterSetName = 'Run')][switch] $SimulateNoGroup,
  [Parameter(ParameterSetName = 'Run')][ValidateRange(1, 60)][int] $WatchMinutes = 15
)

$ErrorActionPreference = 'Stop'
$taskName = 'ClaudeTUN开机自检'
$stateDir = Join-Path $env:LOCALAPPDATA 'ClaudeNetworkGuard\TUN开机自检'
$stateFile = Join-Path $stateDir '最近结果.json'
$logFile = Join-Path $stateDir '日志.log'
$checkSeconds = 3        # 多久看一次
$stableSeconds = 5       # WiFi 每次连上后，「没起来 + 有网」要连续这么久才动手（只管这次连上后的第一次补）
$verifySeconds = 5       # 补完每秒看一次，最多看这么久
$retryGapSeconds = 2     # 没补上、WiFi 还连着时，隔这么久再补
$popupAfterSeconds = 120 # 第一次补开后这么久还没起来，弹一次窗
$maxFixes = 30

function Test-Admin {
  ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---------- 计划任务管理（照后台出口巡检：本机普通权限建不了计划任务，注册要管理员；任务本身普通权限跑） ----------
if (($Install -or $Uninstall) -and -not (Test-Admin)) {
  $verb = if ($Install) { '-Install' } else { '-Uninstall' }
  Write-Host '注册或删除计划任务需要管理员权限。在 PowerShell 7 里粘贴下面这行（会弹一次 UAC）：' -ForegroundColor Yellow
  Write-Host ("Start-Process pwsh -Verb RunAs -ArgumentList '-NoProfile','-NoExit','-File','`"{0}`"','{1}'" -f $PSCommandPath, $verb)
  exit 1
}
if ($Install) {
  $pwsh = (Get-Process -Id $PID).Path
  $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
  $action = New-ScheduledTaskAction -Execute $conhost -Argument ("--headless `"$pwsh`" -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"")
  $user = "$env:USERDOMAIN\$env:USERNAME"
  $logon = New-ScheduledTaskTrigger -AtLogOn -User $user
  $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes ($WatchMinutes + 5)) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
  $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
  Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $logon -Settings $settings -Principal $principal `
    -Description "登录后最多盯 $WatchMinutes 分钟：Clash 的 TUN 开机没起来时，经内核接口打开 TUN（WiFi 连着时隔 2 秒重试，2 分钟没起来弹窗）。脚本：$PSCommandPath" -Force | Out-Null
  Write-Host "已注册计划任务「$taskName」：每次登录跑一轮，普通权限、不弹黑窗口。删除用 -Uninstall。" -ForegroundColor Green
  return
}
if ($Uninstall) {
  if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    Write-Host "已删除计划任务「$taskName」；日志仍在 $stateDir" -ForegroundColor Green
  } else {
    Write-Host "没有计划任务「$taskName」，不用删。"
  }
  return
}
if ($Status) {
  $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
  if ($task) {
    $info = $task | Get-ScheduledTaskInfo
    Write-Host ("计划任务：{0}；上次运行 {1}（结果码 {2}）" -f $task.State, $info.LastRunTime, $info.LastTaskResult)
  } else {
    Write-Host '计划任务：未注册（用 -Install 注册）' -ForegroundColor Yellow
  }
  if (Test-Path -LiteralPath $stateFile) {
    $last = Get-Content -LiteralPath $stateFile -Raw -Encoding utf8 | ConvertFrom-Json
    Write-Host "最近一轮：$($last.Start) → $($last.End)；结论 $($last.Outcome)；补了 $($last.Fixes) 次$(if ($last.DryRun) { '（只看不动）' })"
  } else {
    Write-Host '最近一轮：还没跑过'
  }
  return
}

# ---------- 盯一轮 ----------
if (($SimulateDown -or $SimulateNoGroup) -and -not $DryRun) { throw '-SimulateDown、-SimulateNoGroup 只能和 -DryRun 一起用' }
New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
. (Join-Path $PSScriptRoot '读部署清单.ps1')
. (Join-Path $PSScriptRoot 'Clash内核管道.ps1')

function Write-Log([string] $Text) {
  $line = '{0:yyyy-MM-dd HH:mm:ss} {1}{2}' -f (Get-Date), $(if ($DryRun) { '[只看] ' } else { '' }), $Text
  Add-Content -LiteralPath $logFile -Value $line -Encoding utf8
  Write-Host $line
}

# 界面设置要不要 TUN：读 verge.yaml 的 enable_tun_mode（用户在 Clash 里关了 TUN，本脚本就不管）。
function Test-TunWanted {
  $verge = Join-Path $deployClashDataDir 'verge.yaml'
  if (-not (Test-Path -LiteralPath $verge)) { return $false }
  [bool](Select-String -LiteralPath $verge -Pattern '^\s*enable_tun_mode:\s*true\s*$' -Quiet)
}

# 写内核接口（只用来改 TUN 开关）。HTTP/1.0 读到连接关闭；PATCH 成功返回 204。
function Invoke-ClashPatch([string] $Json) {
  $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', (Get-ClashPipeName), [System.IO.Pipes.PipeDirection]::InOut, [System.IO.Pipes.PipeOptions]::Asynchronous)
  try {
    $pipe.Connect(3000)
    $body = [System.Text.Encoding]::UTF8.GetBytes($Json)
    $head = [System.Text.Encoding]::ASCII.GetBytes("PATCH /configs HTTP/1.0`r`nHost: localhost`r`nContent-Type: application/json`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
    $pipe.Write($head, 0, $head.Length)
    $pipe.Write($body, 0, $body.Length)
    $pipe.Flush()
    $buffer = [IO.MemoryStream]::new()
    if (-not $pipe.CopyToAsync($buffer).Wait(10000)) { throw 'PATCH /configs 超过 10 秒没返回' }
    $status = ([System.Text.Encoding]::UTF8.GetString($buffer.ToArray()) -split "`r`n")[0]
    if ($status -notmatch ' 20[04] ') { throw "PATCH /configs 返回 $status" }
  } finally {
    $pipe.Dispose()
  }
}

# 看一眼现状：返回 内核能不能连、内核记的 TUN 开关、TUN 地址在不在网卡上、有没有真实网卡带默认路由。
function Get-TunState {
  $s = [ordered]@{ CoreOk = $false; CoreEnable = $null; TunIp = $null; IpPresent = $false; Device = $null; Network = $false; Error = $null }
  try {
    $cfg = Invoke-ClashApi -Path '/configs'
    $s.CoreOk = $true
    $s.CoreEnable = [bool]$cfg.tun.enable
    $s.Device = [string]$cfg.tun.device
    $addr = @($cfg.tun.'inet4-address') | Select-Object -First 1
    if ($addr) { $s.TunIp = ([string]$addr -split '/')[0] }
  } catch {
    $s.Error = $_.Exception.Message
  }
  if ($SimulateDown) { $s.CoreEnable = $false; $s.IpPresent = $false; $s.Network = $true; return [pscustomobject]$s }
  if ($s.TunIp) { $s.IpPresent = [bool](Get-NetIPAddress -IPAddress $s.TunIp -ErrorAction SilentlyContinue) }
  $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceAlias -ne $s.Device -and $_.NextHop -ne '0.0.0.0' })
  $s.Network = $routes.Count -gt 0
  [pscustomobject]$s
}

function Format-State($s) {
  if (-not $s.CoreOk) { return "内核接口连不上（$($s.Error)）" }
  '内核记的 TUN={0}；TUN 地址 {1} {2}；真实网卡默认路由={3}' -f $(if ($s.CoreEnable) { '开' } else { '关' }), $s.TunIp, $(if ($s.IpPresent) { '在' } else { '不在' }), $(if ($s.Network) { '有' } else { '无' })
}

function Test-TunUp($s) { $s.CoreOk -and $s.CoreEnable -and $s.IpPresent }

# 内核跑的是不是我们的配置：有 ACCOUNT-US 选择组才算（组名来自 Clash/Clash全局账号通道.js，巡检也按这个名字查）。
function Test-AccountGroup {
  if ($SimulateNoGroup) { return $false }
  try { [string](Invoke-ClashApi -Path '/proxies/ACCOUNT-US').type -eq 'Selector' } catch { $false }
}

function Show-FailPopup([string] $Message) {
  if (-not $Message) { $Message = "Clash 的 TUN 开机没起来，自动打开了 $fixes 次也没成功（$((Get-Date).ToString('HH:mm'))），脚本还在接着试。`n`n可以按桌面「断网急救说明」手动处理：先连 WiFi，连着时在 Clash Verge 里把 TUN 关掉再打开一次。`n`n日志：$logFile" }
  $message = $Message
  $quoted = $message.Replace("'", "''")
  $popup = "Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show('$quoted', 'TUN 开机自检', 'OK', 'Warning', 'Button1', 'ServiceNotification')"
  $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($popup))
  Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-EncodedCommand', $encoded) -WindowStyle Hidden
}

$start = Get-Date
$deadline = $start.AddMinutes($WatchMinutes)
$bootTime = try { (Get-CimInstance Win32_OperatingSystem).LastBootUpTime } catch { $null }
$fixes = 0
$outcome = '超时'
$badSince = $null      # 这次 WiFi 连上后，「没起来 + 有网」从什么时候开始
$netSince = $null      # 这次 WiFi 从什么时候有默认路由
$retryNow = $false     # 上一次补了没起来、WiFi 一直连着：不再等 5 秒
$firstFixAt = $null
$popped = $false
$noGroupLogged = $false
$noGroupPopped = $false
$lastNote = ''
Write-Log "===== 开始（最多盯 $WatchMinutes 分钟） ====="

if (-not (Test-TunWanted)) {
  $outcome = '界面设置没开 TUN，不管'
  Write-Log $outcome
} else {
  while ($true) {
    $s = Get-TunState
    if (Test-TunUp $s) {
      $outcome = if ($fixes) { "补了 $fixes 次后 TUN 已起来" } else { 'TUN 正常，不用补' }
      Write-Log ("{0}：{1}" -f $outcome, (Format-State $s))
      break
    }
    $note = Format-State $s
    if ($note -ne $lastNote) { Write-Log "现状：$note"; $lastNote = $note }

    if ($Once) { $outcome = '只看一眼：TUN 没起来'; break }
    if ((Get-Date) -ge $deadline) { Write-Log "盯满 $WatchMinutes 分钟，TUN 仍没起来"; break }
    if (-not (Test-TunWanted)) { $outcome = '用户在 Clash 里关了 TUN，不管'; Write-Log $outcome; break }

    # 内核还没起来、WiFi 还没连（或刚被断）：等，WiFi 再连上后重新稳 5 秒。
    if (-not $s.CoreOk -or -not $s.Network) { $badSince = $null; $netSince = $null; $retryNow = $false; Start-Sleep -Seconds $checkSeconds; continue }
    if (-not $netSince) { $netSince = Get-Date }
    if (-not $retryNow) {
      if (-not $badSince) { $badSince = Get-Date }
      if (((Get-Date) - $badSince).TotalSeconds -lt $stableSeconds) { Start-Sleep -Seconds $checkSeconds; continue }
    }

    # 内核里没有 ACCOUNT-US：Clash 用的不是我们的配置（多半是开机配置出错换成了基础配置），补开 TUN 会直连，不补。
    if (-not (Test-AccountGroup)) {
      $outcome = '内核里没有 ACCOUNT-US 出口组，不补开 TUN（宁可断网）'
      if (-not $noGroupLogged) { Write-Log "$outcome；修好 Clash 配置、重载后组回来了会接着补"; $noGroupLogged = $true }
      if ($DryRun) { break }
      if (-not $noGroupPopped) {
        Show-FailPopup "Clash 现在用的不是 Claude 防护配置：内核里没有 ACCOUNT-US 出口组（$((Get-Date).ToString('HH:mm'))）。多半是开机时 Clash 配置出错，Clash Verge 换成了没有规则的备用配置。`n`n为防 Claude 直连，没有自动打开 TUN，电脑会断网。`n`n处理：打开 Clash Verge 看订阅和全局扩展脚本有没有报错，修好后重载；或者把这个窗口截图交给 Claude。`n`n日志：$logFile"
        $noGroupPopped = $true
      }
      $badSince = $null
      Start-Sleep -Seconds $checkSeconds
      continue
    }
    if ($noGroupLogged -and -not $fixes) { $outcome = '超时'; $noGroupLogged = $false; Write-Log '内核里已有 ACCOUNT-US 出口组，照常补开' }

    if ($fixes -ge $maxFixes) {
      $outcome = "补了 $maxFixes 次 TUN 仍没起来"
      Write-Log $outcome
      if (-not $DryRun -and -not $popped) { Show-FailPopup; $popped = $true }
      break
    }

    $fixes++
    if (-not $firstFixAt) { $firstFixAt = Get-Date }
    $plan = if ($s.CoreEnable) { '先关再开（内核记成开、但地址不在）' } else { '打开（内核记成关，开机起 TUN 失败）' }
    $when = '开机后 {0} 秒、WiFi 有路由 {1} 秒' -f $(if ($bootTime) { [int]((Get-Date) - $bootTime).TotalSeconds } else { '?' }), [int]((Get-Date) - $netSince).TotalSeconds
    if ($DryRun) {
      Write-Log "第 $fixes 次（$when）：本该 $plan，只看不动"
      $outcome = '只看不动：本该补'
      break
    }
    $sent = '已发送'
    try {
      if ($s.CoreEnable) { Invoke-ClashPatch '{"tun":{"enable":false}}'; Start-Sleep -Seconds 2 }
      Invoke-ClashPatch '{"tun":{"enable":true}}'
    } catch {
      $sent = "发送失败（$($_.Exception.Message)）："
    }
    # 发送成功不等于起来了：每秒看一次，最多看 $verifySeconds 秒，结果写进日志。
    $v = $null
    $took = $null
    foreach ($i in 1..$verifySeconds) {
      Start-Sleep -Seconds 1
      $v = Get-TunState
      if ((Test-TunUp $v) -or -not $v.Network) { $took = $i; break }
    }
    if (Test-TunUp $v) {
      Write-Log "第 $fixes 次（$when）：$sent$plan，$took 秒内起来"
    } else {
      Write-Log "第 $fixes 次（$when）：$sent$plan，没起来（$(Format-State $v)）"
    }
    $badSince = $null
    $retryNow = $true
    if (-not $DryRun -and -not $popped -and -not (Test-TunUp $v) -and ((Get-Date) - $firstFixAt).TotalSeconds -ge $popupAfterSeconds) {
      Write-Log "第一次补开后 $popupAfterSeconds 秒仍没起来，弹窗提醒，脚本继续试"
      Show-FailPopup
      $popped = $true
    }
    if (-not (Test-TunUp $v)) { Start-Sleep -Seconds $retryGapSeconds }
  }
}

$result = [ordered]@{ Start = $start.ToString('s'); End = (Get-Date).ToString('s'); Outcome = $outcome; Fixes = $fixes; DryRun = [bool]$DryRun }
$result | ConvertTo-Json | Set-Content -LiteralPath $stateFile -Encoding utf8
Write-Log "===== 结束：$outcome ====="
# 日志只留最近 2000 行
$all = @(Get-Content -LiteralPath $logFile -Encoding utf8)
if ($all.Count -gt 2000) { $all | Select-Object -Last 2000 | Set-Content -LiteralPath $logFile -Encoding utf8 }
