# CodeArts 权限卡投递失败：根因与修复（2026-11-20）

> 状态：**已修复并经 A/B 实测确认（200 次延迟写：修复前 1 acked、修复后 200 acked）**。
> 真实 CodeArts 会话样本只有 2 次问询（全部出卡、零回退），样本太薄，不作为判据。
> 决策与备选见 `docs/adr/0017`；本文是完整思路记录。
>
> 证据标注沿用仓库惯例：**【实测】** = 本机产物 / 日志 / 探针实际读到；**【推断】** = 由实测推出、尚未跑通。

结论先行：卡片丢失**不是** ruleset 抑制（ADR 0014 那批白发卡），也不是 backlog 溢出，而是
`HookServerSocket` 的读循环把 `EAGAIN` 当成 EOF——macOS 把 listen fd 的 `O_NONBLOCK` 传给每个
accepted fd，于是"数据还没到"被读成"客户端已经写完"，连接带着未送达的 payload 被关闭。

---

## 0. 现象与第一假设（被推翻）

现象【实测】：CodeArts 弹自己的权限对话框时，Island 不出卡，行停在 running。

| permission | 出现 | 结果 |
|---|---|---|
| `external_directory_write` | 插件 `permission.ask` 触发 | `-> ask in 1–203ms`，TUI 自弹 |
| `edit` | 同上 | 有时 `-> allow in 6627ms`（卡片正常），有时 `-> ask in 0ms` |

全量计数【实测】（`/tmp/coder-island-codearts.log`，当日）：`request permission-ca -> fail` **536** 次、
`permission.ask -> ask`（退回 TUI）**375** 次、卡片答复成功（allow/deny）**1295** 次 ⇒ 约 22% 真问询丢失。

第一假设【已推翻】：`listen(fd, 16)` 太小——accept 与 handler 共用一条串行队列
（`HookServer.swift:21`），队列抖动一秒就能填满内核 accept 队列，macOS 对后续 `connect()` 回 RST。
用 bun 1.4.4 + 仿协议 Python server 确实复现出 `ECONNRESET`/`ECONNREFUSED`，所以这个失败类**真实存在**，
但它不是主因：backlog 提到 128、重挂逻辑上线之后，真会话照样失败。

（AGENTS §7.1 item 22 的形态重演：16:42 那次 rebind 探针 200/200 成功，证明的是**重挂路径**，
对 EAGAIN 竞态一个字都没说——"修复在起作用"和"假设是错的"在日志里长得一样。）

## 1. 决定性证据：新加的 trace 立刻兑现

给静默 close 分支补上 `conn-drop` 之后，第一次真会话失败就抓到了：

```
08:50:50 conn-accept fd=11 → conn-drop bytes=0     （同刻三条，对应插件三次尝试）
```

插件侧同一毫秒：

```
09:02 前一次失败样本：attempt0 ECONNRESET wrote=false
                     attempt1 ECONNRESET wrote=true
                     attempt2 EPIPE          → permission.ask -> ask in 805ms
```

`bytes=0` 意味着 app **一个字节都没读到**就结束读循环；而插件 `wrote=true` 说明数据已交给内核。
两者同时成立只有一种解释：`recv` 不是等到 EOF 才返回 0，而是返回了 `-1`。

## 2. 机制【实测】

裸 fd 的 Swift 探针（`/tmp/ca-probe/nb_probe.swift`）复刻 app 的调用序列：

```
listener non-blocking now: true
accepted: inheritsO_NONBLOCK=true  recv=-1 errno=35 (EAGAIN)
=> the app's `else { break }` treats this as EOF and closes
```

- `HookServerSocket.start()` 为了能在 `acceptPending()` 里循环 drain，给 listen fd 设了 `O_NONBLOCK`；
- BSD/macOS 把该状态标志交给每个 accepted fd；
- 读循环 `if n > 0 { … } else { break }` 不区分 `0`（half-close，正常）与 `-1/EAGAIN`（还没到）；
- 关闭一个仍持有未读数据的 socket ⇒ 内核向对端发 RST。

为什么只有 CodeArts 中招【实测+推断】：Bun 的 `connect` 回调在 fd 交付之后的一拍才执行写，
所以 app 的 `recv` 几乎总是先跑；bash helper 在 app 被调度前已经写完并 half-close，
缓冲区里已有数据，`recv` 直接返回 `n>0`。`send()` 路径同样受影响，只是客户端把"干净关闭"
当成成功（diag 里的 `written` vs `acked` 比例就是它的影子），所以长期没人看见。

## 3. 修复

1. `acceptPending()`：`fcntl(clientFd, F_SETFL, 0)` 清掉继承来的非阻塞，并设 `SO_RCVTIMEO` 2s。
2. 读循环判定抽成纯函数 `readAction(n:err:expired:)`：`EAGAIN/EWOULDBLOCK/EINTR` 且 15s 预算未耗尽
   ⇒ 继续等；`n==0` 或硬错误 ⇒ 结束。ParserTests 4 条用例锁死。
3. 纵深保留：backlog 16→128；`conn-drop bytes=N readBudgetExhausted=bool` trace；
   插件重试携带 `request_key`，app 同键重挂 `reply`/`peer` 不画第二张卡（`docs/adr/0017`）。

## 4. 验收判据（怎么自己重跑）

```bash
uv run scripts/hook-transport-bench.py 200          # 自带 app 侧 conn-accept/handled/drop 增量
```

- 修复后：`{'acked': 200}`、`conn-drop=0`、退出码 0
- 修复前：`{'write:32': 198, 'acked': 1}`、`conn-drop≈201`

真会话侧：`grep -E "permission.ask -> ask" /tmp/coder-island-codearts.log` 不再增长；
`hook-ingress.log` 里 `PermissionRequest` 与问询次数对齐，`PermissionRequestRebind` 表示重试被合并。

## 5. A/B 数据【实测】

| build | 200 次「connect→0–80ms 随机间隔→写」 | app 侧 conn-accept / handled / drop |
|---|---|---|
| 修复前（backlog 128 + rebind 均已就位） | `1 acked / 198 EPIPE(errno 32) / 1 eof-no-reply` | 201 / 1 / **201** |
| 修复后 | `200 acked / 0 失败`（间隔 min 0.7ms、median 38ms、max 79.7ms） | 201 / 201 / **0** |

即：这条通道对"晚一拍写入"的客户端原本几乎必丢，线上 22% 只是因为真实场景里插件经常抢先写完。

## 6. 未解决

- accept 与 handler 共用一条串行队列的结构性问题仍在（backlog 只是拉大窗口）。handler 移出 accept
  队列是下一步，等真会话出现残留回退再做。
- `send()` 路径的 `written`/`acked` 比例现在应当显著改善，但还没有专门计数——下次升级断链排查时
  可以用它当基线。
