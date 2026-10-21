# 交接说明（截至 2026-10-20 会话结束）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读一遍，需要时直接引用条目（如「AGENTS.md §7.1 第 1 条」）。
需求与任务清单见 `SRS.md` §13，术语见 `CONTEXT.md`。
本文件只记录**当前精确位置**和**下一步的落点**，会被整篇重写。

## 1. 现在在哪

- 开发分支 `feat/multi-agent-notch`；`stable` 已合并到 `v0.2-codebuddy`（tag 指向阶段 2 验收点）
- **阶段 0 / 1 / 2 全部完成并经用户真机验收**
- 下一步：**阶段 3（按平台的功能开关）或阶段 4（多请求排队标签页）二选一**，见 §6
- 工作区干净，无未提交改动；**从未 push**，远端仍是 `main`

## 2. 构建与验收回路

```bash
# 构建（必须带证书参数，否则验签身份会退化）
xcodebuild -scheme CoderIsland -configuration Debug -derivedDataPath /tmp/ci-build-signed \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="CoderIsland Dev" DEVELOPMENT_TEAM="" build > /tmp/ci-build.log 2>&1
echo $?; tail -2 /tmp/ci-build.log    # 要看到 ** BUILD SUCCEEDED **

# 安装（app 在跑时先杀，避免半替换）
pkill -x "Coder Island"; sleep 1
cp -R "/tmp/ci-build-signed/Build/Products/Debug/Coder Island.app" "/Applications/Coder Island.app"
rm -f ~/.coder-island/hook.sock
open -a "/Applications/Coder Island.app"

# 回归测试（当前 37/37）
timeout 10 "/Applications/Coder Island.app/Contents/MacOS/Coder Island" --run-parser-tests >/dev/null 2>&1
rg "passed, " ~/Library/Logs/CoderIsland/parser-tests.log | tail -1
```

⚠️ **app 正在运行时不要直接跑 `--run-parser-tests`** —— 第二个实例会顶掉 hook socket，
之后所有 hook 静默失败（`Connection refused`）。所以上面把测试放在 app 已 `pkill` 的窗口里跑，
跑完再 `rm -f` socket 并重启。详见 `AGENTS.md` §7.1 第 1 条。

写测试用**现有自定义框架** `ParserTests.swift` 里的 `LogicTestCase`，不要引入 XCTest；
也不要新建 .swift 文件（工程文件手维护，加文件要动 `project.pbxproj`）。

## 3. 调试日志

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 hook 事件（一句话） |
| `~/Library/Logs/CoderIsland/hook-payloads.log` | 权限请求的原始 payload |
| `~/Library/Logs/CoderIsland/status-trace.log` | 会话出现 / 状态迁移 |
| `~/Library/Logs/CoderIsland/parser-tests.log` | 测试结果 |
| `/tmp/coderisland-debug.log` | 每次跳转用的 tty 与 matched/not-found |

排查顺序永远是**先看 ingress 日志尾部**再下结论，因为 hook 脚本失败时是静默 `exit 0`。

## 4. 阶段 2 的产物（别重做）

- **平台**：`AgentType.codebuddy` + `CodeBuddyPixelChar`（`AgentRowView.swift`，7×7，idle `#9B8CFF`）
- **会话发现**：`AgentManager.scanCodeBuddySessions()` 读 `~/.codebuddy/sessions/<pid>.json`，
  只收 `kind=interactive`、跳过死 pid；**不解析它的 jsonl**（schema 与 Claude 不同）
- **扫描不得覆盖 hook 状态**：CodeBuddy 的扫描结果只代表「进程活着」，`effectiveStatus` 里对它有短路
- **hook 安装**：`HookInstaller` 合并写 `~/.codebuddy/settings.json`，事件为
  `PermissionRequest`（→ `coder-island-cb-permission`）+ `PostToolUse`/`Stop`/`UserPromptSubmit`
  （→ `coder-island-event`）；**故意不挂 `PreToolUse`**
- **卡片**：`Yes` / `No` / 右上角 ×（× 回 `{}`，把决定权交还 CLI 原生弹窗）
- **跳转**：零代码，现有 tty 链路已覆盖

平台能力结论（**带版本号，升级后要重测**）全在 `docs/codebuddy-hooks.md`：
§0 内置文档是旧的、§9 `updatedPermissions` 被忽略、§10 跳转与 iTerm session id 格式。

## 5. 已知缺口（别当 bug 重报）

- **SRS 7.3**：卡片不支持 Claude 的「Yes, and switch to auto mode」，需先确认 hook 能否回传权限模式
- **SRS 7.4**：同目录多 agent 且其中一个 `/clear` 后，hook 的新 session_id 找不到会话对象，
  卡片可能变成孤儿卡。根治办法是让 hook 上报 `$PPID`（已实测 hook 的父进程就是 agent 进程）
- CodeBuddy **不支持**规则持久化，卡片对它隐藏「允许且不再问」—— 这是平台限制，不是 bug
- 真 Esc 键做不了：面板不是 key window，接 Esc 只能挂全局监听
- 设置页的「Status indicators」是 Claude/Codex 两列并排，加第三个会破版，故未加 CodeBuddy 预览

## 6. 下一步：阶段 3 还是阶段 4

**阶段 3（SRS 3.1）按平台的功能开关**：设置里每个 Agent 独立选「弹卡 / 原地审批 / 跳转」。

**阶段 4（SRS 4.1）多请求排队标签页**：多个 agent 同时等待时，卡片顶部显示可切换的标签页。

建议顺序：**先问用户当前痛点**。
- 如果近期会接 Trae（阶段 5），阶段 3 的开关很快就有用武之地 —— 先做 3
- 如果痛点是「同时有三四个 agent 等我、卡片叠在一起分不清」—— 先做 4

阶段 3 的落点提示：现在能力是写死的（Claude 全开、CodeBuddy 隐藏 allowAlways），
把它变成 `AgentType → CapabilitySet` 的查询即可；`PermissionView` 和 `NotchView` 是消费点。

## 7. 环境状态（用户机器）

- `~/.codebuddy/settings.json`：我们的 4 条 hook + 用户自己的 bark 3 条，并存无重复
- 原始备份：`/tmp/codebuddy-backups/20261020-224926/settings.json`（`/tmp` 重启即失效）
- 已安装的 app 是阶段 2 的最终构建，正在运行
