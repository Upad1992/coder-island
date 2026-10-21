# 交接说明（截至 2026-10-21 会话）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读一遍，需要时直接引用条目（如「AGENTS.md §7.1 第 1 条」）。
需求与任务清单见 `SRS.md` §13，术语见 `CONTEXT.md`，决策见 `docs/adr/`。
本文件只记录**当前精确位置**和**下一步的落点**，会被整篇重写。

## 1. 现在在哪

- 开发分支 `feat/multi-agent-notch`；`stable` 停在 `232fd06` / tag **`v0.5-trae`**，本会话的提交都还没合并进去
  （历史 tag：`v0.1`→`v0.2-codebuddy`→`v0.3-tabs`→`v0.4-capabilities`→`v0.5-trae`）
- 精确 HEAD 用 `git log -1` 查（本文件自己也是提交，写死哈希必然落后一次）。
  本会话的实质提交是 `0320e4e fix(cards)` 与 `dd5f998 docs(adr)`，之后只有改本文件的提交
- 本会话新增提交（按时间）：
  `4a42789 fix(views)` 文案修复 · `418c5ad docs(spec)` 设计/文案文档 · `73deff6 fix(ax)` 辅助功能按需请求 ·
  `93b1650 feat(hooks)` hook 上报 pid · `c824183 feat(session)` 会话身份 pid 兜底 · `d5cd5c8` 兜底对所有平台生效 ·
  `68d572b fix(session)` pid 歧义时不兜底 · `c78f0c9 feat(ask)` 多选题可勾选并提交 ·
  `0320e4e fix(cards)` 撤卡只认因果证据（同批还有一个 docs 提交：ADR 0006 + 术语 + 本文件）
- **阶段 0–5 完成并验收**；SRS 7.4（`/clear` 后会话身份）已修并经 Claude Code 初测通过；阶段 6（视觉）三项押后，阶段 7（CodeArts）待办
- 工作区干净（除 `.claude/settings.local.json` 是工具自动写的，不属于本项目改动）；**从未 push**
- 本机：macOS 15.8.1、Xcode 16.4、Swift 语言模式 5.0

## 2. 构建与验收回路

```bash
# 构建（必须带证书参数，否则验签身份会退化）
xcodebuild -scheme CoderIsland -configuration Debug -derivedDataPath /tmp/ci-build-signed \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="CoderIsland Dev" DEVELOPMENT_TEAM="" build > /tmp/ci-build.log 2>&1
grep -E "\*\* BUILD (SUCCEEDED|FAILED) \*\*" /tmp/ci-build.log

# 安装（app 在跑时先杀，避免半替换）
# 用 ditto 原地覆盖，不要 rm -rf 后 cp -R：整包删除会让 bundle 身份变新，
# TCC 可能把它当成另一个应用，辅助功能授权就废了（2026-10-21 踩过）
pkill -x "Coder Island"; sleep 1
ditto "/tmp/ci-build-signed/Build/Products/Debug/Coder Island.app" "/Applications/Coder Island.app"
rm -f ~/.coder-island/hook.sock

# 回归测试要在 open 之前跑（此时 app 没在跑，不会顶掉 socket）
timeout 10 "/Applications/Coder Island.app/Contents/MacOS/Coder Island" --run-parser-tests >/dev/null 2>&1
rg "passed, " ~/Library/Logs/CoderIsland/parser-tests.log | tail -1

open -a "/Applications/Coder Island.app"
```

⚠️ **app 正在运行时不要直接跑 `--run-parser-tests`** —— 第二个实例会顶掉 hook socket，
之后所有 hook 静默失败（`Connection refused`）。详见 `AGENTS.md` §7.1 第 1 条。

不新建 .swift 文件（工程文件手维护，加文件要动 `project.pbxproj`）；测试用 `ParserTests.swift`
里的 `LogicTestCase`，不引入 XCTest。

## 3. 调试日志

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 hook 事件（一句话） |
| `~/Library/Logs/CoderIsland/hook-payloads.log` | 权限请求的原始 payload |
| `~/Library/Logs/CoderIsland/status-trace.log` | 会话出现 / 状态迁移 |
| `~/Library/Logs/CoderIsland/parser-tests.log` | 测试结果 |
| `/tmp/coderisland-debug.log` | 每次跳转用的 tty 与 matched/not-found |

排查顺序永远是**先看 ingress 日志尾部**再下结论，因为 hook 脚本失败时是静默 `exit 0`。

## 4. 怎么不靠真实 agent 造出待决请求

验收标签栏要 2 条以上并发请求，没必要真开几个 agent。直接往 socket 写（**每条请求一个独立进程**，
同一进程连续建两条连接会被服务端 `EPIPE` 掉）：

```python
# /tmp/send.py  action payload_json
import json, socket, sys
a, p = sys.argv[1], json.loads(sys.argv[2])
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(1.5)
s.connect("/Users/hezi/.coder-island/hook.sock")
s.sendall(a.encode() + b"\n" + json.dumps(p).encode()); s.shutdown(socket.SHUT_WR)
try: s.recv(8192)
except Exception: pass
s.close()
```

```bash
python3 /tmp/send.py permission    '{"session_id":"fake-1","tool_name":"Bash","tool_input":{"command":"pnpm -r build"},"cwd":"/tmp/coucou"}'
python3 /tmp/send.py permission-cb '{"session_id":"fake-2","tool_name":"Write","tool_input":{"file_path":"/tmp/x/README.md"},"cwd":"/tmp/coder-island"}'
```

- `session_id` 匹配不到真实会话 → 渲染成**孤儿卡**（没有会话行、没有跳回按钮），这是预期
- 不带 `permission_suggestions` → 卡片只有 Yes / No，没有「不再问」，也是预期
- 请求不会自己消失：TTL（默认 120s）到期才清扫，或点掉/取消

**要看到 UI 就用截屏，不要靠猜**：

```bash
screencapture -x -R 400,0,670,560 /tmp/shot.png     # 刘海区域，1470×956 屏
swift -e 'import CoreGraphics; CGWarpMouseCursorPosition(CGPoint(x: 735, y: 6))'   # 悬停展开
```

指针移动**不需要**权限；**合成点击需要**，见 §7 第 1 条。

## 5. 各阶段产物（别重做）

**阶段 1（基础改造）**：TTL 30~300s 滑块（默认 120s，清扫 10s）；`HookInstaller` 写
`settings.json` 前备份 → 写后校验 → 失败回滚；tty 缓存已删，每次跳转现查 `ps -o tty`。

**阶段 2（CodeBuddy）**：`AgentType.codebuddy` + `CodeBuddyPixelChar`；`scanCodeBuddySessions()`；
`HookInstaller` 合并写 `~/.codebuddy/settings.json`（`PermissionRequest` + 3 个事件 hook，故意不挂
`PreToolUse`）；卡片对 CodeBuddy 隐藏「允许且不再问」；跳转走现有 tty 链路，零代码。

**阶段 3（按平台能力开关）**：
- `AgentStatus.swift`：`AgentCapability`（notify / approve / jump）+ `AgentType.capabilities` 静态上限 +
  `AgentCapabilitySettings`（`resolve` 是纯函数便于测试；`isEnabled` 语义 = 平台上限 ∩ 用户偏好，
  所以手改 defaults 也无法给不支持该能力的平台开绿灯）
- 开关存 `UserDefaults`，key 形如 `capability.<agent>.<capability>`；`AppDelegate` 启动时注册默认值
  （不注册的话非 View 代码会读到 false）
- 三个消费点：`HookServer.handleRequest`（notify 关 → 立即回 `{}`，agent 退回原生交互，不阻塞到 TTL）、
  `PermissionView`（approve 关 → 隐藏三行按钮，改为一行说明）、`AgentStatus.jumpToTerminal`
  （jump 关 → 直接 return；三个调用点一次覆盖）
- 设置页 "Per-agent capabilities" 三行，**替换掉了** `monitorClaudeCode` / `monitorCodex` 两个死键
- 能力不支持的开关是 disabled 而不是隐藏，方便横向对比

**阶段 4（排队标签栏）**：
- `NotchView.swift`：`PendingTabItem` / `pendingTabItems(...)` / `PendingTabStrip` / `PendingTabCard`；
  `expandedContentBody` 在 `pendingTabs.count >= 2` 时切标签态；`IslandView.extraTopClearance = 8`
- `NotchWindow.swift`：`selectedPendingRequestId`（带 `didSet` 重新测高）、`pendingSelectionFallback()`、
  `reconcileSelection(preferredFallback:)`、`expirePendingRequest(id:)`；`ExpandedSizingView` 多一个
  `selectedPendingTabId`
- `HookServer.swift` / `AppDelegate.swift`：`onRequestExpired` 回传 `requestId`
- 决策与代价见 `docs/adr/0003-queue-tabs-with-left-fallback.md`（含对窗口层的**唯一一次窄例外**：
  只允许动 view model，不碰窗口几何/层级）

**阶段 5（Trae CN，只做「一轮结束」）**：
- `AgentType.trae` + `capabilities = [.notify, .jump]`；`SettingsView` 的矩阵现在是四行
- `AgentManager.scanTraeSessions()` 每轮读 `snapshot/*/v2/.git/refs/tags/`，
  `before-chat-turn` 有而 `after-chat-turn` 无 → running；`after` 出现 → justFinished，
  `completionMarker = turnId`
- **合并层的 Trae 例外**：允许 `.justFinished → .running`（Trae 无 hook，轮询是唯一真相），
  否则第二轮完成不会响；仍拦截「已确认 marker 复活」
- 项目名：`sessionId → sessionLocalProjectId`（来自 `logs/<run>/window1/renderer.log` 的
  `[Handoff] stage=entry_state_evaluated payload=`）→ `sandbox/<projectId>.json` 的 workspace；
  任一级缺失降级成 `Trae`
- 窗口：running 只在 30 分钟内有活动时显示；结束后 10 分钟从列表移除
- 跳回零代码（`terminalApp = "Trae CN"` 走通用 activate）；图标暂借 CodeBuddy 像素角色 + 品牌紫染色
- **未做**：Trae 的 AskUserQuestion 等用户时抓不到（ADR 0004 已写明），原位审批不存在
- 取舍与边界全在 `docs/adr/0004-trae-cn-completion-only.md`

## 6. 已知缺口（别当 bug 重报）

- **SRS 7.3**：卡片不支持 Claude 的「Yes, and switch to auto mode」
- **SRS 7.4**：同目录多 agent 且其中一个 `/clear` 后，hook 的新 session_id 找不到会话对象 → 孤儿卡
- CodeBuddy 不支持规则持久化，卡片对它隐藏「允许且不再问」——平台限制
- 真 Esc 键做不了：面板不是 key window
- **同一会话并发两条请求时只有一条进标签栏**：`SessionCard` 仍取数组 `.first`，第二条要等前一条处理完
- **Claude Code 的 `PermissionRequest` 不带 `tool_use_id`**（实测 14 条 payload + 运行时构造点），
  所以「对应工具调用完成即撤卡」这条对它不生效；它的卡只能靠 TTL 或对端死亡收场。ADR 0006 记了
  两条可走的近似路径，以及为什么暂时不走
- **用户在终端里点拒绝时没有信号**：工具不执行 → 没有 `PostToolUse` → 卡等到 TTL
- **按 Esc 中断后卡片会滞留到 TTL**：实测 CLI 的 `interrupt` 分支**不杀** hook 子进程，
  那条 socket 仍活着，我们无从得知 turn 已放弃
- **提问卡只认答复与 TTL**：`peer-gone` 对它不成立（实测 18 秒误撤，见 ADR 0006）。
  代价是提问期间用户关掉终端后，卡会留到 TTL
- **`ask` 动作的来源存疑**：2026-10-21 一次提问走的是 `ask` 分支，但转录在
  `~/.claude/projects/` 下（Claude 会话），用户却说是 CodeBuddy 发起的；
  而 CodeBuddy 的 `~/.codebuddy/settings.json` 里 `PermissionRequest` 只挂了 `permission-cb`，
  二进制里也不引用 `~/.claude/settings.json`。至今没有解释
- **活会话被套上死会话的对话文件**：**已修（`59e93b2` → `b35600e`）**。
  成因：`/clear` 后 session file 仍带旧 id，代码用「该目录里最新的 jsonl」当新会话，
  而死进程留下的转录往往最新，于是活进程的行显示的是别人的对话——包括一条永远没有结果的
  AskUserQuestion，看起来像「行一直挂着不消失」。
  最终修法：**删掉这个猜测**。会话 id 只认 hook 上报的 `(conversationId, $PPID)`
  （持久化在 `~/.coder-island/cache/conversation-owners.json`，带时间戳，同一 pid 取最后一次），
  没有上报就用 session file 里的 id。代价：hooks 未安装/未触发的会话在 `/clear` 之后
  行 id 不会自动跟随，但卡片路径本来就依赖 hooks，可接受。
- **标签栏 ≥6 条时横向滚动未验证**：溢出切边已验证，滚动手势本身没测成（详见 §7 第 1 条）
- **Trae 的「等用户回答」抓不到**：AskUserQuestion 抛出时 turn 已闭合，看起来与「已完成」一样，
  所以卡片文案必须中性（「这一轮结束了」），不能写「已完成」
- **`TODO(trae)` 共 7 处**（`NotchView` 3 / `SettingsView` 2 / `AgentRowView` 2），等阶段 6 定稿配色后
  再换专用像素角色，否则要返工

## 7. 已踩过的坑（durable）

1. **`swift` 临时二进制跑合成点击无效**：`AXIsProcessTrusted()` 在那个子进程里恒为 `false`，
   TCC 把权限归给临时编译产物（路径每次都变），而不是宿主 iTerm。改 `osascript` 也不行——
   它带苹果签名，被当成独立客户端，报 `-25211 osascript is not allowed assistive access`。
   **结论：合成点击这条路不通，交互验收交给用户手点**；移动指针（`CGWarpMouseCursorPosition`）不受影响。
2. **ardot MCP 不支持原型连线**：给节点写 `reactions` 返回 `updated: {}`，静默丢弃。交互只能用并列状态帧表达。
3. **`Text` 上的 `.frame(maxWidth:)` 在横向 `ScrollView` 里会取满上限**：标签因此全部等宽并提前溢出。
   改成按内容 hug + 字符串层面截断（16 字符）。
4. **低透明度白叠黑会被 macOS 15 合成器吃掉**：9–12% 在小面积上直接光栅化成全透明。
   小面积填充一律写显式 RGB（见 `TagBadge.swift` 的注释）。
5. **合成请求必须一条一个进程**：同一进程连续两条连接，第二条 `sendall` 抛 `BrokenPipeError`。
6. **工作流的 `parallel`/`pipeline` 单次最多 50 项**：超了直接抛 `parallel: too many items (155); max is 50`，
   **整轮无产出**（不是截断，是全废）。一条一条 `agent()` 的批量核对要先按 50 分块。
   2026-10-21 因此白跑 46 分钟。
7. **辅助功能每次重建后重新弹窗，且一次打包会弹两次**：签名身份其实是稳定的
   （DR = `identifier + certificate leaf`，`codesign --verify` 通过），所以不是重签导致。
   真正的原因是「启动时无条件请求」（旧 `AppDelegate.requestAccessibilityPermissionIfNeeded`），
   叠加两件事：① 安装用 `rm -rf` + `cp -R` 换掉了 bundle 身份，TCC 视为新应用；
   ② `--run-parser-tests` 的测试实例也是完整 app，同样会请求一次。
   现已改成**按需请求**（只在跳 Warp / Ghostty 时，见 `AgentStatus.swift` 的
   `requestAccessibilityForTabMatchingIfNeeded`），安装也改成 `ditto` 原地覆盖。
   2026-10-21 实机确认：重装后启动不再弹窗（用户复述「这次确实没有」）。
   注意：**iTerm2 / Terminal 走 AppleScript，根本不需要这个权限**。

## 8. 下一步：任务队列（按顺序）

**新会话从这里接手。** 上一轮的产物都已提交、app 已装最新构建。按下面顺序做，不要跳：

| # | 任务 | 状态 | 关键点 |
|---|---|---|---|
| 1 | **修「无关事件撤卡」** | ✅ 已修（`0320e4e`），真机验收见 §8.0 末尾 | 已改为按 `tool_use_id` 精确匹配 + 对端死亡 + TTL |
| 2 | 多选卡点击验收 | ⬜ 待用户手点 | 合成点击被 TCC 挡，只能用户点 |
| 3 | Claude Code `/clear` 验收 | 🟡 用户初测通过（「没问题好像」），待正式确认一遍 | 复述见 §8.1 |
| 4 | CodeBuddy `/clear` 验收 | ⬜ 可选 | 至今没有证据表明它会出现同样的身份错配 |
| 5 | 阶段 7.1：CodeArts CLI 调研 | ⬜ | 纯只读，不需要用户 |
| 6 | 用户提出的交互问题 | 🟡 已有两条具体项：SRS 6.4（权限卡 × 的语义）、6.5（只读提问卡的视觉区分） | 视觉改动全部押后到这里 |
| 7 | CodeBuddy 提问卡改用 `PreToolUse` 作来源 | ⬜ 下一轮 | 它带 `tool_input.questions` 与 `tool_use_id`，可省掉读转录、并能按 id 精确撤卡；注意 `~/.codebuddy/settings.json` 里还留着一条我们早前写入的 `PreToolUse` matcher `AskUserQuestion`，改用它就别删 |

### 8.0 已修：无关事件撤掉待决卡片

**原现象**：多选提问卡出现 4 秒后自己消失。成因是 `AgentManager` 把
`PostToolUse` / `PostToolUseFailure` / `Stop` / `StopFailure` / `UserPromptSubmit`
一律当作「用户已在终端答完」，按**会话**撤掉全部卡片。

**修法**（决策与全部实测证据见 `docs/adr/0006-retire-cards-on-causal-evidence-only.md`）：
卡片只在四类证据下结束——用户答复、TTL、该卡对应的工具调用完成（`tool_use_id` 精确相同）、
或对端进程消失（`getsockopt(LOCAL_PEERPID)` 返回 `ENOTCONN`）。所有不以答复结束的路径收敛到
`HookServer.retire(requestId:reason:)`：移除表项 → 释放连接 → 撤卡 → 往 `hook-ingress.log`
写一行 `Retire ... reason=ttl|peer-gone|tool-completed|dismissed`。
`onSessionPromptsResolved` 与 `dismissPendingsForResolvedSession` 已删除。

**合成请求即可验证的部分（已验，2026-10-21）**：

| 场景 | 期望 | 实测 |
|---|---|---|
| 发送进程退出（对端消失） | 10s 内 `reason=peer-gone` | ✅ age=4s |
| 事件 `tool_use_id` 与卡片相同 | `reason=tool-completed` | ✅ |
| 事件 `tool_use_id` 不同 | 不撤 | ✅ |
| 事件无 id（`Stop` / `UserPromptSubmit`） | 不撤 | ✅ |

**仍需你手点/真机（一次做完）**：

1. ~~Claude Code 里造并行工具调用~~ → **已验（2026-10-21，混合法）**。见
   `docs/acceptance-parallel-card.md` §4「已完成记录」：合成卡挂真实 sid，真实 `PostToolUse(Read)`
   到达后卡片仍在，两张截图均在。注意它覆盖的是「卡片带 `tool_use_id`」那条分支（真实场景里
   只有 CodeBuddy 带），**不等于 Claude 侧也能被精确撤卡**。
2. **真实双调用并发**：SKIP。本机 `permissions.defaultMode=auto`，长命令被直接放行，
   造不出「一个被门挡、另一个在跑」。要验需先切回默认权限模式，代价是可能两条同时弹权限
   （那时按 §3 应判「无法构造」）。
3. **关终端后卡片 ≤10s 消失**：**已验（2026-10-21）**。`13:57:06 AskUserQuestion` 造卡 →
   关掉终端 → `13:57:32 Retire id=71626FA4 reason=peer-gone age=25s`。卡片撤掉，机制成立。
   注意 `age` 是从建卡算起，不是从关窗算起。
   **但它暴露了一个独立问题**：那个会话的**行**还留在列表里（紧凑条上的橙色图标），状态停在
   `Waiting for answer`。根因见 §6「活会话被套上死会话的对话文件」。
4. **CodeBuddy 的同等并发测试**：押后到日常使用中观察。真实使用里遇到「另一个调用完成时
   卡还在」就记一笔；若卡被撤了，取 `hook-ingress.log` 当时的 `Retire` 行。
5. ~~探针：卡片挂着时终端里有无原生对话框~~ → **已验：有，两者同时存在**（ADR 0006
   「平台不对称」末尾，含日志证据）。

**TTL 到期路径已实测（2026-10-21）**：`pendingRequestTTLSeconds` 本机是 **300**（不是默认 120）。
造一张卡并保持连接不动，`13:25:48 → 13:30:52` 出现 `Retire ... reason=ttl age=303s`，
与「TTL 300 + 清扫器 10 秒一拍」吻合。四条撤卡路径至此都有真机证据：
`dismissed` / `peer-gone` / `tool-completed` / `ttl`。

### 8.1 Claude Code `/clear` 验收复述

两个 Claude Code 在同一项目目录，其中一个 `/clear` 后触发权限请求：卡片仍落在它自己那一行，
跳回正确，另一个 tab 的请求没有串台。用户 2026-10-21 初测通过。

**2026-10-21 会话的裁定（重要，别按旧计划直接动手）**：

- **视觉改动全部押后。** 用户明确：不追求「接近参考仓库」，外圆角/色晕/胶囊按钮/字重
  等一律等他用一段时间、指出哪里难用之后再说。**毛玻璃不做**（参考源本身是纯黑不透明）。
- **中英切换押后。** UI 需要能切中文（专有名词保持英文），但时机定在「交互问题收完之后」——
  切换会改变卡片文本宽度、触发测高变化，与观察交互问题互相干扰。
- **设置页开关的界面也押后**（逻辑不动，阶段 3 的开关本身已验收）。
- **探索参考仓库不在本会话做**：改用一段自包含提示词，由用户在独立会话执行后贴回结果。
  提示词模板见 `docs/adr/0005-delegate-reference-repo-exploration.md` 附录 A。

已产出并已提交（`418c5ad`）：

| 文件 | 内容 |
|---|---|
| `docs/design-spec.md` | 从 coucou 提取的 8 维设计参数 + 逐条核对记录。**仅供将来参考，不是待办** |
| `docs/copy-zh.md` | 英文现状 + 中文备选 + 术语规则 + 英文一致性问题清单。加切换时直接取用 |

`design-spec.md` 里的关键事实（免得下次重查）：参考源面板是 `Color.black` 不透明 + 卡片底部
径向色晕（`#141518` 底、圆角 20、描边 white 0.035）；展开与收起是两条曲线
（`spring(0.5, 0.72)` / `timingCurve(0.45,0,0.2,1,0.34)`）；卡片上**没有**项目路径，只有项目名 + 8pt 色点。

**本会话唯一落地的代码改动**（已提交 `4a42789`，并已装到 `/Applications`）：

- `NotchView.swift` 空态文案 `Start Claude Code or Codex CLI` → `Start an agent`（两处），
  原文案只提两个平台，实际支持四个
- `PermissionView.swift` 死代码里的 `Claude's Question` → 中性 `Question` / 按平台取名
  （`AskBannerView`、`AskQuestionCard` 全仓无引用，真正渲染的是 `AskCardSwiftUI`，它没有「谁在问」标题行）

阶段 6.2 若重新启动：**边界不变**——只动视图层 `clipShape`，一旦必须改 `NotchWindow.swift`
的几何就先问用户，不要自行套用 ADR 0003 的窄例外。

阶段 7（CodeArts CLI）仍在待办：机器上装的是 `CodeArts Agent.app`（GUI），`codearts` 是个带
AK/SK 的 shell function；调研性质与阶段 5.1 同构。

## 9. 环境状态（用户机器）

- `~/.codebuddy/settings.json`：我们的 4 条 hook + 用户自己的 bark 3 条，并存无重复
- 原始备份：`/tmp/codebuddy-backups/20261020-224926/settings.json`（`/tmp` 重启即失效）
- 已安装的 app = `0320e4e` 的构建（原地 `ditto` 覆盖），正在运行；回归 **51/51**（新增 4 条撤卡判定用例）
- 装完后实测 hook 链路正常：`hook-ingress.log` 尾部有安装后的 `PermissionRequest` 与 `PostToolUse` 记录
- 辅助功能已授权给 iTerm（与合成点击无关，见 §7 第 1 条）
