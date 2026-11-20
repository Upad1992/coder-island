# ADR 0017：CodeArts 权限卡投递失败修在传输层——清除 accepted fd 的 O_NONBLOCK，重试配 request_key 幂等重挂

日期：2026-11-20　状态：已接受（A/B 实测通过，见 §后果）　证据：`docs/codearts-card-delivery.md`

## 背景

CodeArts 的真实问询（`external_directory_write` / `edit` / `dotfile`）里约 22% 在 Island 上不出卡，
CLI 自己弹「Allow once / Allow always / Reject」，行状态停在 running。插件 diag 的签名是
`request permission-ca -> fail ECONNRESET` → 重试 → `EPIPE` → `permission.ask -> ask`（放弃，交回 TUI）。
App 侧同一毫秒只有 `conn-accept`、没有 `conn-handled`。

根因与并发量无关：`HookServerSocket.start()` 给 listen fd 设了 `O_NONBLOCK`，macOS 把这个状态标志
传给每一个 accepted fd；读循环 `recv` 因此在"数据还没到"时返回 `-1/EAGAIN`，而循环的
`else { break }` 把它当成 EOF，于是带着尚未送达的 payload 关闭连接 → 客户端收到 RST/EPIPE。
CodeArts 的插件跑在 Bun 里，`connect` 回调比内核交付 fd 晚一拍，所以几乎必输这个竞态；
bash helper 在 app 被调度前就已写完，因此十年来只有插件通道中招。

## 备选与取舍

| 方案 | 结论 |
|---|---|
| 只把 `listen` backlog 从 16 提到 128 | **不够**。backlog 与 rebind 都已就位的那个 build，200 次延迟写仍 198 次 EPIPE、`conn-drop` 201 条（A/B 见证据文档 §6）。它治的是突发溢出，不是这个竞态；作为纵深保留 |
| 读循环改成 `poll`/`select` + 保留非阻塞 | **弃**。语义等价但多一套状态机；读循环本来就是按"阻塞等到 EOF"写的，一个 `fcntl(F_SETFL, 0)` + `SO_RCVTIMEO` 即回到它假设的语义 |
| 插件侧 connect 后主动 sleep 再写（绕开竞态） | **弃**。把 app 的缺陷转嫁给每个客户端，Claude / CodeBuddy / Qoder 的 helper 要跟着改，且延迟取值没有依据 |
| 维持旧重试规则「write 已冲刷就不重试」 | **弃**。旧规则的前提是"重试会画第二张卡"，前提不成立时它只是把 22% 的问询永久退回 TUI |
| 重试但不去重 | **弃**。一次问询两张卡，答其一时另一张挂到 TTL，且两条连接都在等答复 |
| **选定：accepted fd 清非阻塞 + `SO_RCVTIMEO` 2s + 15s 读预算；插件重试携带 `request_key`，app 同键重挂 `reply`/`peer` 而不画新卡** | 延迟写通道 200/200 送达；就地审批恢复；丢弃路径变成可见信号 |

## 决策要点

1. **`EAGAIN` ≠ EOF 是结构错误，不是概率错误。** 判定抽成纯函数
   `HookServerSocket.readAction(n:err:expired:)`，ParserTests 用 4 条用例锁死"EAGAIN 且预算未耗尽
   = 继续等"，防止有人日后把 `else { break }` 改回去。
2. **有界性分两层**：`SO_RCVTIMEO` 决定单次 `recv` 最长睡眠（2s），`readBudgetSeconds` 决定一条连接
   最多占用一个 worker 的总时长（15s）。只设前者会让"挤牙膏式写入"的客户端无限续命。
3. **重试必须幂等。** `request_key` 由插件在每次 `permission.ask` 生成一次、跨该次的所有重试保持不变；
   app 命中同键时**先对旧连接发一次 `{}` 释放它的 fd**（否则每重试泄漏一条挂起连接），再把
   `reply`/`peer` 重挂到新连接。空键或缺键永不匹配，所以其他平台与旧版插件仍是"一连接一卡"。
4. **红线 4（永不自动批准）靠结构保持。** 重挂只换连接，不产生任何默认判定；三次尝试全失败时插件
   `resolve(null)`，`output.status` 留在内核默认的 `{status:"ask"}`，最坏结果回到 TUI 弹窗，
   不可能是静默放行。

## 后果

- 正面：A/B 各 200 次「connect→0–80ms 随机间隔→写」，修复前 `1 acked / 198 EPIPE / conn-drop 201`，
  修复后 `200 acked / conn-drop 0`。`scripts/hook-transport-bench.py` 可随时重跑并自带 app 侧增量。
- 代价：一条永不写入的连接最多占用一个 worker 15s（本机 socket 权限 0600，只有自己的 helper 能连）。
- 未解决（明确记账）：accept 与 handler 仍共用同一条串行队列（`HookServer.swift:21`），
  backlog 128 只是把溢出窗口拉大。若将来出现高并发 helper 场景，下一步是把 handler 移出 accept 队列。
