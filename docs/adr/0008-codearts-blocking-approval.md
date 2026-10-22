# CodeArts 的就地批准走阻塞式，不走事件式

CodeArts 插件要拦截一条权限请求时，**在 `permission.ask` 里 await 卡片、拿到决定后改
`output.status`**；不使用「`event` 观测 + API 回写」那条路。
理由不是理论比较，是**事件式已被实测排除**。

## 为什么（2026-10-22，measured）

**1. 事件式需要的 API 在这条链路上根本不存在。**
插件 ctx 里的 `client` 不是完整 SDK client：它的 22 个命名空间里**没有 `permission`，也没有
`question`**。实测 `client-introspect`：`ownKeys` 为 `_client / global / project / pty / config /
tool / instance / path / vcs / session / command / provider / find / file / app / mcp / lsp /
formatter / tui / auth / event / directory`，`permissionType` 与 `questionType` 均为 `undefined`。
按 SDK 文档写的 `client.permission.reply(...)` / `client.question.reply(...)` 会直接抛
`TypeError: undefined is not an object`。

**2. 唯一可用的回复方法在 TUI 模式下永久挂住。**
ctx client 原型上唯一的权限回复方法是 `postSessionIdPermissionsPermissionId`
（内部 caller 的形式为 `{sessionID, permissionID, response}`）。实测：调用它之后
**既不 resolve 也不 reject，连 404 都不返回**。因为它发生在插件加载阶段，内核的插件加载被
卡住，TUI 根本出不来——四次启动全部停在同一行日志。这条已升级为项目级红线，见
`AGENTS.md §7.1` 第 20 条：**插件里任何 `await` 都必须包 `Promise.race` 超时**。

**3. 阻塞式的失败模式是安全的，事件式不是。**
`permission.ask` 的 output 初始就是 `{status:"ask"}`，内核只在 `allow` / `deny` 时短路，
其余一律落回 `t.ask(o)` 走原本的 TUI 弹窗。于是所有出错路径——app 没运行、socket 连不上、
超时、插件抛异常（内核 catch 住后按 `ask` 继续）——**全部收敛到「退回原生体验」**。
反过来看事件式：一旦挂住，整次工具调用卡死，且这条路径**没有内置超时**
（插件不同于 hook，没有 `timeout` 字段）。

## 代价（认下，不打算绕）

- **卡片上只能有「允许 / 拒绝」，没有「始终允许」。** 钩子层没有持久化语义，`output.status`
  的取值域只有 `ask | allow | deny`，`once | always | reject` 是另一层（用户对弹窗的回复）。
  想表达 `always` 只能走事件式，而事件式不可用。
- **卡片会滞留到 TTL。** `permission.ask` 的 input **没有 `id`**（实测），所以事后没有可信信号
  把「这次调用结束了」关联回那张卡，ADR 0006 的 `tool_use_id` 精确匹配路径对 CodeArts 不生效。
  沿用 Claude 那条已知缺口的处理方式：不猜，让卡片活到 TTL。
- **钩子是串行 `await` 的。** `Plugin.trigger` 是 `for (…) yield* promise(...)`，一个 handler
  不 resolve 就轮不到下一个，整次工具调用一起等。因此插件侧必须有自己的超时兜底。

## 上游对照（决定这条要留一条编号的原因）

上游 opencode 从 **v1.2.27** 起就不再 trigger `permission.ask`（V2 改名为
`ctx.permission.hook("evaluate", …)`），本分支仍保留——说明它是**分叉保留的旧钩子，不是新特性**。
也就是说阻塞式依赖的这个入口随时可能随版本升级消失，这个事实必须留在决策里，
否则后人会误以为它是稳定契约。

## 重新评估的触发条件

- 内核以 `--port` 启动时，事件式是否变得可用（当前 TUI 模式走进程内 fetch 并挂住）；
- CodeArts 升级后 `permission.ask` 被移除或改名；
- ctx client 上出现 `permission` / `question` 命名空间；
- 出现官方插件文档覆盖 `permission` 回复 API。

四者任一出现，优先回到「事件式 + 完整 `once`/`always`/`reject` 语义」。
