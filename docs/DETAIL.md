# AgentBar 触控栏

在 MacBook 的 Touch Bar 上直接看 DeepSeek Harness 当前会话，并在不切回窗口的情况下停止、发送、
允许、拒绝或回答问题。

## 展示

* **会话名**：最多 10 个字；超出后追加 `...`。
* **空闲**：显示当前对话框（Composer）内容的前 30 个字；超出后追加 `...`。右侧是「发送」。
* **回复/操作中**：两行显示。上行是实时的「思考 · …」（读取推理流末尾）或
  「操作 · 工具名 · 参数摘要」（当前未完成的工具）；下行是当前最新回复的最后 30 个字，
  超出后追加 `...`。回复尚在流式生成时两行都会实时更新；模型还没产生任何回复文本时，
  下行先回退到最新用户消息的末 30 个字。右侧是「停止」。
* **DSH 提问**：整条应用区显示问题和选项。多个问题时按「提问 1/N」顺序展示；
  多选问题逐个点选后按「下一题/提交」。没有选项（需要自由输入）时显示「打开 DSH」。
* **命令审批**：整条应用区显示工具名、原因和「允许」「拒绝」按钮。
* 没有打开会话时显示「未打开会话」；DSH 退出或插件停用后显示「DSH 已离线」。
* **滑动历史**：在正文区右滑看更早、左滑回到更新；拖动时文字跟手连续滚动，不按页分段。左滑越过最新位置、
  点一下正文，或松手 5 秒后会自动回到随最新内容更新的实时界面。标题始终是会话名，不显示
  “历史 i/N”。滚动内容只有用户的话和助手正文，不含思考或工具。

字数按显示宽度加权：中文、全角字符和 emoji 计 1，英文、数字、空格和半角 ASCII 标点计 0.5。
因此标题最多显示 10 个中文或 20 个英文字符，正文最多显示 30 个中文或 60 个英文字符；截断
标记 `...` 不计入额度。

## 余额告警

每 30 秒查询一次 DeepSeek 官方 `/user/balance`（CNY 的 `total_balance` 合计）。余额跌破阈值时，
整条 Touch Bar 显示红底黄字告警：

* `< 0.5` 元：5 秒，文字 `余额低于0.5元，去`，右侧「充值」按钮
* `< 0.2` 元：10 秒，文字 `余额低于0.2元，去`，右侧「充值」按钮
* `< 0.1` 元：15 秒，文字 `余额低于0.1元，去`，右侧「充值」按钮，外圈黄边闪烁

只有降到更严重的档位才触发一次，同一档位不会反复弹；回升到 ≥0.5 元后再次跌破会重新触发。
告警优先于会话、提问和审批画面；期间只有「充值」按钮可点，时间到自动恢复。
「充值」按钮会打开 <https://platform.deepseek.com/top_up>。

如果本次成功检测到的余额高于上一次成功检测（即使增加后仍低于 0.5 元），会显示 5 秒
绿色条，白字 `收到你的充值啦！`；同时取消尚未结束的红色低余额告警。相同余额或余额下降
不会触发绿色条。

在菜单栏闪电图标上右键 →「设置 DeepSeek API Key…」，用安全输入框填入自己的 Key；
「清除已保存的 DeepSeek API Key」可删除。余额查询优先读取
`~/.dsh/agentbar-touchbar/deepseek-api-key`（0600）或 `DEEPSEEK_API_KEY` 环境变量，调用
`https://api.deepseek.com/user/balance`；没有 API Key 时退回已登录的 DeepSeek 账号钱包接口。
Key 不会写入状态文件、代码或日志。

## 安装与启动

把本目录作为 DSH 插件加入 Desktop 的 Plugins。Host 侧会把一个内容极小的状态文档写入
`~/.dsh/agentbar-touchbar/status.json`，并启动 `native/AgentBar.app`。App 是菜单栏常驻程序，
通过私有 `NSTouchBar` system-modal API 接管 Touch Bar。关闭 DSH 或禁用插件后，App 由插件停掉；
如果 App 是由你手动启动的，它会留在菜单栏并显示离线状态。

最左侧的系统关闭按钮（X）默认隐藏，避免误触后等待自动重挂。需要它时可右键点击菜单栏闪电
图标，取消勾选「隐藏左侧关闭按钮（X）」。

从源码编译原生 App：`./scripts/build-native.sh`（macOS 13+，Xcode Command Line Tools）。

## 按钮如何工作

* **停止** 调用当前 live agent 的 `cancel({kind:"user"}, {keepInbox:true})`。
* **发送** 由 Host 把命令排给正在显示该会话的 DSH 页面；页面通过
  `ctx.slots` 的 `conversation.composer.dock` 拿到 `inputActions`，调用 `submit()` 发送现有草稿。
  草稿为空或已排队时不会重复发送。
* **允许/拒绝** 结束 `approval/request` waterfall 中本插件持有的那一项；结果只可能是
  `allowed-once` 或 `rejected`。
* **提问选项** 在 Host 侧累积完整答案批次后才调用一次 `answer`；部分答案不会被接受。

## 限制

* 需要 macOS 13+ 和带实体 Touch Bar 的 MacBook Pro。
* 使用 Mac 私有 Touch Bar API；与其它 Touch Bar 宿主（BetterTouchTool、Pock、MTMR 等）互斥。
* 只跟踪当前 DSH 页面中可见的会话；后台会话的状态可能被保存在状态文档里，但不会自动抢屏。
* 自由文本问题、选项里的「其他」和需要输入文本的审批仍需在 DSH 窗口中完成。
* 自带 App 为 Apple Silicon（arm64）ad-hoc 构建。
* 已在 MacBookPro17,1（macOS 14.2.1）上验证系统模态挂载、触摸输入与真实会话；Host 状态折叠、
  审批/提问、余额告警和滚动逻辑有单元测试，PNG 预览由仓库内置 App 离屏渲染生成。不同机型与
  macOS 大版本仍可能有差异。

## 隐私

除查询 `https://api.deepseek.com/user/balance` 外，桥接只走本机 loopback。`status.json` 保存
界面需要的文字：会话标题、缩略正文、最新 30 个加权字以内的思考/工具摘要、用于滑动回看的最近最多
12 条 / 1800 字对话正文、问题/审批文本、余额数值与按钮状态；不写完整思考过程。状态目录权限
为 0700，文件为 0600；API Key 单独保存在 0600 的 `deepseek-api-key` 文件中。

## 来源

Touch Bar 宿主、主题、菜单栏和基础渲染改造自 MIT 许可的
[AgentBar](https://github.com/patrickb46-hub/agentbar-touchbar)（© 2026 String255）。
DSH Host 侧的 waterfall 与本地 status 模式参考了 MIT 许可的
[DSH Bar](https://github.com/reg4916/dsh-bar)。
