# 把 PermissionRuleWriter 移出窗口层

**Status**: superseded — 2026-10-20

原决定：`PermissionRuleWriter` 这个写 `settings.json` 的类住在唯一列为「不可改动」的 `NotchWindow.swift` 里，而所有 `settings.json` 写入都必须经过备份 / 校验 / 回滚。于是计划把它整块搬到独立文件，窗口逻辑一行不改。

**被推翻的原因**：动手前查调用点发现它**没有任何调用者**。Claude Code 的 "don't ask again" 早已改由 `updatedPermissions` 回传给 CLI 自己处理（见 `NotchWindow.swift` 中 `allowPermissionAlways` 的注释），这个类是被取代后遗留的死代码。

决定改为**直接删除**。保留一段没人调用、却能绕过写保护的配置写入逻辑，风险不是"现在出错"，而是将来有人误以为它是活的并接上调用点。

## Consequences

- `NotchWindow.swift` 因此少一段代码，窗口行为不变。
- 今后任何新的 settings 写入路径都必须走 `SettingsFileStore.writeValidatedJSON`，不得直接 `Data.write`。
