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

## 2. 当前位置：P3 —— CodeArts 探针**已跑完**，结论已定

**探针已从 `~/.codeartsdoer/plugins/` 全部卸掉**，该目录恢复为空（和开工前一致）。
结论在 `docs/codearts-investigation.md §5`，一句话：**只读通知 + 跳回 CLI 可做；就地批准只剩阻塞式一条路。**

三条验收全部拿到硬证据（【实测】）：

- **目录**：`~/.codeartsdoer/plugins/`（复数）生效，是 CLI 内核，不是 GUI
- **`permission.ask`**：input 为 `permission/patterns/always/metadata/sessionID/tool/ruleset`，
  **没有 `id`**；output 默认 `{status:"ask"}`
- **提问**：只有 `question.asked` / `question.replied` 事件，中间**没有** `permission.ask` 钩子

写回那条**验成阴性**：插件 ctx 里的 client 没有 `permission` 也没有 `question` 命名空间，
原型上唯一的回复方法 `postSessionIdPermissionsPermissionId` **在 TUI 模式下永久挂住**
（既不 resolve 也不 reject）。所以它退化成阻塞式：在 `permission.ask` 里 await 卡片再改
`output.status`，代价是**卡片上只能有「允许 / 拒绝」，没有「始终允许」**。

⚠️ 副作用教训已写进 `AGENTS.md §7.1` 第 20 条：**插件里任何 `await` 都必须包 `Promise.race` 超时**，
尤其在加载阶段——那次插件直接把 CodeArts 卡到起不来。

**下一步（等你定）**：实现 `AgentType.codeArts` + 只读通知（`session.idle`）+ 跳回 CLI。
阻塞式就地批准留到后面，且必须先有一套「卡片超时自动放行 TUI」的兜底。

**探针脚本仍留在仓库**：`scripts/probe-codearts.sh`（`install` / `report` / `uninstall` / `status`）。
⚠️ **下次再用之前，先读 `AGENTS.md §7.1` 第 20 条**：它在加载阶段 `await` 会直接卡死 CodeArts 启动，
再跑之前必须给每个 `await` 包上超时。导出形式分 `default`（二进制实测认这个）与 `named`（兜底）。

**GUI 列为待办**（2026-10-22 你定的：GUI 现在不好用，优先级靠后）。调研文档 §7 已经把
「已查过、别重查」的清单落盘，将来扩展到 GUI 时先读它，不要重复探测。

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
