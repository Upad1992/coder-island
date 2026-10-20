# 把 PermissionRuleWriter 移出窗口层

窗口层（`NotchWindow.swift`）是全项目唯一列为「不可改动」的文件：层级、`collectionBehavior`、点击穿透与动画驱动都已调好。但 `PermissionRuleWriter` 这个写 `settings.json` 的类恰好住在这个文件里，而我们要求所有 `settings.json` 写入都必须经过备份 / 校验 / 回滚。

决定：把 `PermissionRuleWriter` 整块搬到独立文件，窗口逻辑一行不改。红线保护的是窗口的行为，不是「这个文件里恰好还住着什么」。若只保护 `HookInstaller` 而放过这条路径，等于加了一个假的安全网。

## Consequences

- 对 `NotchWindow.swift` 的改动仅限删除该类，`git diff` 可逐行核验其无行为变化。
- 今后任何「顺手在 `NotchWindow.swift` 里加个配置写入」的行为都应被拒绝，写入逻辑一律放在 HookServer 目录下。
