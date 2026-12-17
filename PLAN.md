# TokenSpeed：方案与可行性

实时显示 TokenScope 所支持的 Agent 工具的输出速率（token/秒），桌面版和 CLI 都要能看到。
检查日期：2026-12-15（第二轮，已逐个实测）。

**进度：1.2.0 已完成（2026-12-17）**，支持 Claude、CodeX、OpenCode、Kimi、DeepSeek Harness，除 Kimi 外两端都能实时，都在应用里点击开启；Antigravity 按要求先不做，在面板里显示"暂不支持"。使用方法见 [README.md](README.md)。下面第 1、3、4、8 节是动工前的调研，其余已按实际做法更新。

## 1. 结论

除 Qoder 只能粗估外，**凡是同时有桌面版和 CLI 的工具，两端都能看到速率**。区别在刷新时机：

- **实时**：生成过程中数字持续变化。
- **每次请求后**：一次模型请求结束就刷新，生成中显示"生成中 + 已用时"。一条消息通常触发多次请求，所以任务进行中会刷新多次。间隔就是一次请求的时长，中位数：Codex 桌面版 6 秒、`codex exec` 9 秒、Kimi CLI 12 秒、**Kimi 桌面版 34 秒**（54% 超过 30 秒）。

| 工具 | CLI | 桌面版 | 实时靠什么 |
|---|---|---|---|
| Claude Code | 实时 | 实时 | 插件 |
| OpenCode | 实时 | 实时 | 插件 |
| Antigravity | 实时 | 实时 | 读数据库，不用插件 |
| DeepSeek Harness | 实时 | 实时 | 插件 |
| Codex | 实时 | 实时 | 它自带的计数功能（1.2.0）；没开启时旁听后台守护进程，只有终端界面实时 |
| Kimi Code | 每次请求后 | 每次请求后 | — |
| MiniMax Code | 每次请求后（未登录，未实测） | 每次请求后 | — |
| ZCode | 本机没有单独的 CLI | 每次请求后 | — |
| Qoder | 没有 CLI | 每次回复后，粗估 | — |
| Hermes、OpenClaw | 本机未安装 | 本机未安装 | — |

**需要插件的只有三个**，不装时退回"每次请求后"：

- Claude Code、OpenCode：装一次，CLI 和桌面版都生效（两端读同一份用户配置）。
- DeepSeek Harness：写进公共配置 `~/.dsh/cordis.patch.yml`，也只装一次（隔离环境实测，CLI 和桌面版自带引擎都生效）。

其余工具都不用插件。Codex、Kimi、MiniMax、ZCode 开放给插件的事件在生成过程中都不触发，装插件也做不到实时。

近 30 天本机请求：Claude Code 63,614，OpenCode 5,179，Codex 2,000，Kimi 945，Antigravity 329，MiniMax 1，其余 0。能实时的前三个工具（Claude Code、OpenCode、Antigravity）合计占 96%。

## 2. 指标定义

- **实时速率**：最近 2 秒输出的 token 数 ÷ 时间。Claude 和 OpenCode 的插件给的是文本块，token 数由字符数估算；Codex 的一个片段约等于一个 token，直接计数，再按模型修正。
- **本次平均**（面板上标"平均"）：准确的输出 token ÷ 用时，请求结束后替换估算值。插件能看到第一个字的时间，从那里算起；只有日志的（Codex、Kimi、没装插件的 Claude 和 OpenCode）从请求发出算起，包含等待。
- **总速率**：所有模型正在工作的任务相加，正在跑工具的不算。子代理并入所属任务，显示"×N"。
- **状态**：生成中 / 思考中 / 输出中（只显示数字）/ 运行工具 / 等你确认 / 完成。
- **颜色**：<20 红，20–50 黄，50–100 绿，≥100 紫，按显示的整数判断。

两个限制：

- **Claude 的思考阶段没有进度。** 真实请求里，思考开始和结束都有事件，但字符数是 0。近 14 天 Claude 的输出 token 有 41% 是思考。这段时间显示"思考中 mm:ss"，结束后计入平均值。
- **字符估算必须校准。** 用近 14 天记录前一半拟合、后一半检验，按整次回复算，误差中位数 6–9%，P90 17–24%；不校准（4 字符 = 1 token）误差中位数在 60% 以上。
  Opus 5.5 初值：`0.476×拉丁字符 + 1.33×中日韩字符 + 65×工具调用数`，之后按模型用每次的准确值修正。

## 3. 实测结果

### 实时通道（模拟服务按约 50 token/秒吐流，隔离配置）

| 通道 | 真实值 | 测得 |
|---|---:|---:|
| Claude Code CLI，非交互 / 终端界面 | 49.96 / 49.92 | 49.97 / 50.04 |
| Claude Code 桌面版内置引擎 2.1.345，按用户插件安装 | 49.99 | 50.07 |
| OpenCode CLI 1.19.6，`run` / 终端界面 | 49.96 / 49.99 | 49.98 / 49.99 |
| OpenCode 桌面版内置引擎 1.19.5 | 49.90 | 49.99 |
| DeepSeek Harness CLI / 桌面版内置引擎 | 49.98 / 49.88 | 49.94 / 49.94 |
| Codex 终端界面，经守护进程旁听 | 49.94 | 49.95 |

桌面版一栏测的是各 App 自带的引擎，没有在它们的窗口里操作。

### 真实请求

| 工具 | 结果 |
|---|---|
| Antigravity CLI | 生成中数据库更新 22 次（约每 0.16 秒一次）；轮询约 150 t/s，工具自己记录的正文速率 146 t/s |
| Antigravity 桌面版 | 生成中数据库更新 17 次；结束后记录 1,192 token，119.8 t/s |
| MiniMax 桌面版 | 数据库只在结束时更新；401 token / 3.8 秒 ≈ 106 t/s |
| Codex 真实守护进程 | 旁听 0.03 秒接上；299 个 delta 对应 303 个 token，52 对 53 t/s |
| Claude Code + 插件 | 思考 128 token 期间字符为 0；正文 74 块、1,014 字符、419 token |
| Qoder | 免费额度已用尽，没有回复 |

### 现有记录里已经能算出的"本次平均"（中位数，t/s）

| 工具 | CLI | 桌面版 |
|---|---:|---:|
| Claude Code（近 7 天） | 102（1,808 次） | 94（7,249 次） |
| Codex（近 30 天） | 终端界面 29（744 次），exec 31（435 次） | 35（373 次） |
| OpenCode（近 30 天，按客户端版本区分） | 39（4,744 次，1.19.6） | 23（323 次，1.19.5） |
| Kimi Code | 21（65 步） | 11（943 步；首字中位 34.5 秒） |
| Antigravity | 48（Gemini 4 Neon，250 次） | 样本只有 2 次 |

### 排除的方案

- **只盯 Claude Code 日志**：整次回复结束才落盘，首个内容块写完后还要等 6.5 秒（中位数），最长 26.8 秒。
- **Codex OTel 的日志**：内置 provider 走 WebSocket，这时日志里没有 delta 事件。它的**计数**有，第二次排查才发现，1.2.0 用的就是它。
- **Codex 桌面版连守护进程**：默认和设置 `CODEX_APP_SERVER_USE_LOCAL_DAEMON=1` 两种情况下，它都启动自己的服务。
- **按进程看网络流量**：每 token 字节数波动 3 倍以上，只能判断有没有在传输。
- **Kimi 桌面版内部控制通道**：有流式事件，但令牌只交给它自己的界面，不绕过。
- **本地代理转发**：需要让登录凭据经过代理，默认不做。

### 第二次排查：不能实时的还有没有别的办法（2026-12-16 至 17，隔离数据 + 模拟模型）

| 办法 | 结果 |
|---|---|
| Codex 自带的 OpenTelemetry **计数**（`codex.websocket.event`、`codex.sse_event`，按类型数每个片段） | **采用（1.2.0）**：`exec`、终端界面、桌面版都有，包括命令和代码参数；只有数字，没有内容。思路来自 [AVGVSTVS96/speed](https://github.com/AVGVSTVS96/speed)（MIT） |
| `codex exec --remote unix://`（官方参数，接到后台服务上跑） | **可行，TokenSpeed 不用改**：实时 50.0，真实 49.97。代价：后台服务必须开着；不能再带 `--yolo`、沙盒等参数，权限按后台服务的设置；本机 zsh 里的 `codex` 函数会自动加 `--yolo`，直接用会报错 |
| 用 macOS 辅助功能读窗口文字 | CodeX 桌面版真实窗口里可行：量出约 47，真实 50，读一次 10–50 毫秒。代价：要给"辅助功能"权限；窗口最小化或切到别的对话就停（实测）；只能数看得见的文字。Kimi 桌面版没试 |
| 在 CodeX 桌面版和它的引擎之间放一个转发程序（`CODEX_CLI_PATH`），并打开引擎的 TRACE 日志 | **引擎层面可行，能看到命令和代码参数**（2026-12-17）：引擎 0.177.4 和桌面版自带的 0.178.0-alpha.5 都测过，参数逐段约 50.2/秒，真实 49.97。桌面版代码里会读这个变量，整个桌面版窗口没测。代价：桌面版和引擎的全部通信都经过它，它出错 CodeX 桌面版就可能打不开；能看到内容；要设登录会话的环境变量并重启 CodeX；TRACE 不是公开接口。做法来自 [codex-activity-monitor](https://github.com/LiuHanzhang/codex-activity-monitor)（MIT）。有了上一行的计数，**不再需要，没有做** |
| 让请求经过本机转发 | 没试。理论上最全，但登录凭据和全部对话都要经过 TokenSpeed，它一关，工具就断网，违反第 8 节的规则 |
| CodeX 日志库 `logs_2.sqlite` | 不行：当前版本的桌面版和普通 `exec` 不再写逐段记录。本机这个库还有一个拦截写入的触发器（防止大量写盘），不要动它 |
| `CODEX_APP_SERVER_USE_LOCAL_DAEMON=1` | 不行：桌面版只在没有附加配置时才接后台服务，而它自己总会附加 |

看得见的文字占比（近 30 天，按字符估算，不含隐藏的推理）：CodeX 桌面版 14%、`exec` 12%、终端界面 3%，其余是命令和代码参数。所以只旁听守护进程时，大部分时间没有实时数字；计数覆盖全部。

**Kimi 为什么不行**

- 桌面版：只看网络字节数，记录了 36 分钟真实使用中的 17 次请求。10 次在最后一次性到达，7 次约每 15 秒到一块（例如 2,719 token 的回复在第 27、42、57、74 秒到达）。日志里 1,549 次请求有 34% 是一次性到达。内容在生成时不在这台 Mac 上，任何方法都做不到真正实时，读窗口文字也一样。
- CLI：本机 65 步都是逐字收到的，但没有对外的通道：钩子和状态栏不含流式数据；调试日志在正式版里没有接上（实测 0 行）；没有 OpenTelemetry；`kimi web` 只管它自己开的会话。用 `nettop` 按字节数估算也许可行，没有测过。

## 4. 各工具的数据来源

**Claude Code**
- 实时：插件挂 `turn.step`（异步生成器，逐块 `yield` 原样放行），统计 `text`、`input` 块的字符数，每 250 ms 上报；`thinking` 块只用来判断状态；`agentId` 区分子代理；结束时 `usage.output_tokens` 为准确值。上报不 `await`，失败忽略。
- 兜底：`~/.claude/projects/**/*.jsonl` 的 `api-request` 行是请求开始（近 14 天 93% 的请求有，落盘延迟中位 0.1 秒、P90 2.3 秒），没有时用前一条 user 行。同一 `message.id` 写多行且 `usage` 相同，要去重。
- 已经打开的会话要重开才加载插件。
- 官方说明日志格式是内部格式、每个版本都可能变，所以准确的 token 数和起止时间都从插件取，日志只在没装插件时兜底。

**OpenCode**
- 实时：全局插件目录 `~/.config/opencode/plugins/`，两端共用。`event` 钩子里的 `message.part.delta`；`message.updated` 带 `time.completed` 时取 `tokens.output`。官网现在介绍的是新版（V2）写法，本机 1.19 用的是旧版（V1）；同一个插件可以同时提供两种，要都写。
- 兜底：`opencode.db`，生成中不更新。`message` 的起止可能包含工具运行，用 `part` 的时间更准。

**Antigravity**（CLI `~/.gemini/antigravity-cli/`，桌面版 `~/.gemini/antigravity/`，格式相同）
- 实时：轮询 `conversations/*.db` 的 `steps`，`status = 8` 表示生成中；`step_payload` 字段 `20.1` 是正文，`20.3` 是思考。`20.8` 是正文副本，不能直接数字节。
- 结束后：`gen_metadata` 的 `chat_model(1)`：`time_to_first_token(11)`、`streaming_duration(12)`、`usage(4).output_tokens(3)`。

**Codex**
- 实时（1.2.0）：`config.toml` 的 `[otel] metrics_exporter` 指到本机 `/v1/metrics`，`.env` 里设上报间隔 500 毫秒、超时 300 毫秒（不设超时，TokenSpeed 卡住时 `codex exec` 退出会多等 18 秒；设了最多约 0.8 秒）。计数带软件名和模型名，不带会话号：按"软件名 + 模型名 + 日志里正在生成"对应到任务，几个同时生成就平均分；同一软件里请求重叠的时间只占 4–10%。新对话会另发一个起标题的请求，模型不同，要排除。
- 旁听（没开启时）：`~/.codex/app-server-control/app-server-control.sock`（WebSocket + JSON-RPC）：`initialize` → `thread/loaded/list` → `thread/resume` → `item/agentMessage/delta`、`thread/tokenUsage/updated`、`turn/completed`。会话文件建好之前 `thread/resume` 会报错，要重试。
- 某个软件 15 分钟内来过计数，就不再旁听它的会话：旁听会收到回复正文，计数不会。
- **旁听端绝不能回复服务端发来的请求**（例如命令审批），否则等于替用户批准。
- 结束后：`rollout-*.jsonl` 的 `token_usage_record`，起点取前一条 `task_started` 或工具输出；`item_completed` 带毫秒级起止时间和 `content_token_count`，可以给出分段进度。

**Kimi Code**（CLI `~/.kimi-code/sessions/`，桌面版 `~/Library/Application Support/kimi-desktop/daimon-share/daimon/runtime/kimi-code/home/sessions/`）
- `wire.jsonl`：`step.begin`（落盘延迟约 0.04 秒）→ `usage.record` 的 `usage.output`，模型一停就写入。`step.end` 要等这一步的工具跑完，最多晚 5 分钟；1,369 步里两种算法的速率一致（中位比值 0.999），所以用前者。
- 桌面版有 269/950 步是服务端攒完一次性返回（解码不足 0.5 秒），所以平均值用"首字延迟 + 解码"，解码不足 1 秒时不显示纯生成速率。
- 现有的 `hud.py` 靠 `llm.request` 配对，而 Kimi 2.10 已不写这一行，所以它现在显示的是整场会话平均值。改用 `step.begin` 可以恢复。

**DeepSeek Harness**：插件监听 `agent/assistant-stream`（速率）、`agent/status`（开始和结束）和 `session/event`（只看确认和提问的记录，不参与回答），写进公共配置 `~/.dsh/cordis.patch.yml`，对所有 profile 生效。标题取自 `storages/session_projcache/sessions/<会话>.json`。进程退出就算任务结束。没装插件时没有兜底：日志是 zstd 压缩的，系统没有解码器。日志里 `assistant/message.data.stream[].time` 有逐块时间戳。

**MiniMax Code**（两端共用 `~/.minimax`）：`local_runtime_token_usage.ts` 是**开始**时间，结束取 `local_runtime_message_rows` 里对应回复的 `created_at_ms`。多步任务的配对还没测。

**ZCode**：`~/.zcode/cli/db/db.sqlite` 的 `model_usage` 有 `started_at`、`first_token_at`、`completed_at`、`output_tokens`（模拟测试 50.1 t/s，真实 50）。

**Qoder**：`chat_message` 只有写入时间，用相邻消息的时间差粗估（181 条，中位 31.5 t/s）。

## 5. 架构

独立的菜单栏应用（Swift 6、SwiftUI、macOS 14+、不开沙盒）。没有依赖 `TokenScopeCore`：第一版只用得到其中很小一部分，自己写了对应的几个文件，TokenScope 不需要改动。

不并进 TokenScope 的原因：它在 README 里承诺只读取本地文件，而 Claude Code、OpenCode 和 DeepSeek Harness 的实时速率需要安装插件。

```text
插件（Claude Code / OpenCode / DeepSeek Harness）──HTTP──▶ 本机接收端 ─┐
Codex 计数（OTLP/JSON）──HTTP──▶ 本机接收端 ─────────┤
Codex 守护进程 ──WebSocket 旁听──▶ 观察者 ──────────┼─▶ Hub ─▶ SessionMonitor ─▶ 菜单栏数字 / 下拉面板
日志与 SQLite ──FSEvents + 轮询──▶ 各工具读取器 ────┘  （排队）  （状态、滑动窗口、按模型校准）
```

- 所有输入进同一个队列，按顺序处理，各读取器互不知道对方。
- 接收端只监听 127.0.0.1 并校验令牌；插件只上报字符数、token 数、模型、会话 ID 和工作文件夹的名字（没有标题时用来当任务名），不上报文本。端口被占用时面板会提示，每 10 秒重试。
- 会话一旦有插件上报，就不再读它的日志。
- 日志不能只靠 FSEvents：程序一直开着文件追加内容时 macOS 不发通知（Codex 就是这样），所以每 0.2 秒比对一次文件大小。
- 插件的请求最多等 1 秒：Claude Code 退出前会等未完成的请求，默认要 30 秒。
- macOS 27 的菜单栏图标由另一个进程显示，点自己的图标也会被当成"点了外面"，要排除，否则面板关了又弹开。
- 实时曲线用 `Canvas` 自绘：TokenScope 遇到过 Swift Charts 动画被打断时崩溃的问题。面板收起时内容整个卸掉，否则动画会在后台占约 12% CPU。

## 6. 里程碑

1. **1.0.0（已完成）**：Claude Code、OpenCode、Codex、Kimi 两端，插件一键安装/更新/卸载，菜单栏和下拉面板，打包。
2. **1.1.0（已完成）**：DeepSeek Harness 两端，插件页（所有插件的安装、更新、卸载都在一页）。
3. **1.2.0（已完成）**：CodeX 两端实时、「比平时快/慢」、桌面悬浮条。
4. **之后**：Antigravity（数据通道已验证，见第 3 节）。ZCode、Qoder、MiniMax 建议先不做，原因见第 8 节。

1.0.0 的验收结果（模拟服务按 50 token/秒吐流，配置隔离；"骨架"指去掉内容、只留类型和时间的真实日志，按原速重放）：

| 检查 | 真实值 | 显示 |
|---|---:|---:|
| Claude CLI 非交互、终端界面，桌面版内置引擎（插件） | 50.0 | 平均 49.9–50.0 |
| OpenCode `run`、终端界面，桌面版内置引擎（插件） | 50.0 | 实时 48–50，平均 50.1–50.2 |
| OpenCode 没装插件 | 50.0 | 平均 48.6 |
| Codex 终端界面 | 49.9 | 实时 50.0 |
| `codex exec` | 50.0 | 平均 49.2 |
| Kimi CLI | 50.0 | 平均 49.8 |
| 本机真实 Claude 会话（没装插件） | 125.1 / 137.1 / 122.9 | 完全一致 |
| Codex 桌面版真实日志骨架，3 次请求 | 32.3 / 32.3 / 42.7 | 完全一致 |
| Kimi 桌面版真实日志骨架，4 步 | 27.0 / 39.5 / 31.9 / 30.5 | 完全一致 |

- **Claude 实时估算**：用本机 24,353 条真实回复回放，误差中位数 Opus 5.5 为 10%、Sonnet 5.5 为 6%、Fable 5.2 为 13%，八成回复在 11–29% 以内。模拟文本每个 token 约 3 个字符，不像真实文字，所以在模拟测试里实时值偏高 25–50%，随校准逐次下降。
- **Codex 命令确认**：有没有 TokenSpeed 旁听，确认框行为一致；确认框开着时强制结束 TokenSpeed，命令没有被放行也没有被取消。
- **不拖慢工具**：TokenSpeed 关闭时 Claude 和 OpenCode 用时不变；端口被不回应的程序占住时，`claude -p` 最多多等 1 秒。
- **占用**：面板收起约 0.7% CPU、30 MB，打开约 8% CPU、80 MB。

1.1.0 的验收结果（DeepSeek Harness，模拟服务 50 token/秒，配置隔离）：

| 检查 | 真实值 | 显示 |
|---|---:|---:|
| CLI 0.2.2-rc.5 `headless` | 50.0 | 平均 50.1–50.2；实时首次 42，校准后 47–48 |
| 桌面版自带引擎 0.2.2-rc.1 | 50.0 | 平均 50.2 |
| 桌面版真实窗口里发一条消息 | 49.9 | 平均 50.2，识别为 Desktop；它自己的界面显示 50 tok/s |

- 工具调用显示"运行工具"，确认弹窗显示"等你确认"，子代理并入所属任务显示"×2"；两个引擎表现一致。
- 装了插件但 TokenSpeed 没开时，用时 7.04–7.07 秒，没装插件 7.04–7.16 秒。
- 对已经开着的进程，安装不会立即生效，要重新打开。
- **修正 1.0.0 的校准错误**：Claude 思考时最多显示一小段摘要，token 却按完整思考计，旧版把这类回复也拿去校准，本机 Fable 5.2 的系数被学成 1.58，实时值会偏高近六成（平均值不受影响）。现在只用"文字和 token 数都完整"的部分校准：Claude 只用没有思考的回复，OpenCode 用单独计数的正文，DeepSeek Harness 只在模型完整显示思考时才算上思考。近 14 天 2.7 万条回复里，扣掉思考后 token 数与估算的比值，中位数按模型和类型大多在 0.96–1.03。
- `cordis.patch.yml` 写坏会让 DeepSeek Harness 启动失败，所以只在能确定结果正确的写法下追加，否则报错且不改动；先放插件文件再改配置，卸载顺序相反；文件是链接时保持链接。

1.2.0 的验收结果（CodeX，模拟模型，配置隔离）：

| 检查 | 真实值 | 显示 |
|---|---:|---:|
| `codex exec`，文字加命令参数 | 50.0 | 实时 49.5–50.5 |
| 桌面版真实窗口（引擎 0.178.0-alpha.5），新对话 | 50.0 | 实时 49.1–50.2，平均 49.6–49.8 |
| 同一窗口，第二条消息 | 89.9 | 实时 90.4–91.2 |
| 终端界面，文字加命令参数 | 50.0 | 实时 49.7–50.7，平均 49.9 |
| 终端界面，没开启计数 | 50.0 | 实时 49.9–50.2（只有文字） |

- 用本机真实 `config.toml` 的临时副本演练：开启后 CodeX 正常读取，关闭后与原文件逐字节相同。CodeX 自己改写配置后，这些设置还在。已经有 `metrics_exporter` 时报错且不改动。
- **修正安装程序的一个缺陷**：它从用户主目录运行 `claude`。如果 `CLAUDE_CONFIG_DIR` 指向别处，Claude 会把 `~/.claude/settings.json` 当成项目设置，卸载时一起清理。现在从配置目录运行；在假的主目录里验证过，安装和卸载都不再碰它。
- TokenSpeed 没开时，`codex exec` 用时不变（2.19 秒对 2.17 秒）。
- **「比平时快/慢」的规则**：只算 200 token 以上的请求。最近 = 30 分钟内最后 8 次的中位数；平时 = 7 天内、30 分钟之前的中位数，至少 40 次。要同时超出该模型自己的中间一半范围，并且差 20% 以上才显示。用本机 Claude 日志回测：Opus 有 21% 的时间显示，Sonnet 16%，Fable 38%；如果只用固定的 ±25–30%，Fable 会到 41–54%。

## 7. 风险与未验证项

- CodeX 的计数名称没有稳定承诺，升级后可能变化；失效时退回旁听和日志。真实模型下一个片段等于几个 token 还没有测过，靠每次请求结束后的准确值自动修正。
- Claude Code 的 `turn.step` 插件接口较新，版本升级可能变化；失效时自动退回日志档。Antigravity 的数据库格式同样没有公开承诺。
- MiniMax CLI 需要先 `mcode login` 才能实测；它和桌面版用同一个数据库。
- Qoder 额度用尽，没有看到真实回复，不确定生成中数据库是否更新。
- Claude 和 OpenCode 桌面版的实时速率测的是各自的内置引擎，没有在真实窗口里操作过。装好插件后要各发一条消息确认。
- 按 macOS 14 编译，但只在 macOS 27.2 上运行过。
- "登录时启动"没有实际开过，因为会改动系统的登录项。
- 应用是临时签名，只适合在本机使用；要分发给别人需要开发者证书和公证。

## 8. 是不是官方允许的方式（2026-12-15 查官方文档和条款）

**安装插件：是，三个都走官方的插件机制。**

| 工具 | 依据 |
|---|---|
| Claude Code | 官方插件系统；公开文档介绍了 `turn.step`，并把"读取每次请求的 token 用量"列为用途；注明 CLI 和桌面版 Code 标签页都能用（[events](https://code.claude.com/docs/en/plugins/mods/events)、[overview](https://code.claude.com/docs/en/plugins/mods/overview)） |
| OpenCode | 文档写明全局插件目录 `~/.config/opencode/plugins/`（[plugins](https://opencode.ai/docs/plugins/)）；`event` 钩子和事件名在官方类型包 `@opencode-ai/plugin` 1.19.5 里 |
| DeepSeek Harness | 自带文档写明 `cordis.patch.yml` 是用户配置层，扩展示例里就有监听 `agent/assistant-stream` |

**读取数据：官方程度不一。** 全部是只读打开本机文件或连接本机接口。

| 工具 | 官方怎么说 |
|---|---|
| Codex | 本机接口（app-server）有公开文档，是给其他程序集成用的；它用的 WebSocket 方式标注为"实验性、不受支持"。日志格式没有稳定承诺。OpenAI 条款禁止"自动或以程序方式提取数据或输出" |
| Kimi | 文档介绍了会话目录和 `wire.jsonl`，只要求不要手动修改；CLI 是 MIT 开源。桌面版的目录没有文档。条款只禁止对算法、源码、机制做反向工程 |
| Claude Code 日志 | 位置有文档；格式"属于内部格式，随版本变化"，官方建议改用脚本接口（[sessions](https://code.claude.com/docs/en/sessions)） |
| Antigravity | 数据库没有给外部程序用的说明，字段含义是自己对照出来的。[条款](https://antigravity.google/terms)禁止在第三方软件里用它的登录凭据、修改或绕过它的程序，违反会暂停使用权限；本方案都不涉及 |
| MiniMax | 数据库没有文档。[条款](https://agent.minimax.io/doc/en/terms-of-service.html)禁止用自动程序访问其服务，包括监控 |
| ZCode | 数据库没有文档。[条款](https://zcode.z.ai/cn/terms)禁止"以任何方式试图从ZCode中提取数据" |
| Qoder | 数据库没有文档。[条款](https://qoder.com/product-service)禁止用脚本或工具从服务中抓取数据、内容 |

最后三家的措辞较宽，按字面可能包括读取本机记录；近 30 天这三个合计只有 1 次请求，建议先不做。TokenScope 目前也在读这三家的本机记录（ZCode 读的是日志文件，另两家是数据库）。以上是对条款的理解，不是法律意见。

### 用账号登录的工具（2026-12-17 复查条款和文档）

本机登录方式：Claude 是 Max 订阅，Codex 是 ChatGPT 账号，Kimi 是会员账号；OpenCode 里没有保存任何登录；DeepSeek Harness 的登录方式没有查（它的凭据文件不该读）。

| 工具 | 条款里相关的话 | TokenSpeed 的做法 | 判断 |
|---|---|---|---|
| Claude | [合规页](https://code.claude.com/docs/en/legal-and-compliance)：第三方不得收集、保存或中转登录凭据，不得改动程序；[消费者条款](https://www.anthropic.com/legal/consumer-terms)（2025-10-08 生效）限制自动化访问和抓取数据，官方明确允许的除外 | 官方插件机制，只报字符数和 token 数；不碰凭据，不代发请求 | 风险低。条款没有专门提到插件 |
| Codex | [使用条款](https://openai.com/policies/row-terms-of-use/)（2026-01-01 生效）禁止"自动或以程序方式提取数据或输出"，没有给本机工具留例外 | 用[官方设置](https://learn.chatgpt.com/docs/config-file/config-reference) `metrics_exporter` 收计数，里面没有输出内容；收到后不再旁听正文 | 开启后风险低；没开启时的旁听会经过正文（只计数、不保存），按字面更接近这条 |
| Kimi | [服务条款](https://www.kimi.com/user/agreement/modelUse)（2024-01-05 生效）禁止反向工程和扰乱服务；[社区规范](https://www.kimi.com/code/docs/en/kimi-code/community-guidelines.html)要求订阅只用于交互使用、不得伪装客户端 | 只读本机日志，不发请求 | 风险低。CLI 的日志位置有文档，桌面版没有；会员协议没有读到 |
| OpenCode | MIT 开源，自己运行的部分不受它的[服务条款](https://opencode.ai/legal/terms-of-service)约束 | 官方插件目录，数据库只读会话、消息、片段三张表 | 风险低 |
| DeepSeek Harness | MIT 开源；[用户条款](https://cdn.deepseek.com/policies/en-US/deepseek-terms-of-use.html)（2026-03-27 更新）禁止用自动程序抓取服务内容、出借账号 | 官方的用户配置层，只报数量 | 风险低 |

- 逐个核对了代码：没有读取任何凭据文件，没有连接本机以外的地址，没有代替用户确认操作。
- Codex 的 `.env` 没有写进官方设置文档，是它的开源代码（Apache-2.0）在启动时读取的，以后可能变化。
- Codex 文档写明 app-server 的登录方式不允许用于商业或托管服务。TokenSpeed 不用它登录，但如果要公开发布或收费，要先重新确认这一条，并避免名称和图标让人误以为是官方产品。
- 在 OpenCode 里登录 Claude 订阅是另一回事：Anthropic 不允许第三方产品替用户使用订阅凭据。OpenCode 现在的文档是通过本机 Claude Code 登录。

**硬性规则**：不使用任何登录凭据；不向厂商服务器发请求；不修改这些软件和它们的数据；只统计字符数和 token 数，不保存、不上传对话内容。
