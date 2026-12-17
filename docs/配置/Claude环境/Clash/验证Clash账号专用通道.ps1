# Clash 账号通道验证（一键总检第一步调它，也可单独跑）：核对运行配置里的 ACCOUNT-US 组、两个 listener、Claude 规则与 JS 一致且内核已加载、现场 Script.js 同步，
# 用内核 -t 校验配置，经浏览器端口取 Claude trace，绕过代理访问飞书看国内直连。输出一个 JSON 对象给总检读。
# 只读：不改 Clash、不重载、不用管理员。用法：pwsh -NoProfile -File <本脚本>
$ErrorActionPreference = 'Stop'

# 端口按名字从部署清单取（通用 = Clash 混合端口，浏览器 = 专用 Chrome 的 SOCKS）；检查项名字里的 43865 / 43866 是固定字段名，不随端口变。
. (Join-Path (Split-Path $PSScriptRoot -Parent) '工具\读部署清单.ps1')
# Clash 内核接口的管道名新版 Verge 带后缀、会变，统一从公共文件取。
. (Join-Path (Split-Path $PSScriptRoot -Parent) '工具\Clash内核管道.ps1')
# 规则清单只在 Clash全局账号通道.js，这里读出来和内核实际加载的比，不另抄一份。
. (Join-Path (Split-Path $PSScriptRoot -Parent) '工具\读Claude规则.ps1')
# 出口只问 Claude 自己，和总检、巡检、启动器共用一份。
. (Join-Path (Split-Path $PSScriptRoot -Parent) '工具\测Claude出口.ps1')
$portCli = Get-DeployPort 通用
$portBrowser = Get-DeployPort 浏览器

$base = $deployClashDataDir
$runtime = $deployClashRuntime
$core = Join-Path (Get-ClashInstallDir) 'verge-mihomo.exe'
$liveScript = Join-Path $base 'profiles\Script.js'
$repoScript = Join-Path $PSScriptRoot 'Clash全局账号通道.js'

$claudeList = Get-ClaudeRuleList
$group = $claudeList.Group
$inboundPayload = ($claudeList.InboundRule -split ',')[1]

# 2026-11-14 统一海外出口：规则去向只许直连、拦截或账号组，最后一条 MATCH 进账号组（节点挂了就断，不回落直连）。
$allowedRuleTargets = @('DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', $group)
# 遥测域名的 DNS 不绑账号组：照旧由通用解析器处理，路由仍随 MATCH 走账号组。
$forbiddenBroadTelemetryDnsDomains = @('+.sentry.io', '+.statsigapi.net', '+.datadoghq.com', '+.intercom.io', '+.intercomcdn.com')

# 连不上内核时也要照样输出 JSON，让总检显示具体原因，而不是给一个空的失败项列表。
$script:apiError = ''
function Get-ClashData([string] $Path) {
  try { Invoke-ClashApi $Path } catch {
    if (-not $script:apiError) { $script:apiError = $_.Exception.Message }
    $null
  }
}

# 只取 nameserver-policy 一段：内核接口不给 DNS 策略，只能读 Verge 生成的运行配置。
function Get-DnsPolicy([string] $Yaml) {
  $policy = @{}
  $inBlock = $false
  $indent = 0
  $key = $null
  foreach ($line in ($Yaml -split "`r?`n")) {
    if (-not $inBlock) {
      if ($line -match '^(\s*)nameserver-policy:\s*$') { $inBlock = $true; $indent = $Matches[1].Length }
      continue
    }
    if (-not $line.Trim()) { continue }
    if (($line.Length - $line.TrimStart().Length) -le $indent) { break }
    $item = $line.Trim()
    if ($item.StartsWith('- ')) {
      if ($key) { $policy[$key] = @($policy[$key]) + $item.Substring(2).Trim().Trim("'", '"') }
    } elseif ($item -match '^(.+?):\s*$') {
      $key = $Matches[1].Trim("'", '"')
      $policy[$key] = @()
    } elseif ($item -match '^(.+?):\s+(.+)$') {
      $key = $Matches[1].Trim("'", '"')
      $policy[$key] = @($Matches[2].Trim().Trim("'", '"'))
    }
  }
  $policy
}

foreach ($path in @($runtime, $core)) {
  if (-not (Test-Path -LiteralPath $path)) { throw "缺少必需文件: $path" }
}

$text = Get-Content -LiteralPath $runtime -Raw
$listener65 = @(Get-NetTCPConnection -State Listen -LocalPort $portCli -ErrorAction SilentlyContinue)
$listener66 = @(Get-NetTCPConnection -State Listen -LocalPort $portBrowser -ErrorAction SilentlyContinue)
$account = Get-ClashData "/proxies/$group"
# 全局模式下内核只用 GLOBAL 组；JS 把它限定为只有账号组，误切全局也不会直连（2026-11-10 事故）。
$globalGroup = Get-ClashData '/proxies/GLOBAL'
$live = Get-ClashData '/configs'
$rulesResponse = Get-ClashData '/rules'
$liveRules = if ($rulesResponse) { @($rulesResponse.rules) } else { @() }
$validation = @(& $core -t -d $base -f $runtime 2>&1)
$validationExit = $LASTEXITCODE

# 取 Claude 自己的 trace，一次同时证明能到 claude.ai、拿到 Claude 看到的出口 IP。TUN 空闲后第一个 SOCKS 连接握手偏慢，单次 20 秒超时会产生假失败，故重试一次。
$socksTrace = Get-ClaudeTrace -Type socks5h -Port $portBrowser -TimeoutSeconds 20 -Attempts 2
$socksIp = $socksTrace.IP
$socksLoc = $socksTrace.Loc
$claudeStatus = $socksTrace.Http
$feishuStatus = curl.exe --silent --show-error --output NUL --write-out '%{http_code}' --max-time 20 --noproxy '*' https://www.feishu.cn/
$feishuExit = $LASTEXITCODE

# 规则：和内核实际加载的比（文件改了但没重载，这里能查出来）。按 payload + 目标组比，类型名随内核版本会变。
$liveKeys = @{}
for ($i = 0; $i -lt $liveRules.Count; $i++) {
  $key = '{0}|{1}' -f $liveRules[$i].payload, $liveRules[$i].proxy
  if (-not $liveKeys.ContainsKey($key)) { $liveKeys[$key] = $i }
}
$missingClaudeRules = @($claudeList.Rules | Where-Object { -not $liveKeys.ContainsKey(('{0}|{1}' -f ($_ -split ',')[1], $group)) })
# 顺序：规则从上往下命中即停，清单里最后一条之前不许夹别的组，否则会抢走 Claude 流量。
$managedIndexes = @($claudeList.Payloads + $inboundPayload | ForEach-Object { $liveKeys["$_|$group"] } | Where-Object { $null -ne $_ })
$claudeRulesFirst = $false
if ($managedIndexes.Count -gt 0) {
  $lastManaged = ($managedIndexes | Measure-Object -Maximum).Maximum
  $claudeRulesFirst = -not @($liveRules[0..$lastManaged] | Where-Object { $_.proxy -ne $group }).Count
}
# 特征和 JS 的 isClaudeRule 同一个：只看匹配内容不看组名；组合规则（AND / OR / NOT）JS 不动，这里也不查。
$legacyClaudeBindings = @($liveRules | Where-Object {
  $_.type -notin @('AND', 'OR', 'NOT', 'Match') -and $_.payload -match $claudeList.IdentityPattern -and $_.proxy -ne $group
} | ForEach-Object { '{0},{1},{2}' -f $_.type, $_.payload, $_.proxy })
# 运行中进了账号组、像 Claude 规则、但 JS 清单已经没有的：只提醒，重载 Clash 后消失。
# 2026-11-14 起订阅规则和 MATCH 也进账号组，所以只看带 Claude 特征的。
$liveExtraRules = @($liveRules | Where-Object {
  $_.proxy -eq $group -and $_.payload -ne $inboundPayload -and $_.payload -notin $claudeList.Payloads -and
  $_.payload -match $claudeList.IdentityPattern
} | ForEach-Object { '{0},{1}' -f $_.type, $_.payload })
$lastLiveRule = @($liveRules)[-1]
$fallbackToAccountUS = ($liveRules.Count -gt 0 -and $lastLiveRule.type -eq 'Match' -and $lastLiveRule.proxy -eq $group -and
  -not @($liveRules | Where-Object { $_.proxy -notin $allowedRuleTargets }).Count)

# DNS：Claude 后缀的每个解析器都要绑定账号组；只有绑定了账号组的遥测域名才算违规，订阅自己写的不管。
$dnsPolicy = Get-DnsPolicy $text
$missingClaudeDnsPolicies = @($claudeList.DnsDomains | Where-Object {
  $servers = @($dnsPolicy[$_])
  $servers.Count -eq 0 -or @($servers | Where-Object { -not $_.EndsWith("#$group") }).Count -gt 0
})
$broadTelemetryDnsPoliciesAbsent = -not @($forbiddenBroadTelemetryDnsDomains | Where-Object {
  @($dnsPolicy[$_] | Where-Object { $_ -and $_.Contains("#$group") }).Count -gt 0
}).Count
# DNS 绑定后缀只允许 ACCOUNT-US；出现其它组名即视为残留的订阅组耦合。
$foreignDnsBindingGroups = @([regex]::Matches($text, '#([\w\-\.]+)&disable-ipv6') |
  ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -ne $group } | Select-Object -Unique)
$liveScriptInSync = if (Test-Path -LiteralPath $liveScript) {
  (Get-FileHash -LiteralPath $liveScript).Hash -eq (Get-FileHash -LiteralPath $repoScript).Hash
} else { $false }

$checks = [ordered]@{
  MihomoApiReachable = ($null -ne $live)
  ModeIsRule = ($live.mode -eq 'rule')
  TunEnabled = [bool]$live.tun.enable
  MixedPort43865Listening = ($listener65.Count -gt 0)
  AccountPort43866Listening = ($listener66.Count -gt 0)
  SameMihomoPid = ($listener65.Count -gt 0 -and $listener66.Count -gt 0 -and $listener65[0].OwningProcess -eq $listener66[0].OwningProcess)
  AccountGroupExactlyOnce = (([regex]::Matches($text, ('(?m)^- name: ' + [regex]::Escape($group) + '$'))).Count -eq 1)
  AccountListenerExactlyOnce = (([regex]::Matches($text, ('(?m)^- name: ' + [regex]::Escape($inboundPayload) + '$'))).Count -eq 1)
  # 43866 直接进账号组（listener 带 proxy），切全局、直连模式都不漏；2026-11-11 加。
  AccountListenerPinned = ([regex]::IsMatch($text, ('(?m)^- name: ' + [regex]::Escape($inboundPayload) + '\r?\n(?:  (?!proxy:).*\r?\n)*  proxy: ' + [regex]::Escape($group) + '\r?$')))
  # 空订阅时组里是 REJECT 而不是 COMPATIBLE（等于直连）；2026-12-11 加。
  AccountGroupEmptyFallbackReject = ([regex]::IsMatch($text, ('(?m)^- name: ' + [regex]::Escape($group) + '\r?\n(?:  (?!empty-fallback:).*\r?\n)*  empty-fallback: REJECT\r?$')))
  AccountRuleExactlyOnce =(@($liveRules | Where-Object { $_.payload -eq $inboundPayload -and $_.proxy -eq $group }).Count -eq 1)
  ClaudeRulesUseAccountUS = ($liveRules.Count -gt 0 -and $missingClaudeRules.Count -eq 0)
  ClaudeRulesBeforeGeneralRules = $claudeRulesFirst
  NoClaudeRulesBoundToOtherGroups = ($liveRules.Count -gt 0 -and $legacyClaudeBindings.Count -eq 0)
  NoDnsBoundToOtherGroups = ($foreignDnsBindingGroups.Count -eq 0)
  ClaudeDnsUsesAccountUS = ($missingClaudeDnsPolicies.Count -eq 0)
  FallbackToAccountUS = $fallbackToAccountUS
  NoBroadTelemetryDnsInAccountUS = $broadTelemetryDnsPoliciesAbsent
  GlobalModeUsesAccountOnly = ($null -ne $globalGroup -and @($globalGroup.all).Count -eq 1 -and @($globalGroup.all)[0] -eq $group -and $globalGroup.now -eq $group)
  # 账号组里唯一允许的直连是绑死手机网卡的「英国SIM」；2026-12-18 加。
  AccountGroupNoStrayDirect = $(try { -not (Get-AccountDirectProblem $group) } catch { $false })
  # 选中的必须是真节点：空组时 now 会是 COMPATIBLE 或 REJECT 占位项，不算选中。
  AccountNodeSelected =($null -ne $account -and -not [string]::IsNullOrWhiteSpace($account.now) -and $account.now -notin @('COMPATIBLE', 'REJECT', 'DIRECT'))
  MihomoConfigValid = ($validationExit -eq 0)
  SocksHasPublicIp = ($socksIp -match '^(\d{1,3}(\.\d{1,3}){3}|[0-9a-fA-F:]+)$')
  ClaudeReachableThroughSocks = ($socksTrace.Succeeded -and $claudeStatus -ne '000')
  FeishuReachable = ($feishuExit -eq 0 -and $feishuStatus -match '^[23]')
}
$failed = @($checks.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object Key)
$result = [pscustomobject]@{
  Success = ($failed.Count -eq 0)
  Checks = $checks
  FailedChecks = $failed
  AccountNode = $account.now
  MissingClaudeRules = $missingClaudeRules
  MissingClaudeDnsPolicies = $missingClaudeDnsPolicies
  LegacyClaudeBindings = $legacyClaudeBindings
  LiveExtraRules = $liveExtraRules
  LiveScriptInSync = $liveScriptInSync
  ExpectedRuleCount = $claudeList.Rules.Count
  SocksPublicIp = $socksIp
  SocksLoc = $socksLoc
  ClaudeHttpStatus = $claudeStatus
  FeishuHttpStatus = $feishuStatus
  CorePid = @($listener66.OwningProcess | Select-Object -Unique)
  Validation = $validation[-1]
  MihomoPipe = $script:clashPipeNameCache
  MihomoApiError = $script:apiError
}
$result | ConvertTo-Json -Depth 6
if ($failed.Count -gt 0) { exit 1 }
