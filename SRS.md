# 多 Agent 刘海通知器 —— 需求说明 v3

---

## 0. 一句话

> 几个 AI 编码 agent 同时卡在「等你一句话」的时候，在 Mac 刘海弹一张卡，让我**就地允许/拒绝**，或者**一键跳回那个 agent 的精确 tab**。

核心不是「提醒我」，是「省掉找窗口」。提醒我早就有办法了。

---

## 1. 我的使用场景（已实测）

| 项       | 情况                                                         |
| -------- | ------------------------------------------------------------ |
| 机器     | MacBook Air M3（Mac15,12），有刘海                           |
| 系统     | macOS 15.7.9（这台机器最高只支持到 Xcode 16.x）              |
| 终端     | **iTerm2**，多个 tab 平行开，是唯一需要支持的终端            |
| tmux     | **不用**。装了 iTerm2 之后就没再用过。**不做 tmux 兼容，也不要为它降级方案** |
| 并行度   | 经常 3~4 个 agent 同时跑                                     |
| 覆盖平台 | Claude Code、CodeBuddy CLI、Trae CN、CodeArts CLI（华为云）  |

`claude` / `codebuddy` / `codearts` 都在 PATH；Trae 是 GUI 版（`Trae CN.app`）。


---

## 2. 现在的状态：只剩「叫醒我」

**CodeBuddy 侧**（`~/.codebuddy/settings.json`，仍在用）：

- `Notification` → 起 10 秒计时 → 没动静就推 bark → Apple Watch 震动
- `UserPromptSubmit` / `PreToolUse` → 取消计时器

| 能力                          | 现在的状态                 |
| ----------------------------- | -------------------------- |
| 叫醒我                        | ✅ bark → Apple Watch       |
| 就地允许/拒绝                 | ❌ 没有                     |
| 弹卡在刘海                    | ❌ 没有                     |
| **跳回那个 agent 的精确 tab** | ❌ **完全没有，全靠手动找** |

- 因为有些 gui 可能对“就地允许/拒绝”，对于 gui 只要求支持到可以跳回 app 即可
  所以这次要补的是**三件**：弹卡、就地决策、精确跳回。其中**精确跳回是核心价值**，前两件是它的载体。

---

## 3. 需求清单（已锁定，请不要再扩大）

### P0 — 没有就不算完成

| #    | 需求                 | 验收标准                                                     |
| ---- | -------------------- | ------------------------------------------------------------ |
| 1    | 卡片出现在刘海区域   | 全屏看视频、切 Space 时都能看见；**不抢焦点、不打断我正在打的字** |
| 2    | 卡片上能看出是谁在等 | agent 名 + 项目目录（如 `Claude Code · ~/Workspace/xxx`）    |
| 3    | 就地 allow / deny    | 点完 agent 继续跑，我不需要切窗口                            |
| 4    | **一键跳回精确 tab** | **最低标准，核心价值。** 定义见 §4 —— 只激活 App 算不合格    |
| 5    | 多个同时等时排队     | 以**标签页方式**罗列（类似 iTerm2 标签），卡片展开后顶部显示一排标签，点击切换处理；不丢、不覆盖、能逐个处理 |

### P1 — 有更好

| #    | 需求                                                         |
| ---- | ------------------------------------------------------------ |
| 6    | bark 保留但默认关（`AGENTNOTCH_BARK=1` 才推），做离机兜底    |
| 7    | CodeBuddy  / trae/ CodeArts (即GUI端)至少能做到「弹卡 + 跳回」（就地决策做不到就算了，见 §6） |

### 明确不做（别加，加了是减分）

- ❌ 节流 / 静默窗口 / 「延迟 3 秒看我是否已经在终端处理了」—— **已确认不需要，直接弹就行**
- ❌ 自动批准、猜测后放行（安全红线）
- ❌ git 面板、diff 检视、文件树、内置编辑器
- ❌ **手机端、平板端、锁屏审批、跨设备同步、云账号** —— 已放弃，不要再提
- ❌ mascot 动画、主题、听写、音乐、邮件、额度显示
- ❌ tmux 兼容

---

## 4. 「跳回精确 tab」的准确定义

这一条最容易扯皮，先写死。

**输入**：某次权限请求，来自「iTerm2 的某个 window → 某个 tab → 某个 pane」。

**点击「跳回」后期望的全部效果**：

1. iTerm2 到前台（如果没在前台）
2. 目标 window 提到最前
3. **选中那个 tab**
4. 焦点落在那个 pane 上（光标在那里，可以直接敲键盘）

**不合格（都算没做到）**：

| 行为                                     | 判定                     |
| ---------------------------------------- | ------------------------ |
| 只 `activate` iTerm2，停在最后活跃的 tab | ❌                        |
| 跳到了正确的 App 但错误的 tab            | ❌                        |
| 项目名相同就跳过去，跳到了错的 tab       | ❌                        |
| 跳过去了但不抢焦点（我还得再点一下）     | ⚠️ 勉强，能接受但记为缺陷 |

**验收动作（我会照着做一遍）**：
在 iTerm2 开 3 个 tab，第 1、3 个跑 agent A 和 C，第 2 个跑 agent B。只让 B 触发权限请求。点卡片「跳回」→ 必须落在**第 2 个 tab**，不是第 3 个（最后活跃的）。

**多个 tab 标题相同**：如果两个 tab 标题都是 `~/Workspace/xxx` —— 请给出你的处理方案（识别到无法精确时，宁可明确告诉我「只能定位到 tab」也不要乱跳）。

---

## 5. 基座：Coder Island

仓库：`luokebi/coder-island`，Swift + SwiftUI，约 11K 行。

### 5.1 为什么是它

| 理由                     | 说明                                                       |
| ------------------------ | ---------------------------------------------------------- |
| **核心需求已经满足**     | 精确跳 iTerm2 tab 是开箱即用的，不是「要改」               |
| 11K 行，改造面积小       | 这是「自己改编」场景下最大的优势                           |
| **Xcode 15+ 就能编**     | 我用 16.4，**不需要任何移植补丁**，也不用 XcodeGen         |
| 普通 `.xcodeproj`        | 少一层工具链，改工程设置不会被覆盖                         |
| 文档里有自签名证书方案   | 建一个固定的开发证书并「始终信任」，**重编译后权限不重置** |
| 不需要付费开发者账号     | 没有 iCloud / Push，ad-hoc 或自签名足够                    |
| 无遥测                   | 没有 Mixpanel 之类                                         |
| 功能面**接近**我的需求面 | 满足核心需求                                               |
|                          |                                                            |

### 5.2 它已经有的（不用重做）

- 刘海窗口：全屏可见、跨 Space、不抢焦点
- 权限弹卡 + 就地 allow/deny 回传
- `AskUserQuestion` 支持
- 多会话排队
- **iTerm2 精确选 tab**（见下）
- **超时兜底**：`pendingRequestTTL = 300` 秒，由每 60 秒一次的清扫器触发，超时后回 `{}` 让 Claude Code 退回原生弹窗，**不会永久卡死**

> ⚠️ **但 300 秒太长，要改**。实际触发是 300~360 秒（取决于请求落入扫描周期的时刻）。我原来的习惯是 120 秒回落。建议把 TTL 调到 **120 秒**、把清扫周期缩到 **10 秒**，改的是一个常量和一处 `schedule`，成本极低。理由：卡片如果被我忽略（关掉了 app、或者根本没看到），agent 白等 5 分钟，体感上像卡死。
> **已确认：做成设置项**，范围 30~300 秒，默认 120 秒。清扫周期固定 10 秒（不需设置）。

### 5.3 它的跳转实现（已验证，这是选它的核心原因）

在 `AgentStatus.swift` 的 `jumpToITerm2TabIfPossible()`：

1. `ps -p <pid> -o tty=` 拿到 agent 进程的 tty
2. `osascript` 遍历 `windows → tabs → sessions`，比较 `tty of s` 与 `/dev/ttysXXX`
3. 命中后依次 `select w` → `select t` → `activate`
4. 未命中返回 `"not-found"`，**退化为只激活 App**（优雅失败，正是我们要的降级行为）

**这条路已经跑通，不是猜测。** 所以这次不需要探索，只需要**验证它在我机器上准不准**。

### 5.4 已知问题（按严重度）

| 问题                                                    | 严重度               | 说明与对策                                                   |
| ------------------------------------------------------- | -------------------- | ------------------------------------------------------------ |
| **LICENSE**                                             | **已口头获作者同意** | 我只自用，不分发                                             |
| **超时 300 秒太长**                                     | 中（体验）           | 见 §5.2，改成 120 秒，                                       |
| 2026-04 后无提交                                        | 中                   | 半年停更，Claude Code 的 hook 格式在变。对策：**冻结版本用，不跟上游**（§9） |
| 只支持 Claude Code + Codex                              | 中                   | CodeBuddy / Trae / CodeArts 要自己加，这是本次主要工作量     |
| 写 `~/.claude/settings.json` **不做备份**               | 中                   | 会合并、会把同类旧条目去重，但**不备份**，而且会**接管 `statusLine`**（链式串接）。装之前手动备份一份 |
| `AgentManager.swift` 单文件 98KB                        | 低                   | 解析 / 终端检测 / 适配全塞一个文件，改起来不如行数看起来轻松 |
| **tty 缓存会导致跳错 tab** | 中（体验） | Coder Island 把 tty 缓存在 `cachedTTYPath` 里。**已确认去掉缓存**，每次跳转现查 `ps -o tty`（<10ms，无性能问题）。tty 会被复用（关 tab 开新 tab 可能拿到同一个 ttysXXX），缓存会跳到错的 tab，跳错比跳不到更糟 |
| 全屏检测用了 CoreGraphics 私有 API                      | 低（可控）           | 只影响「全屏时隐藏」这个可选功能，跳转和审批不走它。自用无风险，上架会被拒（不上架）。见 §5.7 |
| Warp / Ghostty / Terminal 走 AX + `CGEvent` 发 Cmd+数字 | 低（对我）           | 我用 iTerm2，走的是那条最稳的 AppleScript 路，这条不用管     |

### 5.5 视觉方向

**功能已经够用，但观感要调。** 我希望成品的卡片接近我原先习惯的那种质感：

- 深色、圆角，从物理刘海**自然向下展开**，视觉上和刘海连成一体
- 信息密度低：一眼看到 agent 名 + 项目路径 + 两三个按钮，没有任何多余元素
- 中文排版讲究（字号、行高、留白），不要英文 UI 硬翻
- 半透明毛玻璃质感，跟系统深色模式一致

**明确不要**：吉祥物、卡通形象、弹跳动画、音效。

### 5.6 视觉参考怎么落地（思路，不是让你抄）

先把两个仓库的角色分清楚，别混：

| 角色           | 仓库                     |      | 怎么用                               |
| -------------- | ------------------------ | ---- | ------------------------------------ |
| **主基座**     | Coder Island             |      | 直接改、直接编、只自用               |
| **视觉参考源** | 另一个刘海应用（coucou） |      | **只读、只提取设计参数**，不复制代码 |

我喜欢的那个观感来自后者。它本来就允许参考，但「参考」具体怎么做要定清楚，否则容易走偏。

#### 为什么要拉源码看，而不是看截图

截图只能看出「大概长什么样」，做不出来。真正决定观感的是代码里那些硬编码的数值：圆角的半径、背景色的 RGBA、模糊半径、字号的层级、动效的时长和缓动曲线、展开高度随时间变化的插值。这些**只有源码里才有**，而且是精确值。

所以参考方式定为：**把仓库拉下来，提取设计参数，产出一份规格表**，而不是截图对照凭感觉做。

#### 绝不能做的事：直接把 UI 代码复制过来

两个项目架构不同（视图层级、主题系统、状态管理都不一样）。硬抄 SwiftUI 视图进来会带来一堆依赖和编译冲突，比照着写一遍更贵。

**正确做法**：从参考仓库里**读出数值**，然后按 Coder Island 现有的视图结构重新写。抄的是「设计决策」，不是「代码」。

#### 要提取什么（交付物是一张表）

| 维度     | 具体要拿到的东西                                             |
| -------- | ------------------------------------------------------------ |
| 面板几何 | 展开宽度、展开高度、圆角半径、顶部与物理刘海的衔接方式（是贴合还是留缝）、收起状态尺寸 |
| 材质     | 背景色（含透明度）、模糊半径、边框色、是否有内阴影           |
| 排版     | 主文案 / 次要文案 / 项目路径各自的字号、字重、行高、字间距、颜色（几级层次） |
| 路径文本 | 项目目录怎么截断（`~/Workspace/xxx` 还是省略中间）、用什么字体（等宽还是系统） |
| 按钮     | 尺寸、圆角、间距、常态 / 悬停 / 按下三态、allow 与 deny 是否用不同颜色 |
| 动效     | 展开与收起时长、缓动曲线（`easeOut` / 自定义 spring 参数）、卡片入场方式、多个请求排队切换时的过渡 |
| 状态色   | 等待中 / 允许 / 拒绝 / 超时 各用什么颜色                     |
| 中文文案 | 按钮和提示语的实际措辞（这部分可以直接沿用它的中文表达习惯） |

#### 明确不取的部分

参考仓库里有很多和这个需求无关的东西，**看到也不用管**：吉祥物形象、卡通动画、音乐播放、语音听写、订阅/付费界面、设置页那一整套多标签结构。这些是它的产品形态，不是我要的刘海卡片。

#### 执行方式（留给下一次对话）

1. 把参考仓库浅克隆到一个**独立目录**（不进 Coder Island 工程，也不进 git）
2. 定位刘海卡片的主视图文件，把上面那张表的每一项数值抄出来
3. 产出一份 `design-spec.md`，交给实现时参照
4. 如果某项在源码里找不到（比如动效用的是系统默认），就在表里标「未指定」，不要自己编

> 这一步只花小半天，但它决定了后面反复改 UI 的次数。**先把数值定下来，再写视图。**

### 5.7 技术栈（已核实，不用再查一遍）

**它确实是纯原生 macOS 应用**，没有 Electron / Tauri / Flutter 那一层。**但它并不「全是公开 API」** —— 有一处私有的，见下面第 1 条。

| 层            | 用的什么                                                     |
| ------------- | ------------------------------------------------------------ |
| 语言          | **Swift 5.0 语言模式**（`SWIFT_VERSION = 5.0`，不是 Swift 6） |
| UI            | SwiftUI（`@main` 入口只有 211 字节）+ AppKit                 |
| 窗口          | `NSPanel` 子类；`styleMask = [.borderless, .nonactivatingPanel]`；`level = mainMenu + 2`；`collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]` |
| 点击穿透      | 重写 `hitTest` + `allowedHitRectProvider`，配合 `ignoresMouseEvents` 动态翻转，只有可见区域吃点击 |
| 与 agent 通信 | **独立编译的可执行文件** `coder-island-hook`（单独的 tool target，嵌在 `Contents/Helpers/`）+ Unix socket `~/.coder-island/hook.sock` |
| 终端跳转      | `osascript`（AppleScript，公开 API）+ Accessibility `AXUIElement` + `CGEvent`（给非 iTerm2 终端用，我不需要） |
| 第三方依赖    | **0 个** —— 无 SPM、无 CocoaPods、无 Carthage，全系统框架    |
| 部署目标      | macOS 14.0                                                   |
| target        | 2 个（app + hook tool），没有独立测试 target                 |
| 其他          | 音效（AVFoundation）、开机启动（ServiceManagement）、额度探测（起 CLI 子进程解析输出） |

#### 三个要记牢的点

**1. 全屏检测用了 CoreGraphics 私有 API —— 这是全项目唯一一处「非官方」手段**

```swift
@_silgen_name("CGSMainConnectionID")  private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSGetActiveSpace")    private func CGSGetActiveSpace(_ cid: Int32) -> Int
@_silgen_name("CGSSpaceGetType")      private func CGSSpaceGetType(_ cid: Int32, _ sid: Int) -> Int
```

用途**只有一个**：判断当前 Space 是不是全屏，好决定要不要隐藏刘海条。作者注释说这套符号「稳定了约 10 个 macOS 大版本，所有菜单栏工具都在用，因为公开 API 根本没有能查 Space 类型的」。

**注意：精确跳转跟这个私有 API 无关。** 跳转走的是 AppleScript，是公开接口，只是需要用户授权。

对我的影响：

| 场景             | 后果                                                         |
| ---------------- | ------------------------------------------------------------ |
| 自用             | 没影响                                                       |
| 上架 App Store   | 会被拒（我们不上架）                                         |
| macOS 大版本升级 | 有一定概率失效。**我停在 15.7.9，且这台机器装不了 26**，短期不用管 |
| 失效时的表现     | 「全屏时隐藏」这个**可选**功能失灵，主链路（弹卡 + 审批 + 跳转）不受影响 |

> 所以这条风险是**可控的**，但要知道它存在。如果实现时想更保守，可以把这个功能做成可关闭的开关，默认关。

**2. Swift 5 语言模式，不是 Swift 6 —— 这解释了「为什么它零补丁就能编」**

它没有开 `-strict-concurrency=complete`。这就是我在 Xcode 16.4 上直接 `xcodebuild` 能过、而另一个项目需要打移植补丁的根本原因。

**不要顺手把它升级到 Swift 6 语言模式** —— 那会一次性引入成百上千条并发检查错误，改造面积瞬间翻倍。这是本项目最容易犯的错。

**3. hook 桥是编译出来的二进制，不是脚本**

它在 `Contents/Helpers/coder-island-hook`，被 `~/.coder-island/hooks/` 里的 shell stub 调用。协议是 `"<ACTION>\n<JSON>"` 走 Unix socket，`ACTION` 是 `permission` / `ask` / `event`。

好处：不依赖系统 `python3`，没有解释器版本问题，启动快。
失败行为：socket 不存在或连接失败 → **直接 exit 0 无输出**，Claude Code 静默退回默认行为。这个降级设计正好符合我的红线（§8 第 3 条）。

> 加新平台时，**沿用这个模式**（编译一个 helper + shell stub），不要改成写 Python 脚本到磁盘。脚本方案会引入对系统解释器的依赖，且下次启动可能被覆盖。

### 5.8 技术债与改造边界

这套栈不是「先进」的典范，是「合适」的典型。有几处明确的债，改造前先知道，免得顺手「优化」成返工。

#### 债的清单（按对本次改造的影响排序）

| #    | 债                                                           | 影响                                            | 要不要处理                                                 |
| ---- | ------------------------------------------------------------ | ----------------------------------------------- | ---------------------------------------------------------- |
| 1    | **Swift 5 语言模式，无严格并发**                             | 不是好事，但升级成本极高                        | ❌ **绝对不要升**，见 §8 红线 7                             |
| 2    | **没有测试 target**，`ParserTests.swift` / `CodexParserTests.swift` 直接编进主 app 的 Sources | 测试代码进生产包，且没法单独跑测试              | ⚠️ **不拆 test target，不改成 XCTest**。沿用现有自定义测试模式，只对高风险模块加针对性测试（见下方测试策略） |
| 3    | **`AgentManager.swift` 98KB 单文件**                         | 解析 / 终端检测 / 适配 / 进程管理全在一起       | ⚠️ 只在动到它时顺手拆，不要为拆而拆                         |
| 4    | **私有 API（3 个 `CGS*`）**                                  | 上架死路 + 大版本升级风险                       | ⚠️ 隔离得很好，只服务「全屏隐藏」。建议做成默认关的开关     |
| 5    | **`MACOSX_DEPLOYMENT_TARGET = 14.0`**                        | 用不了 macOS 15 的新 API（如 `@Observable` 宏） | ❌ 不要动。降/升目标都会引入新的兼容问题                    |
| 6    | **`LastUpgradeCheck = 1500`**（Xcode 15.0 时代，没跟上升级） | 缺一些新工程默认值（如脚本沙盒），不影响编译    | ❌ 不要点「Update to recommended settings」，会改一堆设置   |
| 7    | **没有 `ENABLE_HARDENED_RUNTIME`、没有 warnings-as-errors**  | 不能公证（自用不需要）；11K 行里可能藏着警告    | ❌ 不要加，加了只会让编译变难                               |
| 8    | **`ObservableObject` + `@Published`**（不是 `@Observable` 宏） | 粗粒度重绘，刘海高频动画下理论上有性能损失      | ❌ 不要改，现有动画实测流畅                                 |

#### 改造边界（这条最实用）

**可以动**：hook 协议、超时参数、`settings.json` 写入逻辑、视图样式、平台适配层。

**必须不动**：

- 窗口层（`NotchWindow.swift` 39KB）—— 层级、`collectionBehavior`、点击穿透、固定尺寸 + SwiftUI 驱动动画这套已经调好了，动了就是重蹈所有刘海应用踩过的坑
- `coder-island-hook` 的二进制模式
- Swift 版本、deployment target、沙盒设置

**不要加**：SPM 依赖、XcodeGen、XCTest 测试框架（沿用现有自定义测试模式）、任何新的第三方库。这套工程最大的优势就是零依赖，加了就没了。

#### 测试策略（已确认）

**原则：不全量补测试，只对高风险模块加针对性测试。** 这是自用项目，UI 手动验收即可，全面补测试 ROI 低。

**必须加测试的模块**（出问题后果严重）：

| 模块 | 风险 | 测试内容 |
|------|------|---------|
| `settings.json` 写入保护 | 写坏导致 Claude Code 配置全失效（已踩过坑） | 备份成功、JSON 校验通过、校验失败回滚备份三个分支 |
| tty 匹配跳转 | 跳错 tab 比跳不到更糟 | tty 匹配命中、tty 复用场景、匹配失败降级为激活 App |
| 超时机制 | 不回包导致 agent 永久卡死 | TTL 超时触发回包、正常处理不触发超时 |
| 新增平台状态解析 | 解析错会弹错卡或漏弹 | 参考现有 `ParserTests` 模式加回归测试 |

**不测试**：UI 视图、AppleScript 跳转（依赖系统环境）、窗口层（红线不动）。

**测试方式**：沿用现有 `ParserTestCase` / `LogicTestCase` 自定义模式，不引入 XCTest，不建 test target。

---

## 6. 各平台能力上限（先对齐预期，别过度承诺）

| 平台          |  弹卡  |              就地允许/拒绝              |       精确跳回        | 优先级 |
| ------------- | :----: | :-------------------------------------: | :-------------------: | :----: |
| Claude Code   | ✅ 已有 |                 ✅ 已有                  | ✅ 已有 ← **已验证通过** | 已完成 |
| CodeBuddy CLI | 需新增 |                    ❌                    |        需新增         |  P0    |
| Trae CN       | 需新增 | ❌（社区反馈：返回决策后原生弹窗仍会弹，待实测确认） | 需新增（激活 App） |  P1    |
| CodeArts CLI  | 后续待办 |                  待调研                 |       待调研          |  P2    |

**CodeBuddy 为什么不能就地答**：能返回决策的 `PreToolUse` 在权限弹窗**之前**触发、且每次工具调用都跑，拦它等于每个 `ls` 都要点一遍；而 `Notification` 是异步事件，回不了决策。

**适配顺序**：先做 CLI（CodeBuddy）→ 再做 GUI（Trae）→ 最后 CodeArts。

**按平台功能开关**：设置里每个 Agent 可独立选择开启哪些功能（弹卡 / 就地审批 / 跳转）。如果某平台的就地审批有 bug（如 Trae 反馈的"返回决策后原生弹窗仍弹"），可单独关闭审批，只保留弹卡 + 跳转。

---

## 7. 要你回答的问题

### 必须先回答（决定做什么、多少钱）

**Q1. tty 跳转在我机器上准不准，有三个细节要你判断**

路线已定（`ps -o tty` + AppleScript 遍历比 `tty of s` + `select`），要确认的是：

1. 用 `osascript` **子进程** vs `NSAppleScript`，哪种更不容易在重编后重新弹授权？（ad-hoc 签名每次 cdhash 都变，担心每次重装都要重授权 —— 这是 Q2 的核心）
2. **tty 会被复用吗？** 关掉一个 tab 后新开的 tab 可能拿到同一个 `/dev/ttysXXX`。Coder Island 把 tty 缓存在 `cachedTTYPath` 里 —— 遇到 tty 复用时会不会跳到错的 tab？该每次现查（`ps` 很轻），还是需要缓存失效策略？**跳错比跳不到更难受。**
3. 多个 iTerm 窗口 × 每个窗口多个 tab 时，AppleScript 遍历耗时是否可接受（会不会 >0.5 秒、有明显卡顿感）？

**回答：**
1. **两者授权行为完全相同**，都基于 bundle ID + 签名 identity。当前 Coder Island 用的就是 `Process()` + `/usr/bin/osascript` 子进程（`AgentStatus.swift:1104`），且已在 `DispatchQueue.global` 后台线程调用，不阻塞 UI。**保持现状，不改**。
2. **去掉缓存，每次现查**。`ps -o tty` 耗时 <10ms，无性能问题。tty 复用概率不低，缓存会导致跳错 tab，跳错比跳不到更糟。
3. 实测验证（用户已确认跳转功能正常）。多窗口多 tab 的遍历耗时在可接受范围内。

**Q2. 授权门槛有多大？**

发 AppleScript 给 iTerm2 需要 `com.apple.security.automation.apple-events`，首次会弹「允许控制 iTerm2」。这个弹窗：

- 能不能避免？（用 Accessibility 代替呢？）
- 我点了拒绝之后，程序怎么优雅降级、怎么提示我去系统设置里开？
- 会不会每次重装 App 都要重新授权一次？**这条很关键，如果每次重编都要重授权，体验会很差。**

> **一条已知线索，请你确认它对 Apple Events 是否同样有效**：Coder Island 的 `BUILD.md` 里给了方案 —— 用 openssl 自建一个固定的自签名证书，导入钥匙串并「始终信任」，之后固定用这个 identity 签名。文档说明是「使用自签名证书后，重新编译不需要重复授权」（针对 Accessibility）。**Apple Events 的 TCC 记录是不是也认这个？** 如果认，请直接告诉我该怎么做。

**回答：**
- **自签名证书对 Apple Events 同样有效**。TCC（隐私权限）对 Apple Events 的记录是基于 bundle ID + 代码签名 identity 的。用固定的自签名证书签名，bundle ID 不变，**不会重复弹授权**。
- **Accessibility 权限不受签名影响**，它只认 bundle ID，每次都要在系统设置里手动开。但自签名证书可以避免 Accessibility 权限在重编后失效。
- **拒绝后优雅降级**：捕获 AppleScript 执行错误，若为权限错误（错误码 -1743），在设置界面提示用户去「系统设置 → 隐私与安全性 → 自动化」里开启，并提供"打开系统设置"按钮。降级行为：跳转退化为只激活 App（不选 tab）。
- **操作步骤**：按 BUILD.md 用 openssl 建固定自签名证书（如 `Coder Island Dev`）→ 导入钥匙串 → 右键「显示简介」→ 信任 → 始终信任 → Xcode 里 Signing 选这个 identity。

**Q3. 加平台要多少工作量，以及怎么做**

现成的审批/跳转链路是 Claude Code 专用的。要加 CodeBuddy / Trae / CodeArts，你倾向哪种做法？

- 在 Coder Island 里扩展成通用 hook 适配层
- 还是抽出一个独立的中间层，Coder Island 只当展示壳

分别给：① 最小可用版（只 Claude Code，P0 全满足）② 加上 CodeBuddy ③ 加上 Trae/CodeArts ④ 视觉调整（§5.5）。单位用「小时/天」都行，注明哪部分不确定性最大。

**回答：**
采用方案：**在 Coder Island 里扩展成通用 hook 适配层**（不抽独立中间层，因为 Coder Island 的 hook 协议已经很通用，抽中间层增加复杂度无收益）。

工作量估算：

| 阶段 | 内容 | 预估 | 不确定性 |
|------|------|------|---------|
| ① 基础改造 | 超时设置项 + settings.json 备份保护 + tty 去缓存 + 按平台功能开关 | 0.5~1 天 | 低 |
| ② CodeBuddy CLI | 调研 hook 机制 + 弹卡 + 跳转（tty 匹配） | 1~2 天 | **中**（hook 机制待调研） |
| ③ Trae CN | 调研通知机制 + 弹卡 + 激活 App 窗口 | 1~2 天 | **中高**（GUI 应用，机制未知） |
| ④ CodeArts CLI | 调研 + 适配 | 1~2 天 | **高**（完全没调研） |
| ⑤ 排队标签页 UI | 卡片展开后标签页切换 | 0.5~1 天 | 低 |
| ⑥ 视觉调整 | 提取设计参数 + 重写视图样式 | 1~2 天 | 中 |

**不确定性最大的是 CodeBuddy/Trae/CodeArts 的 hook/通知机制**，需要先调研再确定实现方案。

**Q4. 你自己上手需要我先准备什么**

我打算在你动手前把 §5.6 的设计规格表整理出来，并装一次官方包试用。除此之外，**有没有什么前置条件是你希望我先满足的**（比如某个权限先开好、某个版本的 Xcode 命令行工具、截图、某个特定场景的录屏）？有就直说，不用客气。

**回答：**
需要你提前准备：
1. **自签名证书**：按 BUILD.md 建固定开发证书并导入钥匙串"始终信任"，避免重编后重复授权（详见 Q2 回答）
2. **CodeBuddy CLI 的 hook 文档/配置**：确认 CodeBuddy 支持哪些 hook 事件（`PreToolUse`、`Notification`、`UserPromptSubmit` 等），以及它们的触发时机和能否返回决策
3. **Coder Island 官方版试用反馈**：你已验证跳转通过，如有其他小问题或不习惯的地方请记录

不需要：截图、录屏、额外权限（除了首次运行时系统自动请求的自动化/辅助功能权限）。

### 已确认，不用回答

- **tmux：我不用。** 不要做兼容，也不要为「万一会用到」提前加复杂度。
- **手机端：不要。** 不要再评估 iCloud / APNs / 移动端审批。
- **基座：Coder Island。** 不用再对比其它项目，理由见 §5.1。
- **LICENSE：已获作者同意。** 不用再讨论「能不能 fork」，可以直接改。但**落地时要在 issue 里留一条书面记录**（作者同意参考/修改的表述），见 §5.6。
- **视觉：走「提取设计参数」路线。** 不直接复制它的 UI 代码，见 §5.6。

---

## 8. 施工红线

1. **先只读验证，再动手。** Q1 的三项没验通之前不要写实现代码。
2. **不自动批准任何东西。** 所有决定必须我点。
3. **改动必须可回退。** 精确跳转失败 → 自动回落现有 `activate` 行为。
4. **不要破坏超时链。** 我要求把它从 300s 调到 120s，但**必须有兜底**，宁可少个功能，不能让 agent 卡死在等你回包。
5. **写 `settings.json` 必须备份 + 校验 + 失败回滚**（Coder Island 现在没有这三道保护，要补）。"预览"暂不做（需要加 UI），备份+校验+回滚已足够安全。
6. **`settings.json` 校验在代码里做** —— 写入后用 `JSONSerialization` 解析，失败自动回滚备份。不依赖外部 `python3 -m json.tool`。
7. **不要升级 Swift 语言模式。** 现在工程是 `SWIFT_VERSION = 5.0`，升到 6 会一次性引入大量严格并发错误，改造面积翻倍。见 §5.7。
8. 只改 `.xcodeproj` 里必要的地方，别把工程设置改成依赖 XcodeGen。

---

## 9. 我的决策偏好（帮你在权衡时做判断）

- **窄而稳 > 宽而脆。** 只支持 Claude Code 但跳得准，好过四个平台都跳不准。
- **跳不准 = 没做。** 我不接受「大概能跳到那个窗口」。
- **冻结版本，不跟上游。** fork 出来当自用软件维护，不 merge 上游。代价是拿不到新功能，可接受。
- **不要顺手加功能。** 上面「明确不做」那一栏是认真的。
- **越少改越好。** 能靠调参数（超时、圆角、颜色）解决的，不要重写视图。
- **法务干净优先于省一天工。** 见 §5.6 的授权落地要求。

---

## 10. 机器环境（不用再问）

| 项           | 值                                                           |
| ------------ | ------------------------------------------------------------ |
| Xcode        | 16.4 (16F6)，Swift 6.1.2，SDK 15.5 ✅ 已装                    |
| XcodeGen     | 2.46.0 ✅ 已装（但 Coder Island 用普通 `.xcodeproj`，不需要它） |
| 代码签名身份 | **0 个** —— 需要走 ad-hoc 或自签名证书                       |
| Coder Island | ✅ **已安装官方版并验证** —— iTerm2 精确跳 tab 功能正常 |
| 终端         | iTerm2（多 tab）                                             |
| 辅助工具     | 装了 `rtk`，它的 hook 挂在 `PreToolUse`（`Bash` matcher），**不要删** |

---

## 11. 踩坑与决策记录

> 这一节是前期调研的沉淀。**目的是让你不要重复走一遍**，尤其是那些看起来对、实际错的判断。

### 11.1 走过的弯路（技术坑）

| #    | 坑                                         | 真相                                                         | 后果                                                         |
| ---- | ------------------------------------------ | ------------------------------------------------------------ | ------------------------------------------------------------ |
| 1    | **以为「跳回 tab」是配置问题**             | 调研了 4 个同类开源项目（从 64 文件到 62K 行都有），**没有一个真正做到精确选 tab**，全部停在「激活 App」这一级 | 这是需要专门实现的空白，不是找个开关打开。唯一做到的 Coder Island 用的是 tty + AppleScript |
| 2    | **`.activateIgnoringOtherApps` 已废弃**    | macOS 14 起废弃。配合 `.nonactivatingPanel` 会导致 App 不在前台时**静默失败** | 现象是「只有主窗口在前台时点跳转才有反应」，很难从代码看出来 |
| 3    | **把 `activateAllWindows` 当成跳转的关键** | 它只是 `NSRunningApplication.activate` 的一个选项，负责把 App 和所有窗口带到前台，任何项目一行就能调。真正选 tab 的是 tty + AppleScript | 误以为跳转「免费、无门槛」，忽略了它依赖 **Apple Events 授权** |
| 4    | **以为 tty 天然支持 tmux —— 错的**         | tmux pane 里的进程，其 tty 是 tmux 分配的内部 pty；iTerm 的 `tty of session` 拿到的是 tmux **客户端**的 tty，两者永不相等 | 匹配必然失败，退化成激活 App。（对我已不适用 —— 我不用 tmux，但写进实现前要确认没引入这种假设） |
| 5    | **`ITERM_SESSION_ID` 采了却没用**          | 有的项目在 hook 脚本里采集了这个环境变量，但负责跳转的那一侧从来不读它，模型里也没有对应字段 | 说明「采集容易、消费难」，不要把「有数据」当成「能做」       |
| 6    | **Xcode 16.4 移植补丁是沉没成本**          | 为一个更重的项目打过移植补丁（改工程文件 + 修一处 Swift 并发），编译成功了。但 Coder Island 是 Xcode 15+ 普通工程，**根本不需要补丁** | 教训：先验证「目标项目能不能直接编」，再决定要不要投入改造。**根因已查明**：它是 Swift 5 语言模式，那个项目开了 Swift 6 严格并发 |
| 7    | **沉没成本扭曲了选型建议**                 | 因为已经把重项目的源码读透、补丁验通，一度给出「继续用重项目」的建议。被质疑后重查，才发现轻量那个**功能面几乎和需求一一对应** | 教训：改造面积才是最贵的成本，「读过多少代码」不是理由       |
| 8    | **README 写 MIT ≠ 仓库有许可证**           | 目标项目 README 自称 MIT，但根目录没有 LICENSE 文件，GitHub 判定 `license: null` | 法律上默认「保留所有权利」。**教训：动手前先看根目录有没有 LICENSE，没有就去问作者，别拿 README 当授权。** 本项目已通过联系作者解决 |
| 8b   | **口头同意 ≠ 书面授权**                    | 作者在对话里同意了，但仓库里仍然没有许可文本                 | 已经能推进，但要在 issue 里留一条可引用的书面记录，否则将来（尤其是给别人用、或作者换人维护时）说不清 |
| 9    | **hook 安装器不备份配置**                  | 它会合并、幂等去重，但**不做备份**，还会接管 `statusLine`（链式串接） | 装之前必须手动备份 `settings.json`                           |
| 10   | **清理旧应用把 `settings.json` 写坏了**    | 卸载后 `hooks.Notification` 数组结构断裂（`[ {` 后面没闭合就直接接了下一个键），**整份文件 JSON 无效** | Claude Code 读不了这份配置 → env / model / permissions / hooks 全部失效。已修复（备份在 `settings.json.broken-20261020-150438`）。**教训：任何工具改完都必须校验 JSON** |
| 11   | **同一事件挂多个 hook 来源**               | 曾同时挂过 3 个来源写同一份状态，各写各的，可能互相干扰或重复弹卡 | 现在已清理干净，新增时要确认不制造重复                       |
| 12   | **超时链比想象的重要**                     | Coder Island 用的是 300 秒 TTL + 60 秒清扫，也就是最长可能白等 6 分钟 | 对「agent 卡在等你」的场景体感等于卡死，要调到 120 秒        |

### 11.2 已锁定的决策

| #    | 决策                                             | 结论       | 理由                                                         |
| ---- | ------------------------------------------------ | ---------- | ------------------------------------------------------------ |
| D1   | **不做静默节流**                                 | 直接弹     | 我明确不需要「延迟几秒看我是否已经在终端处理」。这砍掉了原计划里唯一的架构级高风险项 |
| D2   | **不做 tmux 兼容**                               | 完全不考虑 | 装上 iTerm2 之后就没用过 tmux，那是以前用系统终端时的习惯。为一个不会用的形态加复杂度不划算 |
| D3   | **放弃手机端 / iCloud**                          | 不做       | 要自己签名、自己建云容器、自己部署推送中继，成本远超收益。而且我本来就有 bark → Apple Watch 兜底。**这条永久关闭，不要再评估** |
| D4   | **基座改为 Coder Island**                        | 定了       | 精确跳转开箱即用、改造面积小 5 倍、Xcode 15+ 直接编、无多余功能包袱。详见 §5.1 |
| D5   | **跳回走 tty 匹配**                              | 定了       | 已在该项目里跑通：`ps -o tty` ↔ `tty of session`，命中后 `select window` → `select tab` → `activate`。比 UUID 稳（内核级，不受 tab 重排影响） |
| D6   | **跳不到就明确退化**                             | 定了       | 匹配失败时只激活 App，不要尝试「按标题模糊匹配」乱跳。**跳错比跳不到更糟** |
| D7   | **冻结版本，不跟上游**                           | 定了       | 当自用软件维护，不 merge 上游提交                            |
| D8   | **只支持定位到 iTerm2**                          | 定了       | 其它终端（Terminal / Warp / Ghostty / VS Code 终端）不在范围 |
| D9   | **视觉沿用我熟悉的深色刘海风格**                 | 定了       | 见 §5.5。只是视觉参考，不是代码依赖                          |
| D10  | **超时从 300s 改到 120s**                        | 待实现     | 见 §5.2                                                      |
| D11  | **视觉走「提取设计参数」，不复制 UI 代码**       | 定了       | 两个项目架构不同，硬抄视图会带来依赖和编译冲突。抄设计决策，不抄实现。见 §5.6 |
| D12  | **LICENSE 已获作者同意，可以直接改**             | 定了       | 但要在 issue 留书面记录，见 §5.6 / 坑 8b                     |
| D13  | **思路阶段不动代码**                             | 定了       | 本轮只讨论和写文档，所有执行动作留到新对话，按 §13 的顺序走  |
| D14  | **保持 Swift 5 语言模式，不升 Swift 6**          | 定了       | 升了会引入大量严格并发错误。见 §5.7                          |
| D15  | **新增平台沿用「编译 helper + shell stub」模式** | 定了       | 不改成写 Python 脚本，避免引入系统解释器依赖。见 §5.7        |
| D16  | **排队用标签页方式**                            | 定了       | 卡片展开后顶部显示一排标签（每个标签 = 一个等待中的 agent），点击切换处理，类似 iTerm2 标签 |
| D17  | **超时做成设置项**                              | 待实现     | 范围 30~300s，默认 120s，清扫周期固定 10s。见 §5.2          |
| D18  | **去掉 tty 缓存，每次现查**                     | 待实现     | 避免 tty 复用导致跳错 tab。见 §5.4 / Q1                     |
| D19  | **AppleScript 保持 osascript 子进程**           | 定了       | 不改 NSAppleScript，当前已在后台线程不阻塞 UI。见 Q1         |
| D20  | **用自签名证书避免重复授权**                    | 待准备     | 按 BUILD.md 建固定证书，导入钥匙串始终信任。见 Q2           |
| D21  | **settings.json 备份+代码内校验+失败回滚**      | 待实现     | 不做"预览"（需 UI），校验用 JSONSerialization 不依赖外部工具。见 §8 红线 5/6 |
| D22  | **按平台加功能开关**                            | 待实现     | 每个 Agent 可独立选弹卡/审批/跳转，Trae 审批有 bug 可单独关。见 §6 |
| D23  | **适配顺序：CodeBuddy CLI → Trae → CodeArts**   | 定了       | 先 CLI 后 GUI，CodeArts 列后续待办。见 §6                   |

### 11.3 已经被排除的方案（别再提）

| 方案           | 为什么排除                                     |
| -------------- | ---------------------------------------------- |
| 只提 PR 给上游 | 上游连这个功能都没有，无从提；且上游已停更半年 |
| 手机端审批     | 见 D3                                          |

---

## 12. TL;DR（30 秒版）

我现在的状态：**只有 bark 到 Apple Watch 的「叫醒」，没有弹卡、没有就地决策、没有跳回。** 上一个刘海应用已经卸载。

要做的事：**以 Coder Island（`luokebi/coder-island`，11K 行，Xcode 15+ 直接编）为基座**，它已经自带刘海弹卡、就地 allow/deny、**iTerm2 精确选 tab**（`ps -o tty` + AppleScript 比 `tty` + `select`，已验证）、以及超时兜底。

要改的几处：

1. **超时做成设置项**（30~300s，默认 120s；清扫周期 10s）
2. **写 `settings.json` 补上备份 + 代码内校验 + 失败回滚**（现在没有）
3. **去掉 tty 缓存，每次现查**（避免跳错 tab）
4. **加 CodeBuddy CLI 适配**（弹卡 + 跳转，不做就地审批）
5. **加 Trae CN 适配**（弹卡 + 跳转，审批待实测确认是否可用）
6. **按平台加功能开关**（每个 Agent 可选弹卡/审批/跳转）
7. **排队标签页 UI**（多个等待时以标签页方式罗列）
8. **CodeArts CLI**（后续待办，先调研）
9. **视觉调整**（最后做，提取设计参数不抄代码）

阻塞项已解除：**LICENSE 已获作者同意**，可以直接改。落地时记得在 issue 里留一条书面记录（§5.6）。

**我不做**：tmux、手机端、节流、自动批准、mascot、diff、文件树。

请你先回答 **Q1（跳转三个细节）、Q2（授权门槛）**，再谈 Q3 的工作量。Q4 是想知道你需要我先准备什么。

---

## 13. 执行任务清单（新会话按此顺序逐项执行）

> 本文档已完成需求确认。**新会话开始时，先通读全文，然后按以下任务清单逐项执行。** 每个任务完成后标记状态，再开始下一个。

### 阶段 0：前置准备

| # | 任务 | 产出 | 负责方 |
|---|------|------|--------|
| 0.1 | 建自签名证书并导入钥匙串"始终信任"（按 BUILD.md） | 固定签名 identity | 用户 |
| 0.2 | 备份 `~/.claude/settings.json` | 备份文件 | 用户/Agent |
| 0.3 | 确认 CodeBuddy CLI 的 hook 机制（支持哪些事件、能否返回决策） | 调研报告 | Agent |
| 0.4 | 确认 Trae CN 的通知机制（有无 hook、如何监听） | 调研报告 | Agent |

### 阶段 1：基础改造（P0）

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 1.1 | ✅ **超时做成设置项**：TTL 30~300s 滑块（默认 120s），清扫周期改为 10s | HookServer.swift + SettingsView.swift | 设置界面可调，生效 | **加测试**：TTL 超时触发回包、正常处理不触发超时 |
| 1.2 | ✅ **settings.json 写入保护**：写入前备份 → 写入后 `JSONSerialization` 校验 → 失败回滚 | HookInstaller.swift | 故意写坏能回滚，备份文件存在 | **加测试**：备份成功、校验通过、校验失败回滚三个分支 |
| 1.3 | ✅ **去掉 tty 缓存**：删除 `cachedTTYPath`，每次跳转现查 `ps -o tty` | AgentStatus.swift | 关 tab 开新 tab 不跳错 | **加测试**：tty 匹配命中、tty 复用、匹配失败降级 |

### 阶段 2：CodeBuddy CLI 适配（P0）

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 2.1 | ✅ 调研 CodeBuddy hook 机制，确定弹卡触发源 | — | 结论见 `docs/codebuddy-hooks.md`，含 §0 对内置文档的更正 | |
| 2.2 | ✅ **弹卡 + 原地审批**：挂 `PermissionRequest`（与 Claude 同一套协议）+ `PostToolUse`/`Stop`/`UserPromptSubmit` 驱动状态 | HookInstaller.swift + AgentManager.swift + AgentStatus.swift | CodeBuddy 需要权限时刘海弹卡，可原地允许/拒绝/取消 | ✅ 已真机验收；`updatedPermissions` 平台不支持，卡片对该平台隐藏「允许且不再问」 |
| 2.3 | ✅ **无需改代码**：现有 tty 链路已覆盖（pid 来自 `sessions/<pid>.json` → `ps -o tty` → iTerm 匹配） | — | 点跳回落到正确 tab | 真机点击验收通过；`ITERM_SESSION_ID` 记为改进项，见 `docs/codebuddy-hooks.md` §10 |
| 2.4 | ✅ **原结论推翻**：CodeBuddy 支持就地审批。`PermissionRequest` 在 2.167.0 中真实存在（二进制代码证据），原「PreToolUse 时机不对所以不做审批」的前提不成立 | — | 改为走 `PermissionRequest`，见 `docs/codebuddy-hooks.md` §0 | |

### 阶段 3：按平台功能开关（P1）

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 3.1 | ✅ **已完成**：设置里每个 Agent 可独立选：弹卡 / 就地审批 / 跳转 | SettingsView.swift + AgentStatus.swift + HookServer.swift | ✅ 真机验收：关 Card 不弹卡且 agent 立即拿回「无决定」；关 Jump 后点会话行不跳转；Codex 的 Approve 按平台上限禁用。Trae 的 case 待阶段 5 加入 |

### 阶段 4：排队标签页 UI（P1）

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 4.1 | ✅ **已完成**：多个请求时卡片展开后顶部显示标签页，点击切换；答完自动顶上并回退到左邻 | NotchView.swift + NotchWindow.swift | ✅ 已真机验收（含 6 条溢出的切边）；决策见 `docs/adr/0003-queue-tabs-with-left-fallback.md` |

### 阶段 5：Trae CN 适配（P1）

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 5.1 | ✅ 已完成 | — | 结论见 `docs/adr/0004-trae-cn-completion-only.md`：IDE Agent 模式不执行 hooks、不投递系统通知，唯一信号是快照 git tag |
| 5.2 | ✅ **已完成**：实现 Trae 弹卡（语义是一轮结束，不是权限确认） | AgentManager.swift + AgentStatus.swift | ✅ 真机验收：running → justFinished 响铃、第二轮能再次触发、项目名从 sandbox 授权反查 |
| 5.3 | ✅ **无需改代码**：`terminalApp = "Trae CN"` 走通用 `app.activate` 分支 | AgentStatus.swift | ✅ 真机点击激活 Trae 窗口 |
| 5.4 | ✅ 已确认无对象：`manual_approval` 下 `rm -rf` 都不弹审批框 | — | 能力矩阵对 Trae 只给 notify + jump，Approve 开关按上限禁用 |

### 阶段 6：视觉调整（P2，最后做）

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 6.1 | ✅ 已完成：浅克隆参考仓库，提取设计参数 → `docs/design-spec.md`（`418c5ad`） | — | 设计参数表完整，含 8 维对照与「参考源没有毛玻璃」的裁定请求 |
| 6.2 | ✅ 已完成（2026-10-23，走 (a) 纯黑实底）：卡片圆角 12→20、实底 `#141518`（悬停 `#1A1B20`）、`white 0.035` 常驻描边、底部径向色晕按状态取色（waiting 琥珀 / running 青 / justFinished 绿 / error 红 / idle 白 8%）、选项行改胶囊 + 12.5 medium | Views/*.swift | 裁定记录在 `design-spec.md §0`；**未做**按钮异色与面板几何/动效，属 8 维里的后续项 |
| 6.3 | ✅ 已完成（`392aed2`）：作废时先降到 45% 不透明度、0.15s easeOut，再移除；同时关掉命中测试，连点不会二次提交 | Views/*.swift | 见 `NotchView.swift` 的 `RetiringCardModifier` |
| 6.4 | ✅ 已完成（`392aed2`）：`PermissionBannerView` 的 `×` tooltip 按平台分文案——Claude 说「只关掉这张卡」，CodeBuddy 说「转到终端回答」 | Views/PermissionView.swift | 见 `dismissHelp` 的注释（引 SRS 6.4 与 2026-10-21 实测） |
| 6.5 | ✅ 已完成（`392aed2`）：只读卡的选项走 `ReadOnlyOptionRow`（无编号、无悬停底色、无按钮外观），整张卡一个「去终端回答」的动作 | Views/PermissionView.swift | 与 6.3/6.4 同一次提交，未再改样式 |

6.3 记录（2026-10-21 设计会话定的方向，暂不做）：卡片因作废而消失时完全静默，用户可能
误以为是自己点错了。候选做法是**先短暂变灰/显示「已关闭」，再移除**（几百毫秒），而不是
加入音效——音效是「有事找你」的通道，作废是「没事了」，共用会污染语义。做之前先收集
交互问题，避免返工。

6.4 记录（2026-10-21 实测）：Claude Code 的权限对话框与我们的卡**同时**存在，所以权限卡的
`×` 只撤掉我们这份副本，agent 侧什么都不变；而 CodeBuddy 是 hook 先返回、再弹它自己的框，
`×` 确实把问题转移到终端。同一个图标两种后果，且 tooltip（"Dismiss here and answer in the
terminal instead"）在 Claude 上是错的。动作对照见 `docs/card-actions.md`。

6.5 记录（2026-10-21 实测）：CodeBuddy 的提问卡是**只读**的（它不走 PermissionRequest，
没有回传通道），但渲染出来与可作答的卡一模一样——带序号的选项行，点一下只是跳回终端。
用户的实际反馈是「点了没反应」，因为看上去像在提交。候选做法：只读卡的选项不编号、整张卡
一个「在终端里回答」的动作、或者选项行直接标注「跳回终端」。做之前先和 6.3 / 6.4 一起看，
避免三次改同一处样式。

### 阶段 7：CodeArts CLI（后续待办）

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 7.1 | ✅ 调研 CodeArts CLI 的 hook/通知机制 | — | 见 `docs/codearts-investigation.md`（§0 是被推翻的旧结论，§9 是实现后实测，§10 是四层验收） |
| 7.2 | ✅ 弹卡 + 就地批准 + 跳转（走 `permission.ask` 阻塞式路线） | Plugin + HookServer.swift + AgentStatus.swift | 允许/拒绝、100 秒退回 TUI、iTerm2 跳回都已真机验收；代价与路线见 `docs/adr/0008` |
| 7.3 | ✅ **已完成**（结论：支持，已实现）：claude 2.1.308 的 `PermissionRequest` 回包里 `updatedPermissions` 元素含 `{type:"setMode", mode, destination}`，`mode` 可取 `auto`、`destination` 可取 `session`。卡片因此加了第三行「Yes, and let auto mode review the rest」，只对 Claude 出现 | PermissionView.swift + HookServer.swift | `buildPermissionHookOutput(.allowAutoMode)` 回 `behavior:allow` + `updatedPermissions:[{setMode, auto, session}]`，有断言。**未做真机点击验证**：需要一次真实 Claude 权限请求点该行，观察 CLI 模式是否切到 auto |
| 7.4 | ✅ **已完成**：hook 脚本上报 `$PPID`，会话身份由 pid 绑定。`ConversationOwner` 落在 `~/.coder-island/cache/conversation-owners.json`，扫描时 `conversationForPid` 取「该 pid 最近报告的会话」，没有报告才退回 session 文件里的 id | `HookInstaller.swift` + `HookServer.swift` + `AgentManager.swift` | ✅ 三条逻辑断言（后报告的赢 / 别的进程报告的会话不认领 / 无报告用 session id）。**唯一残留**：Cursor / VS Code 里的内嵌 Claude 没有 session 文件，仍按 cwd 取最新 jsonl 读状态（身份是 `embedded-claude-<pid>`，已绑 pid，但状态可能读到同目录别的会话） |

---

7.3 待办的前提：7.3 / 7.4 是未排期项，**先做阶段 8、9**，不要因为编号顺序先去动它们。

### 阶段 8：WorkBuddy 只读卡 + 跳回（P2，✅ 已完成 2026-10-23）

> 形态已定（2026-10-22）：卡片**只读**，不提供允许 / 拒绝；唯一的动作是点击把 WorkBuddy
> 激活到前台。卡片能不能写成「在等你授权」，取决于 8.1 的调研结论；拿不到权限级信号就退回
> 「这一轮结束了」，**文案不得冒充授权**（参照 `docs/adr/0004` 的取舍）。
>
> 结论（2026-10-23）：拿到的是**提问级**信号——`workbuddy.db` 的 `pending` + 转录取问题原文，
> 不是 hook（两条 hook 探针都实测不触发）。取舍见 `docs/adr/0011`。

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 8.1 ✅ | 只读调研：WorkBuddy 有没有「等待授权」的可读信号。入口：`/Applications/WorkBuddy.app/Contents/Resources/app.asar`（Electron，可解）、`~/Library/Logs/WorkBuddy/`、`~/Library/Application Support/com.tencent.workbuddy.mac/` | `docs/workbuddy-dumate-investigation.md` | 每个结论标注 measured / documented / 无信号；明确写出「授权级」还是「只能到一轮结束」。**实测：真正的入口是 `~/.workbuddy/`，HANDOFF 里那两个路径是死的** |
| 8.2 ✅ | 按结论接入：有信号→只读授权卡 + 点击激活；无信号→Trae 式完成卡（文案中性） | `AgentStatus.swift`（AgentType + capabilities）、`AgentManager.swift`（扫描）、卡片视图 | 真机通过（2026-10-23 10:11）：`running → waiting ×3 → justFinished` 全部落在 `status-trace.log`，三个问题逐个出卡、点击激活、结束后卡消失 |

### 阶段 9：DuMate 只读卡 + 跳回（P2，✅ 已完成 2026-10-23）

> 与阶段 8 同一形态。DuMate 是百度千帆桌面端（Electron）。
>
> 结论（2026-10-23）：拿到的是**提问级**信号——内嵌 opencode 的 SQLite 里
> `part.tool='question'` 且 `state.status='running'`，带问题原文与选项；等待期实时可见已真机验证。
> **授权等待无信号**（`permission` 表是规则不是队列，HTTP 接口要 inappkey），所以文案只写
> 「在等你回答」，绝不写「等你授权」。取舍见 `docs/adr/0011`（同一形态），考证见
> `docs/workbuddy-dumate-investigation.md §8`。

| # | 任务 | 涉及文件 | 验收标准 |
|---|------|---------|---------|
| 9.1 ✅ | 只读调研：DuMate 有没有「等待」级别的可读信号。**实测真正的入口是 `qianfan_desk_xdg/<userId>/data/opencode/opencode.db`**，`~/Library/Application Support/qianfan-desktop-app/` 只是 Electron 的 user-data-dir | `docs/workbuddy-dumate-investigation.md` §8 | 每条标注 measured / documented / 无信号；明确写出「在等你」级别。✅ 等待期 44 秒内读完 running → completed |
| 9.2 ✅ | 按结论接入：只读提问卡 + 点击激活 DuMate | `AgentStatus.swift`、`AgentManager.swift`（`scanDuMateSessions`）、7 处图标、`ParserTests.swift` | 真机通过（2026-10-23 10:52）：`status-trace.log` 记 `running → waiting(副行=通知测试) → running → justFinished` + `completion_sound`，回归 60/60 |

### 执行规则

1. **严格按阶段顺序**，前一阶段验收通过再进下一阶段
2. **每个任务改完编译通过**再继续
3. **不升级 Swift 版本**、**不动窗口层**、**不加第三方依赖**（红线 §8）
4. **遇到不确定的先问**，不要猜

### 分支管理策略

采用简单的双分支模式，保证 `stable` 始终稳定可回退。

**实际分支**：

```
main                          ← fork 上游原始分支，不动
stable                        ← 我的稳定分支，只放验收通过的代码
feat/multi-agent-notch        ← 当前开发分支，所有阶段的改动都在这里
```

**操作规则**：

1. 所有开发在 `feat/multi-agent-notch` 分支上进行
2. 每个阶段完成 + 编译通过 + 用户验收 OK → 合并回 `stable`
3. 合并后在 `stable` 打 tag（如 `v0.1-base`、`v0.2-codebuddy`）
4. 出问题直接回退到上一个 tag，不影响已完成阶段

**不做**：按阶段开多个 feature 分支、多人协作的 PR/review/CI、复杂 git flow。

# 当前状况

```
hezi@acer-2 ~/Workspace/IndependentProject % ls coucou
android  Casks  design  docs  linux  NotchBuddy  relay  scripts  tests  windows  CHANGELOG.md  CLAUDE.md  CONTRIBUTING.md  LICENSE  LICENSE-ASSETS.md  README.md
hezi@acer-2 ~/Workspace/IndependentProject % ls coder-island
CoderIsland  CoderIsland.xcodeproj  docs  scripts  BUILD.md  grant-accessibility.sh  pixel-editor.html  README.md  test_warp_accessibility.swift
```

