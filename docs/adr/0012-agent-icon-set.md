# 五个 agent 各用一枚专属 7×7 精灵，颜色不再绑定品牌

2026-10-23。trae / codearts / workbuddy / dumate / codebuddy 不再共用 CodeBuddy 的精灵 + 品牌 tint，
各自有独立的 7×7 点阵；其中三个平台的颜色被换成非品牌色。改版前 CodeBuddy 那枚精灵保留备用。

## 为什么（2026-10-23，measured）

1. **借精灵在 13pt 下失效。** 改版前五个里有四个渲染的是同一枚 CodeBuddy 图形，只靠 `colorOverride`
   上不同颜色。但紧凑条 13pt 时颜色先被状态色覆盖（等待 = 橙、运行 = 蓝），形状又一样，
   结果是"认不出这行是谁"。身份只能由形状承载，这是渲染器单色决定的。
2. **品牌色自己就撞。** codebuddy 的紫 `#9C8CFF` 与 trae 的紫 `#8C57F2`、dumate 的蓝 `#4A82F5`
   与 codearts 的蓝 `#218CDC`，五枚并排时只有三种能分开的颜色。
3. **有的品牌没有可用剪影。** codearts 只有官网 favicon 的 V 形（两行高，撑不起轮廓）；dumate 的
   圆脸在 7×7 上反复退化成"实心块 + 一个大孔"，用户连否两版。

## 决定

- 五枚各自 7×7、单色、眼和嘴是镂空或浮在空腔里的 ink。数据集中在 `AgentRowView.swift` 的
  `AgentGlyph`，渲染与眨眼走 `GlyphPixelChar`，仍由既有 `PixelCharEngine` 绘制。
- 身份靠形状：trae = 方框 + 两竖眼；codearts = 窄「8」；workbuddy = 方头 + 天线 + 宽眼 + 大嘴；
  dumate = 「H」；codebuddy = 猫头。
- 颜色：trae `#8C57F2`、codearts `#218CDC`、workbuddy `#E8944A`、dumate `#E06C9F`、
  codebuddy `#1AB8A6`。**只有 trae 和 codearts 仍是品牌色**，另外三个是为避免撞色选的。
- dumate 用「H」（华为首字母）而不照搬它的圆脸 logo —— 用户明确允许不遵循原品牌。

## 代价（已知，接受）

- workbuddy / dumate / codebuddy 三行在 app 里的颜色与官方品牌色不一致，对不上官网。
- trae 的 45° 菱形表达不出来：最小可辨识菱形要 3 格宽，两个并排塞不进 5 格内腔；
  放大到 9 宽会撑破 16pt 行高。
- 五枚里两枚是字形（8、H）、两枚是生物（机器人、猫）、一枚是物件（窗框），
  不是统一的"角色"语言。这是有意的：**剪影互不重复优先于风格统一**。

## 保留旧 CodeBuddy 精灵

改版前 CodeBuddy 用的那枚（尖耳 + 方头 + 两只眼孔 + 窄下巴，紫罗兰 `#9C8CFF`）不再使用，但不删：

- 矩阵、色值、眨眼语义：`docs/icon-design-brief.md §7`
- 预览图：`docs/images/spare-sprite-classic-codebuddy.png`
- 原始数据：`git show bd3181d^:CoderIsland/Views/AgentRowView.swift`

用途：以后新增 agent 时可直接取用。**注意**它与 workbuddy 同属"实心方头"，直接套会撞；
复用时换色或改一处结构（例如把耳朵做成 2 格宽）。

## 修订（2026-10-25 晚）

dumate 的精灵由「H」（华为首字母）改为「D」（DuMate 首字母），**颜色 `#E06C9F` 不变**。
用户看过实物后认为 H 认不出来；上面的"身份靠形状"结论不变，只是换了一个字母。

形状仍是两格粗笔画：左边从上到下笔直（含两个直角），右边从 4 格宽鼓到 6 格再收回。
**右上、右下两格镂空是它与「O」的唯一区别**——补齐这两格就成了一个圆角方框。
矩阵与验收记录见 `docs/icon-design-brief.md §2`。
