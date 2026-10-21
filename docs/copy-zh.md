# 文案参考：英文现状 + 中文备选

> **用途**：英文是主界面，代码里继续用英文；这份表做两件事——
> ① 记下每句英文的**中文备选说法**，将来真加中英切换时直接取用；
> ② 固定术语用法，避免同义多写法。
>
> **本文件不产生代码改动**（除已标注「已修」的几条）。加语言切换是另一个决定，见 §7。
>
> ⚠️ **完成度**：本表是**手工盘点**（51 条），没有经过独立的机器查漏。一次机器盘点跑到
> 155 条候选时因脚本错误中断、未产出结果，而那 155 条里含大量误报
> （`AgentManager.swift` 单文件就有 475 个字符串字面量，绝大多数是路径、键名和日志）。
> 所以这张表覆盖的是**刘海上能看见的句子**，不保证穷尽；真要落代码前，按 §7 的代价重新盘一遍。

## 1. 硬约束

1. **专有名词保持英文**：agent、Claude、Codex、CodeBuddy、Trae、hook、终端、iTerm2。
   `agent` 不译成「智能体」——你的日常说法就是 agent。
2. **中英宽度不同**：1 个汉字约占 2 个拉丁字母的位置。中文备选不是等宽替换，
   真要切换时按钮宽度和换行都会变。
3. **Trae 的完成态必须中性**：Trae 只能感知「一轮结束」，感知不到「你在等它」（`ADR 0004`）。
   中英两版都不能写「已完成」。

## 2. 状态与会话行

| 位置 | 英文（现状） | 中文备选 | 备注 |
|---|---|---|---|
| `CompactBarView.swift:17` | `No agents` | 没有 agent 在跑 | 与下一行同义，可合并 |
| `NotchView.swift:190` | `No agents` | 没有 agent 在跑 | 同上 |
| `NotchView.swift:864` | `No active agents` | 没有 agent 在跑 | 第三处同义串 |
| `NotchView.swift:951` | `No active agents` | 没有 agent 在跑 | 同上 |
| `NotchView.swift:867` | `Start an agent\nto see sessions here` | 启动 agent 后\n会话会出现在这里 | **已修**：原为 `Start Claude Code or Codex CLI`，只提两个平台 |
| `NotchView.swift:953` | `Start an agent\nto see sessions here` | 同上 | **已修**：同上 |
| `AgentRowView.swift:133` | `Running...` | 运行中 | |
| `AgentRowView.swift:143` | `Just finished` | 刚结束 | 中性，四平台通用 |
| `NotchView.swift:247` | `Just finished` | 刚结束 | 与上行重复 |
| `NotchView.swift:244` | `Waiting for answer...` | 等你回答 | |
| `AgentRowView.swift:138` | `Waiting for input...` | 等你输入 | `subtitle ??` 的兜底 |
| `AgentRowView.swift:160` | `Ready` | 就绪 | |
| `AgentRowView.swift:165` | `Error — click to view` | 出错了 — 点开看 | |
| `AgentRowView.swift:722` | `Thinking` | 思考中 | |
| `AgentManager.swift:646` | `Working...` | 工作中 | |

## 3. 权限卡片

| 位置 | 英文（现状） | 中文备选 | 备注 |
|---|---|---|---|
| `PermissionView.swift:64` | `Permission Request` | 请求权限 | |
| `PermissionView.swift:105` | `Yes` | 允许 | 备选：好 |
| `PermissionView.swift:111` | `No` | 拒绝 | 备选：不行 |
| `PermissionView.swift:78` | `Dismiss here and answer in the terminal instead` | 不在这里答，去终端 | `.help()` 提示 |
| `PermissionView.swift:118` | `In-place approval is off for \(X). Open the terminal to answer.` | \(X) 的原地审批已关闭，去终端回答 | 能力开关关闭时出现 |
| `PermissionView.swift:301` | `Send` | 发送 | |
| `PermissionView.swift:437` | `Send` | 发送 | 重复串 |

## 4. 提问卡片

| 位置 | 英文（现状） | 中文备选 | 备注 |
|---|---|---|---|
| `PermissionView.swift:410` | `Question` | 提问 | **已修**：原为 `Claude's Question`。此结构当前无引用（`Legacy ... kept for compatibility`），没有平台信息可用，故取中性 |
| `PermissionView.swift:590` | `\(session.agentType.displayName)'s Question` | \(名) 在问你 | **已修**：原为写死的 `Claude's Question`；此结构同样无引用，但有 `session`，按平台取名 |
| `PermissionView.swift:318` | `Select in terminal — enable hooks for direct answers` | 去终端选 — 开启 hook 才能在这里直接答 | 偏长 |
| `PermissionView.swift:609` | `Select in terminal — enable hooks in Settings for direct answers` | 去终端选 — 在设置里开启 hook 即可在这里答 | 与上一行同义两写法 |
| `PermissionView.swift:273` | `Cancel the question — same as pressing Esc in the terminal` | 取消这个问题 — 等同于在终端按 Esc | `.help()` 提示 |

> ⚠️ 第 410 / 590 两处是**死代码**。上一轮我误以为它们会渲染到 CodeBuddy 的卡片上，
> 实际全仓只有 `AskCardSwiftUI` 被引用（`NotchView.swift:1018/1026/1142`），
> 而它没有「谁在问」的标题行。所以这不是线上缺陷，只是复活时会踩的坑。

## 5. 会话副标题（最常见的行）

来源：`AgentManager.swift:1176-1220` 的 `describeToolUsage`。每调一次工具刷新一次。

| 位置 | 英文（现状） | 中文备选 | 备注 |
|---|---|---|---|
| `:1181` | `$ \(cmd.prefix(40))` | 同英文 | **不译**，命令原文 |
| `:1185` | `Read \(文件名)` | 读 \(名) | |
| `:1189` | `Write \(文件名)` | 写 \(名) | |
| `:1193` | `Edit \(文件名)` | 改 \(名) | 「改」比「编辑」短 |
| `:1197` | `Grep "\(pattern)"` | 搜 "\(pattern)" | 保留引号 |
| `:1201` | `Glob \(pattern)` | 找 \(pattern) | |
| `:1205` | `Agent: \(desc)` | 子任务：\(desc) | 与主标题的 agent 区分 |
| `:1211` | `Search: \(query)` | 搜网页：\(query) | 与「搜」区分 |
| `:1215` | `Fetch: \(url)` | 抓取 \(url) | |
| `:1208` | `Asking...` | 在问你 | 兜底 |
| `:829`、`:836` | `You: \(text)` | 你：\(text) | 用户消息回显 |
| `:116` | `Error: \(tool)` | 出错：\(tool) | |
| `:119` | `Tool error` | 工具出错 | |
| `:150` | `Stop failed: \(msg)` | 收尾失败：\(msg) | |
| `:152` | `Stop failed` | 收尾失败 | |
| `:123` | `Thinking...` | 思考中 | 与 `AgentRowView:722` 统一 |
| `:642` | `Claude session` | Claude 会话 | 拿不到 cwd 时的兜底名；这里写死 Claude 是对的（只有 Claude 走 JSONL 扫描） |

## 6. 英文本身的一致性问题（与语言无关）

这些即使不做中文也值得收拾，但**不在本轮范围内**，列出来备用：

| 问题 | 位置 | 说明 |
|---|---|---|
| 三串同义空态 | `CompactBarView:17`、`NotchView:190/864/951` | `No agents` ×2 + `No active agents` ×2，应收成一条常量 |
| 完成态重复 | `AgentRowView:143`、`NotchView:247` | 同一句两处 |
| 提问提示两写法 | `PermissionView:318` vs `:609` | 一个说 `for direct answers`、一个说 `in Settings for direct answers` |
| 动词写法不统一 | `AgentManager:1185-1215` | `Read X`（空格）与 `Search: X`（冒号）混用 |
| 死代码里的文案 | `PermissionView:396-455`、`:579-620` | `AskBannerView` / `AskQuestionCard` 无引用 |

## 7. 若将来做中英切换：代价与约束

不是「翻译一遍」而是「加一层取文案的间接 + 一个开关」：

- **不新建 .swift**：文案表放 `AgentStatus.swift` 末尾（非 View，视图和 `AppDelegate` 都能引用）。
  若改用 `.strings` 资源文件则必须动 `project.pbxproj`，与「工程文件手维护」的现状冲突。
- **切换点数量**：本表约 50 处，分布在 6 个文件。
- **测高会变**：卡片高度是渲染镜像量出来的（`ExpandedSizingView`），换语言后文本长度变，
  切语言瞬间窗口高度会跳一次。已有 `didSet` 重测机制能吃住，但要实测确认。
- **开关本身**：一个 `UserDefaults` 键（如 `ui.language`）+ 设置页一行。按你的裁定，
  设置页那部分界面等 UI 稳定后再做，所以这个开关的**外观**也属于押后范围。

## 8. 押后

- `SettingsView.swift` 约 35 行可见字面量：设置页界面等 UI 稳定后再动，文案随之。
- 中文切换本身：**已定押后**，等交互问题收完再做（2026-10-21 裁定）。

## 9. 参考源已有的中文译文（可直接对齐）

原先以为「参考源全英文」，实际它有本地化资源 `coucou/NotchBuddy/Resources/Localizable.xcstrings`
（904 个 key，含 `zh-Hans`）。按钮类已有现成译法，**我们的按钮直接对齐这些，不要另起说法**：

| 英文 | 参考源中文 |
|---|---|
| `Allow` | 允许 |
| `Deny` | 拒绝 |
| `Always` | 始终允许 |
| `Denied` | 已拒绝 |
| `Cancel` | 取消 |
| `Send` | 发送 |

它也印证了 §3 里「Yes/No 译成允许/拒绝」的选择不是拍脑袋。
但它**没有**「等待中」「超时」的中文（那两态在源码里是硬编码英文，没有对应 key），所以状态类文案仍需我们自定。
