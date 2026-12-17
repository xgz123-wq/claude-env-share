# Clash 内核接口（命名管道）的名字：只在这里找，其它脚本点源引用后用 (Get-ClashPipeName)，不要再写死。
# 背景：旧版 Clash Verge 固定叫 verge-mihomo；新版加了内核类型和散列后缀（例：verge-mihomo-production-<散列>），
# 而且 clash-verge.yaml 里 external-controller-pipe 写的名字不一定是正在运行的那个（2026-11-03 实测写的是 sidecar-release-…，在跑的是 production-…）。
# 所以只在系统里真实存在的 \\.\pipe\verge-mihomo* 中挑（配置值若在其中则先试），逐个用 GET /configs 返回 200 确认；枚举不到时退回配置值和旧名。
# 找到后在本脚本内缓存；找不到就抛异常并列出试过的名字。实测首次约 0.08 秒。

$script:clashPipeNameCache = $null
# 运行配置路径从部署清单的公共文件取；调用方没点源它时这里补上。
if (-not $deployClashRuntime) { . (Join-Path $PSScriptRoot '读部署清单.ps1') }

# Clash Verge 安装目录：内核以 SYSTEM 身份跑，普通权限读不到它的路径，所以按「运行中的 clash-verge.exe 所在目录 → 卸载注册表 InstallLocation → 默认 C:\Program Files\Clash Verge」找。
# 返回的是安装目录（不是服务模式放在 ProgramData 的内核副本）；全局断网开关只放行安装目录里的内核，关 TUN 后内核也被拦，靠的就是这一点。
function Get-ClashInstallDir {
  $gui = Get-Process -Name clash-verge -ErrorAction SilentlyContinue | Where-Object Path | Select-Object -First 1
  if ($gui) { return (Split-Path $gui.Path -Parent) }
  $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*')
  $entry = Get-ItemProperty -Path $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'Clash Verge*' -and $_.InstallLocation } | Select-Object -First 1
  if ($entry) {
    $dir = ([string]$entry.InstallLocation).Trim('"', ' ')
    if (Test-Path -LiteralPath $dir) { return $dir }
  }
  'C:\Program Files\Clash Verge'
}


function Test-ClashPipe([string] $Name) {
  $pipe = $null
  try {
    $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', $Name, [System.IO.Pipes.PipeDirection]::InOut)
    $pipe.Connect(1500)
    $bytes = [System.Text.Encoding]::ASCII.GetBytes("GET /configs HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`nContent-Length: 0`r`n`r`n")
    $pipe.Write($bytes, 0, $bytes.Length)
    $pipe.Flush()
    $reader = [System.IO.StreamReader]::new($pipe, [System.Text.Encoding]::ASCII, $false, 1024, $true)
    $read = $reader.ReadLineAsync()
    if (-not $read.Wait(3000)) { return $false }
    return ([string]$read.Result -match '^HTTP/1\.[01] 200')
  } catch {
    return $false
  } finally {
    if ($pipe) { $pipe.Dispose() }
  }
}

function Get-ClashPipeName {
  if ($script:clashPipeNameCache) { return $script:clashPipeNameCache }
  $configName = $null
  $configFile = $deployClashRuntime
  if (Test-Path -LiteralPath $configFile) {
    $line = Select-String -LiteralPath $configFile -Pattern '^\s*external-controller-pipe:\s*(.+?)\s*$' | Select-Object -First 1
    if ($line) { $configName = ($line.Matches[0].Groups[1].Value.Trim('''"') -replace '^\\\\\.\\pipe\\', '') }
  }
  # 只试系统里真实存在的管道：试连一个不存在的名字要等满超时（约 1.5 秒），配置值又常常不是在跑的那个。
  $existing = @(Get-ChildItem -LiteralPath '\\.\pipe\' -ErrorAction SilentlyContinue | Where-Object Name -like 'verge-mihomo*' | ForEach-Object Name | Sort-Object)
  $candidates = [System.Collections.Generic.List[string]]::new()
  if ($existing.Count) {
    if ($configName -and $existing -contains $configName) { $candidates.Add($configName) }
    foreach ($name in $existing) { if (-not $candidates.Contains($name)) { $candidates.Add($name) } }
  } else {
    # 枚举不到管道（极少见）时退回配置值和旧名。
    if ($configName) { $candidates.Add($configName) }
    if (-not $candidates.Contains('verge-mihomo')) { $candidates.Add('verge-mihomo') }
  }
  foreach ($name in $candidates) {
    if (Test-ClashPipe $name) {
      $script:clashPipeNameCache = $name
      return $name
    }
  }
  throw ('连不上 Clash 内核接口（Clash Verge 没开，或管道名又变了）；试过：' + ($candidates -join '、'))
}

# 只读调内核接口，返回解析好的 JSON（写接口只有 TUN开机自检.ps1 自己的 Invoke-ClashPatch，用来开机补开 TUN）。用 HTTP/1.0：内核不发 chunked，读到连接关闭就是完整响应。
# 连不上或不是 200 就抛异常，由调用方决定怎么报。
function Invoke-ClashApi {
  param([Parameter(Mandatory)] [string] $Path, [int] $TimeoutMs = 5000)
  $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', (Get-ClashPipeName), [System.IO.Pipes.PipeDirection]::InOut, [System.IO.Pipes.PipeOptions]::Asynchronous)
  try {
    $pipe.Connect(3000)
    $bytes = [System.Text.Encoding]::ASCII.GetBytes("GET $Path HTTP/1.0`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    $pipe.Write($bytes, 0, $bytes.Length)
    $pipe.Flush()
    $buffer = [IO.MemoryStream]::new()
    if (-not $pipe.CopyToAsync($buffer).Wait($TimeoutMs)) { throw "内核接口 $Path 超过 $TimeoutMs 毫秒没读完" }
    $response = [System.Text.Encoding]::UTF8.GetString($buffer.ToArray())
    $split = $response.IndexOf("`r`n`r`n")
    if ($split -lt 0) { throw "内核接口 $Path 返回内容不完整" }
    $status = ($response.Substring(0, $split) -split "`r`n")[0]
    if ($status -notmatch ' 200 ') { throw "内核接口 $Path 返回 $status" }
    $response.Substring($split + 4) | ConvertFrom-Json
  } finally {
    $pipe.Dispose()
  }
}

# ---------- 英国 SIM 出口（2026-12-18） ----------
# ACCOUNT-US 里唯一允许的直连，是绑死手机网卡的「英国SIM」；名字只在 Clash\Clash全局账号通道.js 维护，这里读它。
function Get-SimExitNames {
  $js = [IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) 'Clash\Clash全局账号通道.js'))
  $read = { param($n) [regex]::Match($js, 'var ' + $n + ' = "([^"]+)";').Groups[1].Value }
  [pscustomobject]@{ Adapter = (& $read 'simAdapter'); Node = (& $read 'simNode'); Group = (& $read 'simGroup') }
}
# 核对账号组的每个成员：有问题返回一句话，没问题返回空串。只看名字查不出包在组里的直连，所以按内核给的类型和绑定网卡查。
function Get-AccountDirectProblem([string] $Group = 'ACCOUNT-US') {
  $sim = Get-SimExitNames
  $all = (Invoke-ClashApi '/proxies').proxies
  foreach ($name in @($all.$Group.all)) {
    $member = $all.$name
    if ($name -eq $sim.Group) {
      if ((@($member.all) -join '|') -ne $sim.Node) { return "「$name」里应该只有「$($sim.Node)」，现在是：$(@($member.all) -join '、')" }
      $node = $all.($sim.Node)
      if ($node.type -ne 'Direct' -or $node.interface -ne $sim.Adapter) { return "「$($sim.Node)」没有绑死网卡 $($sim.Adapter)（类型 $($node.type)，绑定「$($node.interface)」），可能走家里宽带直连" }
    } elseif (-not $member -or $member.type -in @('Direct', 'Compatible', 'Pass') -or $member.all) {
      return "$Group 里有不该出现的成员「$name」（类型 $($member.type)）"
    }
  }
  ''
}
# 现在选的是不是英国 SIM。
function Test-SimExitSelected([string] $Group = 'ACCOUNT-US') { [string](Invoke-ClashApi "/proxies/$Group").now -eq (Get-SimExitNames).Group }
