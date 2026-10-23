# WorkBuddy / DuMate 接入调研

> 状态：**WorkBuddy 完成（2026-10-23）**；DuMate 未开始（见 §8）。
> 本文件是这两个 GUI agent 的**唯一考古入口**，别重复挖。证据标注沿用
> `codearts-investigation.md` 的约定：
> 【实测】= 这台机器上从产物 / 二进制 / 配置文件 / 运行中的进程实际读到；
> 【推断】= 由实测结构推出、未跑通；【文档】= 厂商说明；【无信号】= 找过且确认为零。

## 0. 结论先行

1. **「等待授权」级别的信号：有，但不来自 hook。** 来源是
   `~/.workbuddy/workbuddy.db` 的 `sessions.status`，取值 `working` / `pending` / `completed`。
   `pending` = 「GUI 正在等你处理」，在一个个真实会话里被观察到两次以上。【实测】
2. **提问内容也能读到。** `~/.workbuddy/projects/<cwd-slug>/<sessionId>.jsonl` 的
   `function_call` 行带完整 `arguments`，含 `questions[].question` / `header` /
   `options[].label` / `options[].description`。【实测】
3. **hook 对「提问」不可见。** `PreToolUse` + `matcher: AskUserQuestion` 与
   `PermissionRequest` 两条探针在配置确认生效的情况下都没有触发。【实测，见 §4】
4. 所以阶段 8 的形态是「**WorkBuddy 在等你回答：<问题原文>**」的只读卡，不是 Trae 式的
   「这一轮结束了」。仍需注意：`pending` 分不清「等授权」与「等回答」，两者走同一个状态。

---

## 1. 入口更正（HANDOFF 里那两条是死的）

| HANDOFF 写的 | 实际 | 证据 |
|---|---|---|
| `~/Library/Logs/WorkBuddy/` | 停在 2026-08-30；真正的日志在 `~/.workbuddy/logs/` | 【实测】 |
| `~/Library/Application Support/com.tencent.workbuddy.mac/` | 只有 `.TSStubbingSessions` / `Documents` / `.ts_*` 三个占位；真正的用户数据目录是 `~/.workbuddy/`（2.9 GB） | 【实测】 |

`WorkBuddy.app` 的 `--user-data-dir` 也是 `~/.workbuddy/app`。【实测】

## 2. WorkBuddy 的真实结构

WorkBuddy 不是「自己实现了一个 agent」，它**把 CodeBuddy CLI 打包在内**当后端：

- `/Applications/WorkBuddy.app/Contents/Resources/app.asar.unpacked/cli/bin/codebuddy`
  是内嵌 CLI；`cli/dist/codebuddy-lite-wb.mjs` 里的版本号是 2.165.0。【实测】
- 每轮对话由 WorkBuddy 拉起一个 CLI 进程，argv 形如：【实测，取自会话日志的 `[Dispatch] entry opts`】
  ```
  codebuddy --serve --session-id <id> --permission-mode bypassPermissions \
            --allowedTools ... --model <m> --tools ... --settings <JSON> \
            --mcp-config <JSON> --strict-mcp-config --port 0
  ```
- 环境变量把 CLI 的配置目录整体重定向到 WorkBuddy 自己的目录：
  `CODEBUDDY_CONFIG_DIR=/Users/hezi/.workbuddy`、`WORKBUDDY_CONFIG_DIR=…`。【实测】
- `--settings` 那份 JSON 由 WorkBuddy 生成，`hooks` 里**只有内置**的
  `high-credit-gate.cjs`（针对 miora 图像/视频工具），不含用户 settings.json 里的任何 hook。【实测】
  用户级 `~/.workbuddy/settings.json` 由 CLI 自己另读一层 —— 这一点由 2026-10-22 11:20 那条
  `[HookExecutor] spawn … cmd=rtk hook claude` + `PreToolUse hook message: RTK auto-rewrite`
  反证成立：那条 rtk 只可能来自该文件。【实测 + 推断】
- 权限模式实测几乎全是 `bypassPermissions`（617 条会话里 576 条，其余 `fullAccess` 3 条、
  空 38 条，`default` 为 0）。因此**普通工具权限请求在这台机器上基本不存在**，
  `pending` 实际上来自 `AskUserQuestion`。【实测】

## 3. 信号通路对照表

| 通路 | 结论 | 证据等级 | 位置 |
|---|---|---|---|
| `workbuddy.db` → `sessions.status` | 可用，三态 | 【实测】 | `~/.workbuddy/workbuddy.db`，`sessions(id, cwd, status, permission_mode, updated_at, last_activity_at, title)` |
| 会话转录 `*.jsonl` | 可用，带提问原文与选项 | 【实测】 | `~/.workbuddy/projects/<cwd-slug>/<sessionId>.jsonl` |
| `PreToolUse` + matcher `AskUserQuestion` | **不触发** | 【实测】 | 见 §4 第三轮 |
| `PermissionRequest` | **不触发** | 【实测】 | 见 §4 第四轮 |
| `PreToolUse` + matcher `Bash`（rtk） | 会触发 | 【实测】 | 2026-10-22 11:20 会话日志 |
| macOS 通知中心 | 【无信号】 | 【实测】 | asar 内 `requestUserAttention` / `dock.bounce` 各 0 命中；只有 `app.dock.setBadge` |
| 辅助功能（AX）读窗口 | 【无信号】 | 【推断，依据同源】 | 自绘 Electron 内容，且 AGENTS §7.1 第 21 条已记录同类失败 |
| 本地端口 | 无业务数据 | 【实测】 | `127.0.0.1:18488` 仅健康探针，返回 `{"ok":true,"app":"workbuddy-desktop",...}` |

### 3.1 `sessions.status` 的三态

状态机字符串直接写在 `app.asar` 里（代码级，非文档）：【实测】

```
PERMISSION_REQUESTED → pending   // "Worker 请求权限/回答"
PERMISSION_RESOLVED  → working   // "用户应答权限/问答"
TURN_COMPLETED       → idle      // "turn 正常完结"
onStateCommitted: working|planning → persist('working')
                  pending          → persist('pending')
                  terminated/error → persist('terminated'|'error')
```

实测状态序列（2026-10-22 夜，`bypassPermissions`）：【实测】

```
22:37:14 pending  →  22:39:53 working  →  22:40:07 completed
22:40:19 working  →  22:40:45 pending  →  22:40:54 working  →  22:41:11 completed
```

2026-10-23 上午复现：`09:42:19 pending`（会话启动后 8 秒）。落库时延 ≤1 秒（1 秒轮询每次都能
在下一次采样看到新值）。【实测】

### 3.2 转录里的提问内容

`function_call` 行的形状（实测，字段名照抄）：

```json
{"type":"function_call","name":"AskUserQuestion","callId":"…","timestamp":1792719961176,
 "arguments":"{\"questions\":[{\"question\":\"…\",\"header\":\"…\",
   \"options\":[{\"label\":\"…\",\"description\":\"…\"}]}]}"}
```

- `arguments` 是**字符串**，需要二次 `JSON.parse`。【实测】
- 该行在 `pending` 出现的同一毫秒写入（`timestamp` 与 db `updated_at` 对齐到秒），
  即**用户还没作答时就已经可读**。【实测】
- 文件名就是 `sessionId`，与 db 的 `sessions.id` 一一对应，不需要猜。【实测】
- 目录名是 cwd 的 slug（`/Users/hezi/WorkBuddy/<时间戳>` → `Users-hezi-WorkBuddy-<时间戳>`），
  所以取文件只能靠 `<sessionId>.jsonl` 通配，不能靠拼路径。【实测】

## 4. 四轮实验记录（含两次作废）

| 轮次 | 假设 | 做法 | 结果 | 结论 |
|---|---|---|---|---|
| 1（10-22 夜） | 提问是一个 hook 事件 | `hooks.AskUserQuestion` | 0 字节 | **作废**：`AskUserQuestion` 是工具名，不是事件名；该键不存在，CLI 静默忽略 |
| 2（10-23 09:42） | `PreToolUse` + matcher 能拿到提问 | `PreToolUse[matcher=AskUserQuestion]` | 0 字节 | 配置确认晚于进程启动、工具确实执行、日志 `via:"requestPermission"` → **提问不走 PreToolUse** |
| 3（10-23 09:46） | 提问走权限事件 | `hooks.PermissionRequest` | 0 字节 | **对提问也不派发** |
| — | 对照：hook 本身是否还活着 | 历史 rtk `PreToolUse[Bash]` | 2026-10-22 11:20 触发过 | hook 通路在 serve 模式下可用；差别只在工具 |

第 2、3 轮的仪器可信性做了两项前置检查，避免重犯「拿坏仪器下结论」：
CLI 进程启动时间（09:42:07 / 09:45:55）晚于配置写入时间（09:40:27 / 09:44:07）；
同一次会话的 jsonl 里确实有 `function_call name=AskUserQuestion`。【实测】

未排除项：无法直接读出 CLI 的最终生效配置（`--settings` 那份是 WorkBuddy 生成的，不含用户
hook；用户那层由 CLI 内部读取，日志不打印）。所以「提问不派发 hook」是**由三条实测相减**
得到的结论，不是直接看到「hook 被跳过」。若将来 WorkBuddy 升级后行为变化，按 §6 的触发条件重测。

## 5. 实现要点（给 8.2 的输入）

- 读取用**只读连接**，且先 `cp` 一份到临时目录再查，避免和 GUI 的 WAL 写者抢锁。
- 一次扫描 = 一条 SQL：`status IN ('working','pending') OR updated_at > now-窗口`。
- 僵尸会话必须过滤：`0091e86d` 从 2026-09-26 起一直 `working`，db 不会自己清理。【实测】
  沿用 Trae 的 30 分钟活动窗（`AgentManager.scanTraeSessions` 的口径）。
- 跳回零代码：`terminalApp = "WorkBuddy"` 走 `jumpToTerminal` 尾部的 `app.activate` 兜底分支。
- 能力矩阵 `[.notify, .jump]`，没有 `.approve` —— 与 Trae 一致。

## 6. 风险与失效触发条件

- 整条路依赖 WorkBuddy 内部实现（db 表结构与状态机），升级后可能静默失效。
  **必须**在取样失败时写日志（`~/.workbuddy/workbuddy.db` 打不开 / 表结构变更），否则表现为
  「WorkBuddy 再也不通知了」而查不出原因。
- `pending` 语义合并了「等授权」与「等回答」，卡片文案不得写「等你授权」。
- 若用户把会话切出 `bypassPermissions`，普通权限请求也会进 `pending`，届时卡片仍然正确
  （它说的是「在等你」），但**拦不住**要在 GUI 里点的动作。
- 重新评估的触发条件：WorkBuddy 版本升级后 db 状态值变化 / `AskUserQuestion` 开始派发
  `PreToolUse` / WorkBuddy 提供公开的通知或 IPC 接口。

## 7. 已知边界

- 无法在刘海原位回答：提问卡是只读的（无回传通道），点击只能把 WorkBuddy 激活到前台。
- 拿不到「问题被回答」的精确时刻之外的中间态（例如用户在多个问题之间切换）。

## 8. DuMate（阶段 9.1 待补）

未开始。入口：`/Applications/DuMate.app`（Electron）、`~/Library/Application Support/qianfan-desktop-app/`。
按 8.1 的口径调查，结论追加在本节，不要新开文件。
