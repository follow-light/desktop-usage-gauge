# Reclaude Gauge

Reclaude Gauge 把 Codex 和 Reclaude 的用量、剩余额度及重置时间放在桌面上。macOS 还可以查看当前中转账户的余额与花费。Codex 支持任意 `model_provider`，只要会话里存在有效额度事件。

![七款插画仪表与贴边球，使用模拟数据](docs/snapshots/themes.jpg)

## 换肤与常用操作

七款重绘皮肤有独立边框。白色机甲、EVA、漆黑武士、火麟飞使用切角装甲，樱花粉、雷电将军、薄荷青分别使用花瓣、金紫菱纹和掌机外壳。边框随皮肤切换，拖到屏幕边缘时收成圆形小球。

macOS 上右键点击仪表、贴边球或菜单栏图标，选择 **皮肤图库…**。点击卡片立即换肤，右下角可以预览贴边球。图库的双窗口、单窗口、中转余额和含模型额度都用模拟数据，预览不会查询账单。已有皮肤和尺寸选择会保留。原来的「薰衣草紫」沿用 `lavender` 标识，图库中显示为「雷电将军」。

| 皮肤 | 适合的场景 |
| --- | --- |
| 星轨夜航 | 深色桌面，左侧大数字，底部有分段进度 |
| 海风车站 | 喜欢明亮插画，海边电车和黑猫下方是车票式读数 |
| 丹鹤听松 | 浅色桌面，宣纸留白与衬线数字 |
| 静夜光环 | 专注工作，外环看短窗口，内环看长窗口 |
| 白色机甲 | 左侧机甲，右侧驾驶舱表盘，可看计划偏差、周份额和最近用量 |
| EVA 紫绿 | 橙色七段时钟显示重置时刻，紫绿斜格表示主窗口用量 |
| 漆黑武士 | 太狸武神之刃，左右对照两个窗口，刀身显示主窗口进度 |
| 火麟飞 赤金 | 幻麟武装，赤金双翼从中央向两侧填充 |
| 樱花粉 | 春日车窗边的人物，左侧大字和站点式进度线 |
| 雷电将军 | 右侧电光弧线显示用量，闪电标出当前位置 |
| 薄荷青 | 掌机屏幕显示像素数字、电量格和两个窗口的重置时间 |

![macOS 皮肤图库，使用模拟数据](docs/snapshots/gallery.jpg)

- **切换来源**　点顶部的来源名直接选择 Codex、Reclaude 或中转。只更改仪表中的选择。
- **少占桌面**　拖到屏幕左右边缘，松手后收成小球。移上去展开，拖离边缘恢复常驻。也可以选「隐藏桌面仪表」，本次运行期间只在菜单栏显示读数。
- **查看细节**　悬停查看主次窗口和同步时间。菜单里可立即刷新、复制用量摘要。摘要包含用量或金额，分享前请核对内容。
- **可读性**　仪表大小可选小、中、大三档。长时间办公可以开「减少动效」。断开外接屏后，可用「移回主屏右上角」找回仪表。
- **读数是否可靠**　看到「非实时」「已过期」或菜单栏的 `!`，请先查看菜单里的原因和上次同步时间。缺失金额显示「未提供」，真实的零会显示数值。

[30 项优化与验证方法](docs/OPTIMIZATIONS.md) · [前三款插画和静夜光环](docs/snapshots/collection.jpg) · [雷电将军三档大小](docs/snapshots/skin-lavender.jpg) · [插画和提示词](docs/ARTWORK.md)

## 支持范围

| 系统 | 可读取的数据 | 入口 | 功能范围 |
| --- | --- | --- | --- |
| macOS 14+，Apple Silicon | Codex、Reclaude、中转余额 | `scripts/install.sh` | 11 款皮肤、图库、菜单栏、贴边收球、工作时段和用量摘要 |
| Windows 10 1809（build 17763）及以上 | Codex | `windows/CodexGauge.ps1` | 11 款皮肤、尺寸、状态提示、倒计时和贴边收球 |

Windows 端使用 WinForms。便携包使用启动脚本旁的 `Artwork` 文件夹，源码版共用 `Sources/ReclaudeGauge/Artwork/`。单独复制脚本时，可继续使用静夜光环和七款旧版矢量仪表。要看到新插画，请保留 `Artwork` 文件夹。

## Windows 使用方法

使用便携包时，解压后双击 `CodexGauge.cmd`。使用源码时，只需要 Windows 自带的 PowerShell 和 WinForms。

1. 在 Codex 中完成一次请求，让 Codex 写入本地额度事件。
2. 在仓库根目录打开 PowerShell。
3. 运行下面的命令。

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\windows\CodexGauge.ps1
```

也可以双击 `windows\CodexGauge.cmd`。只检查一次数据时运行：

```powershell
.\windows\CodexGauge.ps1 -Once
```

脚本默认读取：

```text
%USERPROFILE%\.codex\sessions
```

如果 Codex 使用了其他目录，先设置 `CODEX_HOME`：

```powershell
$env:CODEX_HOME = 'D:\CodexHome'
.\windows\CodexGauge.ps1
```

如果显示 `No Codex rate-limit event yet`，请先在 Codex 中发送请求，再重新运行脚本。Windows 版本的来源是 Codex，右键仪表可以切换皮肤、尺寸、立即刷新和打开数据目录，拖到屏幕边缘可以收成小球。用量达到 80% 显示橙色，达到 95% 显示红色，读数超过 30 分钟会显示为过期状态。Reclaude 来源和 macOS 菜单栏集成仍由 macOS 版本提供。

## macOS 安装

想保留现有安装，可以先在仓库根目录执行 `./scripts/bundle.sh`。打包产物位于 `dist/ReclaudeGauge.app`，双击可运行。正常启动会请求旧实例退出，导出模拟快照不影响正在运行的仪表。

需要安装到「应用程序」时，在仓库根目录运行以下命令。

```bash
./scripts/install.sh
```

脚本会编译应用，安装到 `/Applications`。没有写权限时会安装到 `~/Applications`，不需要 sudo。更新源码后重新运行即可升级。脚本会先验证新应用，替换或启动命令失败时恢复旧版。只安装不启动时加上 `--no-open`。

没有源码时可以先克隆仓库：

```bash
git clone https://github.com/follow-light/desktop-usage-gauge.git
cd desktop-usage-gauge
./scripts/install.sh
```

## 三方 Key：余额与花费（macOS）

在仪表顶部切换到「中转」，或右键选择「中转（Cockpit）」。默认自动跟随当前 Codex 配置中的服务商地址和 API Key，中央显示余额，下方显示今日花费与昨日花费。仪表约每 5 秒检查配置变化。切换服务商或 Key 后清空旧账户读数并重新查询，请求完成时再次核对当前身份。

- 不需要手选服务商、复制 Key 或在仪表配置中再存一份 Key。自动模式读取 `$CODEX_HOME/config.toml` 和 `auth.json`，默认目录为 `~/.codex`，支持配置中指定的 profile。若使用 `env_key`，仪表进程也需要设置同名环境变量。
- 支持 Sub2API 的 `/usage`、New API 的 billing 接口、Cockpit 网关的 Key 预算及用量接口。`/usage` 同时返回 `actual_cost` 和 `cost` 时，仪表优先显示实际扣费 `actual_cost`，与 Cockpit 的主金额一致。没有实际扣费字段才回退到 `cost`。金额和币种由服务商提供，未说明单位时不添加货币符号。Key 余额、Key 预算余额与账户余额分别标注，不用本地 Token 数估算账单。
- 每 5 秒检查当前配置，余额接口默认每 300 秒查询一次，点击「立即刷新」可马上查询。常规请求失败后等待约 60 秒重试，跨日会清除旧的每日花费并重新查询。异常或过期会标注状态，并在菜单和悬停提示中显示原因。
- 右键 →「中转账户」也可以手动选择 Cockpit Tools 里的其他 Key，再选「自动跟随当前 Codex」恢复自动模式。Cockpit 数据目录读取 `COCKPIT_TOOLS_DATA_DIR`、`~/.cockpit_tools` 或旧版 `~/.antigravity_cockpit`。
- 中转模式会向当前配置的服务商发送只读余额请求，使用当前 Key 认证。不会调用模型生成接口，也不保存 Key、会话正文或账单历史。HTTPS 之外仅允许本机回环 HTTP 地址，并拒绝跟随重定向。

![中转余额与花费（模拟数据）](docs/snapshots/relay.png)

只查询当前中转、检查接口返回：

```bash
swift run ReclaudeGauge --parse-relay
```

直接启动自动跟随模式：

```bash
swift run ReclaudeGauge --relay
```

## 额度读取规则

- Codex 数据来自 `$CODEX_HOME/sessions/**/rollout-*.jsonl`，默认目录是 `~/.codex/sessions`。
- 不限制 `model_provider` 的具体值。只要会话文件包含有效的 Codex `rate_limits` 事件，就会参与读取。
- 如果目录里同时有多个 provider，应用会先按 provider 分开，再从每个 provider 取最新事件。优先选有未来重置时间的读数，其次选时间未知但仍有用量的最新读数，避免把不同服务的额度拼在一起。
- 支持 `token_count` 和 `codex.rate_limits` 事件，读取 `primary`、`secondary` 窗口、已用比例和重置时间。
- Codex 额度模式不访问登录令牌、不发送网络请求，也不会保存或上传会话正文。三方余额模式的读取范围见上节。
- 没有有效额度事件时显示等待状态，不用本地 token 数量推算服务端额度。
- Reclaude 数据来自 `~/.rec/claude/current` 和对应账号的 `usage.json`。
- macOS 优先恢复上次选择。首次启动只检查本地来源，有自定义仪表配置时保留 Reclaude，否则优先检测 Codex。选择「中转」后才会按上节规则查询余额。

## macOS 仪表怎么读

- Codex 只有一个窗口时，主表盘直接显示该窗口。两个窗口同时存在时，主表盘显示较短窗口，下方显示较长窗口。
- Reclaude 模式显示 5 小时、周额度和可用的模型额度。
- 读数超过 30 分钟没有更新时，仪表会变灰，并在菜单中显示上次同步时间。
- 默认 80% 开始用橙色提醒，95% 进入红色区。`critical` 可以调整告急阈值，连续色阶的机甲仪表会相应调整告急刻度。

macOS 使用本地时区。有效倒计时不足一分钟显示 `<1m`。窗口结束后只展示仍有效的窗口，缺少重置时间时保留已用百分比。

## 开发和检查

```bash
swift test
swift run ReclaudeGauge --parse-codex
swift run ReclaudeGauge --parse-usage
swift run ReclaudeGauge --demo tight
swift run ReclaudeGauge --snapshot .build/review
scripts/bundle.sh
bash Tests/Installation/upgrade.sh
```

在 Apple Silicon Mac 上运行 `scripts/package.sh` 可生成 `dist/ReclaudeGauge-macOS-arm64.zip` 和 `dist/CodexGauge-Windows.zip`。macOS 应用使用本地临时签名。

Windows 数据与脚本测试

```powershell
.\Tests\Windows\CodexGauge.Tests.ps1
.\windows\CodexGauge.ps1 -Once
```

界面设计和实现细节见 [docs/DESIGN.md](docs/DESIGN.md)。

## 卸载

macOS：

```bash
rm -rf /Applications/ReclaudeGauge.app ~/Applications/ReclaudeGauge.app ~/Library/Application\ Support/ReclaudeGauge
```

Windows 版从右键菜单退出后即可移除程序文件。偏好设置保存在 `%APPDATA%\CodexGauge`。

## License

MIT License，见 [LICENSE](LICENSE)。
