# 交接说明（截至 2026-10-22 夜，P3 CodeArts 主体完成）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 20 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`；HEAD 用 `git log -1` 查（本文件自己也是提交）
- 本轮 11 个提交，从旧到新：
  `00607a2` SIGPIPE 兜底 · `9debb06` 关闭自动终止 · `e888c5b` ADR 0009/术语 ·
  `e7d0edd` 行增删日志 · `1cdfcc2` 上报重试 · `baa55c3` ADR 0010 ·
  `af9689f` 阻塞式就地批准 · `7a77779` 握手超时重试 · `12691ef` 文档更正 ·
  `c66faac` 设置页安装入口 · `916d2fa` 已知缺口
- 回归 **56/56**；`BUILD SUCCEEDED`
- **未 push、未打 tag、未合入 `stable`**
- 工作区只剩两样：`.claude/settings.local.json`（工具自动写，别提交）、
  `scripts/probe-codearts.sh`（刻意未跟踪，内含会卡死 CodeArts 的裸 await，见 §5）
- 已安装的 app = 当前 HEAD 的 Debug 构建；`~/.codeartsdoer/plugins/coder-island.ts`
  与 bundle 内那份 hash 一致（`6fbb27bb…`）

## 2. 这一轮解决了什么

**A. 反复退出 —— 已定性并兜底。** 不是「干净退出」，是三次 `exited due to SIGPIPE`，
backtrace 指向 `HookServer.handleRequest` 的 reply 闭包。现在启动时装一次性 handler：
抓一次调用栈写进 `lifecycle.log`，随后转 `SIG_IGN`。实测 15 分钟无退出、101 次 sweep 无缺口。
决策与被否掉的方案见 `docs/adr/0009`。

**B. 会话行使慢/会掉 —— 主因是传输，不是 TTL。**
插件 `connect` 会成串被拒（`ECONNREFUSED`，最坏连续 17 次）。加重试后：
启动到行出现从 **3 分 01 秒 → 10–27 秒**；8 分钟静置不掉行；退出 CodeArts 后
`row-remove reason=pid-gone`，无僵尸行。**TTL 与存活判据都没有改**——实测不支持
原来「TTL 误杀活会话」的假设。细节见 `docs/adr/0010`。

**C. 阻塞式就地批准 —— 通了。** 允许 / 拒绝都实测通过（多次），一次由握手超时重试救回。
三个 socket 怪癖与对策写在 `docs/codearts-investigation.md §9`。代价：卡片只有允许/拒绝，
没有「始终允许」；且无法按 `tool_use_id` 精确回收。

**D. 设置页安装 / 卸载 —— 通了。** 状态按文件内容判定
（`installed` / `not installed` / `outdated`）；卸载后目录为空，安装后 hash 与 bundle 一致。

## 3. 下一步（按优先级）

1. **未验：CodeArts 的 100 秒超时退回 TUI。** 修复「超时后不再重试」之后没有实测过。
   验法：触发一次权限，不点卡片，等 100 秒——CodeArts 应自己弹窗，我们的卡随后被
   `peer-gone` 撤掉。注意实际等待是 `min(TTL 滑块, 100 秒)`：TTL 撤卡时回写 `{}`，
   插件读到就立刻返回 `ask`。
2. **未验：设置页的 `outdated` 状态。** 逻辑只有代码，没有人为制造过字节不一致。
3. **未验：CodeArts 跳回。** `scanCodeArtsSessions` 已用 `detectTerminalForProcess(pid:)`，
   iTerm2 按代码推应该能直接跳，没人试过。Warp / Ghostty / Terminal 靠 OSC 标题，TUI 会覆盖，本轮不接。
4. **UI 缺陷**：控制菜单展开时会盖住行内容（`docs/known-gaps.md` 的 UI 一节）。
   修之前先复现确认是层级还是布局。
5. **可选**：把插件的 `PERMISSION_WAIT_MS` 接到 TTL 配置上。现在它写死 100 秒，
   而 TTL 滑块 30–300 秒；两者是「取小值」的关系，不是同一个数。接的话建议复用
   D 步的写入路径，别新增配置文件格式。
6. **提问卡仍只读**：CodeArts 没有可用的作答 API（与 CodeBuddy 同）。

## 4. 别重复挖

`docs/codearts-investigation.md` 是唯一考古入口。**§0 是被推翻的旧结论，§9 是实现后的实测**
（含 `permission.ask` 的真实 input 形状：**没有 `tool` 字段**，工具名只能取 `permission`）。

## 5. 日志速查

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/lifecycle.log` | 进程与行生命周期：`launch` / `sweep-begin|end`（每 10 秒）/ `conn-accept|handled` / `row-add` / `row-remove reason=…` / `send-failed` / `SIGPIPE caught`（带调用栈） |
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 action 一行；`SessionReport` / `PermissionRequest` / `Answer` / `Retire` |
| `~/Library/Logs/CoderIsland/status-trace.log` | `session_appeared` / `status_changed`，按 `agent=codearts` 过滤 |
| `/tmp/coder-island-codearts.log` | 插件自己的诊断（beat、send 结果、permission.ask 的 input）。**临时日志，稳定后要删掉这段** |

两个坑：`status-trace.log` 里搜 `codearts` 有大量假阳性（本会话副标题含这个词），要按
`agent=codearts` 搜；app 在跑时**不要**跑 `--run-parser-tests`（AGENTS §7.1 第 1 条）。

## 6. 新会话提示词（可直接粘贴）

```
新会话任务：继续 P3 —— CodeArts 接入的收尾验证，然后按 §3 的顺序推进。

先读 HANDOFF.md 全文（§2 是这一轮已完成的证据，§3 是下一步）。
AGENTS.md 会自动注入，不用读。

当前状态：A/B/C/D 四层全部落地，回归 56/56，11 个提交未 push。
剩下的是「已实现但未验」的四件事，按顺序：
  1. CodeArts 100 秒超时退回 TUI（最该先验）
  2. 设置页 outdated 状态
  3. CodeArts 跳回 iTerm2
  4. known-gaps 里的控制菜单遮挡

红线（本轮踩过的，别再踩）：
  - 插件里任何 await 都必须有超时（AGENTS §7.1 第 20 条）；超时之后不得重试
  - 服务端只有 permission-ca 允许「JSON 完整即分发」，别把这个例外扩大到其他动作
    —— CodeArts 是 OpenCode 血统，Claude/CodeBuddy 是 Claude 味，不强行统一
  - 不要 kill 任何进程，除非 ps -o pid,ppid,lstart 核对过归属（§7.1 第 18 条）
  - 不新建 .swift 文件；不动 NotchWindow.swift；不引第三方依赖；不引入 XCTest
  - app 正在跑时不要跑 --run-parser-tests
  - xcodebuild 重定向到文件再 grep BUILD SUCCEEDED；debugLog 走 os_log 不落文件
  - 改用户级配置前备份到 /tmp/codebuddy-backups/<时间戳>/；覆盖插件前先 cp 备份
  - 合成点击不可用，刘海面板对 AX 与程序化输入都不可见，交互验收只能靠人
  - 造测试请求时 holder 必须挂后台任务，否则卡会被 peer-gone 立刻撤掉
  - 可以自己提交，但绝不 push、不打 tag、不 merge
  - 一步一确认：先复述任务与假设，列出要改的文件，等我明确确认再动手
```
