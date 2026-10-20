# hook 超时固定为 360 秒，不跟随 TTL

TTL 变成用户可调（30~300 秒）之后，会被误以为 `~/.claude/settings.json` 里那个 `"timeout": 300` 也该跟着变。两者不是一回事：TTL 决定「用户等多久后系统放弃」，hook 超时决定「agent 等 hook 进程多久后杀掉它」。

决定：hook 超时写死 360 秒（大于最大 TTL 加余量），与 TTL 解耦。

## Considered Options

- **写 `TTL + 60`**：改滑块后必须重新安装 hook 才生效，用户无法从界面判断是否已生效。
- **滑块变化时自动重写 settings.json**：把一个 UI 交互变成一次配置文件写入，放大了写坏配置的风险面。

## Consequences

- TTL 滑块改动立即生效，不需要重装。
- 若将来 TTL 上限提高到 300 秒以上，必须同步检查这个常量。
