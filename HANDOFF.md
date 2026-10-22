# 交接说明（截至 2026-10-21 深夜会话）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读一遍，需要时直接引用条目（如「AGENTS.md §7.1 第 1 条」）。
需求与任务清单见 `SRS.md` §13，术语见 `CONTEXT.md`，卡片动作对照见 `docs/card-actions.md`，
决策见 `docs/adr/`。本文件只记录**当前精确位置**和**下一步的落点**，会被整篇重写。

## 1. 现在在哪

- 开发分支 `feat/multi-agent-notch`；`stable` 停在 `232fd06` / tag **`v0.5-trae`**，今天的提交都没合并进去
  （历史 tag：`v0.1`→`v0.2-codebuddy`→`v0.3-tabs`→`v0.4-capabilities`→`v0.5-trae`）
- 精确 HEAD 用 `git log -1` 查（本文件自己也是提交，写死哈希必然落后一次）
- **阶段 0–5 完成并验收**。今天这一轮修了三件事，都是同一个病根——**拿间接证据当直接证据**：
  1. 撤卡模型（`0320e4e`）：卡片只在「用户答复 / TTL / 该卡对应的工具调用完成 / 对端进程消失」时结束
  2. 会话 id（`b35600e`）：删掉「取目录里最新转录」的猜测，只认 hook 上报的 `(conversationId, $PPID)`
  3. CodeBuddy 提问卡（`4223d96`）：从 `Notification` 发现提问，卡片**只读**（能看能跳回，不能作答）
- 回归 **56/56**（原 54 + `questionFields` 两条）；app 已装并被使用验证；工作区干净（除 `.claude/settings.local.json`，工具自动写的）
- **2026-10-22 本轮**：队列 #8、#1、#2、#3、#4、#7 完成并提交；#5 判定「不可构造」后关闭（见 §8）；
  #6 仍押后。本轮还误杀过用户的一个 TyporaLinux 会话，教训见 §7 第 15 条
- **从未 push**，也从未 tag / merge

## 2. 构建与验收回路

```bash
# 构建（必须带证书参数，否则验签身份会退化）
xcodebuild -scheme CoderIsland -configuration Debug -derivedDataPath /tmp/ci-build-signed \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="CoderIsland Dev" DEVELOPMENT_TEAM="" build > /tmp/ci-build.log 2>&1
grep -E "\*\* BUILD (SUCCEEDED|FAILED) \*\*" /tmp/ci-build.log     # 不要用 tail 的退出码判断

# 安装（app 在跑时先杀；用 ditto 原地覆盖，不要 rm -rf 后 cp -R——整包删除会让 TCC 视其为新应用）
pkill -x "Coder Island"; sleep 1
ditto "/tmp/ci-build-signed/Build/Products/Debug/Coder Island.app" "/Applications/Coder Island.app"
rm -f ~/.coder-island/hook.sock

# 回归测试要在 open 之前跑（此时 app 没在跑，不会顶掉 socket）
timeout 15 "/Applications/Coder Island.app/Contents/MacOS/Coder Island" --run-parser-tests >/dev/null 2>&1
rg "passed, " ~/Library/Logs/CoderIsland/parser-tests.log | tail -1     # 期望 56/56

open -a "/Applications/Coder Island.app"
```

⚠️ **app 正在运行时不要跑 `--run-parser-tests`** —— 第二个实例会顶掉 hook socket，
之后所有 hook 静默失败（`Connection refused`）。详见 `AGENTS.md` §7.1 第 1 条。

不新建 .swift 文件（工程文件手维护）；测试用 `ParserTests.swift` 的 `LogicTestCase`，不引入 XCTest。
逻辑尽量抽成纯函数再测（例：`HookServer.eventCompletesPendingRequest`、
`AgentManager.conversationForPid`、`HookServer.expiredRequestIDs`）。

## 3. 调试日志

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 hook 事件一行；撤卡写 `Retire id=… reason=ttl\|peer-gone\|tool-completed\|dismissed age=…`，卡片被点击作答写 `Answer id=… sid=… decision=allow\|allow-always\|deny\|answer\|cancel age=…` |
| `~/Library/Logs/CoderIsland/hook-payloads.log` | 完整 payload。目前 dump：`/permission`、`/Notification`、`/PreToolUse` |
| `~/Library/Logs/CoderIsland/status-trace.log` | 会话出现 / 状态迁移 / 解析器判定 |
| `~/Library/Logs/CoderIsland/parser-tests.log` | 测试结果 |
| `/tmp/coderisland-debug.log` | 每次跳转用的 tty 与 matched/not-found |

排查顺序永远是**先看 ingress 日志尾部**再下结论，因为 hook 脚本失败时是静默 `exit 0`。
⚠️ **卡片按钮的「答复」不写日志** —— 只有作废（retire）写。想证明「卡没被撤」，日志不够，要配截图。

## 4. 怎么不靠真实 agent 造出待决请求

两条脚本（`/tmp` 重启即失效，需要时按下面内容重建）。**每条请求一个独立进程**，
同一进程连续建两条连接会被服务端 `EPIPE` 掉。

```python
# /tmp/send.py  action payload_json   —— 发完就退出（可用于验证 peer-gone）
import json, socket, sys
a, p = sys.argv[1], json.loads(sys.argv[2])
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(1.5)
s.connect("/Users/hezi/.coder-island/hook.sock")
s.sendall(a.encode() + b"\n" + json.dumps(p).encode()); s.shutdown(socket.SHUT_WR)
try: s.recv(8192)
except Exception: pass
s.close()
```

```python
# /tmp/send_hold.py  action payload_json 存活秒数   —— 保持连接（用于验证不撤 / 等 TTL）
import json, socket, sys, time
a, p, hold = sys.argv[1], json.loads(sys.argv[2]), float(sys.argv[3])
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(hold + 5)
s.connect("/Users/hezi/.coder-island/hook.sock")
s.sendall(a.encode() + b"\n" + json.dumps(p).encode()); s.shutdown(socket.SHUT_WR)
try: s.recv(8192)
except Exception: pass
time.sleep(hold)
s.close()
```

action 可以带 pid：`"event 83862"` 会让 `canonicalSessionId` 记下归属映射。

```bash
python3 /tmp/send.py permission '{"session_id":"fake-1","tool_name":"Bash","tool_input":{"command":"ls"},"cwd":"/tmp"}'
python3 /tmp/send.py ask '{"session_id":"fake-2","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Q?","header":"H","options":[{"label":"A"}]}]}}'
# 合成提问卡 / 通知卡：
python3 /tmp/send.py event '{"session_id":"<真实sid>","hook_event_name":"Notification","notification_type":"permission_prompt","message":"needs your permission to use AskUserQuestion","transcript_path":"<真实jsonl>"}'
```

- `session_id` 匹配不到真实会话 → 渲染成**孤儿卡**（没有会话行、没有跳回按钮），这是预期
- 请求不会自己消失：TTL（本机设的 **300 秒**）到期才清扫，或点掉/取消
- **要看到 UI 就用截屏**：`screencapture -x -R 560,0,900,500 /tmp/shot.png`（2560×1664，槽位在顶部居中）
- 移动指针不需要权限：`swift -e 'import CoreGraphics; CGWarpMouseCursorPosition(CGPoint(x: 1280, y: 6))'`；
  **合成点击需要权限且实际不可用**，交互验收交给用户手点

## 5. 各阶段产物（别重做）

**阶段 1（基础改造）**：TTL 滑块（默认 120，本机设成 300）；`HookInstaller` 写 `settings.json`
前备份 → 写后校验 → 失败回滚；tty 每次跳转现查 `ps -o tty`。

**阶段 2（CodeBuddy）**：`AgentType.codebuddy` + 像素角色；`scanCodeBuddySessions()`；
`HookInstaller` 合并写 `~/.codebuddy/settings.json`（`PermissionRequest` + 事件 hook）。

**阶段 3（按平台能力开关）**：`AgentCapability`（notify / approve / jump）、`AgentType.capabilities`
静态上限、`AgentCapabilitySettings.resolve` 纯函数；开关存 `UserDefaults`（key 形如
`capability.<agent>.<capability>`）；三个消费点：`HookServer.handleRequest`、`PermissionView`、
`AgentStatus.jumpToTerminal`。

**阶段 4（排队标签栏）**：`PendingTabItem` / `PendingTabStrip` / `PendingTabCard`；
`selectedPendingRequestId` + `reconcileSelection` + `expirePendingRequest(id:)`；
决策见 `docs/adr/0003-queue-tabs-with-left-fallback.md`（含对窗口层的唯一一次窄例外）。

**阶段 5（Trae CN，只做「一轮结束」）**：轮询 `snapshot/*/v2/.git/refs/tags/`；能力只有
notify + jump；取舍见 `docs/adr/0004-trae-cn-completion-only.md`。

**2026-10-21 本轮（撤卡与会话身份）**：

- `HookServer.retire(requestId:reason:)` 是唯一的「不作答结束」路径：移除表项 → 释放连接 →
  撤卡 → 写 `Retire` 日志。`reason` ∈ `ttl` / `peer-gone` / `tool-completed` / `dismissed`
- `HookServerSocket.Peer`：accept 后取 `LOCAL_PEERPID`，对端死掉时 `getsockopt` 返回 `ENOTCONN`
- 事件撤卡只认 `tool_use_id` 精确相同（`eventCompletesPendingRequest` 纯函数）；
  **提问卡不认 `peer-gone`**（实测误撤，见 ADR 0006）
- `AgentManager.conversationForPid`：会话 id 只认 hook 上报过的对话，映射持久化在
  `~/.coder-island/cache/conversation-owners.json`（带时间戳，同一 pid 取最后一次）
- CodeBuddy 提问卡：`Notification` + `notification_type=permission_prompt` + message 含
  `AskUserQuestion` → `noticeCards`（不进 `pendingRequests`，因为没有连接）→ 只读卡；
  撤卡靠 `PostToolUse(AskUserQuestion)` 或 TTL
- `AskRequest.readOnly` + `AskCardSwiftUI.terminalHint`：只读卡不显示 ×，提示「在终端回答」
- 阻塞型 hook 的 `timeout` 300 → 600（必须长于 TTL 上限）

**2026-10-22 本轮（答复日志 + 提问卡来源）**：

- **队列 #8**：新增 `HookServer.traceAnswer`，`respondToPermission` / `respondToAsk` / `cancelAsk`
  三处作答都写一行 `Answer …`。此前只有作废写日志，「卡为什么消失」有一半是空白
- **队列 #1**：CodeBuddy 提问卡改由 `PreToolUse` 生成
  - 新增 `coder-island-cb-event` 启动器，发 `event-cb` 动作；**平台身份来自 action 行，不猜 payload**
    （Claude 也挂 `PreToolUse`，靠字段推断会把它的提问变成重复的只读卡）
  - `HookInstaller` 为 CodeBuddy 只写一条 matcher=`AskUserQuestion` 的 `PreToolUse`，替换掉早前指向
    `coder-island-event` 的遗留条目；用户自己的 bark 条目原样保留
  - `HookServer.QuestionFields` + `questionFields(from:)` 统一解析（`ask` 分支、`PreToolUse`、
    转录兜底三处共用）；`NoticeCard.toolUseId` 让撤卡按 `tool_use_id` 精确匹配，
    无 id 的兜底卡才退回按会话撤
  - `Notification` 路径保留为兜底（payload 不带 `questions` 或条目缺失时仍能出卡）
- **队列 #2–#4（一次性改同一处样式）**
  - `AskCardSwiftUI.onOpenTerminal`：只读卡整卡可点（跳回终端），选项改用 `ReadOnlyOptionRow`
    （无序号、无 hover、显式 RGB 底色）
  - 权限卡 `×` 的 tooltip 按 `PermissionOrigin` 分叉，不再用同一句话描述两种后果
  - `NotchWindowViewModel.retiringRequestIds` + `retireFadeDuration = 0.45`：作废的卡先变暗并显示
    「Closed」角标再移除；**作答仍是立即移除**，淡出只用于用户没触发的那种结束

## 6. 已知缺口（别当 bug 重报）

- **SRS 7.3**：卡片不支持 Claude 的「Yes, and switch to auto mode」
- **CodeBuddy 的提问卡只读**：能看、能跳回，不能作答 —— 该平台没有回传通道（不走 PermissionRequest）
- **Claude 的权限对话框与我们的卡同时存在**：在终端答完后卡片无法关联回那次调用（它的
  `PermissionRequest` 不带 `tool_use_id`），会滞留到 TTL
- **按 Esc 中断后卡片滞留到 TTL**：hook 子进程不会被杀，我们无从得知 turn 已放弃
- **用户在终端里点拒绝**：工具不执行 → 没有 `PostToolUse` → 卡等 TTL
- **同一会话并发两条请求时只有一条进标签栏**：`SessionCard` 仍取数组 `.first`。
  注（2026-10-22）：CodeBuddy 同批工具调用串行，这个场景在它上面可能**永远触发不了**；
  Claude 是否并行尚未验，别按「已确认」对待
- **标签栏 ≥6 条时横向滚动未验证**：溢出切边已验证，滚动手势没测成
- **Trae 的「等用户回答」抓不到**：卡片文案必须中性（「这一轮结束了」）
- **`TODO(trae)` 共 7 处**，等阶段 6 定稿配色后再换专用像素角色
- **`ask` 动作的来源存疑**：2026-10-21 有一次提问走 `ask` 分支，转录在 `~/.claude` 下（Claude 会话），
  用户却说是 CodeBuddy；CodeBuddy 的 settings 只挂 `permission-cb`，二进制也不引用
  `~/.claude/settings.json`。至今没有解释

## 7. 已踩过的坑（durable）

1. **`swift` 临时二进制跑合成点击无效**：`AXIsProcessTrusted()` 在子进程里恒为 false，TCC 把权限
   归给临时产物（路径每次变）。`osascript` 也被当成独立客户端拒绝（`-25211`）。
   **结论：合成点击这条路不通，交互验收交给用户手点**；移动指针不受影响。
2. **ardot MCP 不支持原型连线**：写 `reactions` 返回 `updated: {}`，静默丢弃。
3. **`Text` 上的 `.frame(maxWidth:)` 在横向 `ScrollView` 里取满上限**：改成按内容 hug + 字符串截断。
4. **低透明度白叠黑会被合成器吃掉**：小面积填充一律写显式 RGB。
5. **合成请求必须一条一个进程**：同一进程连续两条连接，第二条 `sendall` 抛 `BrokenPipeError`。
6. **工作流的 `parallel`/`pipeline` 单次最多 50 项**：超了整轮无产出。
7. **辅助功能授权**：已改成按需请求（只在跳 Warp / Ghostty 时），安装用 `ditto` 原地覆盖。
   iTerm2 / Terminal 走 AppleScript，**不需要**这个权限。
8. **判断某个 hook 到底会不会触发之前，先确认它真的装进了 settings**（2026-10-21 栽在这）：
   当时断言「`PreToolUse` + matcher `AskUserQuestion` 从不触发」，实际是那条 hook 还没被写入。
   事后实测它**会**触发，而且带完整 `tool_input` 与 `tool_use_id`。
9. **别用「目录里最新的转录」猜会话 id**（已删，别加回来）：死进程留下的文件永远最新，
   会把活会话的行套成别人的对话，显示一条永远没有结果的提问。
10. **`Retire` 只记录「作废」**：用户点按钮答复不写日志。想证明卡片没被撤，必须日志 + 截图。
11. **同一个 `×` 在权限卡与提问卡上语义不同**（撤回 vs 拒绝），在 Claude 与 CodeBuddy 上后果也不同
    —— 完整对照见 `docs/card-actions.md`，改这块之前先读它。
12. **`trustedDirectories` 里的项目不会弹权限卡**（2026-10-22 实测）：本仓库在该列表里（`~/.codebuddy/settings.json`），
    同一批发 `git log` + `git status` 都直接执行，日志只有 `PostToolUse`、没有任何 `PermissionRequest`。
    要造待决请求必须换目录。注意**信任对话框本身不会关掉询问**（`/private/tmp/ci-probe` 加进列表后仍弹卡），
    所以本仓库不弹卡另有原因，仍未查明。
13. **同一批工具调用是串行的**（2026-10-22 实测）：`touch` + `git status` 同批发出，`touch` 被卡挡住的 99 秒里
    `git status` 一次 `PostToolUse` 都没有，作答后两者才顺序完成。**别把「两条 `PostToolUse` 同一秒」当并行证据**
    ——日志只到秒。
14. **嵌套/无头 `codebuddy` 的两个坑**（2026-10-22 实测）：
    - `-p` 模式**不询问权限**，直接 deny，日志里没有 `PermissionRequest`（模型原话「non-interactive mode 无法提示授权」）
    - 嵌套交互式实例必须显式 `--port`，否则与父会话的固定端口冲突（`Failed to start server. Is port … in use?`）
15. **不要凭「看起来像自己留下的孤儿」就杀 `codebuddy` 进程**（2026-10-22 教训，代价是杀了用户的任务）：
    当时把 pid 3863 当成 `-p` 试验的残留杀掉，实际上是用户在 `~/Workspace/Github/TyporaLinux` 的
    活跃会话（`01a16102-0b9a-7f9d-ab99-4ed4663851a1`），其 transcript 恰好在被杀那一刻停止。
    两个当时就摆在眼前、被我忽略的判据：**启动时间 08:26:29 早于我的试验 08:28:45**、**父进程是用户
    10-21 19:25 起的交互 zsh**（不是 Bash 工具起的临时 shell）。
    规则：kill 之前先 `ps -o pid,ppid,lstart` 核对启动时间与父进程；对不上就**问**，不要靠叙事自洽。

## 8. 下一步：任务队列

**新会话从这里接手。** 上一轮的产物都已提交、app 已装最新构建。

**仍然有效的裁定（2026-10-21）**：视觉/样式改动一律押后到「用户用一段时间、指出哪里难用」
之后再做——注意这条只覆盖**不影响交互**的样式（圆角、色晕、字重、毛玻璃不做，参考源本身纯黑
不透明）；**功能缺失导致的「看不见 / 点了没反应」算 bug，不在押后范围**。
中英切换、设置页开关的界面也押后。设计参数见 `docs/design-spec.md`（仅供将来参考，不是待办），
中文文案备选见 `docs/copy-zh.md`，参考仓库的探索走 `docs/adr/0005` 附录 A 的自包含提示词。

**验收默认用 CodeBuddy**（2026-10-22，`docs/adr/0007`）：同一场景两边都能造时先跑 CodeBuddy
（它带 `tool_use_id`、不用改配置就弹框）；只有 Claude 独有的分支（nil id、可作答提问卡、
原生对话框并存、`permission_suggestions` 的 Claude 形状）才切过去，并在验收记录里写明原因。

| # | 任务 | 状态 | 关键点 |
|---|---|---|---|
| 1 | **CodeBuddy 提问卡改用 `PreToolUse` 作来源** | ✅ 2026-10-22 | 已改为 `event-cb` + `QuestionFields`；合成事件验证过建卡与按 `tool_use_id` 精确撤卡，**真实链路待下一次 CodeBuddy 提问时确认** |
| 2 | SRS 6.5：只读提问卡与可作答卡视觉区分 | ✅ 2026-10-22 | 走「整卡一个动作」：只读卡选项无序号、无 hover、整卡点=跳回终端；截图已验 |
| 3 | SRS 6.4：权限卡 `×` 的语义与外观 | ✅ 2026-10-22 | tooltip 按平台分叉：Claude 说「只是隐藏，终端那份还开着」，CodeBuddy 说「关掉后终端才弹」 |
| 4 | SRS 6.3：作废时的轻量反馈 | ✅ 2026-10-22 | `retiringRequestIds` + 0.45s：变暗 + 右上「Closed」角标后移除；截图只抓到变暗那一帧，角标与它同一个 modifier |
| 5 | 真实双调用并发验收 | ✅ 关闭（不可构造） | 2026-10-22 实测：卡挂起 99 秒期间，同批的 `git status` **没有任何事件**；作答后两者才顺序完成 —— CodeBuddy 同批工具调用串行，「一个被门挡、另一个在跑」造不出来。现有覆盖：`eventCompletesPendingRequest` 四条单测（同 id 撤 / 不同 id 不撤 / 事件无 id 不撤 / 卡无 id 不撤）+ 两张卡各按自己的 id 撤的合成实测。**重开条件**：某平台确认同批调用并行（Claude 未验）时再回来做 |
| 6 | CodeBuddy 同等并发测试 | 🟡 押后 | 等日常使用中自然遇到 |
| 7 | 阶段 7：CodeArts CLI 调研 | ✅ 2026-10-22 | 结论：opencode 分支，插件钩子里有 `permission.ask`（可作答）；代价是往插件目录放 JS，且仍缺两项探针。见 `docs/codearts-investigation.md` |
| 8 | 给「答复」也写一行日志 | ✅ 2026-10-22 | 已在**真实卡**上确认：`Answer id=AB14471D sid=01a16105 decision=allow age=99s`，紧随 `PostToolUse` 与 `Stop` |

做 2–4 时一起看，避免三次改同一处样式。

## 9. 环境状态（用户机器）

- `~/.codebuddy/settings.json`：我们的 hooks + 用户自己的 bark 脚本并存。其中 `Notification` 与
  `PreToolUse` 各有一条我们的 entry；`PreToolUse` 那条是 matcher=`AskUserQuestion`、指向
  `~/.coder-island/hooks/coder-island-cb-event`（2026-10-22 起由安装器维护，旧的指向
  `coder-island-event` 的条目已被替换）
- 备份：`/tmp/codebuddy-backups/20261022-072848/`（含 `codebuddy-settings.json`、
  `claude-settings.json`、本轮安装前的 `Coder Island.app`，`/tmp` 重启即失效）
- `~/.claude/settings.json`：`PermissionRequest` 拆分两个 matcher（`AskUserQuestion` → ask 脚本，
  其余工具 → permission 脚本），事件 relay 挂在 6 个生命周期事件上
- TTL 用户设置 = **300 秒**（`defaults read com.coderisland.app pendingRequestTTLSeconds`），
  所以 `reason=ttl` 在造卡后约 300–310 秒出现
- 屏幕 2560×1664、缩放后 1920×1080；刘海槽位在顶部居中
- 辅助功能已授权给 iTerm（与合成点击无关，见 §7 第 1 条）
