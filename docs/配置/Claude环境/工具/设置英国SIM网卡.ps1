#requires -Version 7.0
# 手机用 USB 共享网络接上后，把那块网卡设成 Clash「英国SIM」出口认得的样子：改名、关 IPv6、优先级放到 WLAN 后面（国内网站才继续走家里宽带）。
# 网卡名只在 Clash\Clash全局账号通道.js 的 simAdapter 维护，这里读它。换手机或换 USB 口后 Windows 可能给一块新网卡，Clash 就找不到出口（只会断网，不会漏），重跑 -Action Apply。
# 用法（pwsh 7）：-Action Status 只读（默认）；-Action Apply 设置（要管理员，不是管理员会弹一次 UAC）。不改 WLAN、Clash、防火墙。
param([ValidateSet('Status', 'Apply')][string] $Action = 'Status')
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$js = [IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) 'Clash\Clash全局账号通道.js'))
$name = [regex]::Match($js, 'var simAdapter = "([^"]+)";').Groups[1].Value
if (-not $name) { throw 'Clash全局账号通道.js 里找不到 simAdapter。' }
$metric = 500   # WLAN 是自动值（随网速在几十上下变），500 一定排在它后面

# 只认「USB 接的、正连着的、手机共享网络」网卡；不认 WLAN、虚拟机、TUN。
function Get-PhoneAdapter { @(Get-NetAdapter | Where-Object { $_.PnPDeviceID -like 'USB\*' -and $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'NDIS|Internet Sharing|Tether' }) }
function Show-State {
  $phones = Get-PhoneAdapter
  if (-not $phones) { Write-Host '没看到手机共享的网卡（手机没插、没开「USB 共享网络」，或线只能充电）。'; return $false }
  $allOk = $phones.Count -eq 1
  foreach ($a in $phones) {
    $v6 = (Get-NetAdapterBinding -Name $a.Name -ComponentID ms_tcpip6).Enabled
    $m = (Get-NetIPInterface -InterfaceIndex $a.ifIndex -AddressFamily IPv4).InterfaceMetric
    $ok = $a.Name -eq $name -and -not $v6 -and $m -eq $metric
    if (-not $ok) { $allOk = $false }
    Write-Host ('[{0}] 网卡「{1}」；IPv6 {2}；优先级数值 {3}（越大越靠后）' -f $(if ($ok) { 'PASS' } else { '要设置' }), $a.Name, $(if ($v6) { '开' } else { '关' }), $m)
  }
  if ($phones.Count -gt 1) { Write-Host '插了不止一台手机，只留要用的那台。' }
  $allOk
}
if ($Action -eq 'Status') { exit $(if (Show-State) { 0 } else { 1 }) }

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  $p = Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -PassThru -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f $PSCommandPath), '-Action', 'Apply')
  $null = Show-State
  exit $p.ExitCode
}
$phones = Get-PhoneAdapter
if ($phones.Count -ne 1) { Write-Host "要正好插着一台开了 USB 共享网络的手机，现在看到 $($phones.Count) 块。"; exit 1 }
$phone = $phones[0]
# 必须先调优先级再改名：Clash 内核按网卡名记着默认网卡，正用着它时改名会找不到，整机断网（2026-12-18 实测断了约 1 分钟）；先让内核换回 WLAN 就没事。
Set-NetIPInterface -InterfaceIndex $phone.ifIndex -AddressFamily IPv4 -AutomaticMetric Disabled -InterfaceMetric $metric
if ($phone.Name -ne $name) {
  Start-Sleep -Seconds 5
  # 以前那块（换手机、换 USB 口前）可能还占着这个名字，先让出来。
  $old = Get-NetAdapter -Name $name -IncludeHidden -ErrorAction SilentlyContinue | Where-Object ifIndex -ne $phone.ifIndex
  if ($old) { Rename-NetAdapter -InputObject $old -NewName ('{0}-旧{1:MMddHHmmss}' -f $name, (Get-Date)) }
  Rename-NetAdapter -InputObject $phone -NewName $name
}
# 网卡的「属性」窗口开着时 Windows 不让改 IPv6，所以多试几次。
foreach ($i in 1..12) {
  try { Disable-NetAdapterBinding -Name $name -ComponentID ms_tcpip6 -ErrorAction Stop; break }
  catch { Write-Host ('关 IPv6 没成功：' + $_.Exception.Message + '；如果开着网卡的「属性」窗口请关掉，5 秒后再试。'); Start-Sleep -Seconds 5 }
}
Start-Sleep -Seconds 2
exit $(if (Show-State) { 0 } else { 1 })
