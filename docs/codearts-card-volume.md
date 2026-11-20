# CodeArts 卡量过大：根因与修复（2026-11-20）

> 状态：**白发卡已修复并经真实交互会话确认（2026-11-20，见 §3）；edit / external_directory_write 的
> 卡路径部分确认——edit 实测弹出并被点击，ed_write 因 socket 死线未送达、TUI 兜底正确，待补测一次**。
> 本文是这轮探查的完整思路记录；CodeArts 的插件契约与接入史仍在 `docs/codearts-investigation.md`
> （那份不重复，只在 §12 记指针）。
>
> 证据标注沿用仓库惯例：**【实测】** = 本机产物 / 日志 / 二进制实际读到；**【推断】** = 由实测推出、尚未跑通。

结论先行：卡量的大头（read / glob / grep / webfetch / external_directory(+_read) ≈ 全部卡量的 87%）
是**白发卡**——内核在评估自己的权限规则**之前**就触发了我们的插件钩子，而这些权限内核本来就放行，
卡片答不答都改变不了结果。修复在插件侧：钩子拿到内核随 input 下发的 ruleset，判定为无歧义放行时
不发卡。**用户配置一处都没改**（本轮曾获同意的两条配置变更，实测后确认都不需要）。

---

## 0. 现象与最初的假设（都被推翻了）

现象【实测】：一轮任务连出 8–10 张卡，多数是 `read` / `glob`，任务照样完成。全量 diag 日志
（`/tmp/coder-island-codearts.log`，11 MB）里 permission.ask 按类型计数：

| permission | 卡数 | 内核求值结果 | 性质 |
|---|---|---|---|
| read | 762 | allow | **白发卡** |
| external_directory | 303 | allow | **白发卡** |
| edit | 160 | allow（但真问询） | 真问询（走独立闸门） |
| external_directory_read | 148 | allow | **白发卡** |
| external_directory_write | 73 | ask（TUI 真弹） | 真问询 |
| webfetch | 48 | allow | **白发卡** |
| glob | 41 | allow | **白发卡** |
| grep | 32 | allow | **白发卡** |
| dotfile | 28 | ask（TUI 真弹） | 真问询 |
| todowrite / doom_loop / task | 8 / 3 / 2 | allow | **白发卡** |

最初假设（`docs/codearts-investigation.md §11` 的旧结论）：根因是 `codearts_cli.json` 没有
permission 规则，读操作也要问；修法是把规则写进 `agent.build.permission`。这轮全部推翻——见下。

## 1. 探查思路（这一轮是怎么走的）

按 §7.2 的方法：文档可能滞后，**二进制和日志不会**。步骤：

1. **读用户配置现状**。`codearts_cli.json` 只有 `$schema` / `logLevel` / `lsp`，确实没有
   permission 规则——旧假设的第一半成立。但「没有规则」是否等于「要问」，还没证明。
2. **读两侧权限策略文件**（`cli-data` 与 `codearts-data` 各一份 `storage/permission/global.json`）。
   发现 CLI 侧已经有 `bash echo/ls/rtk` 等放行项和 `external_directory_read: allow`——是用户历史上
   点「始终允许」攒下来的。**而 ed_read 在 11-19 依然出卡**：如果放行规则真能拦住卡片，这就是反例。
   探查的转折点在这里。
3. **先回答用户的疑问：run mode = full access 为什么没用**。字符串落盘一次（§7.1 第 24 条：
   `strings` 全量 dump 到 /tmp 再 grep，不逐关键词重复挖），定位到 run mode 的真身：
   - TUI `/run-mode` 与 `--full_access` 都只是切 **bash_mode**（`setBashModeWithoutPersist`，名字就写着不持久化）；
   - 规则注入的 switch **只对 `permission === "bash"` 的规则做手脚**（full access = 注入 `bash:*→allow`），其余权限原样透传；
   - 旁证：全量 diag 日志 bash 卡为 **0**（bash 白名单在 ask 之前就把命令放掉了）。
   所以 full access 只消 bash 卡，read/glob 卡与它无关——用户的直觉「没关系」是对的。
4. **二进制里找规则集的组装点**。ask 流程的 ruleset 来自 `computeAskRulesetEffect`（codeagent-permission-service），
   全量 = `g()`（global.json 规则 + bash_mode 注入）+ `w`（厂商模板）+ `j()` + 自定义 agent 配置 + `z()`（敏感文件 deny 名单）。
   **`w` 模板里 read/grep/glob/edit/webfetch/external_directory 全是 allow**——内核的规则集本来就放行读操作。
   这直接推翻了「配置缺失导致读要问」：配置加不加，规则集里都有 `read:allow`。
5. **顺序问题：钩子先于求值**。包装器 `transformPermissionService` 的代码顺序是：算 ruleset →
   **先 trigger `permission.ask` 插件钩子** → 钩子返回 ask 后才把 ruleset 交给求值器。
   用日志配对坐实【实测】：diag 卡片时间 `2026-11-19T09:34:16.411Z`，内核日志
   `evaluated → action=allow` 落在 `17:34:16.412`（UTC+8）——**同一毫秒级时刻，卡片先发、求值后行**。
6. **反转结论**。read/external_directory 等卡的完整时序是：卡片弹出 → 用户点（或 100s 超时）→
   内核求值 allow → 静默继续，TUI 里连弹窗都没有（内核日志 `"asking"` 行只有
   `external_directory_write` 15 条和 `sandbox_risk_command` 1 条）。**卡片不是在传达内核的问询，
   是我们抢在内核前面替一个本来不存在的问询画了张卡。**
7. **修哪一层**。配置层：写规则到 `agent.build.permission` 没有通路进规则集（二进制里只有 skill
   相关注入碰它；自定义 agent 的配置规则另有入口，但 build 是内置 agent，不走）；写 global.json
   又有归一化陷阱（`external_directory_write` 等四个 permission 的 pattern 会被强制改写成 `*`，
   路径级规则写进去等于全线放行）。**只有插件层能拦**：钩子 input 里就带着 ruleset，
   在这里判定并跳过，卡片根本不出门。

## 2. 修复设计

插件 `CoderIsland/Resources/coder-island.ts` 的 `permission.ask` 里，发卡前先判：

1. `permission` ∈ 白名单（实测的白发卡类型：read / glob / grep / list / lsp / codesearch /
   webfetch / websearch / todowrite / doom_loop / task / external_directory / external_directory_read）；
2. 内核下发的 `input.ruleset` 对**每一个** pattern 的匹配结果都是「无歧义放行」：
   命中 allow 规则，且没有任何 ask / deny / 未知 action 也命中。

两条同时成立才跳过发卡。**为什么需要双条件**：`edit` 的 ruleset 判定也是 allow（`w` 模板里有
`edit:allow`），但 edit 的真闸门是独立的 apply-patch 对话框——单看 ruleset 会误杀 edit 卡。
`external_directory_write` / `dotfile` 的判定是 ask、TUI 真弹，白名单天生不含它们。

**为什么无歧义放行才跳**：内核求值器的优先级语义（首条命中还是末条命中）没有实测定案，
「只命中 allow、无其他命中」是在任何优先级语义下结果都相同的唯一判定。混合结果（ask+allow、
allow+deny）一律照旧出卡。

**红线论证（AGENTS §6.4 never auto-approve）**：跳过路径**不碰 `output.status`**——保持内核默认
`{status:"ask"}`，允许这个动作的只有内核自己的求值器。判定错的最坏结果是把一次真问询挪回 TUI
弹窗（用户照样决定），**结构上不可能造成静默放行**；判定过严的最坏结果是多一张白发卡（即现状）。

回归 fixtures：`scripts/codearts-filter.test.ts`（`bun scripts/codearts-filter.test.ts`），
21+2 条，全部镜像实测数据（global.json 内容、`w` 模板、敏感文件 deny 名单、内核日志里的
matched-rule 形状）。其中专门有一条锁死「edit 不在白名单」防止将来误改。

## 3. 验证状态（诚实版）

| 项 | 状态 | 证据 |
|---|---|---|
| verdict 逻辑 | ✅ | `bun scripts/codearts-filter.test.ts` 全过（2026-11-20） |
| 真实 handler skip 路径 | ✅ | 通过钩子句柄直接调用，output 保持 `{status:"ask"}`，且在 socket 之前返回 |
| `BUILD SUCCEEDED` | ✅ | xcodebuild Debug，产物已 `ditto` 进 `/Applications`，bundle 资源哈希 `75c29853…` 与已安装插件、仓库源码三方一致 |
| 插件加载 + skip 行（**真会话**） | ✅ | 会话 `ses_e09d826d…`（2026-11-20）：`glob` / `read`(README.md、.gitignore) / `external_directory`(记忆目录、/tmp) 全部 `skip verdict=allow in 0–1ms`，整轮没有一张白发卡，终端也无弹窗 |
| `input.ruleset` 字段真实存在 | ✅ | 同会话 input dump 截断前可见 `"ruleset":[{"permission":"bash"…`；二进制里包装器组装 `B={…,ruleset:k}` 的读法被实测印证 |
| edit 卡路径 | ✅ | 同轮 3 张 `PermissionRequest tool=edit` 正常弹出（ingress 日志），`Answer decision=allow age=10–13s` 为用户点击——就地审批不受影响 |
| ed_write 卡路径 | ⚠️ 未送达 | 该次请求 **socket 死线**（`ECONNRESET → 重试 → EPIPE`，diag 23:33:29），从未到达 app；插件按设计退回 `ask` → 内核 TUI 弹窗兜底（行为正确）。卡路径本身待补测；死线属 §9.2 已知怪癖，当日发生率偏高，另案观察 |
| dotfile 触发形态 | ✅ 修正 | 点**文件**（`.gitignore`）走普通 `read`（被本修复跳过）；历史数据里 dotfile 全部由点**目录**触发（`isPathDotDirectory`，如 `.codeartsdoer/`）。要触发它需要读点目录下的文件 |

**结论**：设计目标内的一切都已实测——白发卡（≈87% 卡量）消失，edit 就地审批保留，
兜底链路（socket 死 → TUI 弹窗）正确。唯一没验证到的是 ed_write 的**卡**形态（那次请求死在了线上）。

## 4. 残留与已知边界

- **会话内「始终允许」的白发卡**：内核还会把用户当次会话点过的 always 批准并入求值（那部分不在
  钩子 input 的 ruleset 里），所以 ed_write / dotfile 在同一会话里点了「始终允许」之后，后续同类
  卡仍是白发卡。量小（ed_write 73 + dotfile 28，且只在会话内），先不修。
- **edit 卡保留**：那是真问询（独立 apply-patch 闸门），是 ADR 0008 就地审批的存在意义。
  回合结束的记忆写入现在只剩 edit 卡（`external_directory` 部分已被跳过）；一轮写几个记忆文件
  就有几张（实测一轮 3 张：两个经验文件 + MEMORY.md），量由 CodeArts 自己的记忆行为决定。
- **配置一个字都没改**：本轮用户曾同意的两条变更（`agent.build.permission` 放行读操作、记忆目录
  `external_directory_write` 放行）实测都不需要——读操作规则集里本来就放行；记忆写入的卡是
  `external_directory`（白发，已过滤）+ `edit`（真问询）两种形态，且 global.json 的
  归一化会把路径级 `external_directory_write` 规则改写成 `*`（等于全线放行项目外写入），不可写。
- **运行中的旧插件**：插件在内核启动时加载，已开着的 CodeArts 会话仍是旧行为；新会话生效。
- `/Applications` 里的 app 已被本轮构建覆盖（ditto 原地安装，签名身份不变），运行实例也已在
  修复构建上重启（2026-11-20 00:44）；插件逻辑跑在 CodeArts 内核里，app 版本与本修复无关。

## 5. 回滚

插件回滚 = 用旧版覆盖 `~/.codeartsdoer/plugins/coder-island.ts`（旧版在 git 历史：
本分支的父提交 `stable`，路径 `CoderIsland/Resources/coder-island.ts`），然后重开 CodeArts 会话。
无需动 app。
