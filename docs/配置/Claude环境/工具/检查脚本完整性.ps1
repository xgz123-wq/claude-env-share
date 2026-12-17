#requires -Version 7.0
# 只读检查 docs\配置\Claude环境\ 这一套脚本和文档有没有被改断：语法、相对路径、卫士依赖的入口、桌面图标目标、文档链接；在分享包里还扫个人信息。
# 2026-10-26 整合后替代 Skill 的 Check-SuiteIntegrity.ps1；改了脚本或文档、搬了文件后跑一次，要求 0 FAIL。
# 不联网、不提权、不启动任何程序。运行：pwsh -NoProfile -File <本脚本> [-GuardSource <环境卫士源码目录>]
[CmdletBinding()]
param(
  # 环境卫士源码目录（含 internal\facts\local.go）；传了才核对卫士网段表，分享包用户没有源码就不传。
  [string] $GuardSource
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$envRoot = Split-Path $PSScriptRoot -Parent
$projectRoot = Split-Path (Split-Path (Split-Path $envRoot -Parent) -Parent) -Parent
$results = [System.Collections.Generic.List[object]]::new()
function Add-Result([ValidateSet('PASS','WARN','FAIL')][string]$Status, [string]$Item, [string]$Evidence) {
  $results.Add([pscustomobject]@{ Status = $Status; Item = $Item; Evidence = $Evidence })
}
function Get-Relative([string]$Path) { [IO.Path]::GetRelativePath($projectRoot, $Path) }

$scripts = @(Get-ChildItem -LiteralPath $envRoot -Recurse -File -Filter '*.ps1')

# 1. 语法
$parseErrors = foreach ($s in $scripts) {
  $tokens = $null; $errors = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($s.FullName, [ref]$tokens, [ref]$errors)
  foreach ($e in $errors) { '{0}:{1} {2}' -f (Get-Relative $s.FullName), $e.Extent.StartLineNumber, $e.Message }
}
if ($parseErrors) { foreach ($p in $parseErrors) { Add-Result FAIL '脚本语法' $p } }
else { Add-Result PASS '脚本语法' "$($scripts.Count) 个脚本全部通过 AST 解析" }

# 2. 不用 Windows PowerShell 5.1 调子脚本（5.1 按 GBK 读无 BOM 中文脚本会整片报错）
$legacy = foreach ($s in $scripts) {
  if ($s.FullName -eq $PSCommandPath) { continue }
  $n = 0
  foreach ($line in [IO.File]::ReadAllLines($s.FullName)) {
    $n++
    if ($line -match 'powershell\.exe' -and $line.TrimStart() -notmatch '^(#|·)') { '{0}:{1}' -f (Get-Relative $s.FullName), $n }
  }
}
if ($legacy) { foreach ($l in $legacy) { Add-Result FAIL 'powershell.exe 调用' $l } }
else { Add-Result PASS 'powershell.exe 调用' '0 处' }

# 3. 相对路径：只认几种固定写法，只查程序文件（json 等运行时产物可能还没生成）
$patterns = @(
  @{ Regex = "Join-Path \`$PSScriptRoot '([^']+)'"; Up = 0 }
  @{ Regex = "Join-Path \(Split-Path \`$PSScriptRoot -Parent\) '([^']+)'"; Up = 1 }
  @{ Regex = "Join-Path \(Split-Path \(Split-Path \`$PSScriptRoot -Parent\) -Parent\) '([^']+)'"; Up = 2 }
  @{ Regex = "Join-Path \`$(?:projectRoot|root\.FullName) '([^']+)'"; Up = -1 }
)
$checked = 0
$broken = foreach ($s in $scripts) {
  $text = [IO.File]::ReadAllText($s.FullName)
  foreach ($p in $patterns) {
    foreach ($m in [regex]::Matches($text, $p.Regex)) {
      $leaf = $m.Groups[1].Value
      if ([IO.Path]::GetExtension($leaf) -notin @('.ps1', '.js', '.cjs', '.cs', '.ico')) { continue }
      $base = if ($p.Up -lt 0) { $projectRoot } else { $d = $s.DirectoryName; for ($i = 0; $i -lt $p.Up; $i++) { $d = Split-Path $d -Parent }; $d }
      $checked++
      if (-not (Test-Path -LiteralPath (Join-Path $base $leaf))) { '{0} → {1}' -f (Get-Relative $s.FullName), $leaf }
    }
  }
}
if ($broken) { foreach ($b in $broken) { Add-Result FAIL '相对路径' $b } }
else { Add-Result PASS '相对路径' "$checked 处引用全部存在" }

# 4. 环境卫士、桌面图标、计划任务依赖的入口（改名或搬家会让卫士按钮失效、巡检计划任务悄悄停掉）
$required = @(
  'README.md'
  'Claude环境一键总检.ps1'
  'Claude桌面启动器.ps1'
  'Anthropic网段直连阻断.ps1'
  'Clash\Clash全局账号通道.js'
  'Clash\验证Clash账号专用通道.ps1'
  'Clash\查域名走哪条规则.ps1'
  'Desktop防护\更新三端Claude.ps1'
  'Desktop防护\一键更新ClaudeDesktop.ps1'
  'Desktop防护\更新ClaudeDesktop.ps1'
  'Desktop防护\应用直连防护管理.ps1'
  'Desktop防护\全局断网开关.ps1'
  '部署清单.示例.json'
  '工具\读部署清单.ps1'
  '工具\读防护凭证.ps1'
  '工具\写部署清单.ps1'
  '工具\Clash内核管道.ps1'
  '工具\读Claude规则.ps1'
  '工具\生成架构讲解.ps1'
  '工具\后台出口巡检.ps1'
  '工具\TUN开机自检.ps1'
  '工具\测Claude出口.ps1'
  '工具\WiFi改手动连接.ps1'
  '工具\设置英国SIM网卡.ps1'
  '说明\架构讲解.html'
  '说明\断网急救.txt'
)
$missing = @($required | Where-Object { -not (Test-Path -LiteralPath (Join-Path $envRoot $_)) })
if ($missing) { foreach ($m in $missing) { Add-Result FAIL '必需文件' "缺少 $m" } }
else { Add-Result PASS '必需文件' "卫士、桌面图标与部署清单依赖的 $($required.Count) 个文件在位" }
# 部署清单：示例文件是默认值来源，必须能读出三个端口；本机清单可以还没生成（跑一次一键总检生成），但有了就必须能读。
$portNames = @('通用', '浏览器', 'Desktop')
function Test-ManifestPorts($Json) { -not @($portNames | Where-Object { $p = $Json.'端口'.$_; -not ($p -is [long] -or $p -is [int]) -or $p -lt 1 -or $p -gt 65535 }) }
$exampleJson = try { Get-Content -LiteralPath (Join-Path $envRoot '部署清单.示例.json') -Raw | ConvertFrom-Json } catch { $null }
$localManifest = Join-Path $env:LOCALAPPDATA 'ClaudeNetworkGuard\部署清单.json'
$localJson = if (Test-Path -LiteralPath $localManifest) { try { Get-Content -LiteralPath $localManifest -Raw | ConvertFrom-Json } catch { 'bad' } }
if (-not $exampleJson -or -not (Test-ManifestPorts $exampleJson)) { Add-Result FAIL '部署清单' '部署清单.示例.json 读不出三个有效端口' }
elseif ($null -eq $localJson) { Add-Result PASS '部署清单' '示例默认值有效；本机清单还没生成，跑一次一键总检生成' }
elseif ($localJson -eq 'bad' -or -not (Test-ManifestPorts $localJson)) { Add-Result FAIL '部署清单' "本机清单读不出三个有效端口：$localManifest" }
else { Add-Result PASS '部署清单' ('示例默认值有效；本机清单端口 ' + (($portNames | ForEach-Object { "$_=$($localJson.'端口'.$_)" }) -join '，')) }
# 防护状态是本机安装直连防护后生成的，分享包里没有；缺了总检和启动器会拦，这里只提醒。
$stateFiles = @('Desktop防护\应用过滤目标.json', 'Desktop防护\应用直连防护状态.json')
$missingState = @($stateFiles | Where-Object { -not (Test-Path -LiteralPath (Join-Path $envRoot $_)) })
if ($missingState) { Add-Result WARN '防护状态' ('缺少 ' + ($missingState -join '、') + '；还没装直连防护时属正常') }
else { Add-Result PASS '防护状态' '防护清单与状态文件在位' }

# 5. 桌面上调 pwsh -File 的图标，目标脚本必须存在
$shell = New-Object -ComObject WScript.Shell
$scriptLinks = foreach ($lnk in Get-ChildItem -LiteralPath ([Environment]::GetFolderPath('Desktop')) -Filter '*.lnk' -File) {
  $sc = $shell.CreateShortcut($lnk.FullName)
  if ($sc.TargetPath -like '*pwsh.exe' -and $sc.Arguments -match '-File\s+"([^"]+)"') { [pscustomobject]@{ Name = $lnk.Name; Script = $Matches[1] } }
}
if (-not $scriptLinks) { Add-Result WARN '桌面图标' '桌面没有调用 pwsh 脚本的图标（分享包在别的机器上属正常）' }
foreach ($l in $scriptLinks) {
  if (Test-Path -LiteralPath $l.Script) { Add-Result PASS $l.Name (Get-Relative $l.Script) }
  else { Add-Result FAIL $l.Name "目标脚本不存在：$($l.Script)" }
}

# 6. 文档里的相对链接
$docRoots = @($envRoot)
$docs = @($docRoots | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { Get-ChildItem -LiteralPath $_ -Recurse -File -Filter '*.md' })
$agents = Join-Path $projectRoot 'AGENTS.md'
if (Test-Path -LiteralPath $agents) { $docs += Get-Item -LiteralPath $agents }
$linkCount = 0
$deadLinks = foreach ($doc in $docs) {
  foreach ($m in [regex]::Matches([IO.File]::ReadAllText($doc.FullName), '\]\(([^)\s]+)\)')) {
    $target = $m.Groups[1].Value
    if ($target -match '^(https?:|mailto:|#)') { continue }
    $target = [Uri]::UnescapeDataString(($target -split '#')[0])
    $linkCount++
    if (-not (Test-Path -LiteralPath (Join-Path $doc.DirectoryName $target))) { '{0} → {1}' -f (Get-Relative $doc.FullName), $target }
  }
}
if ($deadLinks) { foreach ($d in $deadLinks) { Add-Result FAIL '文档链接' $d } }
else { Add-Result PASS '文档链接' "$($docs.Count) 份文档、$linkCount 个相对链接全部有效" }

# 7. 入口页：规则表和图要跟 JS、网段脚本、SVG 一致；页面里的相对链接和页内锚点要有效。规则清单读不出来也在这里报。
$entryPage = Join-Path $envRoot '说明\架构讲解.html'
try {
  $fresh = & (Join-Path $PSScriptRoot '生成架构讲解.ps1') -Check
  if ($fresh.Fresh) { Add-Result PASS '入口页与规则一致' '说明\架构讲解.html 的规则表、网段表和图都是最新' }
  else { Add-Result FAIL '入口页与规则一致' $fresh.Problems }
  $entryText = [IO.File]::ReadAllText($entryPage)
  $entryDead = @()
  $entryCount = 0
  foreach ($m in [regex]::Matches($entryText, 'href="([^"]+)"')) {
    $target = $m.Groups[1].Value
    $entryCount++
    if ($target -match '^https?:') { continue }
    if ($target.StartsWith('#')) {
      if ($entryText -notmatch ('id="' + [regex]::Escape($target.Substring(1)) + '"')) { $entryDead += $target }
      continue
    }
    if (-not (Test-Path -LiteralPath (Join-Path (Split-Path $entryPage -Parent) ($target -split '#')[0]))) { $entryDead += $target }
  }
  if ($entryDead) { Add-Result FAIL '入口页链接' ($entryDead -join '、') }
  else { Add-Result PASS '入口页链接' "$entryCount 个链接全部有效" }
} catch {
  Add-Result FAIL '入口页与规则一致' $_.Exception.Message
}

# 7b. 部署提示词的代码块要能整段复制出去单独用，所以抄了一份 Claude 规则；以 JS 为准，这里核对两边的域名、IP 段、ASN、geosite 一致。
try {
  . (Join-Path $PSScriptRoot '读Claude规则.ps1')
  $promptText = [IO.File]::ReadAllText((Join-Path $envRoot '部署提示词.md'))
  if ($promptText -notmatch '(?s)1\. Claude 自家的域名和地址走出口组。(.*?)\r?\n2\. ') { throw '部署提示词里找不到「1. Claude 自家的域名和地址走出口组。」到「2.」这一段' }
  $promptBlock = $Matches[1]
  $promptSet = @(@([regex]::Matches($promptBlock, '[0-9a-f:.]+/\d+|(?<=ASN )\d+|[a-z0-9-]+(?:\.[a-z0-9-]+)+') | ForEach-Object Value) +
    @([regex]::Matches($promptBlock, 'geosite 的 (\S+) 分类') | ForEach-Object { 'geosite:' + $_.Groups[1].Value }) | Sort-Object -Unique)
  $jsSet = @(Get-ClaudeRuleList).Rules | ForEach-Object {
    $parts = $_ -split ','
    if ($parts[0] -eq 'GEOSITE') { 'geosite:' + $parts[1] } else { $parts[1] }
  } | Sort-Object -Unique
  $diff = @(Compare-Object @($jsSet) $promptSet)
  if ($diff) {
    $onlyJs = @($diff | Where-Object SideIndicator -eq '<=' | ForEach-Object InputObject)
    $onlyPrompt = @($diff | Where-Object SideIndicator -eq '=>' | ForEach-Object InputObject)
    Add-Result FAIL '部署提示词规则' ("和 JS 规则清单不一致；只在 JS：{0}；只在提示词：{1}。以 JS 为准改提示词" -f ($onlyJs -join '、'), ($onlyPrompt -join '、'))
  } else { Add-Result PASS '部署提示词规则' "提示词第 1 条规则的 $($promptSet.Count) 项与 JS 规则清单一致" }
} catch {
  Add-Result FAIL '部署提示词规则' $_.Exception.Message
}

# 8. 环境卫士 S7 的网段表：它是卫士一键修复的白名单，故意写死在 Go 里，所以这里核对它和网段脚本一致；没传 -GuardSource（分享包用户没有卫士源码）就跳过。
$guardRangeFile = if ($GuardSource) { Join-Path $GuardSource 'internal\facts\local.go' } else { '' }
if ($GuardSource -and -not (Test-Path -LiteralPath $guardRangeFile)) { Add-Result FAIL '卫士网段表' "-GuardSource 下找不到 internal\facts\local.go：$GuardSource" }
elseif ($guardRangeFile) {
  $scriptRanges = @([regex]::Matches([IO.File]::ReadAllText((Join-Path $envRoot 'Anthropic网段直连阻断.ps1')), "RuleName = '([^']+)'; Cidr = '([^']+)'") | ForEach-Object { "$($_.Groups[1].Value)=$($_.Groups[2].Value)" } | Sort-Object)
  $guardRanges = @([regex]::Matches([IO.File]::ReadAllText($guardRangeFile), 'RuleID: `([^`]+)`, CIDR: "([^"]+)"') | ForEach-Object { "$($_.Groups[1].Value)=$($_.Groups[2].Value)" } | Sort-Object)
  if (-not $scriptRanges -or (Compare-Object $scriptRanges $guardRanges)) { Add-Result FAIL '卫士网段表' "网段脚本：$($scriptRanges -join '、')；卫士 local.go：$($guardRanges -join '、')；改网段后要同步卫士并重新打包" }
  else { Add-Result PASS '卫士网段表' "卫士 S7 的 $($guardRanges.Count) 个网段与 Anthropic网段直连阻断.ps1 一致" }
  # 卫士 S8 按固定 GUID 读断网开关的 9 条过滤（v2.7.0 起），GUID 要和 全局断网过滤.cs 的 AllKeys 一致；漂移会让 S8 误报「没装」。
  $csText = [IO.File]::ReadAllText((Join-Path $envRoot 'Desktop防护\全局断网过滤.cs'))
  $keyNames = @([regex]::Match($csText, 'AllKeys \{ get \{ return new Guid\[\] \{([^}]+)\}').Groups[1].Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
  $scriptKeys = @(foreach ($n in $keyNames) { [regex]::Match($csText, "Guid $n = new Guid\(""([0-9a-fA-F-]+)""\)").Groups[1].Value.ToLower() }) | Sort-Object
  $guardKeys = @([regex]::Matches([IO.File]::ReadAllText($guardRangeFile), '^\s*"([0-9a-f-]{36})", // ', 'Multiline') | ForEach-Object { $_.Groups[1].Value.ToLower() }) | Sort-Object
  if ($scriptKeys.Count -ne 9 -or ($scriptKeys -contains '') -or (Compare-Object $scriptKeys $guardKeys)) { Add-Result FAIL '卫士断网开关 GUID' "全局断网过滤.cs：$($scriptKeys.Count) 个；卫士 local.go：$($guardKeys.Count) 个，内容不一致；改 GUID 后要同步卫士 KillSwitchKeys 并重新打包" }
  else { Add-Result PASS '卫士断网开关 GUID' "卫士 S8 的 9 个 GUID 与 全局断网过滤.cs 一致" }
}

# 9. 个人信息扫描：只在发布出去的仓库（项目根有 git 远程，也就是分享包）里扫。扫描词放在仓库外的本机文件里，
#    一行一个，# 开头是注释；词表本身含个人信息，绝不能进仓库。别人的机器上没有这个文件，就跳过。
$scanWordFile = Join-Path $env:LOCALAPPDATA 'ClaudeNetworkGuard\个人信息扫描词.txt'
$published = [bool](git -C $projectRoot remote 2>$null)
if ($published -and (Test-Path -LiteralPath $scanWordFile)) {
  $words = @(Get-Content -LiteralPath $scanWordFile -Encoding utf8 | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
  $textFiles = @(Get-ChildItem -LiteralPath $projectRoot -Recurse -File | Where-Object { $_.FullName -notmatch '\\\.git\\' -and $_.Extension -notin '.png', '.jpg', '.jpeg', '.ico', '.exe', '.msix', '.zip' })
  $leaks = foreach ($f in $textFiles) {
    $lines = [IO.File]::ReadAllLines($f.FullName)
    for ($i = 0; $i -lt $lines.Count; $i++) {
      for ($w = 0; $w -lt $words.Count; $w++) {
        if ($lines[$i].IndexOf($words[$w], [StringComparison]::OrdinalIgnoreCase) -ge 0) { '{0}:{1} 命中第 {2} 个扫描词' -f (Get-Relative $f.FullName), ($i + 1), ($w + 1) }
      }
    }
  }
  if ($leaks) { foreach ($l in $leaks) { Add-Result FAIL '个人信息扫描' $l } }
  else { Add-Result PASS '个人信息扫描' "$($textFiles.Count) 个文件、$($words.Count) 个扫描词，0 命中" }
}

$color = @{ PASS = 'Green'; WARN = 'Yellow'; FAIL = 'Red' }
foreach ($r in $results) { Write-Host ('[{0,-4}] {1}' -f $r.Status, $r.Item) -ForegroundColor $color[$r.Status]; Write-Host ('       ' + $r.Evidence) }
$fail = @($results | Where-Object Status -eq 'FAIL').Count
$warn = @($results | Where-Object Status -eq 'WARN').Count
Write-Host ''
Write-Host ('结论：{0} PASS / {1} WARN / {2} FAIL' -f @($results | Where-Object Status -eq 'PASS').Count, $warn, $fail)
if ($fail) { exit 1 }
