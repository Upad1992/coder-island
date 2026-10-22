# 交接说明（截至 2026-10-22 下午，CodeArts 一轮）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 20 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`；`stable` 与它同一提交；精确 HEAD 用 `git log -1` 查
  （本文件自己也是提交，写死 hash 必然落后一次）
- tag **`v0.6-cards`** 落在本轮 `stable` 上（`git rev-parse v0.6-cards` 查确切值）
- 本轮 4 个提交，按顺序：
  1. `eed5db6` docs(codearts)：调研实测结论落盘 + ADR 0008
  2. `e18a20c` feat(codearts)：`AgentType.codeArts` + notify/jump 能力位
  3. `8dc99f6` feat(codearts)：`session-ca` / `event-ca` 动作 + 插件上报的会话
  4. `3fcdc63` feat(codearts)：插件本体 + 两个健壮性修复
- 回归 **56/56**；`BUILD SUCCEEDED`，0 error
- 从未 push。工作区只剩两样：工具自动写的 `.claude/settings.local.json`（别提交）、
  **`scripts/probe-codearts.sh`（未跟踪，见下面 ⚠️）**

⚠️ **`scripts/probe-codearts.sh` 带着一个会卡死 CodeArts 的版本**：它的 `api-probe` 在**插件加载阶段**
裸 `await` 一个永不返回的调用，结果 TUI 起不来（当时连续四次启动卡在同一行日志）。
未提交正是为了提醒：**复用前必须先给每个 `await` 包 `Promise.race` 超时**（`AGENTS.md §7.1` 第 20 条）。

## 2. 当前位置：只读通知**跑通过一次，但还不稳**

**已经确认能成的**（【实测】，用户亲眼看到过"成功触发了"）：

- 插件能被加载：`~/.codeartsdoer/plugins/coder-island.ts`，`eval pid=…` 有日志
- 会话行能出现：
  `[session_appeared] agent=codearts id=ses_e9de39d23ffe1tzu701J6LI75d task=ci-probe-repo reason=initial scan insert`
- socket 往返是通的：`session-ca` 发出去 → app 回 `{}` → 行建起来

**还没解决的三个问题，按重要性排**：

1. **Coder Island 反复退出（最要紧，且上一版的解释是错的）**。

   **已证伪**：上一版猜测「我用 `open -a` 启动 → 后台激活态 → 被 Automatic Termination 回收」。
   用户自己启动的实例（pid 25974，13:36:05）同样只活了约 5 分钟，所以**与谁启动无关**。

   实测时间线（用户自己启动的那一次）：
   ```
   13:37:45  SessionReport ok
   13:39:45  SessionReport ok     ← 与上一次相隔 120 秒
   13:40:25  SessionReport ok
             app 退出
   13:43:35  beat 43 -> ENOENT    ← socket 文件都没了
   ```

   **关键判据：ENOENT 而不是 ECONNREFUSED** —— socket 文件被 `unlink` 了，说明走的是
   `HookServer.stop()`，即**干净退出，不是崩溃**（也没有崩溃报告）。

   已排除 / 已查明的：
   - `Info.plist` 只有 `LSUIElement = 1`，**没有** `NSSupportsAutomaticTermination`
     （未开启则系统不该自动终止它）—— 但系统日志里确实出现过
     `[com.apple.AppKit:AutomaticTermination] Setting _kLSApplicationWouldBeTerminatedByTALKey=1`，两者矛盾，需继续查
   - 全仓唯一的退出路径是 `AppDelegate.swift:174-189` 的 `quitApp()`：一个
     `NSAlert`（"Quit Coder Island?"），点了第一个按钮才 `NSApp.terminate(nil)`
   - ⚠️ **最新一条待验证的假设**：`quitApp()` 里有 `NSApp.activate(ignoringOtherApps: true)`
     紧跟 `alert.runModal()`。若这个弹窗在用户在 CodeArts TUI 里打字时弹出并抢到焦点，
     后续按键可能落到默认按钮上导致退出。时间上吻合（app 死在用户操作终端期间）。
     **这只是推测，一次误触也不能解释反复退出，新会话必须自己验证。**

2. **行会掉，且进得慢**。插件的 `setInterval` 跟 agent 主事件循环抢时间：
   实测心跳间隔从 10 秒被拉长到 **120~170 秒**，这解释了用户观察到的
   「对话完之后停了一两分钟，它才会进入插件」。已把 TTL 从 35 秒放宽到 300 秒、
   上报改成事件驱动 + 心跳双保险，**但没验稳**。
   注意：CodeArts 弹权限框时内核是阻塞的，定时器同样不跑。

3. **权限卡没做**。ADR 0008 的结论：事件式回写实测挂死，只剩阻塞式。
   好消息是阻塞式**不需要那个坏掉的 client API**，只需要 socket 往返——而往返已经证明是通的。

## 3. 下一步：先验「行能稳定留存」，再谈权限卡

**第一步（本轮没做完，新会话一上来就该做）：查清 Coder Island 为什么干净退出。**

这是当前唯一的阻塞项——app 活不过 5 分钟，后面所有验收都无从谈起。已查明的三条线索摆在上面 §2 第 1 条，
其中「`quitApp()` 弹窗抢焦点被误触」是最新推测，**未验证**。建议的排查顺序：

1. 确认退出时到底有没有弹过那个 `NSAlert`：查 `~/Library/Logs/CoderIsland/` 与
   `log show --predicate 'process == "Coder Island"'` 里退出前后有没有 AppKit 弹窗痕迹
2. 排除 Automatic Termination：在 `AppDelegate` 里加
   `ProcessInfo.processInfo.disableAutomaticTermination("notch notification server")` 再验一次
   —— 无论是不是它，一个常驻通知服务本来就该关掉这个
3. 如果前两条都不是，在 `applicationWillTerminate` 里加一行 trace，把退出原因写进
   `status-trace.log`，下次重启即可读到

⚠️ 排查期间**不要**用 `open -a`、也不要让 agent 去 kill / 启动它，交给用户自己启动；
重现一次退出后立刻看上面三个日志，别急着改代码。

**第二步（行稳了才做）**：阻塞式就地批准。
- 插件里加 `permission.ask`：发 `permission-ca`，阻塞读响应，把 `decision.behavior`
  映射成 `output.status = "allow"` / `"deny"`
- App 侧：`HookServer` 加 `permission-ca`（照 `permission-cb` 抄），`PermissionOrigin` 加 `.codeArts`，
  `carriesDecision` 白名单加上，`capabilities` 开 `.approve`
- **每个 `await` 必须包超时**；超时就保持 `ask`，让 TUI 自己弹窗接管（失败模式是安全的）
- 已知代价：卡片只有「允许 / 拒绝」没有「始终允许」；卡片滞留到 TTL（input 没有 id，
  走不了 ADR 0006 的 `tool_use_id` 精确匹配）—— 后者要写进 `docs/known-gaps.md`

**第三步**：设置页的「安装 / 卸载 CodeArts 插件」按钮。
插件源码在 `CoderIsland/Resources/coder-island.ts`，已经是 bundle 资源，
用 `Bundle.main.url(forResource:withExtension:)` 取出来写到 `~/.codeartsdoer/plugins/` 即可。
**现在是我手工 `cp` 的**，没有安装器，也没有卸载入口。

**跳回**：`scanCodeArtsSessions` 里已经用了 `detectTerminalForProcess(pid:)`，
`jumpToTerminal()` 本来就只读 pid，所以 iTerm2 应该能直接跳——**还没有人验过**。
Warp / Ghostty / Terminal 靠"往 tty 写 OSC 标题再 AX 读"，TUI 会覆盖标题，本轮不接。

## 4. 别重复挖：CodeArts 的考古结论已落盘

`docs/codearts-investigation.md` 是**唯一考古入口**，二进制很大，挖一次很贵。要点：

- 插件目录 = **`~/.codeartsdoer/plugins/`**（复数），`~/.config/opencode/` 是死路径
- 导出必须 `export default { id, async server(ctx) }`，loader 只认 `default`
- `permission.ask` 的 output 只有 `ask | allow | deny`；`once|always|reject` 是**另一层**（用户回复词表）
- ctx client **没有 `permission` 也没有 `question` 命名空间**；原型上唯一的
  `postSessionIdPermissionsPermissionId` 在 TUI 模式下**永久挂住**
- 提问只有事件无钩子 ⇒ 提问卡只能只读（同 CodeBuddy）
- §7 有 GUI 待办的「已查过、别重查」清单

## 5. 日志速查（排查顺序：先看 ingress 尾部）

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 action 一行；CodeArts 的是 `SessionReport` |
| `~/Library/Logs/CoderIsland/status-trace.log` | `session_appeared` / `status_changed`，带 `agent=codearts` |
| `/tmp/coder-island-codearts.log` | **插件自己的诊断**（心跳次数、每次发送成败）——临时日志，稳定后要删掉这段 |
| `/tmp/codearts-plugin-probe.log` | 探针日志（一次性） |

⚠️ 注意两个坑：`status-trace.log` 里搜 `codearts` 会有**大量假阳性**——我这个 CodeBuddy 会话的
副标题里就含这个字样，要按 `agent=codearts` 搜。另外 `AGENTS.md §7.1` 第 1 条：
app 在跑的时候**不要**跑 `--run-parser-tests`。

## 6. 新会话的提示词（可直接粘贴）

见本文件最后一节 —— 复制下面 `## 7` 里代码块中的内容作为开场白。

---

## 7. 新会话提示词

```
新会话任务：继续 P3 —— CodeArts 接入。目标是把「刘海里出现 CodeArts 这一行」稳定下来，然后做阻塞式就地批准。

开工前读这三个（AGENTS.md 会自动注入，不用读）：
  1. HANDOFF.md —— 整篇都要读，§2 是当前位置，§3 是下一步，§5 是日志速查
  2. docs/adr/0008-codearts-blocking-approval.md —— 就地批准为什么只能走阻塞式
  3. docs/codearts-investigation.md —— CodeArts 唯一考古入口，别重复挖（§7 有 GUI 待办清单）
另外 docs/known-gaps.md 扫一眼，别把已知缺口当 bug 重报。

当前状态：插件能加载、会话行能出现（用户亲眼看到过），但还不稳。三个未解决问题按重要性排：
  A. Coder Island 反复退出 —— 我用 open -a 启动的实例活不过 6 分钟，用户自己启动的活过 5.5 小时。
     系统日志有 AutomaticTermination 线索，但这个推论未证实。
  B. 会话行会掉 —— 插件的定时器跟 agent 主循环抢时间，实测两次心跳相隔 170 秒。
     TTL 已放宽到 300 秒，但没验稳。
  C. 权限卡没做 —— ADR 0008 已定阻塞式路线。

第一步（最重要，先做完这个再碰别的）：查清 Coder Island 为什么每 5 分钟干净退出一次。
已证伪「启动方式」这条解释（用户自己启动的也一样死）；已知是干净退出（ENOENT，socket 被 unlink，
不是崩溃，无崩溃报告）；已排除 NSSupportsAutomaticTermination；全仓唯一退出路径是
AppDelegate.swift:174-189 的 quitApp() 弹窗。详细线索与排查顺序见 HANDOFF §2 第 1 条与 §3。

在 app 能稳定跑之前，不要动插件、不要动权限卡——app 活不过 5 分钟，什么都验不了。

约束（都是踩过的坑）：
  - 不要 kill 任何进程，除非用 ps -o pid,ppid,lstart 核对过归属（AGENTS §7.1 第 18 条）
  - 插件里任何 await 都必须包 Promise.race 超时（AGENTS §7.1 第 20 条）——
    scripts/probe-codearts.sh 里就留着一个会卡死 CodeArts 的反例，别照抄
  - 不要动 ~/.codeartsdoer/plugin/ 之外的东西；插件只新增文件，不覆盖
  - 永不在探针里做自动放行（红线 4）；验证写回只用 reject
  - 一步一确认：先复述任务与假设，等我确认再动手
  - 造测试请求时 holder 必须挂后台任务，否则卡会被 peer-gone 立刻撤掉

产出：稳定的 CodeArts 会话行 → 阻塞式权限卡 → 设置页安装/卸载按钮。
```
