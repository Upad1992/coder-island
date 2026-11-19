# 交接说明（截至 2026-11-20；ZCode 通知已实现待验收，分支 feat/zcode-notify / worktree coder-island-zcode）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 自动注入，不用再读；
需求见 `SRS.md`，术语见 `GLOSSARY.md`，卡片动作对照 `docs/card-actions.md`，
决策 `docs/adr/`（本轮新增 **0014**）。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- **worktree**：`~/Workspace/IndependentProject/coder-island-zcode`（主 checkout 在
  `coder-island/`，仍停在 `stable`）。分支 `feat/zcode-notify`，基于 stable（b1b7d85）。
  用户规则：**只在该 worktree 操作，不切换分支**。
- 本轮任务（用户 2026-11-19 指定）：给 ZCode 加通知——权限请求时 / 结束会话时通知 + 跳回，
  参考 Trae；能跳对应会话更好，不能就放弃。
- 代码已完成并提交：`5b9027d feat(zcode): 接入 ZCode 通知…`（10 文件，+600/−30），
  `xcodebuild` **BUILD SUCCEEDED**（重定向到 /tmp/zcode-build.log 核对过）。
  设计决策见 `docs/adr/0014-zcode-hook-fed-readonly-card.md`——含一条**未验证红线**：
  `{}` 回复若被 ZCode 解释为「放行」必须停用 PermissionRequest hook。

## 2. ZCode 接入要点（ADR 0014，一句话版）

ZCode 的 hook 是活的（七事件：SessionStart/UserPromptSubmit/PreToolUse/PermissionRequest/
PostToolUse/PostToolUseFailure/Stop），所以走 hook 不走轮询。`permission-zc` 动作：
立即回「无决定」+ 挂只读卡（撤卡靠同会话 PostToolUse/PostToolUseFailure/Stop 或 TTL）；
`event-zc` 动作：事件流供养会话行（注册表 30 分钟活动窗，Stop 停留 10 分钟）+ Stop 即完成音。
跳回 = 通用 `app.activate`（terminalApp = "ZCode"），不做会话级定位。
配置写在 `~/.zcode/cli/config.json`（`hooks.enabled` 强制 true、5s 熔断、用户条目保留）。

## 3. 下一步（按序）

| 序 | 任务 | 说明 |
|---|---|---|
| 1 | **征求用户同意后重启 app 装新构建** | `askHooksEnabled` 已是 1，新构建启动即写 `~/.zcode/cli/config.json`（SettingsFileStore 自带备份）。写之前把将写入的键告诉用户 |
| 2 | parser 测试 | 重启序列：`ditto` 装 → 退 app → 跑 `--run-parser-tests` → 核对归属后停测试实例 → 删 socket → `open -a`（§7.1 第 1、23 条）。本轮没跑：宿主 app 在运行，跑了会抢 socket |
| 3 | **红线验证**：真实权限请求上确认 ZCode 仍弹自己的对话框（`{}` ≠ 放行） | 看 `~/Library/Logs/CoderIsland/hook-ingress.log`（`PermissionRequest` 行）+ `hook-payloads.log`（`/permission-zc` 段，验证 payload 形状假设）。若被解释为放行 → 停用 PermissionRequest hook 并回填 ADR |
| 4 | 端到端：卡片出现 → 用户在 ZCode 答复 → 卡被 PostToolUse 撤；一轮结束 → 完成音 + 行 ✓；点卡跳回 ZCode | 会话行出现约 1s 内；真机交互只能用户验收（§7.1 第 21 条） |
| 5 | 用户验收通过后才谈合入 stable / tag | 由用户做 |

## 4. 已知边界（不是 bug，是设计）

- 会话行 30 分钟无 hook 事件即消失（事件驱动没有事件就没有行，同 Trae 活动窗的取舍）。
- ZCode 会话空闲时没有完成通知——没有事件就没有通知。
- 首个 payload 假设 Claude 形状键名（snake_case，兼容 camelCase），未验证项见 ADR 证据表。
- 「跳到对应会话」未做，ZCode 无已验证的定位手段；用户已同意放弃。

## 5. 新会话提示词（可直接粘贴）

```
接着 zcode 分支干：HANDOFF §3 的清单按序走，红线验证（§3 序 3）没过之前不要
宣称 ZCode 权限通知可用。AGENTS.md 自动注入；设计看 docs/adr/0014。
```
