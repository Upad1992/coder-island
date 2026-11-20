# 交接说明（截至 2026-11-20 下午；CodeArts 卡 running 已修复，待实测验收）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 自动注入，不用再读；
需求见 `SRS.md`，术语见 `GLOSSARY.md`，卡片动作对照 `docs/card-actions.md`，决策
`docs/adr/`（CodeArts 卡量治理 = 0014，ZCode 接入 = 0015，Qoder 接入 = 0016），
已知缺口 `docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `fix/codearts-task-card-stuck-running`（worktree `coder-island-codearts-fix/`，
  从 stable@0fe8898 切出），2 个提交：`2aefa38`（插件修复 + fixtures）+ 本轮 docs 提交。
- **本轮 bug**：CodeArts 任务完成后任务卡永远 running。根因与证据链见
  `docs/codearts-row-lifecycle.md`——26.11.11 内核不再向插件投递 `session.idle`
  （ingress 最后一条 11-05，跨二进制升级），busy 转发（d88ef26）让行进 running 后
  结束信号缺失暴露。修复 = 插件把主会话 `session.status {type:"idle"}` 翻译成
  `session.idle` 转发，app 侧零改动。AGENTS §7.1 新增 item 28（并修正 item 26 的
  错误归因：ses_e09c 的"提前翻转"与 idle 转发无关，diag/ingress 双重证明）。
- **合并怀疑已排除**：qoder 合并未触碰 `coder-island.ts`，部署版与 stable 源码当时
  MD5 一致（实测）。
- 新插件**已部署**到 `~/.codeartsdoer/plugins/coder-island.ts`（MD5 429753ae，与
  本分支源码一致）。插件在 CodeArts 内核启动时加载——**已开着的会话（包括发本轮
  任务的会话）仍是旧行为，重开会话才生效**。
- fixtures 32/32 过（`bun scripts/codearts-filter.test.ts`，新增 9 条锁
  `shouldRelayIdle` / `extractStatusType`）。
- 其他平台无改动；`/Applications` 的 app 未重建也无需重建（本轮只改插件）。

## 2. 下一步

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 1 | **实测验收**：重开一个 CodeArts 会话，跑一轮会结束的任务 | —— | 观察三处：行翻 Just finished + 响一次完成音；`hook-ingress.log` 出现 `session.idle` 行；`status-trace.log` 出现 `hook=session.idle old=running` |
| 2 | 看事件普查输出 | diag 日志 `/tmp/coder-island-codearts.log` | heartbeat 行的 `events=[type=N…]` 聚合，一轮下来即知 26.11.11 向插件投递哪些事件（下次升级断链的基线） |
| 3 | 若实测发现任务中途行频繁闪完成/完成音连响 | `docs/codearts-row-lifecycle.md` §5 | 说明 idle 粒度比旧数据细，需在插件侧加去抖（idle 后 N 秒无 busy 才转发）——把 N 和依据记回该文件 |
| 4 | 验收通过后合并 stable + 打 tag（如 v0.14-codearts-idle） | —— | **只有用户能做**；worktree 用完可 `git worktree remove` |
| 5 | 承接上轮待办：ed_write 卡形态补测、socket 死线率观察 | `docs/codearts-card-volume.md` | 与本轮无关，未动 |

## 3. 新会话提示词（可直接粘贴）

```
CodeArts 卡 running 的修复在 fix/codearts-task-card-stuck-running（worktree
coder-island-codearts-fix），插件已部署但未实测。按 HANDOFF.md §2 做实测验收：
重开会话跑一轮任务，看行翻转 / ingress 的 session.idle / status-trace。
根因和证据链在 docs/codearts-row-lifecycle.md；AGENTS §7.1 item 28 是本轮新事实。
若中途闪完成，读该文档 §5 的去抖预案。
```
