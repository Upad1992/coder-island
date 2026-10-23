# 设计参数规格表（阶段 6.1 产出）

> 来源：`~/Workspace/IndependentProject/coucou`（另一个刘海应用，Swift + SwiftUI + AppKit）。
> 方法：只读源码取精确数值，按 `SRS.md` §5.6 的 8 个维度列表。**不复制代码，只抄设计决策。**
> 证据类别：本表除「未指定」外均为 **measured**（直接读到源码行）；「现状」列来自本仓库当前代码，同为 measured。

## 0. 一句话结论（先看这条）

**参考源的面板是「纯黑不透明 + 底部径向色晕」，没有毛玻璃。**
`IslandRootView.swift:60` 是 `.fill(Color.black)`；`NSVisualEffectView` 只出现在 `SettingsView.swift:2312`
（设置窗口侧栏），`glassEffect(.regular)` 只出现在 `Phone/`（iPhone 端），
`design/prototype/notch-buddy.html:47` 的 `backdrop-filter: blur(20px)` 挂在**模拟的菜单栏**上、
不是岛——**岛体与卡片的渲染路径上一处都没有**。
而 `SRS.md:169` 要求「半透明毛玻璃质感」。两者冲突，**需要你裁定**：
要么放弃毛玻璃（跟参考源一致，纯黑更稳，也不会被 §7 第 4 条那个合成器问题坑），
要么保留毛玻璃（那就不是「接近参考」而是我们自己的方向，本节其余数值仍可用）。

> **裁定（2026-10-23）：走 (a) 纯黑实底，放弃毛玻璃。**
> 理由：参考源本来就没有毛玻璃，保留它会让「接近参考」这句话不成立；而且这个面板的问题
> 不是不够通透，是卡片在纯黑岛体上没有边界感——实底 + 底部色晕解决的正是这一点，毛玻璃
> 解决不了，还容易踩 `AGENTS.md §7.1` 第 7 条（低 alpha 白叠黑被合成器吃掉）。
> 落地范围＝下面 §0 五处 + 色晕；按钮的「allow/deny 不用红绿」与面板几何、动效仍是后续项，
> 这一轮没动。

真正拉开观感差距的不是毛玻璃，是下面五处（现状 → 参考）：

| # | 项目 | 现状 | 参考 |
|---|---|---|---|
| 1 | 卡片圆角 | 12 | **20** |
| 2 | 卡片底色 | 透明（只靠悬停 6% 白） | **#141518 实底 + 底部径向色晕** |
| 3 | 按钮形状 | 圆角矩形 r10 | **胶囊 Capsule** |
| 4 | 按钮字重 | 13 semibold | **12.5 medium** |
| 5 | 卡片描边 | white 0.15 仅在有请求时 | **white 0.035 常驻** |

## 1. 面板几何

| 项目 | 参考值 | 出处 | 本项目现状 | 落点 |
|---|---|---|---|---|
| 面板窗口 | **720×560** 透明面板，岛在顶部居中 | `IslandWindowController.swift:76-77`（代码） | 由 `NotchWindow` 决定 | **不动**（红线） |
| 展开宽度 | 640 | `CoucouKit/IslandTypes.swift:210` | `viewModel.panelWidth` | `NotchViewModel` |
| 展开高度 | 160（approval / question / finished / error 等视图统一） | `IslandTypes.swift:220-223`，`:218` 注明「law」 | 按内容测高 | 保持测高，不写死 |
| 收起高度 | 32 | `IslandTypes.swift:209` | `compactBarHeight` | 保持 |
| 收起宽度 | `hidden`: (刘海宽, 32)；`compact`: (刘海宽 **+ 160**, 32) | `IslandWindowController.swift:2048-2049` | 固定 `compactBarWidth` | 保持 |
| 无刘海屏回退 | 80 × 24（高度取 `min(24, 菜单栏高)`） | `CoucouKit/IslandScreenGeometry.swift:6-7` | — | 不必跟 |
| 内容区固定高 | 98（除对话与邮件激活态） | `IslandRootView.swift:507` | 按内容测高 | 保持测高 |
| 两张卡之间的间距 | 10 | `IslandViewContent.swift:68` | — | `NotchView.swift` |
| 外圆角（展开） | 22 | `IslandTypes.swift:213` | 16 / 底 20 | `NotchView.swift:91-92`，形状参数在**视图层** |
| 外圆角（收起） | 14 | `IslandTypes.swift:212` | 顶 8 / 底 14 | 同上 |
| 凹耳半径 | 14 | `IslandTypes.swift:211` | 无凹耳（顶角 10 的 `NotchShape` 已做内凹） | 见下条风险 |
| 顶部衔接 | 展开时 `topRadius = 0`（凸角）；凹耳只在 compact 出现（`earOffset = max(0, -topRadius)`） | `IslandRootView.swift:44`、`:144`、`:226-250` | 顶角固定内凹 | **判断后再定** |
| 头部高度 | 34，距顶 8 | `IslandRootView.swift:79`、`:81-82` | `IslandView` 内自排 | `NotchView.swift` |
| 卡片上下留白 | 8 顶 + 34 头 + 卡片 + 10 底 | `IslandRootView.swift:79` | 自定义 | `NotchView.swift` |
| 卡片内边距 | leading 116 / trailing 16 / vertical 4 | `IslandViewContent.swift:415-417` | `PermissionView.swift:124-125`：h14 / v12 | `PermissionView.swift` |
| 行间距 | 卡片纵向 5、卡片内块间 4、按钮间 8、头部 7 | `:370`、`:451`、`:396`、`:371` | 混用 | 各处 |

> 116 的 leading 是给参考源左侧「bot 形象列」让位，**不是通用值**。我们左侧是 26pt 的圆形序号（`PermissionView.swift:198`），
> 换算后应用 ~44–56，不要照抄 116。

⚠️ **风险边界**：外圆角 22 与「展开时去掉凹耳」都涉及形状，但形状本身在 `NotchShape`（视图层）。
只有在需要改**窗口尺寸/位置/层级**时才碰 `NotchWindow.swift` —— 那是红线，届时先问。

## 2. 材质

| 项目 | 参考值 | 出处 | 本项目现状 |
|---|---|---|---|
| 岛体填充 | `Color.black`（不透明） | `IslandRootView.swift:60` | `Color.black`（`NotchView.swift:32`）✅ 已一致 |
| 岛体阴影 | 形状本身无 shadow | — | black 0.5 / r8 / y3（`NotchView.swift:97-99`） |
| 卡片底色 | `#141518` | `IslandViewContent.swift:4777` | 透明 + 悬停 white 0.06（`:1037`） |
| 卡片圆角 | 20 | `:4776` | 12（`:1036`） |
| 卡片描边 | `white.opacity(0.035)`，lineWidth 1 | `:4792` | white 0.15，仅 `hasAttentionCard`（`:1041`） |
| 底部色晕 | `RadialGradient`，center `(0.5, 1.3)`，startRadius 0，endRadius 280，wash 0 → clear 0.7 | `:4779-4787` | **无** |
| 色晕配色 | red `#F4505E`@0.55 / green `#34D399`@0.5 / pink `#F472B6`@0.55 / amber `#F5A524`@0.42 / cyan `#22D3EE`@0.38 / indigo `#6366F1`@0.5 / soft `white`@0.08 | `:4763-4769` | 无 |
| 代码/命令块 | 底 white 0.07、描边 white 0.06、圆角 10 | `:4856-4858` | 待查 `PermissionView` 命令区 |
| 内阴影 | 未指定 | — | 无 |

**色晕是本表最值得抄的一条**：它让卡片在下沿透出与「等待/完成/报错」对应的颜色，
比给整张卡刷色更克制，也不会踩 `AGENTS.md §7.1 第 7 条`（低透明度白叠黑被合成器吃掉）。
色晕用的是显式 hex + opacity，只要底色是实色 `#141518` 就不会被吃掉。

## 3. 排版

| 层级 | 参考值 | 出处 | 本项目现状 |
|---|---|---|---|
| 状态卡大标题（错误/完成/空态） | **15 / semibold** | `:680`、`:333`、`:754` | 13 semibold |
| 主文案（项目名） | 12 / semibold / `#F5F6F8` | `:4842` | 12 semibold 左右，颜色 `white.opacity` |
| 次要文案（动作描述） | 12 / regular / `#8E939C` | `:4844` | 11 regular |
| 来源标签（Claude Code / Agent） | 11 / regular / `#8E939C` | `:98` | 9–11 |
| 队列计数 `1/N` | 12 / semibold / `#8E939C` / `monospacedDigit` | `:376-378` | 已有标签栏，不适用 |
| 命令/代码 | 12 / `design: .monospaced` / `#E8E9EC` | `:4854` | 12 monospaced |
| 按钮文字 | 12.5 / medium | `:4984` | 13 / semibold |
| 快捷键角标 | 10.5 / 圆角 4 / 描边 0.4 / 整体 0.55 | `:4986-4989` | 9–11 |
| 行高（lineSpacing） | 未指定（唯二显式值都在非卡片路径：`:3834` 的 2） | — | 未设 |
| 字间距（tracking） | 未指定（卡片路径零命中） | — | 未设 |
| 字体族 | 全程 `.system`，无自定义字体 | 上述各行 | 全程 `.system` ✅ 一致 |

层级是**四档**：**15 状态标题 / 12.5 按钮 / 12 主与次 / 10.5 角标**，靠 `weight` 和灰度
（`#F5F6F8` → `#8E939C`）分层，不靠字号拉开。这解释了为什么它看着「信息密度低」。

## 4. 路径文本

| 项目 | 参考值 | 出处 |
|---|---|---|
| 卡片上的项目标识 | 只显示项目名（`task.name`）+ 8pt 圆点，**不显示完整路径** | `:4841-4842` |
| 路径截断 | **未指定**（卡片里没有路径） | — |
| 旁证 | 上传流程的文件名用 `.lineLimit(1)` + `.truncationMode(.middle)` | `:1068`、`:1073` |

结论：参考源没有「项目路径」这个概念，它用彩色圆点 + 项目名。我们卡片上有路径（`cwd`），
截断规则要自己定。**建议沿用参考源旁证的 `.middle`**（保住头尾、省略中间），因为用户在
`SRS.md:203` 明确提到 `~/Workspace/xxx` 这种形态。

## 5. 按钮

| 项目 | 参考值 | 出处 | 本项目现状 |
|---|---|---|---|
| 主按钮 | Capsule，12.5 medium，padding h13 / v7，底 `#F5F6F8`，字 `#0B0C0E` | `:4984-4995` | 圆角矩形 r10，13 semibold（`PermissionView.swift:205,217`） |
| 次按钮 | 同上，底 `white.opacity(0.09)`，字 `#F1F2F4` | `:5020-5031` | 同上，底 `tint` 变量 |
| 间距 | HStack 8 | `:396` | 8 左右 |
| 悬停态 | **未指定**：`.buttonStyle(.plain)`，主/次按钮都没有 hover 反馈 | `:4997`、`:5033` | 有：`bg.opacity(0.7 → 1.0)`（`:218`） |
| 按下态 | **未指定**：`PlainButtonStyle` 无 pressed 反馈 | 同上 | 无 |
| 图标按钮 | 28×28 圆形，底 white 0.08，按下 `scaleEffect(0.94)` | `:5039-5046` | 序号圆 26×26，`tint` 0.3 底 |
| allow / deny 是否异色 | **否**。Deny 是次按钮、Allow 是主按钮，靠明度区分，不用红绿 | `:397-401` | 用 tint 区分 |

→ 按钮三态参考源给不了，我们**保留现有的 hover**，别为了「一致」把它删掉；按下态可以借
`IconButtonStyle` 的 `scaleEffect(0.94)`。

## 6. 动效

| 项目 | 参考值 | 出处 | 本项目现状 |
|---|---|---|---|
| 展开 | `spring(response: 0.5, dampingFraction: 0.72)` | `IslandRootView.swift:33` | `spring(0.4, 0.85)`（`NotchView.swift:121`） |
| 收起 | `timingCurve(0.45, 0, 0.2, 1, duration: 0.34)` | `:34` | 同上（展开收起同一个 spring） |
| 展开 / 收起判定 | `shrinking ? closeEase : openSpring` | `:138-139` | 无区分 |
| 展开内切换视图 | 仍用 `openSpring` | `:162` | — |
| 圆角变化 | 与宽高在同一次 `withAnimation` 内插值（`IslandShape` 有 `animatableData`） | `:143-149`、`:208-217` | `NotchShape` 也有 `animatableData`（`:1263`）✅ 可复用 |
| 内容入场 | `transition(.opacity)` | `:71`、`:84`、`:91` | `.opacity(expandedContentVisible ? 1 : 0)` |
| 悬停 | `spring(response: 0.2, dampingFraction: 0.7)` | `:700` | 无显式动画 |
| 视图之间交叉淡入 | 进入 `spring(0.4, 0.8).delay(0.16)` + `scaleEffect` 0.97→1；离开 `easeIn(0.16)` | `:499-512` | 无 |
| 顶部 tab 切换 | `spring(response: 0.3, dampingFraction: 0.8)` | `:622` | 已有标签栏，机制不同 |
| 排队切换过渡 | **未指定**（参考源没有标签栏，卡片内容直接替换，无自身动画） | `IslandViewContent.swift:363` | 已有（阶段 4） |

差异要点：参考源的**展开是弹簧、收起是定时曲线**，且收起更快（0.34s vs 弹簧约 0.5s）；
我们是同一个 spring 双向。抄这一条能明显改善「收起来粘手」的感觉。

## 7. 状态色

| 状态 | 参考值 | 出处 |
|---|---|---|
| 待审批 / 等待 | `#F5A524`（amber） | `IslandViewContent.swift:4424` |
| 完成 | `#22C55E` | `:4425` |
| 报错 / 拒绝 | `#F4505E` | `:4426` |
| 卡片色晕（对应） | approval → amber、question → cyan、error → red、finished → green | `:369`、`:440`、`:4763-4767` |
| 状态徽标 | 外圆 14（底 `#0B0C0E`）+ 内圆 12（状态色）+ 6pt bold 图标，同色 glow `opacity 0.6` / radius 4 | `:4438-4450` |
| 超时 | **未指定**（参考源没有 TTL 状态色；它只是 110/115 秒后把请求丢掉，改用 Note 卡片提示 `Still waiting in X.`，且 Note 卡无洗色） | `HookServer.swift:934`、`:82-91` |

→ 「超时」这一档我们有 TTL、参考源没有，需要自定。参考源的做法值得注意：**它不给超时单独配色**，
而是退化成一张无洗色的提示卡。我们要么照这个思路（超时=回到中性灰），要么给一档独立色。

## 8. 中文文案

| 项目 | 参考值 | 出处 |
|---|---|---|
| 源码里的文案 | 英文：`needs permission` / `has a plan ready` / `Allow` / `Deny` / `Always` / `Reply in terminal` / `Change plan` / `Auto mode` / `Manual` | `:372`、`:385-411`、`:461` |
| 是否有本地化资源 | **有**：`NotchBuddy/Resources/Localizable.xcstrings`，904 个 key，含 `zh-Hans` | 该文件 |
| 已有中文译文 | `Allow` → 允许、`Deny` → 拒绝、`Always` → 始终允许、`Denied` → 已拒绝、`Cancel` → 取消、`Send` → 发送 | 同上 |
| 没有中文的 | 「等待中」「超时」两态（源码里是硬编码英文，没有对应 key） | — |

→ 所以 `SRS.md:207` 那句「可以直接沿用它的中文表达习惯」是有对象的：按钮类直接对齐上表即可
（这也是 `docs/copy-zh.md` 里最终采用「允许 / 拒绝」的依据）。**它不覆盖状态文案**，那部分要自己定。

## 9. 明确不取（看到也不用管）

- Bot / Mochi 吉祥物、`BotPlacement`、伙伴/服装/情绪、问候动画（`SRS.md:171` 明确不要）
- `1/N` 文本计数 —— 我们阶段 4 已有标签栏，**不要因为参考源是计数就把标签栏砍掉**
- 上传 / 截图 / 语音听写 / 邮件 / 搜索 / 设置页多标签结构
- `DEMO` 角标、`CountdownBar`、`VitalsHoverLine`
- 左侧 116pt 的 bot 列（我们左侧只有 26pt 序号圆）

## 10. 6.2 的三批落点与验收（**已押后，仅备查**）

> 2026-10-21 裁定：视觉改动等用户使用一段时间、指出具体交互问题之后再动。
> 下面保留是为了将来真要做时不用重新勘察。

| 批次 | 改什么 | 文件 | 验收 |
|---|---|---|---|
| a 材质 | 卡片圆角 12→20、底色 `#141518`、描边 white 0.035、底部径向色晕、外壳圆角 16/20→22/14 | `NotchView.swift`（`SessionCard` 的 `:1035-1042`、外壳 `:89-102`） | 截图对比 + 你手点 |
| b 排版 | 四档字号（15 / 12.5 / 12 / 10.5）、灰度层级 `#F5F6F8` / `#8E939C`、路径 `.middle` 截断 | `NotchView.swift`、`AgentRowView.swift`、`PermissionView.swift` | 截图对比 |
| c 按钮与状态色 | 按钮改 Capsule + 12.5 medium + h13/v7、主/次底色、状态色 `#F5A524`/`#22C55E`/`#F4505E`、超时色自定 | `PermissionView.swift`、`TagBadge.swift` | 截图 + 你手点三态 |

每批：编译通过 → 截图（`HANDOFF §4` 配方）→ 你验收。**不新建 .swift，不动 `NotchWindow.swift` 几何。**

## 11. 待你裁定（2026-10-21 已全部有答案）

1. **毛玻璃要不要** → **不要**，跟参考源走纯黑。
2. **外圆角 22 + 展开态凸角** → **先不动**，按现在能用的样子用着，美观押后。
3. **中文词表** → 需要，但要**带中英切换**；时机押后到交互问题收完之后。见 `docs/copy-zh.md`。

## 12. 核对记录（2026-10-21）

本表由一组独立核对逐条回源验证：**79 条确认，7 条被打回**。打回项里有 3 条改动了本表：

| 原写法 | 实际 | 处理 |
|---|---|---|
| 面板窗口 `720×320` | `720×560`（`IslandWindowController.swift:76-77`） | 已改。**320 来自 `IslandRootView.swift:3` 的注释，注释是旧的** —— 这条正好说明为什么不能只信注释 |
| 排版「三档」 | **四档**，漏了 15 semibold 的状态卡大标题（`IslandViewContent.swift:680`） | 已补 |
| 「参考源全英文，没有中文」 | 错。有 `Localizable.xcstrings`（904 key，含 `zh-Hans`），`Allow`/`Deny` 已有「允许/拒绝」 | 已在 §8 更正，并同步到 `copy-zh.md` §9 |

另有 4 条打回属于**核对方越界**，本表不变：

- 「毛玻璃未指定」被判错，理由是 `SettingsView` 侧栏有 `NSVisualEffectView`、`Phone/` 有 `glassEffect`、
  原型 html 有 `backdrop-filter: blur(20px)`。但这三处都不在**刘海面板渲染路径**上
  （html 那处挂在模拟菜单栏），§0 的结论成立。已把这三处证据写进 §0 以免再被误读。
- 「模糊半径未指定」同上，`.blur(radius: 6)` 是机器人外发光，不是卡片材质。
- 「按下态未指定」被判错，理由是 `IconButtonStyle` / `SendButtonStyle` 有 `scaleEffect(0.94)`，
  但那两个不是 Allow/Deny 用的按钮。§5 结论不变，反而印证了「可以借它的 0.94」。
- 「中文措辞未指定」被判错，理由同第 3 条，已按第 3 条处理。
