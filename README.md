# TokenSpeed

Mac 菜单栏应用，显示 Claude、CodeX、OpenCode、Kimi、DeepSeek Harness 正在跑的任务各自的输出速率（toks/s），桌面版和 CLI 分开列。需要 macOS 14 或更高版本。

## 使用

1. 在项目目录运行 `packaging/build_app.sh`（需要 Xcode），把生成的 `dist/TokenSpeed.app` 拖进「应用程序」并打开，菜单栏会出现一个仪表图标。有任务在生成时，图标旁显示总速率。
2. 点图标打开面板。再点一次、点面板外面或按 Esc 关闭。
3. 装插件：插件都在应用里，点一下就装好。面板底部会提示还没装的；点右下角「插件」可以看到全部，安装、更新、卸载都在这一页。CodeX 不用插件，点「开启」会打开它自带的计数功能。

装好后要重新打开才生效：Claude 重新打开会话，CodeX、OpenCode 和 DeepSeek Harness 重新打开软件。CodeX 的终端界面跑在后台服务里，要在没有任务时运行一次 `codex app-server daemon restart`。

「⋯」菜单里可以打开桌面悬浮条、设置登录时启动。

**桌面悬浮条**：一直浮在其他窗口上面的小条，显示总速率和每个任务的状态。拖动可以换位置，点一下打开面板，右键可以隐藏。

## 面板怎么看

- **圆点**：桌面版或 CLI 开着任意一个是绿点，都没开是红点。Antigravity 暂不支持，是灰点。
- **颜色**：<20 红，20–50 黄，50–100 绿，≥100 紫。
- **「平均」**：最近一次请求的平均速率。没有这个标签、正在跳动的数字才是实时速率。
- **变淡的数字**：模型已经停下（在跑工具或等你确认），显示的是上一次的速率。
- **↓35%、↑34%**：这个模型最近 8 次请求的速率，比它最近 7 天的正常水平慢或快多少。只在明显偏离时出现；同一个模型至少要有 40 次较长的请求才会开始比较。
- **×3**：同一个任务里有 3 个请求同时在跑（子代理），速率已相加。
- 鼠标停在任务上会显示模型名。

## 什么时候更新

| 工具 | CLI | 桌面版 |
|---|---|---|
| Claude、OpenCode（装了插件） | 实时 | 实时 |
| Claude、OpenCode（没装插件） | 每次请求后 | 每次请求后 |
| DeepSeek Harness（装了插件） | 实时 | 实时 |
| CodeX（开启后） | 实时 | 实时 |
| CodeX（没开启） | 终端界面只有文字实时，`codex exec` 每次请求后 | 每次请求后 |
| Kimi | 每次请求后 | 每次请求后 |

CodeX 开启后，写文字、命令和代码时都是实时的。同一个软件里有几个任务用同一个模型同时生成时，计数分不清是谁的，会平均分给它们，总数仍然准确。

Kimi 做不到实时：桌面版的回复是服务器整段发来的，或者约 15 秒来一块，生成过程中这台 Mac 上还没有内容；CLI 是逐字收到的，但它没有任何对外的接口。DeepSeek Harness 没装插件时只能看到有没有启动，因为它的日志是压缩的，macOS 不能直接读。

实时速率取最近 2 秒。装插件的三个工具，实时数字由字符数估算；CodeX 由它自己数的片段估算；每次请求结束后用准确的 token 数替换，并按模型修正之后的估算。Claude 思考时不给出进度，这段时间只显示「思考中」和时长。

各工具的平均速率起点不同：装了插件的从第一个字算起；其余从发出请求算起，包含等待时间，所以会偏低。

## 隐私

只读本机文件和本机接口，不使用登录凭据，不向任何厂商发请求。CodeX 的计数里只有数量、模型名和软件名，没有对话内容；收到计数后，TokenSpeed 就不再旁听它的后台服务。插件只上报字符数、token 数、模型名、会话编号和工作文件夹的名字，接收端只监听 `127.0.0.1` 并校验令牌。应用自己只保存 `~/Library/Application Support/TokenSpeed/` 里的端口令牌、估算修正值、各模型最近 7 天的速率（只有模型名、时间和数字）和一份 Claude 插件副本。

安装插件时会改动的地方，卸载时都会还原：

| 工具 | 改动 |
|---|---|
| Claude | 用 `claude plugin` 命令安装，记录在 `~/.claude/settings.json` |
| CodeX | 在 `~/.codex/config.toml` 加 `[otel] metrics_exporter`，在 `~/.codex/.env` 加两行上报间隔，都带 TokenSpeed 标记。开启期间，CodeX 原本发给 OpenAI 的匿名使用统计会改为只发到本机 |
| OpenCode | 放一个文件 `~/.config/opencode/plugins/tokenspeed.js` |
| DeepSeek Harness | 放一个文件 `~/.dsh/tokenspeed/tokenspeed.mjs`，在 `~/.dsh/cordis.patch.yml` 末尾加一段带 TokenSpeed 标记的配置，其余内容不动 |

## 开发

```sh
swift test                                    # 单元测试
swift run TokenSpeed --print                  # 不开界面，在终端里打印读到的数据
swift run TokenSpeed --demo                   # 用假数据看界面（--crowd 任务过多，--empty 没有任务，--plugins 插件页，--bar 悬浮条）
packaging/build_app.sh                        # 生成 dist/TokenSpeed.app
```

| 目录 | 内容 |
|---|---|
| `Sources/TokenSpeedCore/Sources` | 每个工具一个读取器 |
| `Sources/TokenSpeedCore/Model` | 速率计算、token 估算、任务状态 |
| `Sources/TokenSpeedCore/IO` | 文件监听、SQLite、进程、本机接收端、CodeX 计数和后台服务 |
| `Sources/TokenSpeedApp` | 菜单栏图标和面板 |
| `Plugins` | Claude、OpenCode、DeepSeek Harness 的插件 |

`CLAUDE_CONFIG_DIR`、`CODEX_HOME`、`KIMI_CODE_HOME`、`DSH_HOME`、`XDG_CONFIG_HOME`、`XDG_DATA_HOME`、`TOKENSPEED_HOME` 可以把各个目录指到别处，用来隔离测试。

背景、实测数据和各厂商条款见 [PLAN.md](PLAN.md)。

## 许可证

本项目采用 [GPL-3.0](LICENSE) 许可证。
