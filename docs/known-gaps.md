# 已知缺口（不要当 bug 重报）

> 这里是**当前产品状态**，不是决策也不是坑。修掉一条就删一条；每条都注明为什么还没修。
> 长期知识在 `AGENTS.md §7.1`，取舍在 `docs/adr/`。

## Claude Code

- **卡片在两种情形下会滞留到 TTL**：终端里点拒绝、按 Esc 中断。终端里点**允许**已修
  （2026-12-04）：`PermissionRequest` 仍不带 `tool_use_id`，但同一次调用的 `PreToolUse` 带着它，
  按「同 session + 同 tool_name + 同 tool_input」唯一命中时继承，之后靠 `PostToolUse` 撤卡。
  卡片消失的时机是**那次工具执行完**，不是点下允许的瞬间。拒绝/Esc 没有任何事后信号
  （`PermissionDenied` hook 只在 auto mode 分类器拒绝时触发），只能等 TTL；
  引入间接信号（读转录、Stop 事件）正是 ADR 0006 否掉的方案。不修是**有意的**。
- **auto mode 那行没有真机验证过**：`setMode` 的 schema 是从 2.1.308 的二进制里读出来的
  （`updatedPermissions` 元素类型 + `mode`/`destination` 枚举），但「hook 回包里的 `setMode`
  真的会被应用」还没有一次实测。用户 2026-10-23 决定"后续遇到再测"，测法如下：
  1. 换到**不在 `trustedDirectories`** 的项目，起 Claude 会话跑一个会问的命令；
  2. 卡上点第三行「Yes, and let auto mode review the rest」；
  3. **判据是后续调用**：再跑两个会问的命令都不出卡才算通过。当次调用继续执行只证明
     `behavior: allow` 生效，不能当作通过；
  4. 反证成立（后续照旧出卡）说明 CLI 忽略 `updatedPermissions`，这行按钮要么删掉，
     要么把文案改成「仅这一次」；
  5. 顺带确认 `~/.claude/settings.json` 没被写（`destination` 是 `session`，不该落盘）。

## CodeBuddy

- **提问卡只读**：能看、能跳回，不能作答。该平台不走 `PermissionRequest`，没有回传通道，
  卡片来源已改为 `PreToolUse`（带 `tool_input.questions` 与 `tool_use_id`），但通道本身不存在。
- **同批工具调用串行**：一个调用等权限时，同批其余调用不执行。所以「一个被挡、另一个在跑」的并发
  场景在 CodeBuddy 上造不出来，相关验收已关闭（见 AGENTS §7.1 第 16 条）。

## Qoder CN

- **权限卡已安装、未实测**：`PermissionRequest` hook 已注册，但默认 `permissionMode:"auto"`
  会静默放行、根本不触发该事件（实测 2026-11-20，一轮含 `touch /tmp` 的任务零权限请求）。
  要实测需在 Qoder 里把审批模式切到手动。通知与跳转的主链路已实测通过（ADR 0016 §实测）。

## Trae CN

- **抓不到「等用户回答」**：只做「一轮结束」，卡片文案必须保持中性（「这一轮结束了」）。
  取舍见 `docs/adr/0004`。

## CodeArts

- **白发卡（2026-11-20 已修，待真会话确认）**：内核先触发插件钩子、后评估自己的 ruleset，
  而 ruleset 本来就放行 read/glob/grep/webfetch/external_directory(+_read)——这些卡答不答都
  不改变结果。插件现在按钩子 input 里的 ruleset 跳过它们（`docs/adr/0014`、
  `docs/codearts-card-volume.md`）。旧结论「配置缺 permission 规则导致读要问」已推翻，
  `docs/codearts-investigation.md §11` 只剩实测边界还有效。
- **真问询卡仍会出**：`edit`（独立 apply-patch 闸门，就地审批的意义所在）、
  `external_directory_write`、`dotfile`（ruleset 判定是 ask，TUI 真弹）。这是设计行为，不是 bug。
- **回合结束后的记忆写入仍会出 edit 卡**：CodeArts 在 `~/.codeartsdoer/memory/<会话目录>/`
  下写记忆，出卡形态是 `external_directory`（内核本来就放行，已随白发卡一起被过滤）+
  `edit`（真问询）。「任务做完后又来一张卡」的困惑只剩 edit 这一张，且它需要人看。
- **会话内「始终允许」后的白发卡未修**：内核把当次会话的 always 批准并入求值，但那部分不随
  钩子 input 下发，插件看不到。量小（ed_write/dotfile），先不动。
- **一次问多个问题时仍是只读卡**（**用户 2026-11-20 深夜决定保持现状**）：卡片一次只收一个答案，而
  CodeArts 的 `question.asked` 可以带若干问。作答路径只对「恰好一问且有 requestID」开启
  （`questionAskMode`），其余退回批次 2 的通知 + 跳回。要改成逐问翻页或一次列完，先得重开这个决定，
  不是实现疏漏。
- **提问卡没有多选**：CodeArts 的载荷里根本没有 `multiSelect` 字段（实测 `options` 只有
  `{label, description}`），所以「勾选后提交」这条动线在它这里无对应物。自由文本那条有，
  走的是同一个 `answers` 形状。见 `docs/codearts-question-answer-entry.md` §3、`docs/adr/0019`。

## DuMate

- **「等你授权」看不到**：`permission` 表存的是规则数组，不是待决队列；待决的权限请求只活在
  内嵌 opencode 的进程内存里。所以卡片只覆盖 `question` 工具，文案不能写「等你授权」。
  考证见 `docs/workbuddy-dumate-investigation.md §8.3`。
- **提问卡只读**：答案是 GUI 里一个 promise，库里写不回去；点击只能把 DuMate 激活到前台（降级跳回）。

## 跳回

- **iTerm2 之外没有一条精确路径**：Terminal / Warp / Ghostty 靠「往 tty 写 OSC 改窗口标题 →
  辅助功能按标题点 tab 按钮」（`AgentStatus.swift:298-325`、`:924-939`），全屏 TUI 每帧重写标题，
  匹配失败后只剩「把 app 拉到前台」。早前这里把 Terminal 记成 AppleScript，**是错的**；
  全仓只有 iTerm2 走 `osascript` 读 `tty`（`:1175-1204`）。取舍见 `docs/adr/0013`。
- **Warp / Ghostty 在这台机器上没装**（2026-10-25 实测），这两段分支不可达，也从未真机验证过。
- **失败时界面没有任何提示**：匹配失败只写日志。Ghostty 还会在失败后按缓存的标签序号发一次
  Cmd+N 且不验证落点（`:385-390`），可能跳到错误标签；iTerm2 失败时 app 已被激活、
  标签停在原处，同样没有提示。

## 跨平台

- **同一会话并发两条请求时只有一条进标签栏**：`SessionCard` 取数组 `.first`。CodeBuddy 上因串行
  可能永远触发不了；Claude 是否并行仍未验，别按「已确认」对待。

## 稳定性 / 并发（2026-12-04）

- **每 tick 为每个会话 spawn `ps`**：`detectTerminalForProcess` 没有缓存，活跃会话多时会持续创建子进程
  （审计标记为进程风暴，2026-12-04）。不是崩溃路径，也没有实测到可感知的卡顿，先不动。
- **PixelCharEngine 的 `asyncAfter` 链不会在行消失时失效**：可能留下每 0.22s 一次的唤醒，量小；
  修它需要动 SwiftUI 行生命周期，暂不处理。
- **CodeBuddy 生命周期 hook 走通用 `event` 脚本**：`isCodeBuddyEvent` 只用于
  `PreToolUse + AskUserQuestion` 分支，而 `PreToolUse` 已经注册为 `event-cb`，其余事件走通用
  `applyHookEvent`，所以没有行为影响；只影响看线材时的直观性，不改。
- **SIGPIPE / 5s hook 超时的残余**：`SO_NOSIGPIPE` + 进程级一次性 handler 已兜底；CodeBuddy 的 5s
  超时与 `main.sync` 只在主线程卡死超过 5s 时产生「写向已断开 peer」，会转成 EPIPE，不会杀进程。
  没有为它引入异步协议。
- **`~/.codebuddy/sessions/<pid>.json` 的过期文件不删除**：扫描会跳过死进程，只让目录随时间变大、
  每 tick 多几次 `stat`；不影响正确性。
