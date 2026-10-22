# SIGPIPE 用进程级兜底，只保留第一次的调用栈

启动时装一个**一次性** SIGPIPE handler：把 backtrace 写进 `lifecycle.log`，随即把 disposition
改成 `SIG_IGN` 并返回。之后任何写向已关闭对端的操作都只是返回 `EPIPE`，进程不死。
不依赖 `SO_NOSIGPIPE`，也不留常驻 handler。

## 为什么（2026-10-22，measured）

**1. 退出原因是信号，不是崩溃。** launchd 三次明确记录：

```
13:14:14.998  exited due to SIGPIPE | sent by Coder Island[11137], ran for 369503ms
13:27:45.329  exited due to SIGPIPE | sent by Coder Island[19326], ran for 349599ms
13:40:25.407  exited due to SIGPIPE | sent by Coder Island[25974], ran for 260287ms
```

`sent by` 是受害者自己 —— 内核在某个 `write()` 撞上已关闭对端时把信号投给写线程。
SIGPIPE 默认动作是终止进程且**不产生 `.ips`**，这正是「没有崩溃报告」却被误读成
「干净退出」的原因。同机对照：正常退出一定会留下 `exited due to exit(0)`。

**2. 凶手是 `session-ca` 的回写。** 三次退出都落在 CodeArts 插件一次
`send session-ca -> ok` 之后 16–31ms；加上 handler 后第一次复现就抓到了调用栈：

```
SIGPIPE caught — backtrace below, switching to SIG_IGN
0  handleSIGPIPE
2  _sigtramp
3  CoderIsland.HookServer.handleRequest … reply closure + 320
```

**3. `SO_NOSIGPIPE` 已经设了，却没能拦住。** `HookServerSocket.acceptPending` 在
`accept()` 之后立刻对 client fd 设 `SO_NOSIGPIPE`，回写也确实是同一个 fd。信号照样触发。
机制未查清（`setsockopt` 的返回值被丢弃，还没量过），但结论是实测的：
**这个选项在本项目的用法下不足以保证不死，进程级 disposition 才是真正的保护。**

**4. 为什么只抓一次。** 抓一次就够——我们要的是凶手的名字，不是每次写失败的流水账。
常驻 handler 会在每一次对端提前挂断时都打印一遍栈，噪声远大于信息量（复现 100 轮里
`EPIPE` 出现了 132 次，而真正的 SIGPIPE 只有 1 次）。

## 一个值得记住的推理陷阱

加装 handler 后的第一轮复现里，出现了 17 次 `errno=32 (EPIPE)` 而进程活着，于是当场判断
「回写假设被证伪」。**这个判断是错的**：SIGPIPE 早在那一轮的第一次就触发过，handler 已经把
disposition 改成了 `SIG_IGN`——后面的 `EPIPE` 全是**拆除引信之后**的观测。
「修复已经生效」和「假设不成立」在日志上长得一模一样。

判据：看到 `EPIPE` 之前，先确认同一份日志里有没有 `SIGPIPE caught`。有，就说明信号已经被
拦过一次了，后续 `EPIPE` 不构成反证。

## 附带的行为变化

- 回写的 `send` 失败不再静默 `break`，改为记录 `errno` 与 fd 类型（`socket` / `fifo` / …）。
  写失败是「对端走了」唯一能被我们看到的证据。
- 每 10 秒的 sweep 会写 `sweep-begin` / `sweep-end`。它是「进程还活着且这条队列没卡死」
  最便宜的证明——历史上有 4 次退出 launchd 连原因行都没留，只能靠这种心跳反推。
- 复现工具 `scripts/repro-sigpipe.sh`：不带 `--yes-kill` 时只打印计划。它靠 `pgrep` 判死活，
  不靠连 socket——这个 app 每秒只能接 3 个左右连接，快速轰炸会打满 backlog（16），
  产生的 `ECONNREFUSED` / `BROKEN PIPE` 和「进程死了」无法区分。

## 被否掉的替代方案

- **只加进程级 `SIG_IGN`**：止血，但什么都学不到。下次换个路径再撞，仍然要从 launchd 反推。
- **常驻 handler（每次都打栈）**：把一次性的取证工具变成常态噪声，且信号处理里做
  `backtrace` 的代价要付在每个失败写上。
- **逐个 fd 补 `SO_NOSIGPIPE`**：`SIG_IGN` 覆盖所有 fd，逐个设置是同一件事的低效版本；
  而且第 3 条已经说明它单独并不可靠。
- **修 `quitApp()` 的 `NSAlert` 抢焦点**：曾被认为是死因。`NSApp.terminate` 会留
  `exited due to exit(0)`，而实际留的是 SIGPIPE，该假设被直接排除，代码未动。

## 已知缺口（接受，不补）

- **`SO_NOSIGPIPE` 为什么没拦住**：未查清。不影响结果（`SIG_IGN` 兜住一切），但要写清楚它是
  「未解」而不是「已修」。
- **4 次退出没有原因行**：07:28:51 / 07:33:57 / 13:07:22 / 13:21:54，launchd 只写了
  `service inactive`。其中 13:21:54 与当时一次 `pkill` 时间吻合，其余未归因。现在的
  sweep 心跳能把「下一次」定位到 10 秒窗口内，但归因不了已经发生的那几次。
