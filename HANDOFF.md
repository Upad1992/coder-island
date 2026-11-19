# 交接说明（截至 2026-11-20 凌晨；CodeArts 白发卡已修，等真会话验收）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 25 条」）。需求见 `SRS.md`，
术语见 `GLOSSARY.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 **`fix/codearts-card-volume`**（从 `stable` 切出）。
  提交：`131f366`（插件修复 + 回归 fixtures）、`03b1e6d`（文档）。未 push、未合并。
- **本轮做了什么**：CodeArts 卡量过大（HANDOFF 旧待办第 3 条）已定位为**白发卡**——内核先触发
  `permission.ask` 插件钩子、后评估自己的 ruleset，而 ruleset 本来就放行
  read/glob/grep/webfetch/external_directory(+_read)（≈87% 卡量）。修复在插件
  `coder-island.ts`：按钩子 input 里的 ruleset 跳过无歧义放行的卡，`output.status` 保持
  `ask` 交内核。取证全文见 `docs/codearts-card-volume.md`，决策见 `docs/adr/0014`。
- **用户配置一个字都没改**：会话中用户曾同意的两条变更（`agent.build.permission` 放行读操作、
  记忆目录写入放行）经实测确认**不需要**——旧 §11 假设被推翻。
- 已部署：插件已拷进 `~/.codeartsdoer/plugins/`；app 已重建并 `ditto` 进 `/Applications`
  （三方哈希一致 `75c29853…`）。正在运行的 app 实例仍是旧二进制（不影响本修复，插件跑在
  CodeArts 内核里）；已开着的 CodeArts 会话也是旧插件，**新会话才生效**。
- `--run-parser-tests` 未跑过本轮（改的是 TS 插件资源，不碰 Swift 代码路径）。

## 2. 下一步（验收动作，只有用户能做）

1. **开一个新的 CodeArts CLI 会话**，随便跑一轮会读文件的任务。
2. 核对 `docs/codearts-card-volume.md` §3 的三个信号：
   - `/tmp/coder-island-codearts.log` 出现 `permission.ask skip verdict=allow permission=read …`；
   - hook-ingress 里同轮 `PermissionRequest` 只剩 edit / external_directory_write / dotfile；
   - 若出现 `no-skip … ruleset=missing`：该内核版本钩子不带 ruleset，过滤器自动退回现状，
     需要另想信号源（不会更糟）。
3. 验收通过 → 合并 `stable` + 打 tag（用户操作，agent 不 push 不 merge）。

## 3. 待办

| 序 | 任务 | 位置 | 状态 |
|---|---|---|---|
| 1 | CodeArts 白发卡真会话验收（见 §2） | `docs/codearts-card-volume.md` | **等用户** |
| 2 | push、打新 tag | —— | **只有用户能做** |
| 3 | 会话内「始终允许」后的 ed_write/dotfile 白发卡 | `docs/codearts-card-volume.md` §4 | 有意不修（approved 集合不随钩子下发，量小） |
| 4 | 7.3 auto mode 真机测 | `docs/known-gaps.md §Claude Code` | 等用户遇到时 |
| 5 | Warp / Ghostty / Terminal 跳回 | `docs/adr/0013` | 已关闭；不要重开 |
| 6 | iTerm2 跳回失败时界面无提示 | `AgentStatus.swift:1207-1212` | 未遇到就不修 |

## 4. 新会话提示词（可直接粘贴）

```
上一轮修了 CodeArts 白发卡（分支 fix/codearts-card-volume），先问验收结果：
跑一轮 CodeArts 会话后核对 docs/codearts-card-volume.md §3 的信号。
如果话题涉及 CodeArts 卡量：先读 docs/codearts-card-volume.md 与 docs/adr/0014，
不要按 docs/codearts-investigation.md §11 的旧配置路线动手（已被 §12 推翻）。
跳回话题先读 docs/adr/0013；Warp / Ghostty 那条已关闭，不要重开。
AGENTS.md 会自动注入，不用读。
```
