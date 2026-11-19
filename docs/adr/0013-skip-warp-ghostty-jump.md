# Warp / Ghostty 的跳回不投入，代码原样保留

2026-10-25。iTerm2 是唯一在用的终端，Warp / Ghostty 在本机根本没装，Terminal.app 上不跑 agent。
这三家共用的「写 OSC 改标题 → 辅助功能按标题点 tab」手法在全屏 TUI 下必败。因此决定：不为它们投入任何实现，
`AgentStatus.swift` 里的两段分支原样保留、不删，并把「将来要启用必须先拆掉什么」写在这里。

## 现状（2026-10-25，measured）

1. **不存在的目标。** `/Applications` 下只有 `iTerm.app`；`mdfind` 搜 `warp|ghostty` 应用返回空；
   Homebrew Caskroom 无这两个 cask；运行中的终端进程只有 `iTerm2`。
2. **代码是继承来的。** `git log -S jumpToWarpTab` 只有一条：`75d6d5a`（2026-04-03，上游作者 `luo`）。
   不是本项目为解决自己的问题写的，本机也不会执行到。
3. **两家手法相同、都不可靠。** 分派在 `AgentStatus.swift:298-325`：激活 app → 往 tty 写
   `OSC 0;ci:<id> <task>` 把窗口标题改成唯一标记 → 等 100ms → 用辅助功能枚举 tab 按钮按标题找 → 点它。
   全屏 TUI（Codex / Claude）每帧重绘并自己写标题，标记在读到前就被覆盖，匹配失败。
4. **对照：iTerm2 为什么准。** `:1175-1204` 用 `osascript` 遍历 `windows / tabs / sessions`，
   直接比对每个 session 的 `tty` 属性——不写标题、不靠辅助功能、不猜。
5. **Terminal.app 本来也有同样的正规接口。** `sdef` 实测（measured）：tab 暴露只读
   `tty`（`code="ttty"`，`description="The tab's TTY device."`）。只是代码没走它，走的是标题注入（`:318-325`、`:924-939`）。

## 决定

- **不投入 Warp / Ghostty / Terminal 的跳回。** 它们不在使用场景里，投入无法验收——
  验收只能由人肉眼完成（`AGENTS.md §7.1` 第 21 条：辅助功能与合成点击都碰不到刘海面板）。
- **代码不删。** 删掉要动 `.swift`，而本轮是零代码变更；保留下来的代价只是 diff 噪音，没有运行风险。
  将来真要用时，从上游原文改起比从 git 历史里捡回来省事。
- **同一决定同时关掉了 `HANDOFF.md §3` 那条调研任务**（原定三条路：读 Warp 私有数据库 / 找 Ghostty 的 IPC / 认输改文案）。

## 留下的两处地雷（启用前必须先拆）

1. **Ghostty 的兜底会跳错且不验证。** `:385-390` 在 AX 匹配失败后，按**缓存下来的标签序号**发一次
   Cmd+N 就 `return`，不检查落点。这就是 `GLOSSARY.md` 里的**猜跳**。
2. **Warp 的兜底会闪。** `:506-515` 同样按缓存序号切，但每次切完都用标题验一遍，不对再试下一个 ——
   比 Ghostty 诚实，代价是用户可能看到标签闪几下。

## 后续拓展（触发条件，不是待办）

- **哪天装了 Warp**：三条候选路都**未取证**，别把任何一条当结论。
  (a) `~/Library/Application Support/dev.warp.Warp-Stable/` 的 sqlite 里有没有 tty ↔ pane 映射；
  (b) Warp 自己的 URL scheme / 官方 CLI 能否定位到某个 session；
  (c) 辅助功能树里能不能直接读到 tty（而不是标题）。
  取证方式是读一次副本、看一遍 schema，`AGENTS.md §7.1` 第 24 条是上一轮挖崩的教训。
- **哪天装了 Ghostty**：先查有没有 IPC / 控制通道。本轮探针在「app 未安装」处就停了，
  **没有**得出「Ghostty 没有 IPC」这个结论，不要引用成已有结论。
- **哪天要用 Terminal.app**：成本最低的一条 —— `sdef` 已证 tab 有只读 `tty`，
  照 `jumpToITerm2TabIfPossible` 写同款脚本即可，去掉 `sessions of t` 那一层。
- **共同前提**：三家的精确跳回都只缺「tty → tab」这一步；tty 本身已经拿得到
  （`resolveTTYPath()` 从 `ps -o tty=` 实时取，且不做缓存，因为 tty 会被内核复用）。

## 否掉的备选

- **继续调标题注入**（加重试、缩延迟、换标记格式）：失败根因是 TUI 持续覆盖标题，与重试次数无关；
  多试几次只是多次不确定匹配，成功也无法自证。
- **用缓存序号猜**（Cmd+N）：见上，这就是猜跳。
- **现在就把三段代码删干净**：可以，但收益只是行数；而它们与上游同源，删掉会让后续合并更难对齐。
