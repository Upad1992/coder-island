# 交接说明（截至 2026-10-21 会话结束）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读一遍，需要时直接引用条目（如「AGENTS.md §7.1 第 1 条」）。
需求与任务清单见 `SRS.md` §13，术语见 `CONTEXT.md`，决策见 `docs/adr/`。
本文件只记录**当前精确位置**和**下一步的落点**，会被整篇重写。

## 1. 现在在哪

- 开发分支 `feat/multi-agent-notch`；`stable` 已合并阶段 4 并打 tag **`v0.3-tabs`**（上一站是 `v0.2-codebuddy`）
- **阶段 0 / 1 / 2 / 4 完成并经用户真机验收**；阶段 3 仍未开始
- 阶段 4 收尾提交：`dcc7996 feat(notch): 多请求排队标签栏与左邻回退`
- 工作区干净（除 `.claude/settings.local.json` 是工具自动写的，不属于本项目改动）；**从未 push**

## 2. 构建与验收回路

```bash
# 构建（必须带证书参数，否则验签身份会退化）
xcodebuild -scheme CoderIsland -configuration Debug -derivedDataPath /tmp/ci-build-signed \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="CoderIsland Dev" DEVELOPMENT_TEAM="" build > /tmp/ci-build.log 2>&1
grep -E "\*\* BUILD (SUCCEEDED|FAILED) \*\*" /tmp/ci-build.log

# 安装（app 在跑时先杀，避免半替换）
pkill -x "Coder Island"; sleep 1
rm -rf "/Applications/Coder Island.app"
cp -R "/tmp/ci-build-signed/Build/Products/Debug/Coder Island.app" "/Applications/Coder Island.app"
rm -f ~/.coder-island/hook.sock
open -a "/Applications/Coder Island.app"

# 回归测试（当前 37/37）
timeout 10 "/Applications/Coder Island.app/Contents/MacOS/Coder Island" --run-parser-tests >/dev/null 2>&1
rg "passed, " ~/Library/Logs/CoderIsland/parser-tests.log | tail -1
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

指针移动**不需要**权限；**合成点击需要**，见 §7 第 3 条。

## 5. 阶段 2 / 3 / 4 的产物（别重做）

阶段 2（CodeBuddy）：`AgentType.codebuddy` + `CodeBuddyPixelChar`；`scanCodeBuddySessions()`；
`HookInstaller` 合并写 `~/.codebuddy/settings.json`（`PermissionRequest` + 3 个事件 hook，故意不挂 `PreToolUse`）；
卡片对 CodeBuddy 隐藏「允许且不再问」；跳转走现有 tty 链路，零代码。

阶段 3（按平台能力开关）：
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
- **Trae 还没进 `AgentType`**：阶段 5 加 case 时同时在 `capabilities` 里补 `[.notify, .jump]`

阶段 5（Trae CN，只做「一轮结束」）：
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
- 跳回零代码（`terminalApp = "Trae CN"` 走通用 activate）；图标暂借 CodeBuddy 像素角色 + 品牌紫染色，
  `TODO(trae)` 标记了六处待换专用角色
- **未做**：Trae 的 AskUserQuestion 等用户时抓不到（ADR 0004 已写明），原位审批不存在

阶段 4（排队标签栏）：- `NotchView.swift`：`PendingTabItem` / `pendingTabItems(...)` / `PendingTabStrip` / `PendingTabCard`；
  `expandedContentBody` 在 `pendingTabs.count >= 2` 时切标签态；`IslandView.extraTopClearance = 8`
- `NotchWindow.swift`：`selectedPendingRequestId`（带 `didSet` 重新测高）、`pendingSelectionFallback()`、
  `reconcileSelection(preferredFallback:)`、`expirePendingRequest(id:)`；`ExpandedSizingView` 多一个 `selectedPendingTabId`
- `HookServer.swift` / `AppDelegate.swift`：`onRequestExpired` 回传 `requestId`
- 决策与代价见 `docs/adr/0003-queue-tabs-with-left-fallback.md`

## 6. 已知缺口（别当 bug 重报）

- **SRS 7.3**：卡片不支持 Claude 的「Yes, and switch to auto mode」
- **SRS 7.4**：同目录多 agent 且其中一个 `/clear` 后，hook 的新 session_id 找不到会话对象 → 孤儿卡
- CodeBuddy 不支持规则持久化，卡片对它隐藏「允许且不再问」——平台限制
- 真 Esc 键做不了：面板不是 key window
- **同一会话并发两条请求时只有一条进标签栏**：`SessionCard` 仍取数组 `.first`，第二条要等前一条处理完
- **标签栏 ≥6 条时横向滚动未验证**：溢出切边已验证，滚动手势本身没测成（详见 §7 第 3 条）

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

## 8. 下一步

**阶段 3（按平台能力开关）进行中；Trae 的接入形态已定，见 `docs/adr/0004-trae-cn-completion-only.md`。**

Trae 调研结论（2026-10-21，全 measured）：IDE Agent 模式**不执行 hooks**（四组配置全试过，
动作确实执行但 hook 零调用）；**不投递系统通知**（通知中心无记录，只有自播音效）；
**权限审批几乎不弹**（`manual_approval` 下 `rm -rf` 直接放行）。唯一可靠信号是
`ModularData/ai-agent/snapshot/<id>/v2/.git/refs/tags/` 的明文 tag 配对
（`before-chat-turn` / `after-chat-turn`），只能判「一轮结束」，判不了「在等你」。
所以 Trae 的能力矩阵 = 完成通知 + 跳回，没有审批维度。

阶段 3 的落点（已勘察，未动手）：
- 全仓**不存在** `AgentType → 能力集合` 映射；能力判定散在 8 处表现层分支
- 唯一的「能力布尔」是 `PermissionRequest.canPersistRule`，按 `PermissionOrigin` 判定而不是 `AgentType`——先收口这两个枚举
- 设置页的 `monitorClaudeCode` / `monitorCodex` 是**死开关**：除 UI 绑定外全仓零读取点，别指望接现成开关
- 「关掉弹卡」有三个可拦层：不装 hook（最彻底）/ `HookServer.handleRequest` 回空对象（语义等于「无决定」）/
  回调层（**不可行**，agent 会阻塞到 TTL）

阶段 5.1（确认 Trae 通知来源）已完成，结论见 ADR 0004：只做「一轮结束」通知 + 跳回。
`SRS.md` 阶段 5.2 里「Trae 需要交互时弹卡」的「交互」应理解为**一轮结束**，不是权限确认。

## 9. 环境状态（用户机器）

- `~/.codebuddy/settings.json`：我们的 4 条 hook + 用户自己的 bark 3 条，并存无重复
- 原始备份：`/tmp/codebuddy-backups/20261020-224926/settings.json`（`/tmp` 重启即失效）
- 已安装的 app 是阶段 4 的最终构建（含左邻回退修复），正在运行
- 辅助功能已授权给 iTerm（与合成点击无关，见 §7 第 1 条）
