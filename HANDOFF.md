# 交接说明（截至 2026-11-20 早上；CodeArts 白发卡已修复并经真会话确认）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 25 条」）。需求见 `SRS.md`，
术语见 `GLOSSARY.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 本轮（CodeArts 卡量治理 + 会话行状态双修复）的 9 个提交**已全部落在 `stable` 并打 tag
  `v0.11-codearts`**（指向 `61cd96f`，未 push）。措辞更正：没有发生实际的 merge 提交——另一个
  并行会话在 00:13 把工作分支切回了 stable（AGENTS §7.1 第 27 条），提交直接落在 stable；
  `fix/codearts-card-volume` 空壳停在 `b1b7d85`，留着无害。
- **本轮做了什么**：CodeArts 卡量过大（HANDOFF 旧待办第 3 条）已定位为**白发卡**——内核先触发
  `permission.ask` 插件钩子、后评估自己的 ruleset，而 ruleset 本来就放行
  read/glob/grep/webfetch/external_directory(+_read)（≈87% 卡量）。修复在插件
  `coder-island.ts`：按钩子 input 里的 ruleset 跳过无歧义放行的卡，`output.status` 保持
  `ask` 交内核。取证全文见 `docs/codearts-card-volume.md`，决策见 `docs/adr/0014`。
- **用户配置一个字都没改**：会话中用户曾同意的两条变更（`agent.build.permission` 放行读操作、
  记忆目录写入放行）经实测确认**不需要**——旧 §11 假设被推翻。
- **本轮第二项修复**：会话行中途误报「Just finished」。根因：内核中途派生 Auto-Memory
  Extraction 子会话，其 `session.idle` 走同一总线且被插件无过滤转发（AGENTS §7.1 第 26 条）。
  修复：插件按 sessionID 过滤（`d9a1ec4`）。
- **本轮第三项修复**：行整场停在「Ready」。根因：白发卡修掉后，原来顺手驱动行进 running 的
  高频弹卡没了，而插件没有转发任何干活信号。修复：插件把主会话的 `session.status {type:"busy"}`
  转成 event-ca，app 侧 `AgentManager` 新增 case 只把行翻回 running、不动副标题
  （AGENTS §7.1 第 26 条后半）。
- 已部署：插件已拷进 `~/.codeartsdoer/plugins/`；app 已重建并 `ditto` 进 `/Applications`
  （插件哈希 `c69bcdf8` 三方一致，含上述两项行状态修复 + 卡量过滤）。**已开着的 CodeArts
  会话仍是旧插件，新会话才生效**；行状态修复还需重启 app 才有新的 AgentManager case。
- `--run-parser-tests` 未跑过本轮（改的是 TS 插件资源，不碰 Swift 代码路径）。

## 2. 真会话验收结果（2026-11-20，ses_e09d826d…）

- **白发卡消灭实测确认**：glob / read(含 .gitignore) / external_directory(记忆目录、/tmp) 全部
  `skip verdict=allow in 0–1ms`，整轮零白发卡、零 TUI 弹窗。`input.ruleset` 字段在真实 dump 里可见。
- **edit 卡路径正常**：3 张 edit 卡弹出并被用户点击允许（ingress `Answer allow age=10–13s`）。
- **ed_write 卡未送达**：那次请求 socket 死线（ECONNRESET→EPIPE，§9.2 旧怪癖），TUI 弹窗兜底正确；
  卡形态待补测（可选，再跑一次写 /tmp 的步骤即可）。
- dotfile 触发形态修正：点**文件**走普通 read，点**目录**才触发 dotfile。
- 测试产物已清理（ci-perm-test.md、/tmp 测试目录、仓库根 .codeartsdoer/）。

## 3. 待办

| 序 | 任务 | 位置 | 状态 |
|---|---|---|---|
| 1 | ed_write 卡形态补测（可选，一次写 /tmp 步骤即可） | `docs/codearts-card-volume.md` §3 | 有空再测 |
| 2 | 行状态双修复的观察确认（新会话 + 重启 app 后：running 中途不翻车、结束时一次 Just finished） | `AgentManager.swift` session.status case | 等用户自然遇到 |
| 3 | hook socket 死线率当日偏高（ECONNRESET/EPIPE） | `docs/codearts-investigation.md §9.2` | 另案观察，未排期 |
| 4 | push、打新 tag、合并 stable | —— | **只有用户能做** |
| 5 | 会话内「始终允许」后的 ed_write/dotfile 白发卡 | `docs/codearts-card-volume.md` §4 | 有意不修（approved 集合不随钩子下发，量小） |
| 6 | 7.3 auto mode 真机测 | `docs/known-gaps.md §Claude Code` | 等用户遇到时 |
| 7 | Warp / Ghostty / Terminal 跳回 | `docs/adr/0013` | 已关闭；不要重开 |
| 8 | iTerm2 跳回失败时界面无提示 | `AgentStatus.swift:1207-1212` | 未遇到就不修 |

## 4. 新会话提示词（可直接粘贴）

```
上一轮修了 CodeArts 白发卡（分支 fix/codearts-card-volume），真会话已确认生效
（docs/codearts-card-volume.md §3 有验收记录）；先问我要做什么。
如果话题涉及 CodeArts 卡量：先读 docs/codearts-card-volume.md 与 docs/adr/0014，
不要按 docs/codearts-investigation.md §11 的旧配置路线动手（已被 §12 推翻）。
跳回话题先读 docs/adr/0013；Warp / Ghostty 那条已关闭，不要重开。
AGENTS.md 会自动注入，不用读。
```
