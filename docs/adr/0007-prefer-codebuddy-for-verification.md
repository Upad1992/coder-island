# 验收与探针默认用 CodeBuddy，做不到才用 Claude Code

同一件事两个平台都能造出场景时，**先用 CodeBuddy 跑**。只有在 CodeBuddy 上造不出来、或要验的行为
Claude 独有时，才回到 Claude Code。

本条覆盖的是**造场景 / 验收 / 探针**，不是日常使用哪家 agent 的偏好。

## 为什么（2026-10-22，measured）

1. **Claude 的权限卡没有 `tool_use_id`，会让我们测到假绿。** Claude Code 2.1.304 的
   `PermissionRequest` 不带这个字段（ADR 0006），卡上 `toolUseId` 为 nil，
   `eventCompletesPendingRequest` 在 nil 处直接短路返回 false——**id 比较那段代码根本没被执行**。
   哪怕比较写反了，Claude 上的测试照样绿。CodeBuddy 的 `PermissionRequest` 带 `tool_use_id`
   且与 `PostToolUse` 同值，才能真跑到「id 不同则不撤」那条分支。
2. **CodeBuddy 不用改配置就能造出「被门挡」。** 它的 `~/.codebuddy/settings.json` 没有
   `defaultMode`，`allow` 只有 `git diff` / `git status` 与几个 WebFetch 域名——**不在白名单就问**。
   Claude 那边是 `defaultMode=auto`，要靠 `permissions.ask` 规则（`curl` / `git add` / `git commit` /
   `git push`）才逼得出弹框，规则覆盖面窄得多。
3. **顺带覆盖 CodeBuddy 链路。** 每次在 CodeBuddy 上验收，等于顺带验一遍它的 hook 安装、
   `permission-cb` 回复形状、提问卡来源（`event-cb`）。这些脆弱点只会在真实会话里暴露。

## 什么时候必须用 Claude Code（不能用 CodeBuddy 顶替）

| 要验的东西 | 为什么只能在 Claude |
|---|---|
| 「nil `tool_use_id` 永不被事件撤」这条规则本身 | 只有 Claude 的权限卡是 nil，CodeBuddy 永远走不到这个分支 |
| `ask` 动作（可作答提问卡） | CodeBuddy 的提问没有回传通道，只有只读卡（ADR/HANDOFF §6） |
| 终端原生对话框与卡片并存、Esc 后滞留 | Claude 特有：对话框与 hook 并行；CodeBuddy 是 hook 先等、再弹框 |
| `permission_suggestions` 的 Claude 形状（`updatedPermissions`） | 两个平台字段形状不同，各自有解析分支与测试 |
| SRS 7.3 的「Yes, and switch to auto mode」 | Claude UI 专有 |

另外：**跨平台代码仍要两边各验一次**。本决定只解决「同一场景两个平台都能造时先选谁」，
不构成「CodeBuddy 验过就等于全平台验过」。

## 落地方式

- 验收计划里默认写 CodeBuddy 步骤；只有在「必须用 Claude」表里命中时才切过去
- 需要造待决请求时优先用真实会话，而不是合成 socket 事件——合成的 `event-cb` 验不到
  hook 是否真的装上、launcher 是否指向新脚本
- 切到 Claude 时，要在验收记录里写明**为什么不能用 CodeBuddy**，避免下一轮又从头试一遍
