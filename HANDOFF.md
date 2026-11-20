# 交接说明（截至 2026-11-20 晨；ZCode 通知 e2e 全部实测通过，幻影行修复已上线，待用户最终确认）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 自动注入，不用再读；
需求见 `SRS.md`，术语见 `GLOSSARY.md`，决策 `docs/adr/`（本轮新增 **0014**）。
**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- **worktree**：`~/Workspace/IndependentProject/coder-island-zcode`（主 checkout 在
  `coder-island/`，仍停在 `stable`）。分支 `feat/zcode-notify`，基于 stable（b1b7d85）。
  用户规则：**只在该 worktree 操作，不切换分支**。
- 本轮任务（用户指定）：给 ZCode 加通知——权限请求 / 结束会话时通知 + 跳回，参考 Trae。
- 提交链：`5b9027d`（功能）、`8cfdafe`（ADR+HANDOFF）、`84c27a0`（幻影行修复）。
- `/Applications/Coder Island.app` 已装 zcode 构建并在运行；旧 stable 版备份在
  `~/Library/CoderIslandAppBackups/20261120-081431/`。

## 2. e2e 验收结果（2026-11-20 晨，全部 measured）

| 链路 | 证据 |
|---|---|
| UserPromptSubmit / PostToolUse → 会话行 | ingress log 逐条落行，行直接出现在刘海 |
| PermissionRequest → 只读卡 | `PermissionRequest` + `NoticeCard` 同秒；payload 形状已实测（snake/camel 双键、cwd、tool_use_id） |
| **红线：`{}` 不放行** | 用户确认 ZCode 自己的对话框照常弹出；工具 33s 后才执行；yolo 模式下普通 Bash 根本不产生 PermissionRequest，无从放行 |
| 答复后精确撤卡 | `Retire reason=tool-completed age=33s`（tool_use_id 精确匹配） |
| 点卡跳回 | 用户确认切回 ZCode |
| Stop → 完成通知 | `00:25:47 Stop`，用户确认触发；**排队消息不结束 turn**——agent 未结束时提交的消息不产生 UserPromptSubmit/Stop |
| 压缩幻影行 | 两条一次性 sid 的 SessionStart 曾各建一行 → `84c27a0` 修复：SessionStart 只作心跳不建行 |

## 3. 下一步

| 序 | 任务 | 说明 |
|---|---|---|
| 1 | 用户确认刘海只剩一行 ZCode | 修复版已上线（app 重启清了内存注册表）；本会话下次实质事件会重建本会话的行 |
| 2 | 用户日常使用观察几天 | 重点：完成音不误报（排队消息不再触发）、卡片量合理（yolo 下应很少） |
| 3 | 验收通过后合入 stable / tag | **只有用户能做**（push/tag/merge 不归 agent） |

## 4. 已知边界（不是 bug，是设计）

- 会话行 30 分钟无 hook 事件即消失；空闲会话没有完成通知（事件驱动，无事件即无通知）。
- 「跳到对应会话」未做——ZCode 无已验证的定位手段，用户已同意放弃。
- 压缩会话现在不建行，但若某真实会话只有 SessionStart（一句没说），行延迟到首次活动。

## 5. 新会话提示词（可直接粘贴）

```
ZCode 通知已 e2e 验收（ADR 0014 证据表全 measured）。等用户观察几天后合入。
如出现「ZCode 再也不通知」，从 hook-ingress.log 和 hook-payloads.log（/permission-zc 段）查起。
AGENTS.md 自动注入。
```
