# ADR 0014：CodeArts 白发卡在插件侧按内核规则集过滤，不走配置

日期：2026-11-20　状态：已接受（待真会话确认）　证据：`docs/codearts-card-volume.md`

## 背景

CodeArts CLI 一轮任务连出 8–10 张权限卡，多数是 read/glob。实测（2026-11-20）根因不在配置：
内核的 `transformPermissionService` 包装器在评估自己的 ruleset **之前**触发 `permission.ask`
插件钩子，而 ruleset 里厂商模板早就放行了 read/glob/grep/webfetch/external_directory(+_read)。
这些卡答不答都不改变结果（TUI 连弹窗都没有），是纯阻塞噪音。

## 备选与取舍

| 方案 | 结论 |
|---|---|
| 把放行规则写进 `codearts_cli.json` 的 `agent.build.permission`（旧 §11 假设） | **弃**。二进制里没有它进 ask 规则集的通路（只有 skill 注入碰它）；实测 `agent.build.permission` 下已有规则时 read 卡照发 |
| 写 `cli-data/storage/permission/global.json` | **弃**。归一化会把 `external_directory_write` 等 4 个 permission 的 pattern 强制改写成 `*`（`B(e)` 函数），路径级规则写进去等于全线放行项目外写入；且 read 的放行根本不缺这一笔 |
| App 侧限流/合并卡片 | **弃**。卡片背后是阻塞中的工具调用，合并不能让任何一个提前结束，还掩盖真实问询 |
| **插件在钩子里按 ruleset 判定，无歧义放行则跳过发卡（选定）** | 白发卡消失；真问询（edit / external_directory_write / dotfile）原样保留 |

## 决策要点

1. **双条件**：permission ∈ 实测白名单 **且** ruleset 对每个 pattern 无歧义放行（只命中 allow，
   无 ask/deny/未知）。后者是因为内核求值优先级未定案，只取任何语义下结果一致的判定。
2. **红线安全靠结构**：跳过路径不碰 `output.status`（保持 `{status:"ask"}`），允许动作的只有内核
   自己的求值器。误判的最坏结果 = 问询挪回 TUI 弹窗，不可能静默放行（AGENTS §6.4）。
3. **edit 必须留在白名单之外**：它的 ruleset 判定也是 allow，但真闸门是独立的 apply-patch 对话框；
   单看 ruleset 会误杀就地审批（ADR 0008）的核心能力。fixtures 里有一条锁死这一点。

## 后果

- 白发卡（≈87% 的卡量）消失，待真会话确认。
- 新增风险面：内核版本升级若改掉「钩子先于求值」的顺序或 ruleset 字段形状，过滤器自动退化
  （ruleset 缺失 → 照旧出卡），不会更糟；`no-skip … ruleset=missing` 的 diag 行是监测点。
- 会话内「始终允许」之后的 ed_write/dotfile 白发卡不在本修复范围（approved 集合不随钩子下发），
  已记 `docs/card-volume.md` 残留节。
