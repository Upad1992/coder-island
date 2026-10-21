# 交接说明（截至 2026-10-20）

新会话从这里开始读。项目背景见 `AGENTS.md`，需求与任务清单见 `SRS.md` §13，术语见 `CONTEXT.md`。
本文件只记录**不要重复踩的坑**和**当前精确位置**。

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`，工作区干净
- **阶段 0**：0.1 证书、0.2 备份、0.3 CodeBuddy 调研已完成；0.4 Trae 只做了 5 分钟事实检查（`~/.trae-cn/hooks.json` 存在且与 CodeBuddy 同构），完整调研留到 5.1
- **阶段 1**：1.1 / 1.2 / 1.3 全部完成并**经用户真机验收**
- **阶段 2**：**全部完成并真机验收**。2.1 结论见 `docs/codebuddy-hooks.md`；2.2 弹卡/允许/拒绝/取消全通；2.3 无需改代码（现有 tty 链路已覆盖）；2.4 原结论被推翻（CodeBuddy 支持原地审批）
- 下一步：**阶段 3 —— 按平台的功能开关**（弹卡 / 原地审批 / 跳转三项独立开关）
- 阶段 1 尚未合并 `stable`、未打 tag —— 这两步归用户

## 2. 构建与验收回路（照抄即可）

```bash
# 构建（必须带证书参数，否则验签身份会退化）
xcodebuild -scheme CoderIsland -configuration Debug -derivedDataPath /tmp/ci-build-signed \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="CoderIsland Dev" DEVELOPMENT_TEAM="" build

# 安装：先备份再覆盖（官方版备份见 §5）
pkill -x "Coder Island"; sleep 1
rm -rf "/Applications/Coder Island.app"
cp -R "/tmp/ci-build-signed/Build/Products/Debug/Coder Island.app" "/Applications/Coder Island.app"
open -a "/Applications/Coder Island.app"

# 跑回归测试（必须启动 app，测试编在主 target 里）
"/Applications/Coder Island.app/Contents/MacOS/Coder Island" --run-parser-tests
cat ~/Library/Logs/CoderIsland/parser-tests.log    # 当前 28/28
```

**踩过的坑**：`xcodebuild ... | tail` 拿到的是 `tail` 的退出码，会把失败当成功。要么重定向到文件后 `echo $?`，要么看日志尾部是否有 `** BUILD SUCCEEDED **`。

## 3. 调试日志在哪

| 日志 | 内容 |
|---|---|
| `/tmp/coderisland-debug.log` | 每次跳转用的 tty 与 matched/not-found（`AgentStatus.writeLog`） |
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 hook 事件（PreToolUse / PermissionRequest / Stop …） |
| `~/Library/Logs/CoderIsland/hook-payloads.log` | 原始 payload |
| `~/Library/Logs/CoderIsland/parser-tests.log` | 测试结果 |
| `~/Library/Logs/CoderIsland/status-trace.log` | 会话出现/状态迁移 |

`debugLog()` 走 `os_log`，**不落文件**，`log show` 也常常捞不到。要落盘就自己写文件。

## 4. 本会话改了什么（只列"为什么"）

1. `PixelEffectOverlay.swift:112`：`max(0, CGFloat)` 在 Swift 6.1 下有重载歧义 → 整个工程原本**编译不过**
2. `SettingsFileStore`：所有 `settings.json` / `hooks.json` 写入改走"备份 → 回读校验 → 失败还原"，内容不变时整次跳过
3. TTL 可配置（30~300，默认 120），清扫 60s→10s；**清扫后必须通知 UI**，否则卡片残留且按钮全是空操作
4. 两张卡常驻输入框：空发送 = 拒绝/取消，有内容 = 原文回传
5. 问答卡取消 = 回 `deny`（`{}` 会让 Claude 继续等，不是 ESC 语义）
6. 跳转：删 `cachedTTYPath`；**真正的 bug 是会话身份**——`activeConversationId()` 原本把同目录下所有 agent 合并成「最新 jsonl」那一个，导致三个 tab 共用一个 pid。现改为：目录里只有一个 agent 时才启用该兜底
7. CodeBuddy 接入：**内置 hook 文档是旧的**，`PermissionRequest` 其实存在（二进制代码证据），于是 2.4「不做审批」的结论被推翻，直接复用 Claude 那套回包
8. CodeBuddy 会话扫描：`sessions/<pid>.json` 与 Claude 同构，**不要**去解析它的 jsonl（schema 不同：`message`/`function_call`/`reasoning`、毫秒时间戳）
9. 扫描对 CodeBuddy **只代表「进程活着」，不代表状态**：必须跳过它的 `.idle` 占位，否则每 3 秒把 hook 刚设的 running 刷回 idle（已在 `effectiveStatus` 里短路）

## 5. 备份位置

- 三份 hook 配置与官方 app：`/tmp/codebuddy-backups/<时间戳>/`
- `/tmp` 重启会清空，用户已确认**不需要保留**这份官方 app 备份（可随时重新下载）

## 6. 已知缺口（别当 bug 重报）

- **SRS 7.3**：卡片不支持 Claude 的「Yes, and switch to auto mode」，需要先确认 hook 能否回传权限模式
- **SRS 7.4**：同目录多 agent 且其中一个执行 `/clear` 后，hook 的新 session_id 找不到会话对象，卡片可能不出现。根治办法是让 hook 脚本上报 `$PPID`（已实测 hook 的父进程就是 agent 进程）
- 权限卡**有**右上角 ×（2026-10-20 改的）：语义是「这里不做决定」，回 `{}` 让 CLI 弹自己的框。之前"刻意不加"的结论已作废
- 真 Esc 键做不了：面板不是 key window，接 Esc 只能挂全局监听

## 7. 下一步（阶段 2）的确切落点

**2.2 已完成并真机验收**（2026-10-20）：
- `AgentType.codebuddy` + `CodeBuddyPixelChar`（7×7，idle 色 `#9B8CFF`）
- `AgentManager.scanCodeBuddySessions()`：读 `~/.codebuddy/sessions/<pid>.json`，只收 `kind=interactive`、跳过死 pid
- `HookInstaller` 注册/卸载 `~/.codebuddy/settings.json`：`PermissionRequest` 单条 `matcher: ""` + `PostToolUse`/`Stop`/`UserPromptSubmit`，**不挂 `PreToolUse`**
- 卡片：`Yes` / `No` / 右上角 ×（× = 回 `{}`，把决定权交还终端）
- 回归测试 37 条全绿

**2.2 的两个平台结论**（都实测过，别再重复试）：
1. `PermissionRequest` 在真实 TUI 弹窗时**确实触发**，payload 与 Claude 同构
2. **`updatedPermissions` 被忽略** —— 三条相同命令弹了三次，「允许且不再问」在 CodeBuddy 上不生效，所以对 CodeBuddy 隐藏了该按钮。详见 `docs/codebuddy-hooks.md` §9

**2.3 已完成，没有写代码**：
- pid 来自 `sessions/<pid>.json`，`ps -o tty` 能解出真 pty，祖先链 `codebuddy → zsh → login → iTermServer` 命中 `iterm` 别名，AppleScript tty 匹配返回 `matched`
- `ITERM_SESSION_ID` 故意没接：iTerm 的 `id of session` 是**裸 GUID**（`w0t2p0:` 前缀要去掉），只有 tty 复用场景才需要，见 `docs/codebuddy-hooks.md` §10

**2.4**：结论已被推翻，就地审批走 `PermissionRequest`，证据见 `docs/codebuddy-hooks.md` §0。

## 8. 测试期间的环境改动（已恢复）

- 2.2 验收期间按 Q5=B 临时移除过三条 bark hook（`Notification` / `UserPromptSubmit` / `PreToolUse` → `notify-phone.sh`），**2026-10-20 已逐条恢复**，与我们的四条并存、无重复
- 当前 `~/.codebuddy/settings.json` 的 hooks：`PermissionRequest`→`coder-island-cb-permission`；`PostToolUse`/`Stop`/`UserPromptSubmit`→`coder-island-event`；外加 bark 的三条
- 原始备份仍留在 `/tmp/codebuddy-backups/20261020-224926/settings.json`（时间戳记在 `/tmp/codebuddy-backups/LATEST`）

