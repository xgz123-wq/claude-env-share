# Claude 环境：部署与维护约定

> 给 Claude Code / Codex 等读取 AGENTS.md 的工具使用。
> 本目录是分享版：原机器的账号别名、出口 IP、状态文件已去掉；README 里标「参考值」的版本号以本机实测为准。

## 入口

| 要做什么 | 入口 |
|---|---|
| 整套要做成什么样、怎么算合格（规格 + 验收，不分平台） | `docs/配置/Claude环境/部署提示词.md` |
| 了解整体、给用户解释 | 用户入口 `docs/配置/Claude环境/说明/架构讲解.html`；`README.md` |
| 收到外部域名或网段 | `docs/配置/Claude环境/说明/排障与变更.md` 第 7.3 节 |
| 目录、代理路线 | `docs/配置/Claude环境/README.md` |
| 排障、换订阅、改端口、回滚、专用 Chrome | `docs/配置/Claude环境/说明/排障与变更.md` |
| 安装、回滚等一次性工具 | `docs/配置/Claude环境/工具/` |
| 部署后的 Desktop / CLI 更新 | `docs/配置/Claude环境/Desktop防护/更新维护说明.md` |

## 首次部署（新机器）

按顺序做，每步先向用户说明要改什么，确认后再执行；每个脚本先读文件头部说明，有只读 / 预览模式的先跑只读模式。

| 步骤 | 做什么 | 依据 |
|---|---|---|
| 0 前置 | 确认 Windows 10/11、PowerShell 7、Clash Verge Rev、Chrome、Claude Code、Claude Desktop 已安装；用户已导入订阅；新开窗口能直接运行 `pwsh`，不能就把 `C:\Program Files\PowerShell\7` 加进用户 PATH | `README.md`「适用条件」 |
| 0a 端口预检 | 读 `%APPDATA%\io.github.clash-verge-rev.clash-verge-rev\verge.yaml` 的 `verge_mixed_port`，不是 `43865` 就请用户在 Verge「设置 → Clash 设置 → 端口设置」里改成 `43865`，不要改脚本去迁就；再查 `43866` / `43867` 是否已被非 `verge-mihomo` 的程序监听，有就停下告诉用户。只读这一个字段，不读 `profiles.yaml` | `README.md`「端口说明」 |
| 1 Clash | 把 `docs/配置/Claude环境/Clash/Clash全局账号通道.js` 装为 Verge 全局扩展脚本；开 TUN、关系统代理；请用户在 `ACCOUNT-US` 手选节点 | `docs/配置/Claude环境/说明/排障与变更.md`「全局扩展脚本 `Script.js` 做的事」 |
| 2 IPv6 与 DNS | 网卡、Clash 全局关闭 IPv6；请用户在 Verge「设置 → DNS 覆写」给当前订阅打开覆写，并在窗口里打开「遵循规则」、域名服务器保留海外 DoH，保存后跑一键总检看「通用 DNS」PASS（订阅自带 DNS 已能让它 PASS 时，覆写开不开由用户定） | `docs/配置/Claude环境/说明/排障与变更.md`「DNS 与 IPv6」 |
| 3 Claude Code | `~/.claude/settings.json` 的 `env` 设 `HTTPS_PROXY` / `HTTP_PROXY` / `ALL_PROXY` 为 `http://127.0.0.1:43865`，`NO_PROXY` 为 `localhost,127.0.0.1,*.local`；只改 `env`，不动其他字段 | `docs/配置/Claude环境/说明/排障与变更.md`「三个入口的配置位置」 |
| 4 专用 Chrome | 每个账号建独立浏览器：`创建账号浏览器.ps1 -Alias 账号1`（别名由用户定） | `docs/配置/Claude环境/工具/创建账号浏览器.ps1`、`docs/配置/Claude环境/说明/排障与变更.md`「专用 Chrome」 |
| 5 Desktop 通道 | `Desktop防护/Claude自动更新管理.ps1 -Action Disable`（管理员）：在 HKLM 同一层写 `disableAutoUpdates` 和 `egressProxyUrl=http://127.0.0.1:43867`；43867 本身由第 1 步的 JS 开好 | `docs/配置/Claude环境/Desktop防护/更新维护说明.md` |
| 6 直连防护 | 按 `应用过滤目标.示例.json` 生成本机 `应用过滤目标.json`：填本机真实路径，SHA256 审核后填写，GUID 新生成；再 `应用直连防护管理.ps1 -Action Install`（管理员） | 同上 |
| 6a 网段阻断 | 以管理员运行 `pwsh -File docs/配置/Claude环境/Anthropic网段直连阻断.ps1 -Action Install`，阻断 `160.79.104.0/23`、`153.61.224.0/22` 的直接出站；再用默认只读模式核对 | `docs/配置/Claude环境/说明/排障与变更.md`「三道断网开关」 |
| 6b 全局断网开关 | 先读 `排障与变更.md`「三道断网开关」里的后果（Clash/TUN 不在时整机无外网），用户同意后以管理员运行 `pwsh -File docs/配置/Claude环境/Desktop防护/全局断网开关.ps1 -Action Install`（先临时试装对比，通过才装常驻）；再 `-Action Status` 核对 9 条；急救用 `-Action Remove` | `docs/配置/Claude环境/说明/排障与变更.md`「三道断网开关」 |
| 7 快捷方式 | 桌面建「Claude-环境一键总检」「Claude-桌面启动器」「Claude-三端更新」，目标为 PowerShell 7 加 `-File` 指向对应 docs 脚本；再建「Claude-系统架构」，目标为 `说明/架构讲解.html`；装了 6b 的再建「全局断网开关-安装」「全局断网开关-解除（断网急救）」（PowerShell 7 加 `-File` 指向 `Desktop防护/全局断网开关.ps1`，参数分别为 `-Action Install -Pause`、`-Action Remove -Pause`，不用勾管理员，脚本自己弹 UAC）和「断网急救说明」（目标 `说明/断网急救.txt`）；所有路径按本机分享包实际位置和 `pwsh` 实际路径填，不照抄别人的；各账号 Chrome 快捷方式第 4 步已建 | `docs/配置/Claude环境/说明/日常使用.md`「桌面入口与维护」 |
| 8 验收 | 按 `部署提示词.md`「怎么算做好了」逐项报结果：`工具/部署验收.ps1` 0 FAIL（第 1~9 项，只读）；用户退出 Claude 后跑 `工具/断网演练.ps1`，第 10、11 项通过；一键总检 0 FAIL；`工具/检查脚本完整性.ps1` 0 FAIL；用户肉眼核对检测站；把结果写进 `维护日志.md` | `docs/配置/Claude环境/部署提示词.md` |
| 8a 环境卫士 | 把卫士最新版的两个 exe 下到安装目录，和分享包 clone 出来的文件夹放在一起（例如 exe 在 `D:\Tools\Claude环境\`，分享包在 `D:\Tools\Claude环境\claude-env-share\`）：`curl.exe -L --fail -o <目录>\ClaudeEnvGuard.exe https://github.com/xgz123-wq/ClaudeEnvGuard/releases/latest/download/ClaudeEnvGuard.exe`，`ceg.exe` 同理；`<目录>\ceg.exe version` 能输出版本号才算下好；再在桌面建「Claude 环境卫士」快捷方式，目标为 `<目录>\ClaudeEnvGuard.exe`、起始位置为 `<目录>`。卫士不用安装、不用填任何设置，第 9 步生成部署清单后它自己找到分享包 | 卫士 [README](https://github.com/xgz123-wq/ClaudeEnvGuard) |
| 9 部署清单 | 最后再跑一次一键总检（顺带生成清单）：它从 Clash 运行配置读出三个端口、登记桌面上的专用浏览器，写进 `%LOCALAPPDATA%\ClaudeNetworkGuard\部署清单.json`；确认三个端口与 Clash 一致、每个专用浏览器都已登记。之后改端口只在 Clash 改，再跑一次总检 | `docs/配置/Claude环境/README.md`「部署清单」 |

- **分享版的已知问题**：步骤 6 之前，`工具/检查脚本完整性.ps1` 的防护状态项报 WARN；步骤 7 之前，它的桌面图标项报 WARN；步骤 6 之前，总检的直连防护项报 FAIL；步骤 6a 之前，网段阻断项报 FAIL；步骤 6b 之前，总检的全局断网开关项报 FAIL。都属预期，做完对应步骤后消失。

## 推荐安装目录

| 情况 | 位置 |
|---|---|
| 有 D 盘 | `D:\Tools\Claude环境\`：放环境卫士两个 exe 和本分享包（git clone） |
| 没有 D 盘 | `%LOCALAPPDATA%\Programs\Claude环境\` |
| 专用浏览器数据 | 不随安装目录走，固定在 `%LOCALAPPDATA%\ClaudeAccountBrowsers\` |

- **分享包放哪都行**：一键总检会把自己的位置写进部署清单，环境卫士按清单找，不用放桌面，设置页也不用填；目录层级不能变（总检按「脚本目录往上 3 层 = 项目根」定位）。

## 维护工作流程（部署后）

1. **先读现状**：`docs/配置/Claude环境/部署提示词.md`（要求、验收、已接受的风险）→ `docs/配置/Claude环境/README.md` → `维护日志.md` 末尾 → 上表对应文档。
2. **改前备份**：分享包本身是 git 仓库，改前 `git status` 确认干净，改完提交一次简短中文 commit，不再复制备份；仓库外的文件（Clash 配置、服务和注册表等）仍复制到 `%LOCALAPPDATA%\ClaudeNetworkGuard\<中文任务名>-<yyyyMMdd-HHmmss>\`。
3. **改后验证**：一键总检 0 FAIL；动了脚本或文档再跑 `docs/配置/Claude环境/工具/检查脚本完整性.ps1`。
4. **记录**：`维护日志.md` 只保留最近一轮的完整一节，上一轮压成「历史」表一行，不新建记录文件。
5. **清理**：收尾跑 `docs/配置/Claude环境/清理维护残留.ps1`（默认只列清单），列给用户确认后加 `-Yes` 删除。

## 约束

- **先查网关**：`~/.claude/settings.json` 的 `env` 若有 `ANTHROPIC_BASE_URL` 指向第三方网关，Claude 域名规则对 Claude Code 不生效，先向用户说明再继续。
- **订阅链接是高危信息**：部分订阅 URL 参数是 base64 编码的节点密钥；排查中不要打印，若已打印提醒用户不要外发终端记录。
- **不代替用户**：不选节点、不登录账号、不读或输出订阅链接、节点密钥、Cookie、token。
- **默认不启动**：Claude Desktop、Claude Code、浏览器；一键总检带 `-OpenBrowser` 会打开日常专用 Chrome（部署清单的 `日常浏览器`；只有一个专用浏览器时自动选它，多个时跑 `工具/写部署清单.ps1 -DailyBrowser <别名>` 登记），先告知。
- **Claude 规则只在一处**：加减规则只改 `Clash/Clash全局账号通道.js` 的规则清单，网段只改 `Anthropic网段直连阻断.ps1`，再跑 `工具/生成架构讲解.ps1`；用户当次确认后可复制到现场 `Script.js`，重载由用户做。
- **目录层级不能变**：总检按「脚本目录往上 3 层 = 项目根」定位。
- **docs 是唯一来源**：脚本、配置和防护状态 json 只在 `docs/配置/Claude环境/`；文档也只在这里，不建 Skill。
- **桌面只放快捷方式**：新功能要桌面入口时，真文件（脚本、说明）放进 `docs/配置/Claude环境/`，桌面只建 `.lnk` 指向它，并登记到 `说明/日常使用.md` 图标表；要管理员的脚本自己弹 UAC。
- **不导入别人的状态**：防护状态 json、指纹、GUID 必须在本机生成。
- **会话代理**：若会话环境被注入 `HTTPS_PROXY=http://127.0.0.1:43867`，访问国内站点前用 `env -u HTTPS_PROXY -u HTTP_PROXY -u ALL_PROXY` 去掉代理变量，不要为此改 Clash。

## 部署清单的三条规矩

端口和路径记在部署清单 `%LOCALAPPDATA%\ClaudeNetworkGuard\部署清单.json`，说明见 `docs/配置/Claude环境/README.md`「部署清单」。

| 规矩 | 意思 |
|---|---|
| 同一个值只存一处 | 端口、路径只在清单里有数字（源头是 Clash）；脚本用 `Get-DeployPort` 按名字取，环境卫士按名字读，不再写死 |
| 写的和查的分开 | 分享包脚本写清单（一键总检刷新、建浏览器登记）、按清单抄写配置；环境卫士只读清单和对账，不改清单 |
| 第三次出现就收进清单 | 新功能要用某个值时，如果已经有两处在用，先加进清单和 `读部署清单.ps1`，再用 |

## 文档规范

- 结论和操作先写；每行一个事实；成对信息用表格；bullet 用加粗字段名开头。
- 相同事实只在一个位置维护；区分当前状态、历史证据、未验证事项。
