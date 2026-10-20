# 交接说明（截至 2026-10-20）

新会话从这里开始读。项目背景见 `AGENTS.md`，需求与任务清单见 `SRS.md` §13，术语见 `CONTEXT.md`。
本文件只记录**不要重复踩的坑**和**当前精确位置**。

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`，HEAD `263ca18`，工作区干净
- **阶段 0**：0.1 证书、0.2 备份、0.3 CodeBuddy 调研已完成；0.4 Trae 只做了 5 分钟事实检查（`~/.trae-cn/hooks.json` 存在且与 CodeBuddy 同构），完整调研留到 5.1
- **阶段 1**：1.1 / 1.2 / 1.3 全部完成并**经用户真机验收**
- 下一步：**阶段 2 CodeBuddy 适配**，从 2.2 开始（2.1 的产出就是 `docs/codebuddy-hooks.md`）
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

## 5. 备份位置

- 三份 hook 配置与官方 app：`/tmp/codebuddy-backups/<时间戳>/`
- ⚠️ `/tmp` 重启会被清空。若官方 1.2.0 的 `.app` 还需要保留，建议先移到持久目录

## 6. 已知缺口（别当 bug 重报）

- **SRS 7.3**：卡片不支持 Claude 的「Yes, and switch to auto mode」，需要先确认 hook 能否回传权限模式
- **SRS 7.4**：同目录多 agent 且其中一个执行 `/clear` 后，hook 的新 session_id 找不到会话对象，卡片可能不出现。根治办法是让 hook 脚本上报 `$PPID`（已实测 hook 的父进程就是 agent 进程）
- 权限卡**没有**右上角 ×，是刻意为之：它的 `No` 与 Esc 等价，加 × 是重复入口
- 真 Esc 键做不了：面板不是 key window，接 Esc 只能挂全局监听

## 7. 下一步（阶段 2）的确切落点

**2.2 弹卡**：`HookInstaller` 新增 CodeBuddy 的安装/卸载，写 `~/.codebuddy/settings.json`。
- 现有文件里已有三个 bark hook（`Notification` / `UserPromptSubmit` / `PreToolUse`），**必须合并而不是覆盖**，参考 Codex 那条路径的写法
- 只挂 `Notification`（异步，不能回决策），卡片不显示允许/拒绝
- 写入必须走 `SettingsFileStore.writeValidatedJSON`，禁止直接 `Data.write`

**2.3 跳转**：优先 `ITERM_SESSION_ID`，兜底 hook 的 `$PPID` 的 tty。
- 探针已确认：hook 进程的 `$PPID` 就是 agent 进程，且 `ITERM_SESSION_ID` 完整继承
- 未确认：iTerm2 AppleScript 的 `unique id` 与 `ITERM_SESSION_ID` 的分隔符是否一致（`:` vs `-`），实现前先实测

**2.4**：不实现就地审批，理由已写进 `docs/codebuddy-hooks.md` §6。
