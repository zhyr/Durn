# 启椟 Durn 配色 / UI / UE / UX 评审与修复

日期：2026-12-16
范围：macOS 输入法（候选窗、偏好设置 9 页、菜单、插件窗口、快速翻译、AI 配置/工作台、语义召回、语音悬浮条、录音/剪贴板/短语/隔空传送）+ Android 键盘 + RN 配套 App。
状态：已改代码，未提交、未推送、未打包。

## 0. 结论

- 桌面端已存在一套可用的语义色系统（`DurnDesignSystem.swift`），候选窗与偏好设置本体质量较高；本轮的主要问题不在“色值选得对不对”，而在**独立窗口没有接入主题刷新链路**，以及**移动端两套 UI 各用一套色**。
- 本轮修复 2 个 P0、3 个 P1、5 个 P2；桌面端全部界面现在共用 `DS` 语义 token，Android / RN 与桌面共用同一组基准色，且双主题对比度全部达标。
- 关键量化变化：Android 深色强调色对比 2.59:1 → 5.34:1；RN 深色主按钮文字 3.68:1 → 6.85:1；RN 强调文字 3.74:1 → 5.04:1；RN 警告文字 3.56:1 → 5.64:1。
- 输入法响应路径没有新增每键开销：主题刷新只发生在主题变化事件上，候选窗 footer 反而少拼两段开发期字段。

## 1. 评审口径与证据

- 规范来源：产品给定的基准色 + `ui-ux-pro-max` 的 `ux`（对比度、焦点、颜色不单独承载信息）、`style`（Flat / App Shell）与 `swiftui`/`jetpack-compose` 规则。
- 对比度：WCAG 2.1 相对亮度独立复算（Python），不引用实现里的常量；`scripts/test-design-system.sh` 会把 Swift 源码里的 token 重新算一遍。
- 截图：每个界面分别在 `DURN_DIAG_APPEARANCE=light|dark` 下取真实窗口图。
  - 候选窗/语音条走 `window-server`；
  - 偏好设置、快速翻译等窗口在本机被前台应用遮挡时，项目自带的 `DurnWindowCapture` 会回退到 `view-cache`（视图层真实重绘），原生按钮 bezel 可能不被合成；本轮已把透明底合成到对应主题底色再对比，并在图注中说明。
- 本机 macOS 26 的原生圆角按钮在深色下本身偏浅（系统样式），不属于本轮改动范围。
- 输入法菜单与系统菜单栏图标由 AppKit / `tsInputMethodIconFileKey` 的模板 PDF 渲染，随系统外观自动着色；本轮核对的是菜单层级、分组、勾选态与可执行性（`MenuContract` 套件 7/7 通过），未自绘颜色。

## 2. 问题清单

### P0-1 独立窗口不跟随主题，出现“深底浅控件 / 浅底深文字”的残留

- 界面：快速翻译、AI API 配置、AI 工作台、语义召回、插件生态；录屏、剪贴板历史、短语库、隔空传送的窗口底色同源。
- 现象：这些控制器在 `buildIfNeeded()` 时把 `DS.current.window/surface/text...` 写进 `layer.backgroundColor`、`textColor`、`contentTintColor`，但**没有订阅** `AppearanceManager.didChangeNotification`。强制浅色 / 深色或“跟随系统”切换后，自绘部分停留在旧主题，而 `NSButton`、`NSScrollView` 跟随 `NSApp.appearance` 变成新主题。
- 影响：同一窗口内深浅混搭；深色主题下会出现浅底浅字，属可读性事故；关闭再打开才恢复，违背“三态真实可用、切换后不残留”。
- 根因证据：`grep didChangeNotification` 显示 11 个窗口控制器均未订阅；Fast Translate 的 `container.layer?.backgroundColor = DS.current.window.cgColor` 只执行一次。
- 处理：
  - `DS.applyTheme(_:to:window:)`：按 `identifier` 声明的语义角色统一重刷窗口底、正文/次要/品牌/警告文字、`NSTextView` 输入区、`NSTableView`。
  - `DS.Role`：`text / secondary / brand / warning`。
  - 五个窗口容器改为 `DSView`（复用其主题订阅与 `viewDidChangeEffectiveAppearance`），`themeStyle` 调 `applyTheme`；构建结束时立即 `applyTheme()` 一次。
- 新增回归：`DesignSystem.independent_windows_retheme_all_roles`（断言浅→深后每个角色的实际颜色都换掉）。

### P0-2 语音悬浮条 / 录音窗口绕开语义色

- 界面：听写悬浮条、录音工作区。
- 现象：录音点 `NSColor.systemRed`、错误点 `systemOrange`、状态点 `systemGreen/systemOrange`、声纹球 `systemTeal`，其中红点是 `CGColor` 快照，主题变化不刷新。
- 影响：与品牌色不一致；“录音中 / 失败 / 空闲”三种状态没有稳定的语义 token，深色下红点偏亮、绿点偏荧光。
- 处理：新增 `recording`（#D92D20 / #FF6B6B）、`success`（#067647 / #4ED8A0）、`scrim`；悬浮条状态点改为 `idle / recording / failed` 三态，并在 `root.themeStyle` 内重刷。录音窗口 6 处系统色全部换成 token。

### P1-3 Android 键盘色板未接入语义系统，深色强调色对比不足

- 界面：Android 键盘（候选区、Shift、翻页引导、首候选底、水波纹）。
- 现象：`#17191E / #E9EBF0 / #2C2F36 / #3A3D44 / #2563EB` 写死；`accent` 是常量，不随深浅主题变化；首候选底与水波纹里还重复写死 RGB。
- 量化（WCAG 2.1）：

| 配对 | 改前 | 改后 |
| --- | --- | --- |
| 深色强调色 / 键帽 | `#2563EB` on `#2C2F36` = **2.59:1** | `#6E9BFF` on `#232A38` = **5.34:1** |
| 深色强调色 / 功能键 | **2.10:1** | **4.70:1** |
| 浅色次要文字 / 键盘底 | `#6B7280` on `#E9EBF0` = **4.05:1** | `#4A5262` on `#FFFFFF` = **7.85:1** |

- 影响：Shift 高亮、还有候选时的“›”引导、短语候选在深色下几乎看不清；浅色提示文字低于 4.5:1。
- 处理：新增 `DurnColors.kt`（唯一原始色值来源，浅/深两套 `Palette` + `brandAlpha`）；键盘全部改读 `colors.*`，`accent` 改为随主题的属性；首候选底用 `brandSubtle`，水波纹用 `brandAlpha`。
- 新增回归：`DurnColorsTest`（基准色锁定、正文/品牌/状态色 ≥4.5:1、首候选底可读）。

### P1-4 RN 配套 App token 偏离规范，文字对比不足

- 界面：Android/RN 配套 App 全部页面（首页、设备、语料、键盘、语音、录音、剪贴板、隔空传送、模型）。
- 现象：`primary #2563EB`、`accent #0D9488`、`warning #EA580C`、深色底 `#0F1115`；`accent` 同时当文字用；主按钮文字固定 `#FFFFFF`。
- 量化：

| 配对 | 改前 | 改后 |
| --- | --- | --- |
| 强调文字 / 白底 | `#0D9488` = **3.74:1** | `#0A7C78` = **5.04:1** |
| 警告文字 / 白底 | `#EA580C` = **3.56:1** | `#C2300A` = **5.64:1** |
| 深色主按钮文字 | 白 on `#3B82F6` = **3.68:1** | `#10141C` on `#6E9BFF` = **6.85:1** |
| 深色品牌 / 卡片 | — | `#6E9BFF` on `#1A1F2B` = **6.12:1** |

- 处理：`src/theme.ts` 对齐桌面 token，新增 `accentGraphic`（纯装饰用 #0ABAB5）与 `onPrimary`；5 处主按钮文字改为 `theme.onPrimary`。

### P1-5 候选窗状态栏暴露开发期信息，挤掉可操作提示

- 界面：候选窗底部状态栏。
- 现象：`简体中文 · 第 1/6 页 · 共 36 项 · 单词 · durn.native · zh-CN · 拖组合条移动 · ↑↓ 选择…`。状态栏右对齐且尾部截断，`durn.native`、`zh-CN` 占据了本应显示“- /= 翻页 / Tab 切换列”的位置。
- 影响：普通用户看到无意义标识；真正可操作的快捷键提示被截掉。
- 处理：只保留候选类型（单词/短语），引擎标识与语言码留在诊断报告里。
- 改前 / 改后：
  - 改前：`… · 单词 · durn.native · zh-CN · …`
  - 改后：`… · 单词 · 拖组合条移动 · ↑↓ 选择…`

### P2-6 复选框强调色是系统蓝，不是品牌蓝

- 界面：快速翻译窗口（其余页面已由偏好设置的统一上色覆盖）。
- 现象：勾选态是系统强调蓝，和品牌 `#165DFF` 并排出现两种蓝。
- 处理：复选框标记 `DS.Role.brand`，`DS.applyTheme` 统一下发 `contentTintColor = theme.brand`。

### P2-7 偏好设置短选项下拉框固定 420pt

- 界面：偏好设置「主题」「每页候选数」等。
- 现象：只有 3 个选项的下拉框拉满 420pt，横向留白大、扫视路径长。
- 处理：`row(..., controlWidth:)` + 按最长选项自适应，三选项宽度约 180–210pt（截图可见）。

### P2-8 独立窗口字号写死

- 界面：快速翻译、AI 配置。
- 现象：`NSFont.systemFont(ofSize:)` 绕过 `DS.Font`，不跟随系统字号、也无 11pt 下限。
- 处理：本轮先把颜色与层级收口进 DS；字号迁移涉及多个窗口的固定坐标布局，列为后续项（见 §6）。

### P2-9 系统滚动条 / 边框为中性灰，与蓝调边框不一致

- 界面：快速翻译的原文/译文/链路区。
- 现象：`NSScrollView` 用 `.lineBorder`，深色下是中性灰，和 `theme.border`（#394152，蓝调）并排可见色相差。
- 处理：`DS.applyTheme` 统一设置 `scroll.layer.borderColor = theme.border`；滚动条本身是系统 overlay scroller，保留系统行为（不为了统一而破坏滚动性能与惯性）。

### P2-10 候选窗有两个齿轮入口

- 界面：候选窗（详情列右上 + 底栏右侧）。
- 现象：两个入口都打开同一设置页，功能重叠、视觉噪声。
- 处理：本轮未删（可能影响既有用户肌肉记忆与诊断断言），记为待产品确认项。

## 3. 语义色系统（唯一真源）

桌面：`Sources/DurnInputService/DurnDesignSystem.swift`；移动端：`mobile/src/theme.ts`、`mobile/android/.../ime/DurnColors.kt`。

| 语义 | 浅色 | 深色 | 主要用途 |
| --- | --- | --- | --- |
| window | `#FFFFFF` | `#10141C` | 窗口 / 面板底 |
| surface | `#FFFFFF` | `#1A1F2B` | 卡片 / 详情 / 输入区 |
| surfaceAlt | `#F7F8FA` | `#232A38` | 次级面 / 斑马纹 / 键帽 |
| border | `#D8DCE5` | `#394152` | 分组线 |
| borderStrong | `#7F8795` | `#8A93A6` | 控件边界 / 焦点（≥3:1） |
| text | `#10141C` | `#F7F8FA` | 正文 |
| textSecondary | `#4A5262` | `#C7CDD9` | 次要文字 |
| textTertiary | `#667085` | `#9AA3B2` | 辅助文字 |
| brand | `#165DFF` | `#6E9BFF` | 选中 / 强调 |
| brandSubtle | `#E9F0FF` | `#25314F` | 选中底 / 首候选底 |
| teal（图形） | `#0A8F8A` | `#81D8D0` | 波形 / 指示 |
| tealText | `#0A7C78` | `#81D8D0` | 英文扩展等文字 |
| warning | `#C2300A` | `#FF8A5C` | 警告 / 破坏性操作 |
| recording | `#D92D20` | `#FF6B6B` | 录音中状态点 |
| success | `#067647` | `#4ED8A0` | 成功 / 已连接 |

双主题实测（正文与状态色，均来自自动复算）：

| 配对 | 浅色 | 深色 |
| --- | --- | --- |
| 正文 / 窗口 | 18.44:1 | 17.35:1 |
| 次要 / 窗口 | 7.85:1 | 11.56:1 |
| 辅助 / 窗口 | 4.97:1 | 7.25:1 |
| 品牌 / 窗口 | 5.19:1 | 6.85:1 |
| 警告 / 窗口 | 5.64:1 | 7.94:1 |
| 录音 / 窗口 | 4.83:1 | 6.64:1 |
| 成功 / 窗口 | 5.69:1 | 10.23:1 |

`contrastPairs` 从 27 对扩到 31 对，`scripts/test-design-system.sh` 全部通过。

## 4. 改前改后对照

截图目录：`reports/ui-ux-review/before|after`（after 为视图层真实重绘并合成到主题底色）。

| 界面 | 改前 | 改后 | 观察点 |
| --- | --- | --- | --- |
| 候选窗（深色） | ![](ui-ux-review/before/panel-dark.png) | ![](ui-ux-review/after/panel-dark.png) | 状态栏去掉 `durn.native` / `zh-CN`，让位给操作提示 |
| 候选窗（浅色） | ![](ui-ux-review/before/panel-light.png) | ![](ui-ux-review/after/panel-light.png) | 同上；行高、选中底、详情面层级不变 |
| 快速翻译（深色） | ![](ui-ux-review/before/quick-translate-dark.png) | ![](ui-ux-review/after/quick-translate-dark.png) | 复选框改为品牌蓝；输入区/边框统一；切主题即时重刷 |
| 偏好设置（深色） | ![](ui-ux-review/before/settings-general-dark.png) | ![](ui-ux-review/after/settings-general-dark.png) | 短选项下拉框 420pt → 约 190pt |
| 语音悬浮条（浅色） | ![](ui-ux-review/before/voice-light.png) | ![](ui-ux-review/after/voice-light.png) | 录音点改用 `recording` token，主题切换会重刷 |

量化对照（同一套 WCAG 算法）：

| 指标 | 改前 | 改后 |
| --- | --- | --- |
| Android 深色强调 / 键帽 | 2.59:1 | 5.34:1 |
| Android 浅色次要文字 / 底 | 4.05:1 | 7.85:1 |
| RN 强调文字 / 白 | 3.74:1 | 5.04:1 |
| RN 警告文字 / 白 | 3.56:1 | 5.64:1 |
| RN 深色主按钮文字 | 3.68:1 | 6.85:1 |
| 桌面双主题对比矩阵 | 27 对 | 31 对，全部 ≥ 阈值 |

## 5. 验证

- `DURN_ARCHS=$(uname -m) ./scripts/build-dev.sh`：通过（本机 arm64）。
- `./scripts/test-design-system.sh`：通过 —— 基准色 8/8、`Palette` 外泄 0、`contrastPairs` 31 对、文案与图标纪律通过。
- `tests/Unit`：704 通过 / 1 失败。失败项为 `NativeEngine.native_engine_orthography_preserves_distinctions`（`lu` / `lü` 等价），属于并行任务正在改的引擎与测试，本轮未触碰，也未回退。
- `DesignSystem` 套件 11/11 通过（含新增的 `independent_windows_retheme_all_roles`）。
- RN：`npx tsc --noEmit` 仅剩 3 个与本轮无关的历史类型错误（`StatusBar.backgroundColor`、`absoluteFillObject`、`getCurrentUrl` 回调签名），本轮改动行无类型错误；`npx jest` 1 个失败为 `DurnSync.start()` 在 jest 环境无原生 mock（历史问题，与本轮无关）。
- Android：`./gradlew :app:compileDebugKotlin :app:testDebugUnitTest --offline` 通过；新增 `DurnColorsTest` 4/4 通过（基准色锁定、正文/品牌/状态色 ≥4.5:1、首候选底可读），既有键盘/引擎单测同样通过。

## 6. 已知限制与并行改动说明

- **并行任务**：`CandidatePanel.swift`、`DurnSettingsWindowController.swift`、`DurnQuickTranslateWindowController.swift`、`DurnVoiceInputSession.swift` 等在本轮开始前已有未提交改动（语音、翻译链路、引擎策略）。我只做增量修改，没有回退任何他人代码；`CandidatePanel` 的 footer 改动只删了两个开发期字段。
- **仍会在“保持打开时切主题”残留的窗口**：录屏、剪贴板历史、短语库、隔空传送。它们目前只统一了品牌语义色，尚未接入 `DS.applyTheme`（这些窗口的界面由 `refresh()` 整体重建，接入需要逐个处理连接码浮层等状态）。已在代码中保留统一入口，后续可直接接入。
- **Android / RN 的三种外观**：桌面端偏好设置提供“跟随系统 / 浅色 / 深色”并已覆盖全部窗口；Android 键盘与 RN App 目前跟随系统深浅色（平台惯例），token 已与桌面同源。若要移动端也提供显式三态，需要新增偏好项与桥接（本轮未做，避免扩大改动面）。
- **截图限制**：本机未签名 dev 二进制触发 ImageIO（PNG 解码）`SIGBUS`，因此诊断截图统一用本地临时签名副本执行；窗口被遮挡时 `DurnWindowCapture` 回退到 `view-cache`，原生按钮 bezel 可能缺失，已按主题底色合成后对比。该签名仅用于取证，不进入仓库、不参与打包。
- **未做**：未提交、未推送、未打包；`dist/` 与安装包未更新。
