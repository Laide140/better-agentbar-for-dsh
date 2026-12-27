# AgentBar Touch Bar for DeepSeek Harness

把 DeepSeek Harness（DSH）的当前对话放上 MacBook 的 Touch Bar。项目改造自
[AgentBar](https://github.com/patrickb46-hub/agentbar-touchbar)（MIT，© 2026 String255）的
Touch Bar 宿主、菜单栏和渲染实现，并新增 DSH 的 Host 插件、Composer 观察桥和交互按钮。

**仓库：** <https://github.com/Laide140/better-agentbar-for-dsh>

## 预览

以下都是仓库内置 App 用合成状态离屏渲染的真实画面（685pt）：

| 空闲 | 回复 / 操作中 |
|---|---|
| ![空闲状态](docs/preview-idle.png) | ![回复与操作中](docs/preview-working.png) |

| 连续滚动 | 低余额告警 |
|---|---|
| ![连续滚动对话](docs/preview-scroll.png) | ![低余额告警与充值按钮](docs/preview-balance.png) |

| 收到充值 | 完成 10 秒后的翻页时钟 |
|---|---|
| ![收到充值提示](docs/preview-recharge.png) | ![翻页时钟与烟花背景](docs/preview-clock.png) |

## 显示规则

| 状态 | 左侧标签 | 文字内容 | 按钮 |
|---|---|---|---|
| DSH 空闲（未滚动） | 对话名（会话标题，最多 10 个加权字） | 当前对话框（Composer）内容，最多前 30 个字，超出后加 `...` | 发送 |
| DSH 回复/操作中 | 同上 | 两行：上行是正在进行的「思考 · …」或「操作 · 工具 · 摘要」，下行是最新回复的末 30 个字（没有回复文本时回退到最新用户一句话的末 30 个字） | 停止 |
| DSH 工作还没结束、但模型暂时没有输出 | 对话名 | 鲸鱼在海浪里来回游动的小动画（不旋转、不越界） | 停止 |
| 刚完成一次工作 | 对话名 | 绿色勾 + `工作完成！`，持续 5 秒，然后回到空闲 | 发送 |
| 工作完成超过 10 秒且输入框为空 | 对话名 | 本机当前时间 `HH:mm:ss` 的翻页时钟，背景有烟花特效 | 发送 |
| 正在滑动历史 | 当前这一轮问答的**用户问题**（最多 10 个加权字） | 当前这一轮问答的助手回复（不显示用户消息，不跨轮次） | 停止 / 发送 |
| DSH 提问 | 占用整条应用区 | 当前问题（多题时显示「提问 1/N」），选项按钮 | 选项；多选时再显示「下一题/提交」 |
| 命令审批 | 占用整条应用区 | 工具名和审批原因 | 允许 / 拒绝 |

**字数按显示宽度加权**：中文、全角字符和 emoji 计 1，英文、数字、空格和半角 ASCII 标点计
0.5。所以 10 字标题最多显示 10 个中文或 20 个英文字符，30 字正文最多显示 30 个中文或
60 个英文字符；截断标记 `...` 不计入额度。

实时回复直接读取 `agent/assistant-stream` 的 `text-delta`，思考读取同一条流里的
`reasoning-delta`；回合结束后读取 `assistant/message` 的文本/思考块。工具运行时上行显示
正在执行的工具名与参数摘要（优先用 `description`，其次 `command`/路径等）。模型还没有产生
任何助手文本时，下行短暂显示最新用户消息的末 30 个字。空闲时只显示当前打开会话的
Composer 草稿。

### 滑动看对话

在正文区域（左侧标签和按钮之外）**右滑看更早、左滑回到更新**；拖动时文字会跟手**连续滚动**
（按像素偏移裁剪，不再按 30 字分段翻页），不用等松手。**横向滚动只在这一轮助手回复内进行**，
到头就停住，不会滚到另一轮的回复里，也不会滑入另一场对话。

滑动时，左侧标签显示当前这一轮问答的**用户问题**（截取最多 10 个加权字）；**正文只显示
助手回复，不显示用户消息**，也不会自行添加 `·` 等标点。**松手 5 秒后**（或点一下正文）会自动
回到实时界面，标签恢复为对话名，正文继续跟随最新内容更新。不会出现“历史 x/y”字样。

**左右滑动左侧标签区域**在当前对话内跳到**上一轮/下一轮问答**：**右滑上一轮，左滑下一轮**；
方向固定，到头没有轮次时就不动，不会反向，也不会切到其他对话或工作区。切换后左侧标签显示
该轮的用户问题，正文从该轮助手回复的最末尾开始（再右滑看更早内容）；横向滚动仍只在当前
轮次内，内容区严格裁剪在边界内，不会覆盖标签或按钮。当前对话保留最近 12 条 /
1800 字（含用作标签的用户问题）；正文只有助手回复，不含用户消息、思考、工具名或工具参数。

### 空闲翻页时钟

工作正常完成、并且输入框连续 10 秒为空之后，正文区切成**翻页式时钟**：用分瓣数字牌显示
本机当前时间（24 小时制 `HH:mm:ss`），背景有持续绽放的烟花特效。秒钟变化时数字会像翻页牌
一样翻过去。输入文字、开始新一轮或切换会话后立即退出时钟；文字清空后重新连续空满 10 秒
才会再次出现。

### OLED 防烧屏

在 Touch Bar 的**正文或空白区域长按约 0.6 秒**（不要在发送 / 停止 / 审批等按钮上按），松手后
整个 Touch Bar 内容切换为**纯黑**，什么都不显示。再次长按即可恢复。开关状态写在
`config.json`，App 重启或插件重载后保持；菜单栏的闪电图标不受影响。

### DeepSeek API 余额告警

每 30 秒查询一次 DeepSeek 官方 `/user/balance`。余额跌破阈值时，整条 Touch Bar 会被红底黄字
的告警盖住：

| 余额（CNY） | 文案（右侧带「充值」按钮） | 持续 | 边框 |
|---|---|---|---|
| `< 0.5` | `余额低于0.5元，去` | 5 秒 | 无 |
| `< 0.2` | `余额低于0.2元，去` | 10 秒 | 无 |
| `< 0.1` | `余额低于0.1元，去` | 15 秒 | 黄色闪烁 |

只在余额**下探到更严重的档位**时触发一次；同一档位不会每 30 秒重复弹出。充回 ≥0.5 元后再次
跌破会重新触发。右键点击菜单栏闪电图标 →「设置 DeepSeek API Key…」输入自己的 Key（不会显示
在菜单、日志或状态里）；「清除已保存的 DeepSeek API Key」可删除。余额检查优先用
`~/.dsh/agentbar-touchbar/deepseek-api-key`（0600）里的 API Key，也识别 `DEEPSEEK_API_KEY`
环境变量；没有 Key 时退回已登录的 DeepSeek 账号钱包。

告警中的「充值」按钮会打开 <https://platform.deepseek.com/top_up>。

如果这次余额比上次成功检测到的余额增加了（哪怕增加后仍低于 0.5 元），整条 Touch Bar 会
显示 **5 秒绿色条 + 白字 `收到你的充值啦！`**，并取消还在进行的低余额红色告警。

## 安装

当前构建针对 **macOS 13+、带 Touch Bar 的 MacBook Pro、Apple Silicon**。

1. 安装本目录为 DSH 插件（Desktop：**Plugins → Add plugin → 选择本目录**）。
2. 插件激活时会启动内置的 `native/AgentBar.app`。菜单栏出现闪电图标即已启动。
3. 在 DSH 里打开一个会话，Touch Bar 会切到 DSH 专用的一屏。

也可以先克隆仓库再安装：

```sh
git clone https://github.com/Laide140/better-agentbar-for-dsh.git
cd better-agentbar-for-dsh
./scripts/build-native.sh
```

然后在 DSH 的 Plugins 页面选择克隆下来的目录。

如果已经装了 BetterTouchTool、Pock 或 MTMR 的 Touch Bar 接管功能，请先停用其中一个宿主。
Touch Bar 由 DSH Host 插件通过私有 `NSTouchBar` system-modal API 持有，DSH 退出/插件卸载后
约 6 秒内变为「DSH 已离线」。

macOS 在控制条可见时会在最左侧画一个系统关闭按钮（X）。本构建**默认把它隐藏**，避免误触后
等 4 秒重新挂载；右键点击菜单栏闪电图标，可取消勾选「隐藏左侧关闭按钮（X）」把它按回来。

右侧不再默认预留 85pt 的控制条宽度，DSH 屏会使用完整的 Touch Bar 宽度。如果你的系统设置里
打开了右侧控制条并且它遮住了内容或按钮，右键点击菜单栏闪电图标 →「校准右侧边界（点一下最右
可用位置）」，扫一次后会记住实际需要预留的宽度。

从源码重建原生 App：

```sh
./scripts/build-native.sh
```

需要 Xcode Command Line Tools。输出为 `native/AgentBar.app`（ad-hoc 签名，arm64）。

## 体系结构

```
DSH Web Client                DSH Host plugin                    AgentBar.app
BridgeProbe (composer.dock) → Board (state fold + pending) → status.json
        ↑                     ↑ HTTP loopback (Bearer)             ↓
        └── inputActions.submit() ← /send ←────────────── Touch Bar buttons
```

* `index.js` — Host 入口：写 `status.json` / `runtime.json`，订阅会话、流式文本、审批和提问事件。
* `client.js` — 注册在当前会话的 `conversation.composer.dock`，上报 `sessionId` 和草稿，执行发送命令。
* `lib/board.js` — 增量折叠状态、持有审批/提问 waterfall、限制发送命令只由当前可见的浏览器实例消费。
* `lib/http.js` — 仅监听 DSH 的 loopback WebServer；原生通道需要 Bearer token。
* `native/Sources/AgentBar/DSHBridge.swift` — 读取状态、调用本机按钮接口、多题/多选状态。
* `native/Sources/AgentBar/Renderer.swift` — DSH 专用的一屏 Touch Bar 渲染。

## 数据与权限

* 除查询 DeepSeek 官方余额接口外不联网；这个请求只向 `api.deepseek.com` 发送 API Key 与
  User-Agent。其余桥接请求只走本机 DSH WebServer。
* 状态目录默认是 `~/.dsh/agentbar-touchbar/`（目录 0700、文件 0600）。
* `status.json` 只包含展示所需的内容：对话名和轮次标签、缩略正文、最近 30 个加权字的思考/工具
  摘要、当前对话最多 1800 字的滑动正文、问题/审批内容、余额数值和按钮状态。它不保存 API Key，
  也不写完整思考过程。
* 你提供的 API Key 保存在插件私有目录 `~/.dsh/agentbar-touchbar/deepseek-api-key`（0600），
  不写入仓库、`status.json` 或日志。
* 命令审批按钮只在 DSH 的 `approval/request` 仍处于 pending 时有效；回答也只对仍 pending 的提问有效。
* 子代理（`subagent`）的审批不占用用户的 Touch Bar，会直接交给其它 answerer。

## 已知限制

* 依赖 macOS 私有的 system-modal Touch Bar 接口，系统升级后可能失效。
* 需要实体 Touch Bar（或 Xcode 的 Touch Bar Simulator）；无 Touch Bar 的 Mac 仍能运行菜单栏 App，但看不到这一屏。
* 不提供多台 Mac 之间的同步；实时状态、发送/停止和审批只针对当前 DSH 页面里可见的会话。
  滑动只回看当前对话；左右滑动左侧标签只在当前对话的问答轮次之间跳转，不会切到其它对话或工作区。
* 纯文本自由回答输入和选项里的「其他」仍需在 DSH 窗口里完成；Touch Bar 的「打开 DSH」按钮会切回应用。
* 仓库自带的 App 是 arm64 ad-hoc 构建（Apple Silicon）。Intel Mac 请用 Xcode 自行重编。
  实体 Touch Bar 的挂载、触摸输入与真实会话已在 MacBookPro17,1 上验证；不同机型的宽度和
  macOS 大版本仍可能有差异。

## 开发

```sh
node --test test/*.test.mjs
./scripts/build-native.sh
```

修改状态文件后可用离线渲染检查像素：

```sh
DSH_AGENTBAR_DIR=/path/to/status-dir \
  native/AgentBar.app/Contents/MacOS/agentbar render --bridge --width 680 --theme midnight --out /tmp/bar.png
```

## License

MIT。上游 AgentBar 的版权与许可见 `LICENSE`；DSH Host 桥接方案参考了
[DSH Bar](https://github.com/reg4916/dsh-bar) 的公开实现。

## 参与贡献

欢迎 issue / PR。提交前请运行 `node --test test/*.test.mjs` 和 `./scripts/build-native.sh`。
不要提交 API Key、`~/.dsh/agentbar-touchbar/` 里的状态文件或日志。更多约定见
[CONTRIBUTING.md](CONTRIBUTING.md)，安全问题见 [SECURITY.md](SECURITY.md)。
