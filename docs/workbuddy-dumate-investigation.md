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

## 8. DuMate（阶段 9.1，2026-10-23 实测）

> 判据同 8.1：能不能拿到「在等你」级别；拿不到就退回「这一轮结束了」，文案不得冒充授权。

### 8.0 结论先行

1. **能做到「在等你」，但只在它用 `question` 工具向你提问时。** 信号源是内嵌 opencode 的
   SQLite：`part` 表里 `tool='question'` 且 `state.status='running'` 的行，带完整的
   `questions[].question / header / options[].label|description / multiple`。【实测】
2. **「等你授权」不可见**：`permission` 表是**规则**（`{permission, pattern, action}`），不是
   待决队列；待决的权限请求只活在进程内存里，库里没有对应的行。授权这条通路确实存在
   （`log/opencode/std.log.1` 有 `POST /permission/per_g001a15d0…/reply`，2026-10-21），
   但**没有实时可读的状态**：`GET /permission` 只由 app 在特定时机（开会话/重连）触发，
   日志里 `pendingCount` 恒为 0，且只给数量不给内容。【实测 + 无信号】
3. **「一轮结束了」可以精确到毫秒**：`message.data.time.completed` 存在即一轮结束，
   `finish:"stop"` 同时落盘。【实测】
4. **入口需要更正**：`~/Library/Application Support/qianfan-desktop-app/` 确实是 Electron 的
   `--user-data-dir`（HANDOFF 这一条是对的），但**业务数据不在它下面，也不在 `/Applications/DuMate.app` 里**，
   而在它内部的一次 XDG 重定向：
   `…/qianfan-desktop-app/qianfan_desk_xdg/<userId>/data/opencode/opencode.db`。【实测】

### 8.1 它到底是什么

Electron 43.1.1（`1.0.87`，`com.baidu.qianfan.desktop`），主进程只做壳，真正的 agent 是
**内嵌的 opencode 分叉**，四层进程全部挂在主进程下：

| pid | argv 要点 | 作用 |
|---|---|---|
| 7362 | `DuMate.app/Contents/MacOS/DuMate` | Electron 主进程，`--user-data-dir` 指向 `…/qianfan-desktop-app` |
| 7757 | `dumate-opencode serve --port=52986 --hostname=127.0.0.1 --print-logs --log-level=DEBUG` | agent 内核（opencode 分叉） |
| 7758 | `dumate-main-server -c …/config/desktop-main/config.yml --port=52547 --opencode-base-url=http://127.0.0.1:52986 --user-id=697dd413…` | Go 后端 |
| 7756 | `dumate-router start` | 模型路由（`opencode-router.db`） |

XDG 被整体重定向，这是入口找错的原因（与 WorkBuddy 的 `CODEBUDDY_CONFIG_DIR` 是同一个套路）：

```
~/Library/Application Support/qianfan-desktop-app/qianfan_desk_xdg/
├── <userId>/{cache,config,data,state}   ← data/opencode/opencode.db 在这里
├── global/{cache,config,data,state}
└── data/
```

**`<userId>` 会变**：`4a5cbff538e948fcbabd13a7aae868ac`（用到 2026-10-22）→
`697dd41310a542ea91c15e82f8c20bec`（2026-10-23 10:14 起）。当前运行的实例用的是后者，
而它的库是**空的**（0 行），全部历史在前者（153 MB / 168 个会话）。所以扫描必须 glob
`qianfan_desk_xdg/*/data/opencode/opencode.db`，不能写死 userId。

### 8.2 库结构（drizzle 迁移建表）

`opencode.db`：`project` `session` `message` `part` `permission` `session_input` `todo`
`session_share` `workspace` `requirement*` `memory_chunk` `change_queue*` `control_account`。
行数（历史库）：session 168 / message 3574 / part 14092。

| 表 | 关键列 | 语义 |
|---|---|---|
| `session` | `permission`(JSON 规则) `read_status`(read/unread) `time_updated` `title` | 会话；**没有** running/pending 列 |
| `message` | `data` JSON：`role` `time.created` `time.completed` `finish` | 一轮 = 一条 assistant message |
| `part` | `data` JSON：`type` `tool` `state.status/input/output/time` | 工具调用/文本/推理/状态标记都在这里 |
| `permission` | `project_id` + `data` = 规则数组 | **规则**，不是待决请求 |
| `session_input` | `state` `text` `delivery` | 12 行，全是 `steer` + `completed`，与「等用户」无关 |

`part.type` 实测分布：`tool` / `text` / `step-start` / `step-finish` / `reasoning` /
`follow-up` / `status` / `compaction` / `file` / `skill` / `images` / `iab-readonly` 等 18 种。
`part.state.status` 只有三种：`completed` / `running` / `error`。

### 8.3 信号对照表

| 信号 | 通路 | 结论 | 等级 |
|---|---|---|---|
| 提问中（在等你回答） | `part` 里 `tool='question'` 且 `state.status='running'`，`state.time.end` 缺失 | 可用，且带问题原文；等待期实时可见 | 【实测，见 §8.7】 |
| 提问内容 | 同上 `state.input.questions[]` | 与 Claude 的 `AskUserQuestion` 同构 | 【实测】 |
| 用户的回答 | 同上 `state.output` / `metadata.answers` | 答完才知道 | 【实测】 |
| 一轮进行中 | 最近一条 assistant `message` 缺 `time.completed` | 可用 | 【实测】 |
| 一轮结束 | `time.completed` + `finish:"stop"`；另有 `status` part `{phase:"done"}` | 可用，两种都有 | 【实测】 |
| 等你授权 | 只在 `log/opencode/std.log` 里留痕：`service=permission pendingCount=N`（只在 app 主动 GET 时写，实测恒为 0）与事后 `POST /permission/<id>/reply` | 不可用作实时信号 | 【无信号】 |
| hook / 事件 | —— | 没有可挂的 hook：`plugins/` 是 agent/skill 包（`SKILL.md` + `agents/`），不是代码插件 | 【实测】 |
| 本地 HTTP `/session` `/app` | `127.0.0.1:52986` | **403** `{"msg":"inappkey auth failed"}`，需要 app 内部签发的 key | 【实测】 |
| 桌面通知 / webhook | —— | 未发现对外通道 | 【无信号】 |

### 8.4 「在等你」怎么判

```sql
SELECT p.id, p.session_id, p.data
FROM part p JOIN session s ON s.id = p.session_id
WHERE json_extract(p.data,'$.tool') = 'question'
  AND json_extract(p.data,'$.state.status') = 'running'
  AND p.time_created > (strftime('%s','now')*1000 - 1800000);   -- 30 分钟活动窗
```

问题原文在 `state.input.questions[0].question`，标题在 `.header`，选项在 `.options[]`。
一次提问可能带**多个** `questions[]`（历史样本里 1–2 个），与 Claude 一致，按「一张卡一轮提问」
处理即可，不必拆成多张。

反向判据（撤卡）：同一 `part.id` 的 `state.status` 变成 `completed`、或 `state.time.end` 出现。
`state.output` 形如 `User has answered your questions: "<q>"="<a>"`，拿不到更细的答案结构
时不必解析它——只要有 `end` 就说明人已经答过。

### 8.5 「一轮结束」怎么判

```sql
SELECT m.id, m.session_id, m.time_updated
FROM message m
WHERE json_extract(m.data,'$.role')='assistant'
  AND json_extract(m.data,'$.time.completed') IS NOT NULL
  AND m.time_updated > (strftime('%s','now')*1000 - 600000);
```

比 `status` part 更可靠：`status` 只在 75 个 part 里出现，且 phase 只有 `done` 和
`search_begin` 两种（不是状态机）；`message.time.completed` 每条 assistant 消息都有。

### 8.6 读库的技术细节（给 9.2）

- **实时库是 WAL 模式**（新 userId 的库 `PRAGMA journal_mode = wal`）。用
  `file:<path>?mode=ro` 打开**可以**读到 WAL 里尚未 checkpoint 的行（实测能开、能查）。
- 历史库（`4a5cbff…`）已被 checkpoint 成 `journal_mode = delete`，此时 `mode=ro` 反而报
  `unable to open database file (14)`，`immutable=1` 能读。所以两种 URI 都要能退化，
  不能只写一种。
- `immutable=1` **看不见 WAL**，只能读 checkpoint 过的内容——用在实时库上会漏掉最新状态，
  只能用 `mode=ro`。
- 仍沿用 WorkBuddy 的节流：先 `stat` db + `-wal` 的 mtime/size，变了才 shell out 到
  `/usr/bin/sqlite3 -readonly`（不引 `libsqlite3`，不加依赖）。

### 8.7 活体验证：已通过（2026-10-23 02:35:54Z）

问题曾是「`question` 的行在提问那一刻就落盘，还是等答完才整块写」。静态证据指向「开始时写」：

- 一条 2026-10-04 15:35:14 的 `compaction` part 至今停在 `state.status='running'` 且没有
  `state.time.end`——那是进程被杀留下的。**只有「开始时写、结束时更新」才会留下这种行**，
  一次性写入的模型产生不出 running 行。【实测】
- 提问前后的 `rowid` 顺序：`text(14:28:36) → question(14:28:37) → step-finish(14:30:56)`，
  提问行插在「提问后两分钟才可能产生的 step-finish」之前。【实测】

真机补测（用户手动触发一次 `question` 提问，卡片停在屏幕上时读库）：

| 时刻 | 库里读到 |
|---|---|
| 02:35:54Z（提问刚落） | `tool=question`、`state.status=running`、`time.end` **缺失**、`time.start=1792722955396`，`input.questions[]` 已含完整 `header` / `question` / 两个 `options` |
| 02:36:38Z（用户答完） | `state.status=completed`、`time.end=1792722998812`、`output="User has answered your questions: …"="通知已正常收到"` |

结论：**等待期实时可见，不需要等答完。**【实测】卡片可以做到「在等你回答」级别，
内容来自 `state.input.questions[0]`，撤卡凭据是同一 `part.id` 的 `status` 变为 `completed`
或 `time.end` 出现。整个等待期约 44 秒，轮询周期只要 ≥1 秒就能覆盖。


### 8.8 与 WorkBuddy 的差异（容易踩错的地方）

| 维度 | WorkBuddy | DuMate |
|---|---|---|
| 存储 | SQLite `sessions.status` 三态 | SQLite `part` 明细，无会话级状态列 |
| 「在等」判据 | 会话行 `pending` | `question` part 处于 running |
| 会话身份 | 会话 id | `session.id` + `session.title`（可作卡片标题） |
| 空闲/进行中 | `working` | `message.time.completed` 是否缺失 |
| 配置重定向 | `CODEBUDDY_CONFIG_DIR` | XDG_DATA_HOME 等四个变量指向 `qianfan_desk_xdg` |
| 授权等待 | 混在 `pending` 里 | 根本不可见 |

### 8.9 风险与失效触发条件

- 依赖 opencode 分叉的私有 schema（Drizzle 迁移）。升级改表就静默失效 →
  查询失败必须写 trace 行，同 `workbuddy-scan`。
- userId 换过一次（2026-10-23）。写死路径必然失效；glob + 取 mtime 最新的库。
- 崩溃会留下永远的 `running` 行（compaction 那条已存在 19 天），必须靠 30 分钟活动窗挡掉。
- 提问期间**无法从刘海作答**：`question` 的答案是 opencode 内存里的 promise，库里回写不了。
  点击只能**降级跳回**（激活 app），与 Trae / WorkBuddy 同。
- 重新评估的触发条件：DuMate 暴露带鉴权的本地 API / 出现代码插件（hook）机制 /
  `part` 表结构变化。
