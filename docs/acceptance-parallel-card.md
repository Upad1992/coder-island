# 验收：并行工具调用不误撤卡片

给可操控桌面的执行者。目标是证明「同一会话里另一个工具调用完成时，待决卡片不会被撤」。

## 0. 判定依据

日志：`~/Library/Logs/CoderIsland/hook-ingress.log`

```
<ISO8601> <事件名> sid=<会话前8位> [tool=<工具名>] [ppid=<pid>]
<ISO8601> Retire id=<请求前8位> sid=<会话前8位> reason=<ttl|peer-gone|tool-completed|dismissed> age=<秒>s
```

⚠️ **`Retire` 只记录「作废」。用户点击卡片按钮（答复）不写日志。** 所以「没有 `Retire`」单独
不构成证据，必须与截图同时成立。

判定：

| 结论 | 条件 |
|---|---|
| PASS | 出现了「`PermissionRequest` 之后、其 `Retire` 之前夹着另一条 `PostToolUse`」的结构，且该请求没有 `Retire`，且截图里卡片仍在 |
| FAIL | 并发结构成立后出现了 `Retire`，且 `reason` 不是 `ttl` / `dismissed` |
| UNDECIDED | 并发结构成立但截图判不清，或日志与截图矛盾 |
| SKIP | 结构没造出来。必须标注原因：`未产生权限请求` / `CLI 串行` / `无法构造` |

`reason=ttl` 的出现时机由用户设置决定，不是固定的 120 秒：

```bash
defaults read com.coderisland.app pendingRequestTTLSeconds   # 本机当前 300
```

按那个值往后推（清扫每 10 秒一次，所以最多晚 10 秒）。`reason=dismissed` 只可能来自点 ×，
测试全程**不允许**出现 —— 执行者一下都不能点卡片按钮。

## 1. 前置检查

```bash
pgrep -x "Coder Island" || open -a "/Applications/Coder Island.app"
rg -c 'Retire' ~/Library/Logs/CoderIsland/hook-ingress.log   # 应 > 0，证明跑的是新构建
ls -l ~/.coder-island/hook.sock
```

任一不满足就停下报告，不要自行修复。

## 2. 禁止事项

- 不要运行 `--run-parser-tests`（会顶掉 hook socket，之后所有 hook 静默失败）。
- 不要 `pkill` 应用、不要改 `~/.claude/settings.json`、不要做 git 操作。
- 不要点击刘海卡片上的任何按钮。
- 不要点终端里 Claude 自己的权限对话框（观测窗口内）。
- 所有 CLI 交互放在新建的临时目录与会话里，不碰用户正在使用的会话。

## 3. 并发结构的要求

每一轮必须满足：**恰好一个调用被权限门挡住（产生 `PermissionRequest`），另一个调用不被挡住且
持续 ≥ 30 秒**。两个都弹或都不弹的，判 `无法构造`，不是 `CLI 串行`。

允许在轮内替换命令，但必须在报告里注明实际用了哪条。

## 4. 触发策略（按序尝试，成功即停）

### 策略 1：同一条消息，两个不同工具

发给 Claude：

```
在同一条消息里发出两个 tool_use，不要等第一个返回：① Bash 前台执行 sleep 40  ② Write 写入 $HOME/ci-acceptance-probe.txt（内容随意）。只发这两个调用，不要先解释。
```

`Write` 落在 `$HOME` 下是为了确保它被权限门挡住；`sleep 40` 是重叠窗口。

若 15 秒内日志没有 `PermissionRequest`，说明负责挡门的那个被放行了，**在同一策略内**把 ② 换成：

```
Bash 执行 curl -sS --max-time 40 https://example.com -o /dev/null
```

再试一次。替换后仍无 `PermissionRequest` → 该轮 `未产生权限请求`。

### 策略 2：后台执行

```
在同一条消息里发出两个 tool_use：① Bash 用 run_in_background 执行 sleep 40  ② Write 写入 $HOME/ci-acceptance-probe2.txt。不要等待第一个。
```

### 策略 3：子 agent

```
先启动一个 subagent 让它执行 sleep 40，然后在主线程立即请求 Write 写入 $HOME/ci-acceptance-probe3.txt。两件事不要串行等待。
```

### 策略 4：混合法（前三条都 SKIP 时用；不依赖并发）

1. 从 `hook-ingress.log` 末尾找出真实 Claude 会话的 sid（`sid=` 后 8 位）。
2. 用 `/tmp/send_hold.py` 发一条合成请求，`session_id` 填**这个真实 sid**，`tool_use_id` 填
   `ci-probe-X`，第三个参数（存活秒数）给 90：

   ```bash
   python3 /tmp/send_hold.py permission-cb '{"session_id":"<真实sid>","tool_name":"Bash","tool_input":{"command":"echo probe"},"cwd":"/tmp","tool_use_id":"ci-probe-X"}' 90 &
   ```

3. 在那个真实 Claude 会话里，让 Claude 跑一个会被放行的工具（任意 `Read` 或 `echo`）。
4. 判据同上：同 sid 出现真实 `PostToolUse`，而 `ci-probe-X` 那张卡没有 `Retire` 且截图可见 → PASS。

这条路径在旧代码下必然失败（旧代码按会话撤卡），对本 bug 的鉴别力完整；非真实部分只有
「卡片由合成请求制造」，事件流来自真实 CLI。

⚠️ **策略 4 覆盖的是「卡片带 `tool_use_id`」这条分支**（真实场景里只有 CodeBuddy 的卡带）。
Claude Code 的 `PermissionRequest` 不带这个字段，它的卡 `toolUseId` 恒为 nil，永远不会走这条
分支 —— 本次验收不能、也不应被读成「Claude 侧也能被精确撤卡」。

用 `permission-cb` 时卡片会标成 CodeBuddy（`origin` 由 action 字符串决定），这是预期的；
若希望卡片归属 Claude，改用 `permission` 动作即可，撤卡逻辑与 action 无关。

### 已完成记录

| 日期 | 策略 | 结论 | 备注 |
|---|---|---|---|
| 2026-10-21 | 4（混合法） | PASS | sid=d3fea4b1；`PermissionRequest 13:19:33` → 真实 `PostToolUse(Read) 13:19:43` → 窗口内无 `Retire`，两张截图卡片均在；收尾 `reason=peer-gone age=148s` 由清理合成客户端触发 |
| 2026-10-21 | 1 / 2 / 3 | SKIP | `permissions.defaultMode=auto`，长命令被直接放行，造不出「一个被门挡、另一个在跑」 |
| 2026-10-21 | TTL（非本文件策略） | PASS | `13:25:48 PermissionRequest` → `13:30:52 Retire reason=ttl age=303s`，本机 TTL 为 300 秒、清扫 10 秒一拍 |

## 5. 取证

每轮开始记录基线，之后只读新增：

```bash
BEFORE=$(wc -l < ~/Library/Logs/CoderIsland/hook-ingress.log)
```

循环每秒读一次日志，一旦出现并发结构立刻截图：

```bash
screencapture -x -R 400,0,670,560 /tmp/ci-acceptance/card-<轮次>.png
tail -n +$((BEFORE+1)) ~/Library/Logs/CoderIsland/hook-ingress.log > /tmp/ci-acceptance/log-<轮次>.txt
```

截图必须能看出卡片上的工具名，否则判 `UNDECIDED`。

## 6. 驱动终端

允许用 `tmux`（`new-session -d` / `send-keys` / `capture-pane`）代替 iTerm2 前台窗口。hook 由
`claude` 子进程调起，PTY 归属不改变 hook 语义；本轮也不验证跳回。报告注明这一偏差。

## 7. 结束与清理

1. 观测结束：在终端里拒绝那次待决调用，让 Claude 继续；卡片消失属正常。
2. 退出 Claude 会话，关闭临时 tmux 会话或标签。
3. 不删除 `/Applications/Coder Island.app`。

## 8. 报告格式

```
结论：PASS / FAIL / UNDECIDED / SKIP（策略 N）
并发证据：<日志原文三行：PermissionRequest、夹在中间的 PostToolUse、该请求是否有 Retire>
卡片证据：<截图路径，并说明图上读到了什么>
失败时的 Retire：<原文，无则 None>
是否替换过命令：<是/否，替换成什么>
各策略结果：1=<…> 2=<…> 3=<…> 4=<…>
```

三种（或四种）策略都 SKIP 时，写「无法让该 CLI 并发执行两个工具调用」，附全部日志，不要用推断代替结论。
