# CodeArts Agent 接入调研（2026-10-22）

结论先行：**CodeArts 不是「只能通知」的平台**。它是一个 opencode 的厂商分支，保留了 opencode 的
插件系统，`permission.ask` 钩子就在二进制里。所以「弹卡 + 就地作答」在原理上可达，代价是**我们要
往它的插件目录放一个 JS 文件**，而不是写 settings.json。这条路径比 CodeBuddy 更重，但比 Trae 更轻
（Trae 只能轮询 git tag）。

证据标注：**【实测】** = 这台机器上读到的产物 / 二进制 / 运行输出；**【推断】** = 由实测结构推出、
尚未跑通；**【文档】** = 厂商文档或上游说明（本次没有可用的官方文档，全部结论都不属于这一类）。

---

## 1. 形态（【实测】）

| 项 | 值 |
|---|---|
| GUI | `/Applications/CodeArts Agent.app`，bundle id `com.huawei.codearts.agent`，26.10.0，765 MB |
| GUI 底座 | VS Code 分支（`~/.codeartsdoer/CodeArts_Agent/Vscode_26_10_0-…`，扩展目录 `~/.codearts-doer-for-coding/extensions`） |
| URL scheme | `codearts-agent`（Info.plist `CFBundleURLTypes`） |
| CLI | `~/.codeartsdoer/installers/bin/codearts`，115 MB，Mach-O arm64，**bun 打包的 opencode 分支** |
| CLI 配置 | `OPENCODE_CONFIG=~/.codeartsdoer/codearts_cli.json`，内容只有 `{"$schema":"https://opencode.ai/config.json","lsp":false}` |
| 数据目录 | `KERNEL_DATA_DIR=~/.codeartsdoer/cli-data`（`storage/`、`log/`、`checkpoint/`…） |
| 项目级目录 | `<repo>/.codeartsdoer/`（agents、rule、skills、mcp、experience-reuse）——**没有转录** |
| 分支自有配置 | `~/.config/opencode/hm.jsonc` 与 `<repo>/.opencode/hm.jsonc`，字段含 `disabled_hooks` / `disabled_tools` / `disabled_agents` |

`codearts --help`（【实测】）暴露的命令值得记：`serve`（无头 server）、`attach <url>`、
`run [message]`、`session`、`export [sessionID]`、`debug`，以及一个关键开关：

```
--pure    run without external plugins
```

`--pure` 的存在等于承认「默认会加载外部插件」。这是本次调研最重要的一条：**插件是官方支持的扩展点，
不是我们硬塞进去的**。

## 2. 三个可能的接入面

### 2.1 插件钩子（推荐）

二进制里保留了 opencode 的插件加载器（【实测】，minified JS）：

```js
for (let f of await glob.scan("{plugin,plugins}/*.{ts,js}", {cwd, absolute:true, dot:true, symlink:true}))
    list.push(pathToFileURL(f).href)
```

同时 `pluginSpecifier` / `pluginOptions` 支持配置里写 `plugin: ["pkg"]` 或 `["pkg", {...}]`。

钩子触发名（【实测】，字符串表逐条命中）：

| 钩子 | 用途 |
|---|---|
| `permission.ask` | 权限请求询问我们 → 可改 `output.status` |
| `tool.execute.before` / `after` | 工具调用前后；提问类工具也走这里 |
| `session.idle` | 一轮结束 |
| `chat.message` / `chat.params` | 消息级 |

事件流（【实测】，TUI 与 wire 两层都出现）：`permission.asked` / `permission.replied` /
`question.asked` / `question.replied` / `question.rejected` / `session.status`（`busy`/`idle`）/
`session.error`。权限回复的取值是 `once | always | reject`。

**这意味着**：`permission.ask` 与 Claude Code 的 `PermissionRequest` 语义等价——我们可以阻塞，
把卡片交给用户，再把 `once`/`always`/`reject` 回填。**就地作答在这一层是可行的（【推断】，
钩子存在但本机未跑通一次真实会话）。**

### 2.2 无头 server + SSE

`codearts serve` + `codearts attach <url>`（【实测】帮助文本）说明内核能当独立 server 跑。二进制里
还能看到 IDE ↔ 内核的 wire 契约（【实测】）：

```
invoke 方法: chat / create_session / close_session / permission_reply / abort_session / question_reply / status_query
消息:       register / register_ok / heartbeat / tool_event / tool_done / session_status
```

这条路能做「订阅事件 + 回复权限」，但它**是 GUI 正在用的那条通道**（【推断】：GUI 是 VS Code 分支，
扩展通过它驱动内核）。两个客户端抢同一条通道，失败模式是静默的，不建议走。

### 2.3 文件轮询（兜底）

`cli-data/log/` 有 `experience-*.log` 与 `kernel-*.log`，`storage/session_diff/*.json` 有会话 diff。
**没有找到逐条消息的转录**（【实测】：`storage/` 下只有 `permission`、`sandbox`、`session_diff`）。
所以「读转录推状态」这条路在 CodeArts 上不成立——这一点和 CodeBuddy 相反，反倒省掉了猜的诱惑。

## 3. 能力评估

| 能力 | 可行性 | 证据 | 说明 |
|---|---|---|---|
| 通知「需要你批准」 | 高 | 【实测】`permission.ask` 钩子 | 复用现有 socket 协议，另写一个 `permission-ca` 动作即可 |
| 通知「这一轮结束」 | 高 | 【实测】`session.idle` | 比 Trae 的 git tag 轮询干净 |
| 就地批准 | 中高 | 【推断】钩子可改 `output.status` | 需一次真实会话验证；失败模式同 Claude（阻塞等我们回） |
| 提问卡 | 中 | 【实测】`question.asked` + `question_reply` | **没找到 `question.ask` 这类钩子**，只有事件 → 大概率只能只读（同 CodeBuddy） |
| 跳回 CLI 终端 | 高 | 与 Claude/CodeBuddy 同构 | CLI 是 TUI，进程有 tty，走现有 `ps -o tty` |
| 跳回 GUI | 中 | 【实测】bundle id + URL scheme | 激活 App + 聚焦窗口，同 Trae（`docs/adr/0004`） |
| 按平台开关 | 直接复用 | `AgentCapability` | 新增 `AgentType.codeArts`，能力上限给 notify + jump，approve 待验证后再开 |

## 4. 代价与风险（与已有两个平台对比）

| | CodeBuddy | Trae | CodeArts（本方案） |
|---|---|---|---|
| 接入方式 | 改 settings.json 的 hooks | 轮询 git tag | **往插件目录放 JS 文件** |
| 我们能控制的失败面 | hook 脚本 exit 0 | 只读，零风险 | 插件在**agent 进程内**跑，抛异常可能连带权限流程 |
| 需要重启 | 否 | 否 | 是（插件在启动时加载） |
| 卸载 | 删 hook 条目 | 无 | 删文件 |

风险具体化：插件是 Bun 模块，我们要在里面开 UDS 连接、等回复。若我们的 socket 不可用而插件忘记
超时，**那次工具调用会一直挂着**——比 Claude 的 hook 更糟，因为 hook 是子进程、有 `timeout` 字段，
而插件没有等价的内置超时。所以插件里必须自己设 `setTimeout` 兜底 `reject`。

## 5. 尚未验证的三件事

1. **插件目录到底是哪个**。加载器用 `glob("{plugin,plugins}/*.{ts,js}", {cwd})`，`cwd` 由调用方传入；
   二进制里同时存在 `~/.config/opencode` 与 `~/.codeartsdoer`，无法从静态代码断定本项目会用哪个。
2. **`permission.ask` 的 input/output 精确形状**（字段名、`output.status` 的取值域）。opencode 上游是
   `{status: "ask" | "allow" | "deny"}`，但本分支的回复词表是 `once | always | reject`——两者是否同一层
   还没对上。
3. **提问是否真的只有事件没有钩子**。只读卡已经够用（能看能跳回），但决定了要不要多写一个状态机。

### 建议的探针（需要人跑，成本≈一次极短会话）

```bash
mkdir -p ~/.config/opencode/plugin
cat > ~/.config/opencode/plugin/ci-probe.js <<'EOF'
import { appendFileSync } from "node:fs"
const log = (m) => appendFileSync("/tmp/codearts-plugin-probe.log", `${new Date().toISOString()} ${m}\n`)
log("loaded")
export const CiProbe = async () => {
  log("handler built")
  return {
    "permission.ask": async (input, output) => {
      log("permission.ask " + JSON.stringify({ input, output }))
    }
  }
}
EOF
codearts run --help   # 先看这个子命令的参数，确认不会真的花 token
```

然后在一个**临时目录**里让 codearts 触发一次需要批准的操作（例如让它写一个文件），观察
`/tmp/codearts-plugin-probe.log`：

- 出现 `loaded` → 目录猜对了，外部插件确实加载
- 出现 `permission.ask {...}` → 钩子拿到完整 input，可据此定字段名与状态值
- 什么都不出现 → 换项目级 `<repo>/.opencode/plugin/` 再试一次

## 6. 建议

- **不要现在做**。SRS 把 CodeArts 排在 P2，而这条路径的前置（探针 1、2）需要你本机跑一次会话，
  且它的独有价值（就地批准）与 CodeBuddy 已覆盖的场景高度重叠。
- 真要做时的顺序：`AgentType.codeArts` + 只读通知（`session.idle` 一轮结束）→ 跳回 → 再评估批准。
  先做只读部分的好处是不碰权限路径，插件崩了也只影响通知。
- **和 Trae 的取舍**：Trae 只有 git tag 轮询，CodeArts 至少还有 `session.idle` 与 `permission.ask`。
  若将来只维护一个 GUI 平台，CodeArts 的接入质量更高。
