# ADR 0019：CodeArts 就地作答走插件的 `client._client.post`，app 不直连 HTTP

日期：2026-11-20　状态：已接受（实现已落地；只读 GET 与写 POST 都经真会话实测，`×` 走作废也实测到位）　证据：`docs/codearts-question-answer-entry.md`

## 背景

批次 2 把 CodeArts 的问题做成了只读卡（通知 + 跳回，ADR 0018）。批次 3 要做就地作答，前提是
"在插件事件上下文里到底能不能调出答复入口"。两轮非破坏性探测的结果：

- 照二进制 SDK 类型声明写的 `client.question.list()` **在插件 ctx 里不存在**【实测 `no-list`】——
  `ctx.client` 有 22 个命名空间（`session/permission?/tool/file/app/tui/event/…`），**没有 `question`**。
  类型声明与实际投递的 client 不是一回事，这条与 AGENTS §7.2「文档可能滞后，以产物为准」同形。
- 换成通用客户端 `client._client.get({url:"/question"})` **1ms 返回**，挂起的问题就在里面
  【实测 `get ok rows=1 pendingInList=true`】，没撞上 §7.1 item 20 的挂起。
- `ctx.serverUrl` = `http://localhost:4096/`，但 `lsof -iTCP:4096 -sTCP:LISTEN` 无输出、
  外部 `curl` 连不上【实测】。所以这条调用是**进程内**的 fetch 桥，app 侧不可能自己 POST。

## 备选与取舍

| 方案 | 结论 |
|---|---|
| 插件调 `client.question.reply(...)` | **不可行**【实测】。该命名空间在插件 ctx 里不存在；继续照 SDK 声明写等于把一个未验证的字段当接口 |
| App 直接 POST `/question/{id}/reply` | **不可行**【实测】。TUI 无对外监听（ADR 0018 的结论，本轮用 `lsof` + `curl` 两种方式复核） |
| 插件调 `client._client.post({url:"/question/{requestID}/reply", path:{requestID}, body:{answers}})` | **选定**。与内核自己那条路由、TUI 自己那份调用逐字段同形【二进制】；只读那一半已实测可用 |
| 由被 await 的 `permission.ask` 承载答复 | **弃**。问题不是权限事件，借它答题会把红线 4 的判定面扩大到语义无关的通道上 |
| 轮询 `GET /question` 等答案变化 | **弃**。答复入口本来就是 POST，轮询只是把竞态做得更难对齐 |

## 决策要点

1. **只测只读，再谈写**。两轮探测全程不碰 `reply`/`reject`：那会把用户真正的问题替他答掉（红线 4）。
   写路径的第一次实测必须发生在一个"允许被答掉"的测试问题上，且要事先说清这是测试。
2. **答复必须由点击驱动，默认不答**。插件在 `question.asked` 时持一条有界入站连接，只有 app 回来说
   用户点了某个选项才 POST；超时/断连一律什么都不做，问题留在 TUI 里等用户。
3. **`question.replied` 是取消信号**。用户很可能在终端里自己答了；插件收到该 requestID 的 replied 就必须
   放弃挂着的连接和任何未发出的 POST，否则会把已答完的问题再答一次（同一纪律见 §7.1 item 26/30）。
4. **`×` 在 CodeArts 问题卡上不 POST reject**。各平台 `×` 语义本就不同（`docs/card-actions.md`），
   替用户"拒绝"不是更省一步，而是未经同意的一个答案。
5. **探测代码是一次性的**。步骤 2 落地时 `probeQuestionApi` / `probe2` 相关 diag 一并删掉，
   改成正式路径自己的状态行（`question.reply -> …`），别把 TEMPORARY 留在主干上。
