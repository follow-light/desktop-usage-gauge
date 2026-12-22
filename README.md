# Reclaude Gauge

Reclaude Gauge 是一个本地用量仪表。它可以读取 Codex 的额度事件，也可以读取 Reclaude 的本地用量文件。Codex 的 `model_provider` 不设白名单，因此官方 Codex、中转服务和自定义 provider 都可以使用。

## 支持范围

| 系统 | 可读取的数据 | 入口 | 功能范围 |
| --- | --- | --- | --- |
| macOS 14+，Apple Silicon | Codex、Reclaude | `scripts/install.sh` | 完整机甲仪表、菜单栏、皮肤、贴边收球 |
| Windows 10 1809（build 17763）及以上 | Codex | `windows/CodexGauge.ps1` | 与 macOS Codex 仪表一致的机甲表盘、状态提示、皮肤、尺寸、倒计时和贴边收球 |

Windows 版本支持 Windows 10 和 Windows 11。更低版本不在支持范围内。OpenAI 的 [Windows 应用系统要求](https://help.openai.com/en/articles/9982051-using-the-chatgpt-windows-app) 也以 Windows 10 build 17763 为最低版本。Codex 的 Windows 支持见 [OpenAI Codex 文档](https://help.openai.com/en/articles/11369540-using-codex-with-your-chatgpt-plan)。

## Windows 使用方法

Windows 版本不需要 Swift、Node 或额外运行库，只需要 Windows 自带的 PowerShell 和 WinForms。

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

在仓库根目录运行：

```bash
./scripts/install.sh
```

脚本会编译应用，安装到 `/Applications`。没有写权限时会安装到 `~/Applications`，不需要 sudo。更新源码后重新运行即可升级。只安装不启动时加上 `--no-open`。

没有源码时可以先克隆仓库：

```bash
git clone https://github.com/follow-light/desktop-usage-gauge.git
cd desktop-usage-gauge
./scripts/install.sh
```

## 额度读取规则

- Codex 数据来自 `$CODEX_HOME/sessions/**/rollout-*.jsonl`，默认目录是 `~/.codex/sessions`。
- 不限制 `model_provider` 的具体值。只要会话文件包含有效的 Codex `rate_limits` 事件，就会参与读取。
- 如果目录里同时有多个 provider，应用会先按 provider 分开，再从每个 provider 取最新事件。带有效未来 `resets_at` 的 provider 优先；都没有重置时间时才使用最新事件，避免把不同服务的额度拼在一起。
- 支持 `token_count` 和 `codex.rate_limits` 事件，读取 `primary`、`secondary` 窗口、已用比例和重置时间。
- 读取过程不访问登录令牌，不发送网络请求，也不会保存或上传会话正文。
- 没有有效额度事件时显示等待状态，不用本地 token 数量推算服务端额度。
- Reclaude 数据来自 `~/.rec/claude/current` 和对应账号的 `usage.json`。

## macOS 仪表怎么读

- Codex 只有一个窗口时，主表盘直接显示该窗口。两个窗口同时存在时，主表盘显示较短窗口，下方显示较长窗口。
- Reclaude 模式显示 5 小时、周额度和可用的模型额度。
- 读数超过 30 分钟没有更新时，仪表会变灰，并在菜单中显示上次同步时间。
- 所有时间跟随系统时区显示。
- 用量颜色在 80% 进入橙色，在 95% 进入红色。默认 95% 也会显示为“告急”，可在配置文件里用 `critical` 调整告急阈值。

macOS 仪表支持三档大小、多种皮肤、拖动定位和贴边收球。点击仪表顶部的来源名称，或打开菜单栏图标里的「用量来源」，可以切换 Codex 和 Reclaude。切换不会修改客户端账号或模型。

## 开发和检查

```bash
swift test
swift run ReclaudeGauge --parse-codex
swift run ReclaudeGauge --parse-usage
swift run ReclaudeGauge --demo tight
swift run ReclaudeGauge --snapshot docs/snapshots
scripts/bundle.sh
```

Windows 数据检查：

```powershell
.\windows\CodexGauge.ps1 -Once
```

界面设计和实现细节见 [docs/DESIGN.md](docs/DESIGN.md)。

## 卸载

macOS：

```bash
rm -rf /Applications/ReclaudeGauge.app ~/Applications/ReclaudeGauge.app ~/Library/Application\ Support/ReclaudeGauge
```

Windows 版本是单文件脚本。关闭窗口并删除仓库目录即可。

## License

MIT License，见 [LICENSE](LICENSE)。
