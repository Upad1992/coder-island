# CodeArts Agent 接入调研

> 状态：**静态取证已完成（2026-10-22）**；实跑验证待探针（`scripts/probe-codearts.sh`）执行后补齐。
> 本文件是 CodeArts 的**唯一考古入口**。二进制很大，挖一次很贵，拓展到 GUI 之前先读一遍，别重复挖。

证据标注：**【实测】** = 这台机器上从产物 / 二进制 / 配置文件实际读到，给出文件内字节偏移；
**【推断】** = 由实测结构推出、尚未跑通；**【文档】** = 厂商或上游说明。

结论先行：CodeArts 是 **opencode 的厂商分支**，插件系统完整可用，`permission.ask` 钩子就在二进制里且是活的，
所以「弹卡 + 就地作答」在原理上可达。代价是**我们要往它的插件目录放一个 `.ts` 文件**，
而不是改 settings.json —— 这比 CodeBuddy 重，比 Trae 轻（Trae 只能轮询 git tag）。

---

## 0. 修正记录（先读，别被旧结论带偏）

本文件前一版有三条结论已被本轮取证推翻：

| 旧结论 | 现状 |
|---|---|
| 插件目录是 `~/.config/opencode/plugin/` 或 `<repo>/.opencode/plugin/` | **错。** 扫描根是**配置根目录**；`SCENARIO=codeartsdoer` 下 = `~/.codeartsdoer`。`~/.config/opencode/` 是 upstream opencode 的路径，对 CodeArts 是**死路径** |
| `once\|always\|reject` 与插件钩子的 `output.status` 是同一层 | **错，不同层。** `output.status ∈ {ask, allow, deny}`；`once\|always\|reject` 是**用户回复弹窗**的词表（`Permission.Reply`） |
| 提问「大概率只能只读」 | **存疑。** 确实没有 question 钩子，但插件拿得到 `client`，可走 `client.question.reply`（【推断】） |

---

## 1. 形态（【实测】）

| 项 | 值 |
|---|---|
| GUI | `/Applications/CodeArts Agent.app`，bundle id `com.huawei.codearts.agent`，**26.10.0** |
| GUI 底座 | VS Code 分支（`~/.codeartsdoer/CodeArts_Agent/Vscode_26_10_0-…`） |
| CLI | `~/.codeartsdoer/installers/bin/codearts`，120,511,586 B，Mach-O arm64，bun 打包的 opencode 分支，**版本 26.9.26** |
| CLI 配置目录 | `~/.codeartsdoer`（wrapper 里 `export KERNEL_CONFIG_DIR="$HOME/.codeartsdoer"`、`SCENARIO=codeartsdoer`） |
| CLI 数据目录 | `~/.codeartsdoer/cli-data` |
| **GUI 数据目录** | **`~/.codeartsdoer/codearts-data`**（与 CLI 分开） |
| 依赖声明 | `~/.codeartsdoer/package.json` → `@opencode-ai/plugin@1.0.0-1159287104046016` |

**CLI 与 GUI 是两个不同的内核二进制**（【实测】）：GUI 由内置扩展
`extensions/huaweicloud.codearts-snap/out/extension.js` 把 `agentkernelServer-<arch>` 复制成
`~/.codeartsdoer/CodeArts_Agent/AgentKernel_Vscode_26_10_0_1_0_0-1159287104046016`，
`spawn(..., ["--port=N", "serve"])` 拉起，sha256 与 CLI 的 `codearts` 不同。
但**两个二进制里都能找到逐字对应的插件 glob 与 `permission.ask` 调用点**。

`codearts --help` 里有一个关键开关：`--pure    run without external plugins`
——它的存在等于承认「默认会加载外部插件」。插件是官方支持的扩展点，不是我们硬塞进去的。

### 权限策略：CLI 与 GUI 不一致（【实测】）

`storage/permission/global.json`：

| permission | CLI | GUI |
|---|---|---|
| edit | **ask** | **allow** |
| write | **ask** | **allow** |
| webfetch | **ask** | **allow** |
| browser / external_directory_write / dotfile | ask | ask |
| websearch / external_directory_read | allow | allow |

⇒ **权限卡只有 CLI 造得出来**。GUI 的 edit/write/webfetch 全放行，本轮不做就地批准的验收对象。
（`bash_mode: "sandbox"`，`sandbox/config.json = {"network_policy":"deny_all"}`，两侧同。）

### 目录与配置的现状（【实测】）

- `~/.codeartsdoer/plugins/` —— **存在且为空**，就是 CLI 与 GUI 都会扫的目录
- `~/.config/opencode/plugins/rtk.ts` —— 存在，但那是 upstream opencode 的路径，**对 CodeArts 是死文件**
- `~/.config/opencode/hm.jsonc` 与 `<repo>/.opencode/hm.jsonc` —— **文件不存在**，但读取机制是真实的
  （`disabled_hooks` / `disabled_tools` / `disabled_agents` / `agents`）。它只开关华为自家 hook 与 agent，
  **不能用来挂第三方插件**，与本任务无关。

---

## 2. 三个可能的接入面

### 2.1 插件钩子（推荐）

二进制里保留了 opencode 的插件加载器（【实测】，偏移 84708091）：

```js
async function B($1){let L1=[];for(let z1 of await X9.scan("{plugin,plugins}/*.{ts,js}",
  {cwd:$1,absolute:!0,dot:!0,symlink:!0}))L1.push(bA(z1).href);return L1}
```

调用点在配置加载循环里（偏移 84736666），对**每个配置目录**都跑一次，结果经 `J8(e1,d4)` 进 `plugin_origins`，
再由 Plugin 服务 `loadExternal` 加载（`OPENCODE_PURE` 会跳过它们，79604283）。

事件流（【实测】）：`permission.asked` / `permission.replied` / `question.asked` / `question.replied` /
`question.rejected` / `session.status` / `session.idle` / `session.error`。

### 2.2 无头 server + SSE（不建议）

`codearts serve` + `attach <url>` 存在，二进制里也有 IDE ↔ 内核的 wire 契约。
但**它就是 GUI 正在用的那条通道**，两个客户端抢同一条通道，失败模式是静默的。

### 2.3 文件轮询（兜底）

**没有逐条消息的转录**：`cli-data/storage/` 下只有 `permission/`、`sandbox/`、`session_diff/`。
会话数据落在 SQLite `cli-data/opencode.db`（表：`session`、`message`、`part`、`event`、
`permission`、`todo`…），日志是 key=value 文本流（`service=` 字段，含 `codeagent-permission-service`）。
⇒ 「读转录推状态」这条 CodeBuddy 上的路子，在 CodeArts 上不成立，也就省掉了猜的诱惑。

---

## 3. 插件契约（【实测】，含偏移）

这条是本轮最值钱的产出，实现和后续 GUI 接入都直接用。

**目录**：`{plugin,plugins}/*.{ts,js}` —— 花括号，**只一级，不递归**，`.ts` 和 `.js` 都收。
`cwd` = 配置根目录，来源 `LW.directories(directory, worktree)`（84695402）：

| 来源 | CodeArts 下的实际路径 |
|---|---|
| `Path.config`（= `KERNEL_CONFIG_DIR`） | `~/.codeartsdoer/{plugin,plugins}/` |
| 从 `directory` 向上找到 `worktree` 的 `.codeartsdoer` | `<project>/.codeartsdoer/{plugin,plugins}/` |
| home 下的 `.codeartsdoer` | `~/.codeartsdoer/`（与第一条重合） |
| `$OPENCODE_CONFIG_DIR` | 未设置 |

**导出**：loader **只读 `mod.default`**（`Ku0`，84702586）。`default` 必须是**对象**，含 `server()`（或 `tui()`，
二者不能同时有），`id` 必须是 trim 后非空字符串。兜底分支 `G(mod)` 才是「遍历所有 export 找 function」。

```ts
export default {
  id: "ci-notch",
  async server(ctx: any) {                 // ctx = { client, project, worktree, directory, serverUrl, $ }
    return { "permission.ask": async (input: any, output: any) => { /* output.status = "allow" | "deny" */ } };
  },
};
```

**`permission.ask`**（调用点 72060990，`permission-extension` / `Rvn`）：

```js
let o={...e,patterns:i,always:r,ruleset:u}, c={status:"ask"};
if(yield*...n5.trigger("permission.ask",o,c)...,
   c.status==="allow")return ... yield*Nn.succeed(void 0);
if(c.status==="deny")return yield*new Dt.DeniedError(...);
return yield*t.ask(o)      // 交回内核，走正常 TUI 弹窗
```

- input = `{id, sessionID, permission, patterns[], metadata{}, always[], tool?:{messageID,callID}}` + 追加的 `ruleset`
  （`id` 由核心在 hook 之后生成，hook 里可能拿到 undefined）
- output 初始 `{status:"ask"}`，**合法值仅 `ask | allow | deny`**；`allow` 跳过询问，`deny` 抛 `DeniedError`，
  保持 `ask` 则落回 TUI 弹窗
- **串行 await**：`Plugin.trigger` 是 `for (…) yield* promise(...)`（79605736），
  handler 不 resolve → **整次工具调用一直挂着，此路径无超时**
- handler 抛异常会被 catch 吞掉并记日志，然后按 `ask` 继续（等于退回原弹窗）

**`event`**（79605736）：`subscribeAll()` 通配订阅，逐个调 `hook.event?.({event:{id,type,properties}})`，
在 `Effect.sync` + `forkScoped` 里触发，**不 await** ⇒ 只能观察，不能改变行为。

**全量钩子名**（`trigger("…")` 调用点枚举，共 20 个）：
`chat.headers`、`chat.message`、`chat.params`、`command.execute.before`、
`console.org.switch`、`experimental.chat.messages.transform`、`experimental.chat.system.transform`、
`experimental.chat.tools.resolved`、`experimental.session.compacting`、`experimental.text.complete`、
**`permission.ask`**、`prompt.paste`、`session.child.next`、`session.child.previous`、`session.parent`、
`session.redo`、`shell.env`、`tool.definition`、`tool.execute.after`、`tool.execute.before`

**client**：`baseUrl` 硬编码 `http://localhost:4096`，但 `fetch` 被换成
`Server.Default().fetch`（79603860）⇒ 走进程内，TUI 模式下不需要真监听端口。

**⚠️ 实测形状与 SDK 文档完全不同（2026-10-22）**：插件 ctx 里的 `client`
**没有 `permission` 也没有 `question` 命名空间**（`permissionType`/`questionType` 均为 `undefined`）。
它的 ownKeys 是 22 个：`_client, global, project, pty, config, tool, instance, path, vcs, session,
command, provider, find, file, app, mcp, lsp, formatter, tui, auth, event, directory`；
原型上只有一个生成方法 **`postSessionIdPermissionsPermissionId`**。
所以按 SDK 文档写的 `client.permission.reply(...)` / `client.question.reply(...)` **在本分支上根本不存在**。

权限回复的正确形式（`W9n` 包装器，内部 caller 就是这么调的）：
```js
await ctx.client.postSessionIdPermissionsPermissionId({
  sessionID, permissionID, response: "once" | "always" | "reject",
})
```

**但这个调用在 TUI 模式下会永久挂住**（【实测】：`eval` 之后既不 resolve 也不 reject，
连 404 都不返回；因为它发生在插件加载阶段，直接导致 TUI 起不来 —— 见 `AGENTS.md §7.1` 第 20 条）。
⇒ **事件式作答在 TUI 模式下不可用**，除非内核以 `--port` 启动。

**加载失败的错误文案**（可直接反推原因）：
`must default export an object with server()` / `has invalid server export` /
`must default export either server() or tui(), not both` / `has invalid id type` / `has an empty id` /
`Plugin export is not a function` / `does not expose a … entrypoint` / `module is empty`

---

## 4. 能力评估

| 能力 | 可行性 | 证据 | 说明 |
|---|---|---|---|
| 通知「需要你批准」 | 高 | 【实测】`permission.ask` 钩子 | 复用现有 socket 协议，新写一个 `permission-ca` 动作 |
| 通知「这一轮结束」 | 高 | 【实测】`session.idle` | 比 Trae 的 git tag 轮询干净 |
| 就地批准 | 中 | 【实测】事件式已被排除 | 只剩阻塞式（见 §4）；**无法表达 `always`** |
| 提问卡 | 只读 | 【实测】无作答 API | ctx client 无 `question` 命名空间；与 CodeBuddy 同 |
| 跳回 CLI 终端 | 高 | 与 Claude/CodeBuddy 同构 | CLI 是 TUI，进程有 tty，走现有 `ps -o tty` |
| 跳回 GUI | 待办 | 【实测】bundle id + URL scheme | 见 §7 |
| 按平台开关 | 直接复用 | `AgentCapability` | 新增 `AgentType.codeArts`，能力上限先给 notify + jump |

### 就地批准的两条路线：**事件式已被实测排除**

| | 阻塞式（**保留**） | 事件式（**已排除**） |
|---|---|---|
| 做法 | 在 `permission.ask` 里 await 我们的 socket，答完返 `allow` / `deny` | `permission.ask` 放行，靠 `event` 收 `permission.asked` 发卡，点完调 API 回写 |
| 实测 | 待验（需要真卡片） | ❌ 回写 API 在 TUI 模式下**永久挂住**；且 ctx client 上没有 `permission` 命名空间 |
| TUI 表现 | **不弹窗**，弹窗被我们接管 | — |
| 语义 | **无法表达 `always`**（钩子层不持久化） | — |
| 风险 | 插件挂死 → 整次工具调用挂住，无内置超时，**必须自带 `setTimeout` 兜底** | — |

⇒ 实现时**只能按阻塞式设计**，并且卡片上的按钮只能有「允许 / 拒绝」两个，没有「始终允许」。

---

## 5. 实测结果（2026-10-22）

静态取证能证明「代码存在且会执行」，**不能证明「我们放进去的文件真的被加载」**。
以下四条已用探针（一次真实 CLI 会话 + 若干次启动）回答，**逐条【实测】**：

| # | 问题 | 结果 |
|---|---|---|
| 1 | 插件是否被加载 | ✅ 加载。生效目录 = **`~/.codeartsdoer/plugins/`**（复数），`kernel_data_dir=cli-data` 确认是 CLI 内核不是 GUI |
| 2 | `permission.ask` 的 input 实际形状 | ✅ 字段为 `permission` / `patterns` / `always` / `metadata` / `sessionID`；**确实没有 `id`**；output 默认 `{status:"ask"}`。⚠️ **没有 `tool` 字段**（静态取证时以为有，实现时 dump 到的真实 payload 里不存在，见 §9） |
| 3 | 写回是否可达 | ❌ **不可达**。ctx client 没有 `permission` 命名空间；原型上的 `postSessionIdPermissionsPermissionId` 在 TUI 模式下**永久挂住**（既不 resolve 也不 reject） |
| 4 | 提问是否只有事件 | ✅ 只有事件。`tool.before question` 之后直接是 `event question.asked`，**中间没有 `permission.ask`**；且 ctx client 上连 `question` 命名空间都没有 |

回复词表也是实测读到的：`permission.replied {sessionID, requestID, reply:"once"}`；
`question.replied {sessionID, requestID, answers:[["户外活动"]]}`。事件流健康
（`message.part.updated` / `session.updated` / `message.part.delta` / `tui.toast.show` 等全部可见），
`session.idle` 真实存在 ⇒ **只读通知这条路是通的**。

### 由此得出的结论

- **只读通知 + 跳回 CLI：做。** 事件流已实测可用，这是本轮唯一无争议的产出。
- **就地批准：只剩阻塞式一条路。** 在 `permission.ask` 里 await 我们的卡片再改 `output.status`，
  代价是无法表达 `always`（钩子层不持久化）。事件式已被实测排除。
- **提问卡：只能只读**，同 CodeBuddy——作答需要的 API 在这条链路上不存在。

### 闸门表（事先定死，避免阴性结果被事后解释）

| 观测 | 结论 |
|---|---|
| 两个导出形式都无 `eval` 日志 | **不可行**，P3 结案；不走 serve/SSE 那条 GUI 通道 |
| 加载成功、事件流正常 | **通知可行**（`session.idle`），P3 至少做到只读 |
| `reply-reject ok` | **就地批准可行**（事件式），可进入实现 |
| `reply-reject failed`（无 HTTP server / 401 / not found） | 就地批准降级为「阻塞式待验」；本轮只写「只读可行」 |
| `permission.asked` 出现但无对应 `permission.ask` 钩子 | 钩子名不匹配；换 `tool.execute.before` 兜底观测 |

同一个未知数**最多重试一次**，不做无上限试探。

### 风险登记

- 上游 opencode 从 **v1.2.27** 起不再 trigger `permission.ask`（V2 改名为 `ctx.permission.hook("evaluate")`）。
  本分支仍保留，说明是**分叉保留的旧钩子，不是新特性** —— 随时可能在版本升级中被移除。（【文档】+【实测】）
- 插件在 agent 进程内运行，没有 hook 那样的 `timeout` 字段；任何阻塞都必须自己 `setTimeout` 兜底。
- 上游 V1 对象形式只认 `server`，不认 `setup`；写错会抛 `Plugin export is not a function`。

---

## 6. 建议

- **本轮只做 CLI**，GUI 列为待办（§7）。理由：GUI 的 edit/write/webfetch 全 `allow`，本轮验不到权限卡；
  且 GUI 体验本身不佳，优先级靠后。
- **实施顺序**（探针通过后）：`AgentType.codeArts` + 只读通知（`session.idle`）→ 跳回 → 再评估就地批准。
  先做只读部分的好处是不碰权限路径，插件崩了也只影响通知。
- 探针脚本：`scripts/probe-codearts.sh`（`install` / `report` / `uninstall` / `status`）。
  它**只写日志、不改 `output.status`、不阻塞、不启动 codearts** —— 跑会话是你自己的事。
- 不要为了拿到答案而在探针里做自动放行（红线：never auto-approve）。写回验证只用 `reject`。

---

## 7. GUI 待办（backlog）

扩展到 GUI 之前，**这些已经查过了，不要重查**：

已经定案的（【实测】）：

| 项 | 结论 |
|---|---|
| 启动者 | 内置扩展 `huaweicloud.codearts-snap` → `spawn(kernel, ["--port=N","serve"])` |
| 内核二进制 | `~/.codeartsdoer/CodeArts_Agent/AgentKernel_Vscode_26_10_0_1_0_0-1159287104046016`，与 CLI 不同 sha256 |
| 数据目录 | `~/.codeartsdoer/codearts-data`（与 CLI 的 `cli-data` 分开，各有 `opencode.db`） |
| 是否传 `--pure` | **否**，扩展里 `--pure` / `OPENCODE_PURE` 均 0 命中 ⇒ 外部插件照常加载 |
| 插件 glob | GUI kernel 里有逐字对应的 `{plugin,plugins}/*.{ts,js}` |
| 权限策略 | edit/write/webfetch = `allow` ⇒ GUI 侧权限需求极低 |
| 会话数据 | `codearts-data/opencode.db`，`storage/session_file_diff/`（12 个子目录） |
| 另一处 `plugins/` | `ExtensionManager.getComponents` 扫的是**扩展安装目录**下的 `plugins/*.ts`，只产出元数据，不是插件加载器 —— 别被它误导 |

还没查的（GUI 扩展时再动）：

1. GUI kernel 的 `KERNEL_CONFIG_DIR` 实际值（静态只能推定为 `~/.codeartsdoer`，未运行时确认）
2. GUI 的 session id 格式与 `codearts-data/opencode.db` 的对应关系
3. GUI 跳回方式：激活 App + URL scheme（`codearts-agent://`）能否定位到具体会话窗口
4. GUI 下 `serverUrl` 是真实端口还是仍是 `opencode.internal`

---

## 9. 就地批准实现后的实测（2026-10-22）

阻塞式路线按 ADR 0008 接通，允许 / 拒绝都验证过。实现过程中推翻了三条原本的假设，
也踩到了三个 socket 运行时怪癖——它们全部只在「Node 客户端 + 我们的半关闭协议」这个组合下出现。

### 9.1 `permission.ask` 的 input 没有 `tool`

dump 到的真实 payload（`edit` 一次，截断）：

```
{"permission":"edit","patterns":["Users/hezi/Downloads/test_write_edit.md"],
 "always":["*"],
 "metadata":{"filepath":"…","diff":"Index: …"},
 "sessionID":"ses_e9c8…"}
```

`permission` 取值为 `edit` / `read` / `external_directory_read` / `sandbox_risk_command`。
卡上的工具名只能从 `permission` 取，`tool` 那条静态结论是错的。

### 9.2 三个 socket 怪癖

| 现象 | 实测 | 对策 |
|---|---|---|
| 客户端半关闭后读不到回执 | Node `net.connect` 0–2/10，`allowHalfOpen: true` 无效；同服务 Python 客户端 10/10 | 服务端**只对 `permission-ca`** 允许「JSON 完整即分发」，客户端保持连接读回执（不改其他动作的 EOF 语义） |
| 连接被接受但 `connect` 事件从不触发 | 3 次里 1 次：app 有 `conn-accept`、无 `conn-handled`，客户端 100 秒后超时 | 2 秒握手超时 → 销毁重试（最多 3 次） |
| 写入阶段被 RST | `EPIPE` 在 1–3ms 内，app 完全没见到请求 | 同上，靠握手/写完成判据触发重试 |

### 9.3 一条踩过的错误设计

超时之后**不能**重试。超时意味着服务端很可能已经收下请求并正在等用户；再发一次会把
100 秒的阻塞变成 200 秒（实测），还可能在服务端留下第二张卡。重试的唯一合法条件是
「请求根本没写出去」。

### 9.4 已知代价（接受）

- 卡片只有「允许 / 拒绝」，没有「始终允许」——钩子层不持久化。
- 卡片无法按 `tool_use_id` 精确回收：input 里没有 id，只能靠决定、peer-gone 或 TTL。

---

## 10. 四层验收记录（2026-10-22）

### 10.1 100 秒超时退回 TUI —— 通过

一次真实 `edit` 权限请求，全程不点刘海。数字全部取自 `/tmp/coder-island-codearts.log`
与 `~/Library/Logs/CoderIsland/hook-ingress.log`：

| 时刻 (UTC) | 事件 |
|---|---|
| 12:37:03.432 | 插件进入 `permission.ask` |
| 12:37:05.436 | 第一次连接 2 秒没握手 → 销毁重试（请求未写出，重试合法） |
| 12:37:05.4 | 第二次送达，服务端 `conn-handled action=permission-ca` |
| 12:38:45.644 | `request permission-ca -> timeout after 100000ms` |
| 12:38:45.645 | `permission.ask -> ask in 102213ms`（output 保持内核默认 `ask`） |
| 12:38:52 | `Retire … reason=peer-gone age=107s` |

超时之后没有任何 `retry`。CodeArts 自己弹出编辑确认，允许后工具正常执行完。
102213 ms 而非 100000 ms 的差额来自握手失败那 2 秒与 200 ms 重试延迟，符合预期。

### 10.2 重复出卡不是 bug

同一轮任务里共 10 条 `PermissionRequest`：`edit` → `edit` → `read` →
`external_directory_read`×2 → `external_directory`×2 → `glob` → `read` →
`external_directory` → `external_directory_write`。其中 8 条由用户从刘海直接允许
（`Answer … decision=allow`，年龄 2–23 秒），其余两条都走满了 100 秒退回 TUI
（第二条 `age=104s`）。根因是 `codearts_cli.json` 里没有 permission 规则，读操作也要问；
以及回合结束后 CodeArts 会往 `~/.codeartsdoer/memory/<会话目录>/` 写记忆，那是一次项目外的
`write`，照样要权限。两条都记进了 `docs/known-gaps.md`。

### 10.3 跳回 iTerm2 —— 通过

同一 iTerm2 窗口开两个标签，焦点先停在第 1 页的 shell，点刘海里 CodeArts 那一行，
切到了第 2 页的 TUI。`detectTerminalForProcess(pid:)` 走父进程链，pid 是 CodeArts 自己。

### 10.4 设置页状态 —— 通过（修过一次）

首次验证失败：文件 hash 与 bundle 不同时，重开设置页仍显示 `installed`。原因是设置窗口被
强引用复用，行上的 `.onAppear` 只在首次挂载时触发。改为监听
`NSWindow.didBecomeKeyNotification` 后，重开即显示 `outdated`，点 Install 后 hash 复原
（`6fbb27bb…`）。

---

## 11. 降低卡量的配置建议（未应用；**已被 §12 推翻**，别按这节动手）

> **2026-11-20 更新**：本节的假设（读操作出卡 = 配置缺 permission 规则）已被实测推翻——内核规则集
> 里本来就有 `read:allow`，卡是插件在内核求值**之前**白发出来的，配置写了也没通路。见 §12 与
> `docs/codearts-card-volume.md`。本节保留是因为「顶层写法实测无效」与 global.json 归一化陷阱
> 两条实测边界仍然成立、以后还会用得上。

`codearts_cli.json` 是用户自己的环境，**本项目不改它**（AGENTS §9）。这里只留做法与实测边界，
省得下一个人重试。

Schema 从 `~/.codeartsdoer/installers/bin/codearts` 读出（不是按文档猜）：

- `PermissionAction = "ask" | "allow" | "deny"`
- `PermissionRule = PermissionAction | record(pattern → PermissionAction)`
- 已知键：`read` / `edit` / `glob` / `grep` / `list` / `bash` / `task` / `external_directory` /
  `todowrite` / `question` / `webfetch` / `websearch` / `codesearch` / `lsp` / `doom_loop` / `skill`，
  其余键走 `catchall`

**实测失效**：把 `"permission": {read:"allow", …}` 写在配置**顶层**，进程 21:07:21 启动
（晚于写入 20:58），同一会话仍然出现 `tool=read` 的 `PermissionRequest`（13:10:45Z）。

**未验**：同样的键放到 `agent.build.permission` 下。二进制里 fork 的合并是
`let c = e.build?.permission ?? {}` 再 `{...c, …注入项}`，所以那里更可能生效，但没有实跑过。

建议片段（是否应用由用户决定，应用后需重启 CodeArts）：

```json
"agent": {
  "build": {
    "permission": { "read": "allow", "glob": "allow", "grep": "allow", "list": "allow" }
  }
}
```

取舍：`external_directory_read` 放行等于允许读项目外任意路径，风险高于读项目内文件；
`edit` / `bash` 建议保持 `ask`——它们正是需要人看一眼的两类。

---

## 12. 卡量根因修正与插件侧过滤（2026-11-20）

§11 的配置路线被本轮实测推翻，完整取证链、修复设计与验证状态见 **`docs/codearts-card-volume.md`**，
决策记录见 **`docs/adr/0014-codearts-ruleset-card-filter.md`**。要点：

- 内核在评估自身 ruleset **之前**触发 `permission.ask` 插件钩子【实测，日志 1ms 配对】，
  而 ruleset 里厂商模板早已放行 read/glob/grep/webfetch/external_directory(+_read)——
  这些卡（≈87%）是白发卡，答不答都不改变结果。
- run mode（manual/auto/full-access）只是 bash_mode 开关，只注入 `bash:*` 规则，管不到文件权限。
- 修复在插件 `coder-island.ts`：钩子 input 自带 ruleset，白名单 ∩ 无歧义放行 → 跳过发卡，
  `output.status` 保持 `ask` 交给内核（结构上不可能静默放行，红线 §6.4 安全）。
- 本轮**没有改任何用户配置**；曾获同意的两条配置变更经实测确认不需要。
- `agent.build.permission` 对当前 CLI 内核无通路进 ask 规则集（推翻 §11 的推断）；global.json 的
  归一化陷阱（4 个 permission 的 pattern 被强制改 `*`）维持原文警示。




