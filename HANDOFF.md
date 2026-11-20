# 交接说明（截至 2026-11-20 晚；批次 1 已验收，下一步批次 2 = question 卡）

新会话从这里开始读。长期规则在 `AGENTS.md`（自动注入）；需求 `SRS.md`，术语 `GLOSSARY.md`，
卡片动作 `docs/card-actions.md`，决策 `docs/adr/`（CodeArts 卡量治理 = 0014，ZCode = 0015，
Qoder = 0016，**hook 传输阻塞读 = 0017**），已知缺口 `docs/known-gaps.md`。**本文件只记当前精确
位置和下一步落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `fix/codearts-task-card-stuck-running`（worktree `coder-island-codearts-fix/`）。本轮 3 个提交：
  `2aefa38` 卡 running 修复（上轮）+ `d2721ef` backlog/request_key 重挂 + `789656e` **EAGAIN 根因修复** + 本轮 docs。
- 任务来源【用户报】：CodeArts 在 TUI 内弹提问（图1）或权限问询（图2）时 Island 不弹卡、行停 running；
  只有少数情况弹卡（图3）。批准分 3 批按序执行：① 权限卡投递可靠性 ② `question.asked` 转发成问题卡
  ③ 问题就地作答（可选，风险最高）。
- **批次 1 已完成并验收通过**。第一假设（backlog 16 太小）**被推翻**：backlog 与重挂逻辑都就位后真会话
  照样失败。真正根因是 accepted fd 继承 listen fd 的 `O_NONBLOCK`，`recv` 的 `-1/EAGAIN` 被读循环当成
  EOF，连接带着未送达 payload 被关闭 → 插件 ECONNRESET/EPIPE。A/B 各 200 次「connect→0–80ms 随机间隔→写」：
  修复前 `1 acked / 198 EPIPE / conn-drop 201`，修复后 `200 acked / conn-drop 0`。
  事实条目 `AGENTS §7.1 item 29`，全过程 `docs/codearts-card-delivery.md`，决策 `docs/adr/0017`。
- 真会话侧样本薄：CodeArts 那轮只产出 probe-7（2 次问询全部出卡、0 回退、0 重试），所以判据以 A/B 为准。
- 部署状态：`/Applications/Coder Island.app` = 修复版（`exe-mtime=2026-11-20T08:59:33Z`），常驻实例正常
  （**不是** `--run-parser-tests` 实例，item 23 已核）；`~/.codeartsdoer/plugins/coder-island.ts` 与仓库一致
  （MD5 `47992f38`）。回滚备份：`/tmp/ci-app-backups/20261120-164106`（批次1 前）、
  `…/20261120-165945`（EAGAIN 修复前）、`…/fixed-b1b`（当前版）、`/tmp/codearts-backups/20261120-164106`（插件）。
- 探针脚本：`scripts/hook-transport-bench.py`（已入库，自带 app 侧 conn-accept/handled/drop 增量与退出码）；
  一次性探针留在 `/tmp/ca-probe/`（`nb_probe.swift` 证 O_NONBLOCK 继承、`transport_probe.py` 复现 Bun 时序、
  `client.ts`/`client2.ts`+`server*.py` 证 backlog 溢出确实存在但非主因）。

## 2. 下一步（批次 2：把 CodeArts 的提问变成卡片）

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 1 | 插件转发 `question.asked` / `question.replied` / `question.rejected`，按 `sessionID` 过滤（同 idle/busy 的规矩，item 26） | `CoderIsland/Resources/coder-island.ts` 的 `event` 钩子 | 只做"显示 + 跳回"，不在卡片上作答，避开 item 20 |
| 2 | App 新增 `ask-ca` 分支生成问题卡；现有 `ask` 分支把 origin 硬编码成 `.claude`，要按平台打通 | `CoderIsland/HookServer/HookServer.swift`（`case "ask"` 附近） | 退休按 `requestID` 精确配对，不要按会话猜（item 12/19 的教训形态） |
| 3 | 行状态：卡片挂起期间不应停在 running | `CoderIsland/Agents/AgentManager.swift` | 与批次 1 的"还是 running"是同一症状的另一面 |
| 4 | 批次 3（可选，风险最高）：就地作答 = 插件在 `Promise.race`+`setTimeout` 里调 `ctx.client.question.reply` | 插件 | **必须先小范围实测**，item 20 是为此而写的 |
| 5 | 验收通过后合并 stable + 打 tag | —— | **只有用户能做**；worktree 用完可 `git worktree remove` |

批次 2 已钉死的实测事实（下轮不要重做研究）：

- `question.asked` properties：`{sessionID, id, messageID, callID, toolCallId, questions:[{question, header?, options:[{label}]}], tool?}`
- `question.replied` / `question.rejected` properties：`{sessionID, requestID}`
- 回答入口只有进程内：`client.question.reply(requestID, {answers:[[label]]})` / `client.question.reject(requestID)`；
  `POST /question/{requestID}/reply` 存在但 **TUI 模式没有 TCP 监听**（`lsof -iTCP -sTCP:LISTEN -p <codearts>` 实测为空），
  所以外部无法直接 HTTP 作答
- 通道完好【实测】：ses_e081 一轮普查 `question.asked=9 question.replied=9`；插件 ctx keys
  `["client","project","worktree","directory","serverUrl","$"]`
- CodeArts 二进制文本导出：`strings ~/.codeartsdoer/installers/bin/codearts > /tmp/codearts-strings.txt`
  （683k 行，grep 时用 `-oE ".{0,240}"` 开窗，整行是 minified 巨行）

## 3. 新会话提示词（可直接粘贴）

```
CodeArts 权限卡投递的修复已在 fix/codearts-task-card-stuck-running 完成并 A/B 验收（批次 1，
AGENTS §7.1 item 29 + docs/codearts-card-delivery.md + docs/adr/0017）。现在按 HANDOFF.md §2 做
批次 2：把 question.asked/replied/rejected 转发成 Island 问题卡（只通知+跳回，不就地作答），
载荷形状已实测、记在 §2 表下。app 与插件都已部署到本机，改完需 ditto 重装 + 重开 CodeArts 会话。
```
