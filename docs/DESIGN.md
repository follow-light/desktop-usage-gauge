# Reclaude Gauge · 设计文档

> 在桌面查看 Codex、Reclaude 额度或中转账单。可用来源和数据含义独立于皮肤。

## 1. 问题

| 现状 | 焦虑来源 |
| --- | --- |
| 5 小时额度的重置时间以 UTC/相对时间给出 | 要在脑子里换算成北京时间 |
| 周额度藏在设置页 | 不点开就不知道还剩多少 |
| 只有用量，没有"节奏" | 63% 到底算多还是少？取决于还剩多久重置 |

## 2. 目标 / 非目标

**目标**

- 界面不需要图例和说明文字就能读懂（见 §3）
- 允许手动选择来源，切换后立即清空旧读数，保持皮肤、尺寸和停靠位置
- 只有一个额度窗口时用主表盘显示该窗口，同时返回两个窗口时按时长从短到长排列
- 所有时间按系统时区显示，能区分昨天、今天和明天
- 用"计划"代替"用量"表达风险：已用 % 对比计划进度，直接给出超了 / 省了多少个点，以及按最近的速度会在几点用完

**非目标（v0）**

- 不做 token 级统计、不做按项目/会话拆分
- macOS 主程序不做 Windows 原生 SwiftUI/AppKit 移植

## 3. 设计原则：布局即说明

点仪表顶部的来源按钮可直接选择目标，切换两个本地来源时无需经过中转。右键点击仪表、贴边球或菜单栏图标可打开完整菜单。

Codex 如果只返回周额度，中央显示 `7D`、已用和剩余百分比。重置时间可靠时，下面再显示重置日期和倒计时。只有实际返回两个有效窗口时才显示第二行额度。以下截图使用模拟读数。

![ReCodex 单窗口](snapshots/recodex.png)
![ReCodex 双窗口](snapshots/recodex-dual.png)

所有皮肤复用同一份读数。数字、进度、倒计时和来源按钮都由程序绘制。图中出现的时间和用量都来自模拟数据。数据过期时显示「非实时」，缺少重置时间时保留已知百分比。未开启的 Reclaude 窗口单独标记。

白色机甲在驾驶舱内提供更细的节奏信息。

| 元素 | 读法 |
| --- | --- |
| 右侧 270° 仪表 | 20 个 LED 格代表已用额度，每格约 5 个百分点。中央显示窗口名、已用比例与本地重置时刻 |
| 白色指针与三角 | 计划进度。亮格超过指针，说明当前消耗速度高于计划 |
| 青色刻线与菱形 | 配置工作时段且采样充足时，标出周额度分给当前主窗口的份额 |
| 内侧短线和暗亮区 | 短线按时间展示消耗。快于计划且预计提前耗尽时，在刻度末端标出可能没有额度的时段 |
| 下方分段条 | 双窗口下显示次窗口用量与计划位置，单窗口下显示主窗口的剩余额度 |
| 底部说明 | 第一项模型额度、今日预算、可能的用完时间、剩余比例或上次同步时间 |
| 来源左侧状态点 | 绿色表示读数新鲜。过期时关闭光迹，保留可用的重置时刻和倒计时 |

## 4. 颜色与节奏

白色机甲的用量色从绿逐渐过渡到黄，80% 进入橙色，95% 进入红色。其他皮肤保留各自主色，在 80% 和告急阈值切换提示色。节奏通过偏差小块、暗亮段和用完钟点表达，所以低用量不会因为超前计划而改变主表盘颜色。

**偏差** = 已用 − 计划。5h 的计划取"钟点进度"和"周份额"中更小的那个，所以 5h 本身不快、但这样用下去周额度撑不到重置，也会显示超了。

| 状态 | 规则 | 表现 |
| --- | --- | --- |
| 计划内 | 偏差在 −10 到 +3 个点之间（默认值） | 绿色 ✓，不出数字 |
| 有余量 | 偏差 < −10 | 青色 `−37`：额度不攒到下个窗口，可以多用 |
| 超计划 | 偏差 > +3 | 橙色 `+8`；超过 10 个点出现会被锁住的暗亮段和用完钟点 |
| 透支周额度 | 5h 亮格越过青色周份额刻度 | 同超计划，偏差按周份额算 |
| 告急 | 已用 ≥ 95% | 此时用量本身已接近红，出现暗亮段 |

**工作时段**（`plan`，见 §6）：没配时一天 24 小时都算，周二下午正常上班就会被误报超计划，夜里和周末又显得很宽裕。配了以后：

- 周额度的 ▼ 进度只在工作时段里往前走；5h 窗口很短，仍按钟点
- **周份额** = 周剩余 ÷ 剩余工作时段里的 5h 窗口数，再按这个窗口每用 1 点花掉多少周额度，换算到 5h 刻度上。没配工作时段时不显示（一周 33 个窗口会让份额小到没有意义）
- **今日额度** = 周剩余 × 今天的工作时长 ÷ 本周剩余工作时长。休息日没用时不显示这一行

用完钟点与弧线阴影优先使用近 45 分钟内相隔至少 10 分钟的读数。记录不足时，窗口开启超过一分钟才使用平均速度。过期时隐藏预测。今日额度和周份额需要更早的样本，缺数据时留空。

## 5. 皮肤与交互

### 图库与十一款布局

![图库与贴边预览](snapshots/gallery.jpg)

图库用四份模拟数据渲染所有卡片和贴边球。它与桌面共用 `GaugeView`，预览中的按钮不接收点击，整张卡片用于选中皮肤。点击只更新外观偏好，不启动计时器、读取凭据或查询账单。

| 皮肤 | 画面与关键读数 |
| --- | --- |
| 星轨夜航 | 右侧人物配左侧大字，底部为分段用量与辅助信息 |
| 海风车站 | 上半部海边站台，下半部车票，百分比与重置时间分列两侧 |
| 丹鹤听松 | 宣纸、飞鹤和朱日，衬线百分比配细进度线 |
| 静夜光环 | 外圈主窗口，内圈次窗口，数字居中。余额模式隐藏进度环 |
| 白色机甲 | 左侧机甲，右侧驾驶舱表盘，可看计划偏差、周份额和最近用量 |
| EVA 紫绿 | 橙色七段时钟显示重置时刻，紫绿斜格表示主窗口用量 |
| 漆黑武士 | 太狸武神之刃，左右对照两个窗口，刀身显示主窗口进度 |
| 火麟飞 赤金 | 幻麟武装，赤金双翼从中央向两侧填充 |
| 樱花粉 | 春日车窗边的人物，左侧大字和站点式进度线 |
| 雷电将军 | 右侧电光弧线显示用量，闪电标出当前位置 |
| 薄荷青 | 掌机屏幕显示像素数字、电量格和两个窗口的重置时间 |

[插画说明](ARTWORK.md)记录了取景、生成提示词和资源路径。使用原皮肤标识恢复选择，包括将原来的 `lavender` 映射到雷电将军。用户的尺寸和停靠位置独立保存。图库切换只更新外观，不会改变数据来源。

四款装甲皮肤裁去 11 pt 的角，三款圆角皮肤的半径为 22 pt。七张透明边框由 `scripts/render-frames.swift` 统一生成，两端只在全尺寸表面叠加边框，读数和按钮始终保持实时可用。贴边球使用单独的圆环。

![七种独立读数布局与贴边球](snapshots/themes.jpg)

### 查看不同尺寸与状态

[漆黑武士](snapshots/skin-bujin.png) · [雷电将军](snapshots/skin-lavender.jpg) · [EVA 紫绿](snapshots/skin-eva.png) · [火麟飞 赤金](snapshots/skin-huolin.png)

![白色机甲的三档尺寸与贴边球](snapshots/tight.png)

- 悬停可查读数摘要，右键可复制。复制内容包含数值和时间，省略账号、密钥和服务地址
- 浮在其他应用的窗口之上，所有桌面空间和全屏应用里都在，可拖到任意位置
- 三档大小（小 108 / 中 140 / 大 176 pt，默认小）。显示模型额度推荐中号或大号
- **贴边收球**：拖到屏幕左或右边缘松手，收成 60pt 的小球，显示来源、主要窗口的已用百分比和可用的时间信息，外圈刻度是已用比例；指针移上去展开，移开收回，拖离边缘恢复常驻。停靠位置会记住

<details><summary>计划内 / 有余量 / 透支周额度 / 告急</summary>

![机甲仪表 · 计划内](snapshots/easy.png)
![机甲仪表 · 有余量](snapshots/roomy.png)
![机甲仪表 · 透支周额度](snapshots/overdraw.png)
![机甲仪表 · 告急](snapshots/critical.png)

</details>

## 6. 配置：显示什么、数字从哪来

配置文件位于 `~/Library/Application Support/ReclaudeGauge/config.json`，保存后几秒内自动生效。三个来源共用过期时间。两个额度来源共用告急阈值和工作时段。以下指标、模型及外部命令配置只在 Reclaude 模式下生效。Codex 根据额度事件决定窗口，中转读账单。二者均不运行这些命令。无效设置会提示原因并保留上一份有效配置，改变指标顺序后重新读取。

```json
{
  "metrics": [
    { "name": "5 小时", "window": "5h", "source": "reclaude:five_hour" },
    { "name": "7 天",   "window": "7d", "source": "reclaude:seven_day" }
  ],
  "models": true,
  "refresh": 300,
  "staleAfter": 1800,
  "tight": 10,
  "critical": 95
}
```

**指标的配置顺序决定主次。**

| 位置 | 仪表上的位置 | 徽章 |
| --- | --- | --- |
| 第 1 个 | 主读数、进度与重置时刻 | 窗口长度，如 `5H` |
| 第 2 个 | 次窗口已用比例与重置时间 | 窗口长度，如 `7D` |
| 第 3 个 | 底部模型读数 | 指标名，如 `FABLE` |
| 第 4 个起 | 悬停提示和复制摘要 | 使用完整名称 |

| 字段 | 含义 |
| --- | --- |
| `window` | 时长例如 `30m`、`5h`、`7d`、`2w`，范围为 1 分钟至 365 天。长窗口最多分 14 格 |
| `source` | `reclaude:five_hour`、`reclaude:seven_day`、`reclaude:seven_day_<模型>`，或 `command`、`file` |
| `command` | `source` 为 `command` 时：一条 shell 命令，每次刷新执行一次，10 秒超时，标准输出上限 1 MiB，切换来源时取消 |
| `path` / `key` | `source` 为 `file` 时：JSON 文件路径；`key` 可选，是点分路径，数字表示数组下标（`usage.limits.2`）。读数时间取文件的修改时间 |
| `models` | 自动追加 reclaude 报告的按模型周额度（如 Fable） |
| `refresh` | 多少秒取一次数，默认 300，最小 30 |
| `staleAfter` | 达到该秒数后标为过期，默认 1800，最小 60 |
| `tight` / `critical` | 超前多少个百分点算吃紧（也是"有余量"的落后阈值）、用到百分之多少算告急，默认 10 / 95 |
| `plan` | 工作时段，可选。`days` 是星期几（1 = 周一，`1-5`、`1,3,5`），`hours` 是几点到几点（`10-19`；`22-2` 表示跨午夜）。缺的字段按 `1-5` / `10-19`；不写 `plan` 就一天 24 小时都算 |

**命令和文件要给出的东西**只有两样，其余都由应用算：

```json
{ "used_percentage": 25, "resets_at": 1795072045 }
```

`used_percentage` 也可以写成 `utilization`、`percent`，或 `used` + `limit`；`resets_at` 是 Unix 秒或 ISO 8601 字符串，缺省时保留比例，隐藏未确认的倒计时。接别的服务的例子：

```json
{ "name": "某 API", "window": "30d", "source": "command", "command": "~/bin/quota.sh" }
```

改完可以先干跑一遍，看每个指标读出来是什么：

```bash
swift run ReclaudeGauge --check-config ~/Library/Application\ Support/ReclaudeGauge/config.json
```

## 7. 用量数据源

启动时先恢复 `UserDefaults` 的 `usageProvider`。首次启动已有自定义仪表配置时保留 Reclaude。否则检测会话目录、`/Applications/ReCodex.app` 和 `~/.recodex` 选择 Codex，均不存在时使用 Reclaude。只有在用户选择中转、恢复上次的中转选择或显式使用中转参数时才会查询余额。切换来源取消待处理的刷新并清空旧读数和错误信息。

### Codex（兼容旧版 ReCodex）

- 约每 5 秒检查一次是否有目录变化。FSEvents 递归监听 `$CODEX_HOME/sessions`，目录无变化时复用索引，60 秒兜底扫描。唤醒和手动刷新立即重扫。监听不可用时回退到轮询。只处理 `rollout-*.jsonl`，默认目录为 `~/.codex/sessions`。不限制首行 `session_meta` 的 `model_provider` 值，只要文件包含有效的 Codex `rate_limits` 额度事件就参与统计。仪表不保存对话内容。
- 从每个文件末尾最多回读 4 MiB，按块查找 `event_msg` 中的 `token_count` 或 `codex.rate_limits`。文件大小和修改时间用于复用缓存。每个 provider 保留最近事件，优先显示有未来重置时间的有效读数，其次为缺重置时间的用量，已过期窗口排在最后。
- 分别校验 `primary` 和 `secondary` 的 `window_minutes` 与 `used_percent`。过期窗口自动移除，全部过期则等待新读数。单周模式不会补上 5 小时额度或本地推算的今日预算。
- `resets_at` 为 Unix 秒。如果最新事件缺少它，只在同一会话内向前查找 30 分钟以内、套餐与窗口组合及各窗口百分比均相同的记录。没有可复用的有效时间就隐藏倒计时和进度游标。

### Reclaude

本应用服务于 reclaude（命令 `rec`）：它管理多个 Claude 账号，每个账号的 Claude Code 配置在 `~/.rec/claude/accounts/<账号>/config`，并且会自己拉取用量、写到本地。仪表直接读这份文件，不碰令牌、不发网络请求、没有限流。

| 文件 | 作用 |
| --- | --- |
| `~/.rec/claude/current` | 当前选中的账号 id |
| `~/.rec/claude/accounts/<id>/usage.json` | reclaude 拉到的用量：`usage.five_hour` / `usage.seven_day`（`utilization` + `resets_at`），按模型的周额度在 `usage.limits` 里（`kind: weekly_scoped`，带 `display_name`），读数时间是 `fetched_at_ms` |

（`ReclaudeSource.swift`）

- 后台约每 5 秒核对账号和文件状态。账号、修改时间、大小和文件编号都相同时，复用上次解析的结果
- 跟随 `current`：在 reclaude 里切换账号后，旧账号的读数立即丢弃，菜单顶部显示当前账号
- `available: false`、文件缺失、还没选账号时，菜单顶部写明原因
- 数据目录可以用环境变量 `RECLAUDE_HOME` 改到别处（默认 `~/.rec/claude`）
- 菜单里"打开 reclaude 数据目录"可直接定位到这些文件

本地历史保存在 `history.json`，记录每个窗口的有效采样。用量短时间内没有变化时跳过重复写入。Reclaude 账号或 Codex 服务商变化时重建对应窗口的样本，避免切换造成虚假峰值。账号和服务商信息只保留摘要标识，未观察到的时间段不估算为零。

默认采样满 30 分钟后，界面显示非实时提示，指示灯熄灭，动态光迹停止。有效窗口继续按原始时间倒计时，到达重置时刻才结束。菜单和悬停提示包含原因及上次同步时间。Reclaude 用量为零且没有重置时刻时显示“未开窗”，有读数但没有重置时刻时标明时间未知。

### 三方 Key 的余额视图（macOS）

「中转」是独立用量来源。默认自动跟随 `$CODEX_HOME/config.toml` 中的 `model_provider`（或配置中指定 profile 的 provider），从当前服务商地址和 `auth.json` 的 `OPENAI_API_KEY` 解析请求目标；配置了 `env_key` 时仅取该环境变量，不回退到其他 Key。手动模式可选择 Cockpit 的 `codex_model_providers.json` 中某个服务商及 Key，不解析加密账号存储。

配置每 5 秒检查，余额默认每 300 秒查询，手动刷新跳过间隔。地址和 Key 的摘要只保存在内存中。切换后先清空读数，请求成功或失败后都再次核对身份。跨日后隐藏旧花费和今日用量，保留余额并标为非实时，重新获取新一天的账单。API Key 不写入配置、历史、日志或菜单。失败不会更新成功采样时间，失败重试间隔为 60 秒。

使用 Cockpit Key 协议、Sub2API `/usage` 或 New API billing 查询。`/usage` 同时返回 `actual_cost` 和 `cost` 时，优先使用实际扣费 `actual_cost`，与 Cockpit 的主金额一致；没有实际扣费字段才回退到 `cost`。金额单位仅按响应声明展示，保留「账户余额 / Key 余额 / Key 预算余额」的区别。New API 的 display 字段视为一组，不与原始 quota 或其他币种混算；缺少今日或昨日花费时不通过余额差值补算。Cockpit 按系统本地日边界查询今日和昨日用量，网关返回 estimatedCostUsd 时明确标注「今日估算 / 昨日估算」。Sub2API 的「今日」和「昨日」跟随服务商返回的口径。

每种构图为余额、账户和两日花费单独排版，隐藏百分比和重置时间。贴边球保留余额。过期、错误或未配置时保持明确状态；菜单提供采样时间、错误原因和响应中可用的今日请求 / Token 数。

已知 Sub2API 或 New API 时直接查询对应接口。主接口和可选统计接口遇到重定向、HTTP 401、403 或 429 时都停止查询。网络使用无持久缓存的 URLSession、有限超时及 1 MiB 响应上限。仅允许 HTTPS 和回环 HTTP，禁止 URL 内凭据、query、fragment，不跟随重定向。HTTP 错误只展示本地说明或状态码，省略可能含敏感信息的响应正文。Windows 此版本保持 Codex 额度功能。

![只提供余额时的显示效果（模拟数据）](snapshots/relay-balance-only.png)

## 8. 技术方案

- Swift + SwiftUI + AppKit，SwiftPM 构建（无需 Xcode 工程），arm64
- `NSStatusItem` 默认显示图标，可选常显主读数。隐藏悬浮窗时自动显示读数，并移除桌面的动画视图
- 无边框 `NSPanel`，`.statusBar` 层级 + `fullScreenAuxiliary`，可拖动、贴边收球
- 用单次计时器安排配置检查、刷新、倒计时和过期边界。白色机甲的光迹由独立 `TimelineView` 驱动，系统或菜单启用减少动效时关闭
- LED 分格逐点计算成独立色块：把多段 `addArc` 拼进同一个 Path 时，SwiftUI 会把各段连成一整条
- 时区：一律跟随系统设置。启动时丢弃继承来的 `TZ` 环境变量，否则从终端或别的工具里启动时，所有钟点会跟着那个环境的时区走

```
Sources/ReclaudeGauge/
├── App.swift            入口、菜单栏图标与菜单
├── Config.swift         配置文件、命令 / 文件来源、应用数据目录
├── UsageStore.swift     来源切换、刷新调度、演示场景
├── UsageWindow.swift    窗口、节奏和预计耗尽时间
├── History.swift        采样与本地持久化
├── SessionChanges.swift 会话目录变化监听
├── GaugeView.swift      仪表入口、资源读取、用量摘要与来源菜单
├── SkinGallery.swift    外观偏好、模拟读数与图库
├── ArtFace.swift        图库首排四款仪表和贴边小球
├── Artwork/             十幅本地插画
├── ThemeFace.swift      七款主题的主次读数、空状态与来源按钮
├── ThemeBall.swift      各主题贴边取景与读数
├── CommandFace.swift    EVA 七段数字与斜格刻度
├── ArmorFaces.swift     漆黑武士的武刃和火麟飞的能量翼
├── SoftFaces.swift      樱花粉、雷电将军与薄荷掌机
├── Plan.swift           工作时段、周份额、今日额度
├── RecodexSource.swift  来源选择、会话识别和额度窗口解析
├── ReclaudeSource.swift reclaude 来源：当前账号、读取并解析 usage.json
├── Components.swift     格式化、窗口徽章、刻度零件、悬停检测（贴边收球用）
├── TechGauge.swift      白色机甲、刻度、计划与活动记录
├── RelaySource.swift    当前 Key 识别、Cockpit 账户列表、只读余额查询和金额解析
├── RelayFace.swift      余额、今日花费、昨日花费面板
├── Look.swift           稳定皮肤标识、标题与图库说明
├── WidgetWindow.swift   桌面窗口：大小档位、拖动、贴边收球
└── Snapshot.swift       --snapshot 输出 PNG，用于设计评审
```

### 8.1 Windows Codex 版本

官方 Codex 在 Windows 上运行时仍把会话记录放在 `%USERPROFILE%\.codex\sessions`（也可以用 `CODEX_HOME` 改目录）。Windows 版本最低支持 Windows 10 1809（build 17763），包括 Windows 11。SwiftUI 和 AppKit 没有 Windows 实现，因此 macOS 主程序不在 Windows 上编译。仓库额外提供 `windows/CodexGauge.ps1`，使用 Windows 自带的 WinForms 绘制桌面仪表，读取逻辑与 `RecodexSource` 保持一致：

- 不限制 `model_provider` 的值，兼容官方 Codex、第三方中转和自定义 provider
- 从 `event_msg` 的 `token_count` 或 `codex.rate_limits` 事件取 `primary` / `secondary`
- 忽略 `rate_limits: null`、损坏的尾行和不完整写入
- 通过文件大小和修改时间复用读数，尾部最多读取 4 MiB。无变化的展示内容跳过重绘
- 两端共用十幅插画与七张透明边框，Windows 端按需解码。单独复制脚本时保留静夜光环和七款旧版矢量皮肤
- 不保存会话正文，不读取令牌，不发网络请求
- Windows 版本提供 Codex 额度窗口、状态灯、过期提示、80% 橙色 / 95% 红色阈值、预计用完时间、皮肤、三档尺寸、倒计时、右键菜单、拖动和贴边收球；Reclaude 来源与 macOS 菜单栏功能仍由 macOS 版本提供

PowerShell 脚本和 Swift 解析器都按事件时间选择最近读数，不按文件修改时间猜测额度。没有有效事件时明确显示等待状态，不用本地 token 统计推算服务端额度。

## 9. 运行

在仓库根目录内执行：

```bash
swift test                            # 读取、窗口及切换回归测试
swift run ReclaudeGauge --parse-codex     # 检查本机 Codex 数据
scripts/install.sh                    # 一键编译、安装到"应用程序"并启动
scripts/bundle.sh                     # 只生成 dist/ReclaudeGauge.app
swift run ReclaudeGauge               # 直接跑，实时数据
swift run ReclaudeGauge --demo tight  # 演示数据：easy | roomy | tight | overdraw | critical
swift run ReclaudeGauge --snapshot .build/review    # 导出模拟数据预览
```

菜单栏图标：左右键都出菜单。菜单里可以调仪表大小、切换用量来源、立即刷新、打开当前来源的数据目录、打开配置文件、开机启动（仅 .app）。

## 10. 里程碑

1. **v0 Demo**：多方案 + 模拟数据 + 三种场景切换 ✓
2. **v1**：接入数据源，打包 `.app`，开机自启 ✓；选定仪表形态，加入模型额度（Fable）✓
3. **v1.1**：改为读取 reclaude 当前账号的用量 ✓；只保留机甲外观 ✓；一键安装脚本 ✓
4. **v1.2**：按计划看用量：偏差小块、工作时段、周份额、今日额度、用完钟点 ✓
5. **v1.3** 支持 Codex 与 Reclaude 切换，按实际返回的额度窗口布局。
6. **v1.4** 支持任意 Codex `model_provider`，并提供 Windows PowerShell 额度仪表。
7. **v1.5** 增加中转账单与皮肤图库，提供十一款布局、七套边框和升级回滚。具体改动见 [30 项优化](OPTIMIZATIONS.md)。
