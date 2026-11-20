# CodeArts 就地作答的入口到底在哪（批次 3 探测两轮）

> 结论先说：**能答**，但入口不是文档/类型声明里那个 `client.question.reply`。
> 插件拿到的 `ctx.client` **没有 `question` 命名空间**【实测】，可用的形状是它下面的通用 HTTP 客户端
> `client._client`，且这条调用只在**进程内**成立。决策见 `docs/adr/0019`。
>
> 证据等级标注：**【实测】**= 本机跑出来的；**【二进制】**= 从 `~/.codeartsdoer/installers/bin/codearts`
> （26.11.11，导出 `/tmp/codearts-strings.txt`）读到的类型声明与调用点；**【推断】**= 由前两者推出来。

## 1. 第 1 轮：照 SDK 声明写 → `no-list`【实测】

探测挂在 `event` 钩子 relay 之后（`type==="question.asked"` 且属于被跟踪会话），
`Promise.race` 配 `setTimeout(3000)` + `unref`，只调只读 `client.question.list()`。真会话现场
（2026-11-20，pid 71374 / ses_e079c304，`/tmp/coder-island-codearts.log`）：

```
09:57:37.070Z question.probe no-list pending=que_1f863deac001mzWdtrtk3Gvk1E hasClient=object hasQuestion=undefined hasList=undefined
```

同轮 relay 链路本身正常（heartbeat 计数 `question.asked=1 question.replied=1`、
`send event-ca -> ok attempt=0 acked`），所以**不是事件没到**，是插件 ctx 里没有这个命名空间。
二进制里的 `question.list` 是内核 HTTP 路由的 `operationId`，与插件 client 不是一回事。

## 2. 第 2 轮：先把 ctx 表面打出来 → 只读可用【实测】

改成一轮 `Object.keys` diag（不 await）+ 按 `question.list → _client.get → client.get` 择优调用：

```
10:06:09.235Z question.probe2 surface pending=que_1f86baf4f001wuZTiZYs8DwEkY via=_client.get serverUrl=http://localhost:4096/
    clientKeys=["_client","global","project","pty","config","tool","instance","path","vcs","session","command","provider","find","file","app","mcp","lsp","formatter","tui","auth","event","directory"]
    coreKeys=["buildUrl","connect","delete","get","getConfig","head","interceptors","options","patch","post","put","request","setConfig","trace"]
10:06:09.236Z question.probe2 get ok rows=1 pendingInList=true in 1ms via=_client.get
    raw={"data":[{"id":"que_1f86baf4f001wuZTiZYs8DwEkY","sessionID":"ses_e07946495ffefeaNV9nNK2FBTA","questions":[{"header":"测试单选题","question":"…","options":[{"label":"选项A","description":"…"},{"label":"选项B","description":"…"}]}],"tool":{"messageID":"msg_…","callID":"chatcmpl-tool-…"}}],"request":{},"response":{}}
```

三个可用事实：

1. `ctx.client` 有 22 个命名空间，**没有 `question`**；`client._client` 是完整 HTTP 客户端
   （`get/post/put/patch/delete/connect/options/trace/request`）。
2. 只读列表在提问挂起时 **1ms 返回**，且挂起的那条就在里面（`pendingInList=true`）——
   没撞上 item 20 的挂起。
3. 载荷比批次 2 记的更宽：选项是 `{label, description}`，**没有 `multiSelect`**，
   顶层还带 `tool:{messageID, callID}`。`requestID` 用的字段名在 asked 侧是 `id`。

## 3. 写端点形状【二进制】

生成的 SDK 客户端源码（同一次导出）把三个操作都写清了：

```js
reply(r,e){ let s=t([r],[{args:[{in:"path",key:"requestID"},{in:"query",key:"directory"},
        {in:"query",key:"workspace"},{in:"body",key:"answers"}]}]);
  return (e?.client??this.client).post({url:"/question/{requestID}/reply",...e,...s,
    headers:{"Content-Type":"application/json",...}})}
```

内核路由侧：`.post("/:requestID/reply", … Qt.reply({requestID, answers}) …)`；
校验失败的原文是 `answers must be strings, e.g. [["option1"]]`。
TUI 自己作答走的是同一个载荷：`client.question.reply({requestID: request.id, answers: se})`，
其中 `se` 按**问题顺序**每问一个数组（`questions.map((_, i) => v.answers[i] ?? [])`）。

【推断】插件侧等价调用 = `client._client.post({url:"/question/{requestID}/reply",
path:{requestID}, body:{answers:[[label]]}, headers:{"Content-Type":"application/json"},
query:{directory}})`。写路径**尚未实测**——它需要一个可以被答掉的问题，不能拿用户真问题试。

## 4. `serverUrl` 是名义值，app 直连这条路仍然死【实测】

`ctx.serverUrl` 是 `http://localhost:4096/`，看着像可以绕开插件直接 HTTP。复核结果：

```
lsof -nP -iTCP:4096 -sTCP:LISTEN   → 无输出
curl -m 4 http://localhost:4096/question → (7) Failed to connect … （http=000）
```

所以 TUI 模式下**没有对外监听**（ADR 0018 的结论没变，且现在有了第二种测法）；
插件里那次 GET 之所以 1ms 成功，【推断】是 client 构造时把 `fetch` 接在了进程内的 server 实例上，
`serverUrl` 只当 base URL 用。结论：**答复只能借插件走**，app 侧无法自己 POST。

## 5. 由此定下的实现路径（批次 3 步骤 2，已落地）

| 环节 | 做什么 | 约束 |
|---|---|---|
| 插件 | `question.asked` 时改走 `request("question-ca", …)` 持一条**有界**入站连接等 app 回话 | `event` 钩子内核不 await，长等不会卡 CodeArts；等待仍要有上限，超时=什么都不做 |
| app | 新 action 出**可点**问题卡（现有 `attachQuestionCard` 是只读 notice 卡），点击把 `answers` 写回那条连接 | 退休仍按 `requestID` 配对（item 26/30 的纪律） |
| 插件 | 拿到答案后调 §3 的 `_client.post(...reply)`，一行 diag 记状态 | **默认不答**：只有用户真点过才 POST（红线 4） |
| 竞态 | 用户在 TUI 自己答了 → `question.replied` 到 → 插件必须放弃挂着的连接与 POST | 否则会把已经答完的问题再答一次 |
| `×` | 对 CodeArts **不** POST reject | 先读 `docs/card-actions.md`：同一个 `×` 各平台语义不同 |

落成的样子（实现轮，代码在同一分支）：

- 插件：`questionAskMode` 决定一条 ask 走哪条路——**一个问题且有 requestID** 才走
  `request("question-ca", {session_id, request_id, tool_input:{questions}, cwd}, QUESTION_WAIT_MS)`；
  多问题、无 id 仍旧 `send event-ca`（只读 notify + jump）。回来只有
  `questionAnswersToPost` 认得的 `{answers:[[非空字符串]]}` 才发 POST，其余一律 `question.hold -> nothing`。
  `QUESTION_WAIT_MS = 330000`，刻意大于卡片 TTL 的可配上限 300s：app 一定先决定，晚到的点击才不会丢。
- app：`question-ca` 与 `permission-ca` 共用早期派发白名单（`HookServerSocket.pluginHeldActions`，
  函数改名 `hasCompleteDecisionRequest`）——插件读不到半关之后的回复，这是唯一能持连接的机制。
  卡片进 `pendingRequests`（`type:.ask, origin:.codeArts, toolUseId=dedupeKey=requestID`），
  所以重试走 `rebindTarget` 重绑而不弹第二张，退休走那条按 toolUseId 配对的通用路径。
  答复体 `buildAskReplyBody(origin:.codeArts)` = `{"answers":[[label]]}`；
  `×`/TTL/关通知/解析不出问题四种结尾都是 `{}`，`buildAskCancelBody` 只对 Claude 发 deny。
- 第 1 步的 TEMPORARY 探测已删（ADR 0019 要点 5）。

### 写 POST 的真会话实测（2026-11-20，三次提问，代码 `3931254`）

| 用户动作 | 插件事件上下文 | app 侧 | 内核是否接受 |
|---|---|---|---|
| 点选项 | `question.reply ok id=que_1f885789b001jg68v88Vpl7puh in 12ms answers=[["是，开始测试"]]` | `QuestionRequest` → `Answer decision=answer age=4s` | 同一秒 `QuestionAnswered`，heartbeat `question.asked=1 question.replied=1` |
| 自由文本输入框提交 | `question.reply ok id=que_1f885f9ec001ueXWYmJNZQS1jI in 9ms answers=[["我不想听 我不想听"]]` | `Answer decision=answer age=9s` | 同上，`replied` 计数 +1 |
| 点 `×` | `question.hold -> nothing id=que_1f8866f970017zwANIcdrFgIuq`（**没有任何 POST**） | `Answer decision=void age=2s` | 问题仍在 TUI 里等，用户随后自己答，`replied` 才 +1 |

全程 `kernelError` 0 次、`question.reply timeout` 0 次、`QuestionRebind` 0 次（三次都是首发即达），
`lifecycle.log` 三条 `conn-handled action=question-ca` 对应三条被持有的连接。
唯一一条 `conn-drop bytes=0`（10:34:05）发生在旧 CodeArts 进程退出时——紧跟着就是
`row-remove … reason=pid-gone`，与本路径无关。

结论：**答复链路可用，且默认不答这条红线在真会话上成立**。自由文本不需要额外实现（步骤 3 因此
只剩"多选"这个 CodeArts 载荷里根本不存在的字段）。判据以后是回归基线：再改动这段时，
三次动作应分别得到 `answer / answer / void`，而不是多出一次 POST。
