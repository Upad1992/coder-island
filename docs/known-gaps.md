# 已知缺口（不要当 bug 重报）

> 这里是**当前产品状态**，不是决策也不是坑。修掉一条就删一条；每条都注明为什么还没修。
> 长期知识在 `AGENTS.md §7.1`，取舍在 `docs/adr/`。

## Claude Code

- **卡片在三种情形下会滞留到 TTL**：终端里作答、终端里点拒绝、按 Esc 中断。
  根因同一个——Claude 的 `PermissionRequest` 不带 `tool_use_id`，事后没有可信信号把「这次调用结束了」
  关联回那张卡；引入间接信号（读转录、Stop 事件）正是 ADR 0006 否掉的方案。不修是**有意的**。
- **卡片不支持「Yes, and switch to auto mode」**（SRS 7.3）。没做的原因：没验证过 hook 返回里如何
  表达模式切换，也没有用户实际提出需要。

## CodeBuddy

- **提问卡只读**：能看、能跳回，不能作答。该平台不走 `PermissionRequest`，没有回传通道，
  卡片来源已改为 `PreToolUse`（带 `tool_input.questions` 与 `tool_use_id`），但通道本身不存在。
- **同批工具调用串行**：一个调用等权限时，同批其余调用不执行。所以「一个被挡、另一个在跑」的并发
  场景在 CodeBuddy 上造不出来，相关验收已关闭（见 AGENTS §7.1 第 16 条）。

## Trae CN

- **抓不到「等用户回答」**：只做「一轮结束」，卡片文案必须保持中性（「这一轮结束了」）。
  取舍见 `docs/adr/0004`。
- **`TODO(trae)` 共 7 处**：等阶段 6 定稿配色后再换专用像素角色。

## CodeArts

- **`TODO(codearts)` 共 7 处**：暂借 CodeBuddy 的像素角色并染蓝（列与行两处配色），
  等定稿配色后再换专用角色。与 Trae 同一个套路，不新增第三种占位机制。
- **跳回没有验证过**：`scanCodeArtsSessions` 已经用 `detectTerminalForProcess(pid:)`，
  `jumpToTerminal()` 只读 pid，iTerm2 按代码推应该能直接跳，但没有人实际验过。
  Warp / Ghostty / Terminal 靠「往 tty 写 OSC 标题再由 AX 读」，TUI 会覆盖标题，本轮不接。
- **阻塞式权限卡还没有做**：`permission-ca`、`PermissionOrigin.codeArts`、`capabilities.approve`
  都未接线，CodeArts 的权限请求目前仍然只走它自己的 TUI 弹窗。路线与代价见 `docs/adr/0008`。

## 跨平台

- **同一会话并发两条请求时只有一条进标签栏**：`SessionCard` 取数组 `.first`。CodeBuddy 上因串行
  可能永远触发不了；Claude 是否并行仍未验，别按「已确认」对待。
- **`ask` 动作曾被误判为「平台串台」**：2026-10-22 已查明是合成请求，判据见 AGENTS §7.1 第 19 条。

## UI

- **控制菜单展开时会盖住下面的行**（2026-10-22 截图观察）：从面板菜单点 `Settings…` 时，菜单与
  行内容重叠、标题被截断。修之前先复现确认是层级（z-order）还是布局问题——截图只能证明「看起来
  重叠」，不能证明原因。等下一次 UI 打磨一起处理。
