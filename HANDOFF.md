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

1. **Coder Island 反复退出（最要紧）**。对比很清楚：

   | 实例 | 启动方式 | 存活 |
   |---|---|---|
   | 07:34 | 用户自己启动 | **5.5 小时** |
   | 13:08 / 13:20 / 13:21 | 我用 `open -a` 从受限 shell 启动 | **约 6 分钟** |
   | 13:36 | 用户自己启动 | 已撑过 2 分 44 秒（尚在观察） |

   系统日志线索：`[com.apple.AppKit:AutomaticTermination] Setting _kLSApplicationWouldBeTerminatedByTALKey=1`。
   推论是我用 `open -a` 拉起的是后台激活态，被 macOS 的 Automatic Termination 回收。
   **没有崩溃报告**，所以不是崩。⚠️ 这个推论**未证实**，新会话第一件事就是验它。

2. **行会掉**。插件的 `setInterval` 跟 agent 主事件循环抢时间，实测两次心跳相隔 **170 秒**。
   已把 TTL 从 35 秒放宽到 300 秒并把上报改成事件驱动 + 心跳双保险，**但还没验稳**。
   注意：CodeArts 正在弹权限框时内核是阻塞的，定时器一样不跑。

3. **权限卡没做**。ADR 0008 的结论：事件式回写实测挂死，只剩阻塞式。
   好消息是阻塞式**不需要那个坏掉的 client API**，只需要 socket 往返——而往返已经证明是通的。

## 3. 下一步：先验「行能稳定留存」，再谈权限卡

**第一步（本轮没做完，新会话一上来就该做）**：让用户**自己**启动 Coder Island
（Spotlight / Dock / 双击，**不要用 `open -a`，也不要让 agent 去 kill / 启动它**），
然后看 `/tmp/ci-probe-repo` 那个 CodeArts 会话的行能不能一直留着超过 5 分钟。
判据看两处：`~/Library/Logs/CoderIsland/hook-ingress.log` 里 `SessionReport` 的间隔、
`status-trace.log` 里 `session_appeared agent=codearts` 之后有没有被移除。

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

第一步（最重要，先做完这个再碰别的）：让用户自己启动 Coder Island（Spotlight / Dock，
不要用 open -a，也不要 kill / 启动它），验证那个 CodeArts 会话行能不能稳定留存超过 5 分钟。
判据是 hook-ingress.log 里 SessionReport 的间隔，以及 status-trace.log 里
session_appeared agent=codearts 之后有没有被移除。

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
