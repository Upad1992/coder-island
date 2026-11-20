# CodeArts 任务卡卡在 running：根因与修复（2026-11-20）

> 状态：**修复已过 fixtures（32/32），待真实会话验证**——插件需部署 +
> 重开 CodeArts 会话后，跑一轮任务观察行是否在完成时翻成 Just finished。
> 证据标注沿用仓库惯例：**【实测】** = 本机产物 / 日志 / 二进制实际读到；
> **【推断】** = 由实测推出、尚未跑通。

结论先行：行卡 running 不是合并事故（qoder 合并未触碰
`coder-island.ts`，部署版与 stable 源码 MD5 一致【实测】），也不是
d9a1ec4 的 sessionID 过滤误杀（那只是修了一个不存在的问题，见 §4）。
真正的断点是 **CodeArts 内核升级后 `session.idle` 事件不再投递给插件**，
而 11-20 早上 d88ef26 的 busy 转发让行第一次能进 running——结束信号
缺失随之暴露为"永远 running"。修复：把主会话 `session.status {type:"idle"}`
翻译成 `session.idle` 转发（app 侧零改动）。

## 1. 证据链（全部实测）

| # | 事实 | 出处 |
|---|---|---|
| 1 | ingress 里 `session.idle` 最后一次到达是 **2026-11-05T11:54:25Z**，此后为 0 | `~/Library/Logs/CoderIsland/hook-ingress.log` grep |
| 2 | 11-05~11-19 期间运行的插件是 10-22 版（**无过滤、无条件转发 idle**），也没转发过一条 | 插件提交时间线 3fcdc63→7a77779（10-22）→131f366（11-20） |
| 3 | ses_e086（11-20 14:17 本地）从 idle 被 busy 翻成 running 后，15 分钟内**只有 busy 刷新，无任何结束信号**，也无 parser/scan 翻转 | `status-trace.log`，`hook=session.status` 连续、无 `session.idle` |
| 4 | CodeArts 无逐条消息转录，「读转录推状态」不成立 | 本文件前史 `docs/codearts-investigation.md` §2.3 |
| 5 | CodeArts CLI 现版本 26.11.11（11-17 安装）；调研时的版本是 26.9.26 | `installers/bin/codearts --version`、investigation §1 |
| 6 | 26.11.11 二进制里 `session.idle` 仍存在（28 处），且发布点是 **级联**：`publish(Status,{sessionID,status:n})`，`if(n.type==="idle"){publish(Idle,{sessionID:t})}` | strings dump /tmp/codearts-strings.txt |
| 7 | status.type 的枚举只有 `["busy","idle"]` | 同上（`oZ=["busy","idle"]`） |
| 8 | busy 形态的 Status 到达插件正常（ingress 大量记录） | ingress `session.status` 行 |
| 9 | 26.9.26 时代插件能收到 `session.idle`（当时事件流实测清单里有它） | investigation §2.1 |
| 10 | 旧时代（≤11-05）ingress 里 idle 的频率是**每会话 4-5 条**，与真实轮次结束吻合，不是每迭代一条 | ingress 10-27、11-05 记录 |

事实 1+2 ⇒ 插件**根本收不到** `session.idle`（不是收到了被过滤）。
事实 5 ⇒ 断链窗口跨过一次二进制升级。事实 6+7+8 ⇒ 同一枚举的 busy 半边
活着，idle 半边（级联事件）死了——**【推断】升级改了级联事件向插件的
投递（或该级联路径本身），Status 事件通道完好**。

## 2. 为什么今早才炸

- 11-20 之前：行整场停在 Ready（没有 busy 转发），"结束信号缺失"不可见
  ——没有 running 就没有"该翻转"的期待。
- d88ef26（08:06）让行进 running；idle 断链立刻暴露为"任务完成后
  行卡 running"（用户 11-20 下午报告，ses_e086）。

## 3. 修复

插件 `CoderIsland/Resources/coder-island.ts` 的 `session.status` 分支：

- busy（原有）：转发 `session.status` + `tool_input {status:"busy"}` →
  app 翻 `.running`；
- **idle（新增）**：主会话的 idle 形态 Status 到达 → 翻译转发
  `hook_event_name: "session.idle"` → app 走既有 `"Stop","session.idle"`
  case（`.justFinished` + 完成音 + marker + 防重复响铃）。

红线自检（AGENTS §6.4）：翻译只发生在**事件转发**层，与权限卡无涉；
idle 的判定条件是 `eventSessionId === sessionId && status.type === "idle"`
（`shouldRelayIdle`，fixtures 锁死），子会话（Auto-Memory Extraction，
parentID=ses_silent）的 idle 不会误结束主会话行。

决策核心抽成纯函数 `shouldRelayIdle` / `extractStatusType` 导入
`__test`，`scripts/codearts-filter.test.ts` 新增 9 条 fixture（32/32 过）。

## 4. 副产品：d9a1ec4 修了一个不存在的问题

d9a1ec4（11-20 07:58）给 idle 转发加 sessionID 过滤，依据是
"ses_e09c 的子会话 idle 被转发导致行提前翻 Just finished"（AGENTS §7.1
item 26）。本轮核查：ses_e09c 时段（UTC 11-19T23:4x-23:5x）diag 里
**没有任何 `send event-ca` 行**，ingress 里也没有任何 `session.idle` ——
idle 从未到达 app。当时的"提前翻转"另有其因（status-trace.log 已 1MB
轮转清掉，无法复核，但与 idle 转发无关是坐实的）。过滤本身无害
（新翻译路径同样按 sessionID 过滤），但其动机记录（item 26 前半段）
与事实不符，已在 AGENTS §7.1 item 28 修正。

## 5. 残留与待验证

- **真实会话验证**：部署新插件 → 重开 CodeArts 会话 → 跑一轮任务 →
  行应在完成时翻 Just finished + 响一次完成音。观察点：
  `hook-ingress.log` 出现 `session.idle`（翻译转发）行；
  `status-trace.log` 出现 `hook=session.idle` 且 old=running。
- **事件普查**：新插件在 heartbeat diag 里输出 `events=[type=N …]`
  聚合计数，一轮会话即可弄清 26.11.11 到底向插件投递哪些事件类型
  （为下次升级断链留基线）。临时诊断，验证后随 heartbeat 诊断一起移除。
- **idle 粒度假说**：事实 10 支持"仅轮末 idle"，故未加去抖。若实测
  发现任务中途行频繁闪 Just finished / 完成音连响，需要在插件侧加
  去抖（idle 后 N 秒无 busy 才转发），届时把 N 和依据记回本文件。
- **`session.idle` 原生分支保留**：若未来内核恢复投递，翻译路径与原生
  路径双触发时 app 侧防重（`oldStatus.isActive` 才响铃）兜底。

## 6. 回滚

插件回滚 = 用 stable 版覆盖 `~/.codeartsdoer/plugins/coder-island.ts`
（git 历史本分支父提交），重开会话。app 未改，无需重建。
