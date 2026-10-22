# 交接说明（截至 2026-10-22 上午）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 19 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`；`stable` 与它同一提交；精确 HEAD 用 `git log -1` 查
  （本文件自己也是提交，写死 hash 必然落后一次）
- tag **`v0.6-cards`** 落在本轮 `stable` 上（`git rev-parse v0.6-cards` 查确切值）；历史 tag
  `v0.1.0`→`v0.2-codebuddy`→`v0.3-tabs`→`v0.4-capabilities`→`v0.5-trae`
- 回归 **56/56**；app 已装最新构建并在用
- **任务队列已清空**（本轮完成 #1–#8，其中 #5/#6 判定「不可构造」后关闭）
- 从未 push；工作区干净（除 `.claude/settings.local.json`，工具自动写的）

## 2. 下一步：P3 —— CodeArts 适配，先跑探针

调研已完成，结论写在 **`docs/codearts-investigation.md`**（先读它，再动手）。一句话摘要：
CodeArts 是 **opencode 的厂商分支**，`codearts --help` 里有 `--pure run without external plugins`，
二进制里保留了 opencode 的插件加载器（`glob("{plugin,plugins}/*.{ts,js}")`）与钩子
（`permission.ask`、`session.idle`、`tool.execute.before/after`），所以**就地批准在原理上可达**。

**还没验证的三件事，必须先用探针定案，再设计**：

1. 插件目录到底是 `~/.config/opencode/plugin/` 还是项目级 `<repo>/.opencode/plugin/`
2. `permission.ask` 的 input/output 精确形状（本分支的回复词表是 `once | always | reject`，
   与上游 opencode 的 `allow | deny | ask` 是否同一层尚未对上）
3. 提问是否真的只有事件（`question.asked`）而没有钩子 —— 决定提问卡能否作答

**探针做法**（`docs/codearts-investigation.md §5` 有完整脚本）：写一个只写日志、不干活的插件放进
候选目录，然后在**临时目录**里让 `codearts` 跑一次极短会话并触发一次需要批准的操作，看
`/tmp/codearts-plugin-probe.log`。出现 `loaded` = 目录猜对；出现 `permission.ask {...}` = 钩子可用。

⚠️ 这步需要**用户开一次真实会话**（我无法可靠驱动交互式 TUI，且 AGENTS §7.1 第 17/18 条有两次教训）。
所以本轮的第一步不是写代码，是**把探针准备好并交派给用户**，拿到日志后再决定做不做。

**探针通过后的实施顺序**（SRS 阶段 7，P2 优先级）：`AgentType.codeArts` + 只读通知
（`session.idle` 一轮结束）→ 跳回 → 再评估就地批准。理由：先做的部分不碰权限路径，
插件崩了也只影响通知。**如果探针证明插件加载不了，P3 直接结案为「不可行」，不要硬做。**

## 3. 构建与验收回路

```bash
# 构建（必须带证书参数，否则验签身份会退化）
xcodebuild -scheme CoderIsland -configuration Debug -derivedDataPath /tmp/ci-build-signed \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="CoderIsland Dev" DEVELOPMENT_TEAM="" build > /tmp/ci-build.log 2>&1
grep -E "\*\* BUILD (SUCCEEDED|FAILED) \*\*" /tmp/ci-build.log     # 不要用 tail 的退出码判断

# 安装（app 在跑时先杀；用 ditto 原地覆盖，不要 rm -rf 后 cp -R）
pkill -x "Coder Island"; sleep 1
ditto "/tmp/ci-build-signed/Build/Products/Debug/Coder Island.app" "/Applications/Coder Island.app"
rm -f ~/.coder-island/hook.sock

# 回归测试要在 open 之前跑（此时 app 没在跑，不会顶掉 socket）
timeout 30 "/Applications/Coder Island.app/Contents/MacOS/Coder Island" --run-parser-tests >/dev/null 2>&1
rg "Parser tests:" ~/Library/Logs/CoderIsland/parser-tests.log | tail -1     # 期望 56/56

rm -f ~/.coder-island/hook.sock
open -a "/Applications/Coder Island.app"
```

⚠️ app 正在运行时**不要**跑 `--run-parser-tests`（AGENTS §7.1 第 1 条）。
不新建 `.swift` 文件（工程文件手维护）；测试用 `ParserTests.swift` 的 `LogicTestCase`，不引入 XCTest。
逻辑尽量抽成纯函数再测。

## 4. 日志与造卡脚本

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 hook 一行；`Retire id=… reason=…`，作答写 `Answer id=… decision=…` |
| `~/Library/Logs/CoderIsland/hook-payloads.log` | 完整 payload（`/permission`、`/Notification`、`/PreToolUse`） |
| `~/Library/Logs/CoderIsland/status-trace.log` | 会话出现 / 状态迁移 / 解析器判定 |
| `~/Library/Logs/CoderIsland/parser-tests.log` | 测试结果 |
| `/tmp/coderisland-debug.log` | 每次跳转用的 tty 与 matched/not-found |

排查顺序永远是**先看 ingress 日志尾部**。⚠️ 作答**会**写 `Answer`（2026-10-22 起），
但「卡没被撤」仍要日志 + 截图双证。

造待决请求的脚本（`/tmp` 重启即失效，需要时按 `docs/` 或历史提交重建）：`/tmp/send.py`
（发完即退，用于验 peer-gone）与 `/tmp/send_hold.py`（保持连接，用于延迟 TTL）。
**一条请求一个独立进程**（AGENTS §7.1 第 8 条）；holder 必须挂在**后台任务**里，
用 `( … ) &` 起的会随工具 shell 一起死，卡立刻被 `peer-gone` 撤掉（2026-10-22 踩过）。
TTL 本机 = **300 秒**，所以造出来的卡最多活 5 分钟。

截图：`screencapture -x -R 400,0,1800,300 /tmp/shot.png`（2560×1664，面板在顶部居中）。
移动指针不需要权限：`swift -e 'import CoreGraphics; CGWarpMouseCursorPosition(CGPoint(x: 1000, y: 12))'`；
合成点击不可用，交互验收交给人（AGENTS §7.1 第 4、20 条）。

## 5. 环境状态（用户机器）

- `~/.codebuddy/settings.json`：我们的 hooks（`PermissionRequest`→`coder-island-cb-permission`；
  `PreToolUse` matcher `AskUserQuestion`→`coder-island-cb-event`）+ 用户自己的 bark 脚本并存
- `~/.claude/settings.json`：`PermissionRequest` 拆两个 matcher；事件 relay 挂 6 个生命周期事件；
  `permissions.defaultMode=auto`，另有 4 条 `ask` 规则（`curl`/`git add`/`git commit`/`git push`）
- TTL 用户设置 = 300 秒（`defaults read com.coderisland.app pendingRequestTTLSeconds`）
- 屏幕 2560×1664、缩放后 1920×1080；刘海槽位在顶部居中
- 辅助功能已授权给 iTerm 与 TRAE 主应用；TRAE 的 Computer Use helper 需单独授权屏幕录制

## 6. 已知缺口

见 **`docs/known-gaps.md`**（会随修复增减，别在本文件重复维护）。
