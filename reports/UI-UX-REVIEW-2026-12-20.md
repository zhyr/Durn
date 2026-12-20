# 启椟 Durn 设计系统 review 与修复（2026-12-20）

范围：macOS 桌面端（候选窗 / 偏好设置 / 独立窗口）+ Android 键盘 + RN 配套 App。
标准：简洁、清晰、权威、准确；语义 token 单一真源；WCAG 2.1（正文 ≥ 4.5:1，非文本 ≥ 3:1）；明暗双主题 + 跟随系统三态。
依据：产品基准色 + `ui-ux-pro-max` 的 `ux`（Color Contrast / Color Only / Touch Target Size / Contrast Readability）与 `web`（iOS/Android/RN 触控与标签）规则。

状态：**代码已改，未提交、未推送**（工作区仍有未提交改动，见 §6）。

## 0. 结论

- 手机键盘本轮按要求补齐了「键态」这一层：**中文输入态下中/英键与回车键共用专属键色，英文 / 数字 / 符号态回落普通键色**；**每个键位都有静息 / 按下两档底色**，全部走语义 token，不写死色值。
- 顺带修掉一个此前没人发现的浅色硬伤：**浅色键盘的键帽和键盘底都是 #FFFFFF**，2dp 缝隙也是白的——键帽没有面，只剩字浮在白底上。改用产品灰 #F2F2F2 做托盘后，键帽才有分层；同时校准了因此掉到 4.5:1 以下的三个文字 token。
- 移动端补上**外观三态**（跟随系统 / 浅色 / 深色），App 与键盘共用一份偏好，切换即时重建键盘。
- 桌面端修掉 1 个 P1（设置页用系统色，浅色对比约 2:1，且切主题不重刷）、2 个 P2（字号绕过 DS 字号档、`.secondaryLabelColor` 对比不足）。
- 双端 0.1.37 已打包：桌面签名 + 公证 + staple 全部通过，`DurnGitCommit` = `854a408` = HEAD；Android release APK 已产出，但**签名仍是 debug keystore**，且**真机在本轮中途从 USB 掉线，未完成推送与实机核对**（详见 §5）。

## 1. 本轮定稿的 token 与规范

原始色值只允许出现在 `DurnColors.kt`（移动）与 `DurnDesignSystem.swift`（桌面）；页面与键盘只消费语义 token。

### 1.1 键盘键态（新增）

| token | 浅色 | 深色 | 用途 |
| --- | --- | --- | --- |
| `window` | `#F2F2F2` | `#10141C` | 键盘托盘（浅色由 `#FFFFFF` 改为产品灰） |
| `key` | `#FFFFFF` | `#232A38` | 主键（字母 / 数字）静息 |
| `keyPressed` | `#E8EBF1` | `#343D4F` | 主键按下 |
| `funcKey` | `#F3F3F3` | `#2C3342` | 功能键静息 |
| `funcKeyPressed` | `#DDE2E9` | `#3D4759` | 功能键按下 |
| `chineseKey` | `#165DFF` | `#6E9BFF` | 中文输入态：中/英键 + 回车键 |
| `chineseKeyPressed` | `#0E4ED6` | `#8FB2FF` | 同上，按下 |
| `chineseKeyText` | `#FFFFFF` | `#10141C` | 同上，键帽字 |

解析规则收敛到一个纯函数 `DurnColors.keyColors(palette, function, chineseActive)`，键盘所有键（含九宫格回车、符号长按弹层）都走它，避免某个键漏处理按下态或中文态。

「中文输入态」定义为 `!english && !numeric`：中文 26 键页与九宫格页算中文输入；数字符号页虽然仍属中文键盘，但当前输入的是数字与符号，两个键回到普通配色。

### 1.2 三态外观

`appearance_mode ∈ {system, light, dark}`，存于 `durn_ime` 偏好：App 侧 `DurnIme.getAppearance/setAppearance`，键盘侧 `resolveNightMode()` 读取并监听该键即时重建输入视图，App 侧 `resolveDark(mode, systemDark)` 解析。两端不会出现一浅一深。

### 1.3 宗门约束（沿用）

- 深色不是浅色反转：品牌 / 强调 / 警告取提亮变体，双主题分别校验。
- 正文 ≥ 4.5:1，非文本边界 / 图形 ≥ 3:1，键帽分层 ≥ 1.1:1，按压态差分控制在 1.10–1.50:1（清晰但不突兀）。
- 键帽按下态用 `StateListDrawable` 常驻切换，不用只在触摸瞬间淡出的水波纹——按住 / 长按连删期间颜色保持。

## 2. 量化对比（WCAG 2.1 相对亮度独立复算）

| 配对 | 改前 | 改后 |
| --- | --- | --- |
| 浅色键帽 / 键盘底 | `#FFFFFF` on `#FFFFFF` = **1.00** | `#FFFFFF` on `#F2F2F2` = **1.12** |
| 浅色主键按下 / 静息 | 无水波纹等于 1.00（按住期间无差分） | `#E8EBF1` / `#FFFFFF` = **1.19** |
| 浅色功能键按下 / 静息 | 同上 1.00 | `#DDE2E9` / `#F3F3F3` = **1.17** |
| 深色主键按下 / 静息 | 1.00 | `#343D4F` / `#232A38` = **1.32** |
| 深色功能键按下 / 静息 | 1.00 | `#3D4759` / `#2C3342` = **1.35** |
| 浅色中文态键底 / 普通键底 | 无此状态 | `#165DFF` vs `#FFFFFF` = **5.19** |
| 深色中文态键底 / 普通键底 | 无此状态 | `#6E9BFF` vs `#232A38` = **5.34** |
| 中文态键帽字 | 无此状态 | 白 on `#165DFF` = **5.19**；墨 on `#6E9BFF` = **6.85** |
| 浅色辅助文字 / 托盘 | `#667085` on `#FFFFFF` = 4.97 | `#5F6979` on `#F2F2F2` = **4.96** |
| 浅色蒂芙尼文字 / 托盘 | `#0A7C78` on `#FFFFFF` = 5.04 | `#0A7672` on `#F2F2F2` = **4.88** |
| 浅色录音红 / 托盘 | `#D92D20` on `#FFFFFF` = 4.83 | `#CC281C` on `#F2F2F2` = **4.83** |
| 设置页「可用」 | `.systemGreen` ≈ **1.8–2.1**（系统色，未按 4.5 校验） | `theme.success` `#067647` = **5.69** |
| 设置页「需要下载语言包」 | `.systemOrange` ≈ **2.1** | `theme.warning` `#C2300A` = **5.64** |
| 编程优化窗口次要文字 | `.secondaryLabelColor` ≈ **3.4** | `theme.textSecondary` `#4A5262` = **7.85** |

## 3. 问题清单

| # | 问题 | 所在界面 | 严重度 | 修法 |
| --- | --- | --- | --- | --- |
| 1 | 浅色键帽与键盘底同为 `#FFFFFF`，键帽无面、只剩字 | Android 键盘全部页面 | **P1** | `window` 改 `#F2F2F2`，键帽保持白（1.12:1 分层），功能键 `#F3F3F3` 成第三级 |
| 2 | 按下态只有水波纹，按住 / 长按期间底色与静息一致，按没按上看不出来 | Android 键盘所有键 | **P1** | 改 `StateListDrawable`：`state_pressed → keyPressed / funcKeyPressed`，差分 1.17–1.35 |
| 3 | 中/英键与回车键不指示输入类型，无法一眼区分中文 / 英文 / 数字态 | Android 键盘底行 + 回车列 + 九宫格 | **P1** | 中文输入态两键共用 `chineseKey/chineseKeyText/chineseKeyPressed`；英文 / 数字 / 符号态回落 `key/keyPressed/text` |
| 4 | 托盘改灰后 3 个文字 token 掉到 4.5:1 以下（4.44 / 4.50 / 4.32） | Android 键盘（候选、状态、录音） | **P1** | `textTertiary #5F6979`、`tealText #0A7672`、`recording #CC281C`，并写进单测锁定 |
| 5 | 设置页「系统翻译」状态用 `.systemGreen` / `.systemOrange`，浅色约 2:1，且切主题不重刷 | 偏好设置 → 智能与个性化 | **P1** | 语义状态枚举 + `applySystemTranslationColor(theme)`（success / warning / textSecondary），`applyAllThemes()` 中重刷 |
| 6 | 候选词可点但无按压反馈 | Android 候选栏 | **P2** | `candidateBackground(highlighted)` 状态列表，按下铺 `brandSubtle` |
| 7 | 键盘与 App 没有外观三态，只能随系统 | 键盘 + App 键盘设置页 | **P2** | `appearance_mode` 偏好 + 键盘监听即时重建 + App「外观」分段控件 |
| 8 | 中/英键、回车键缺读屏说明（「中」被读成无动作符号） | Android 键盘 | **P2** | `contentDescription`：「切换到英文/中文输入」「回车，上屏中文候选」 |
| 9 | AI 配置 / 快速翻译窗口字号绕过 DS 字号档，其中一行为 10pt，低于 11pt 下限且不随系统字号缩放 | AI API 配置、快速翻译 | **P2** | 改 `DS.Font.scaled(size, weight:)` |
| 10 | 「编程优化」窗口三处次要文字用 `.secondaryLabelColor`（浅色约 3.4:1） | 编程优化窗口 | **P2** | 改 `DS.current.textSecondary` |

未列入本轮：桌面深色下系统原生圆角按钮偏浅（系统样式，上一轮已记录）；Android 横屏字母行 40dp（低于 48dp 触控基线，属横屏空间权衡，沿用现状）。

## 4. 回归保护

- `DurnColorsTest` 新增 4 组断言：键帽 / 托盘分层 ≥ 1.1；按下 / 静息差分必须落在 1.10–1.50（主键、功能键、中文态键各判一次）；中文态键底 vs 普通键底 ≥ 3 且键帽字 ≥ 4.5；三档键色互不相同。
- 既有断言（基准色锁定、双主题正文 / 品牌 / 状态色 ≥ 4.5、首候选底可读）全部保留并通过。
- 桌面 `scripts/test-design-system.sh` 全绿：基准色 8/8、`DS.Palette` 外泄 0、`contrastPairs` 31 对、light min 1.37:1 / dark min 1.80:1（最低项是只要求 1.2:1 的分组线）、三态文案与图标纪律通过。
- 本轮**没有改动**刚做完的两处手机端逻辑：整列左移（`KeyboardGeometry.sideInsets` / `applyKeyboardSideBias`）与字面优先 / 选词优先级（`LiteralPolicy`）；对应单测沿用并通过。

## 5. 门禁与打包（如实）

### 桌面端

- `./scripts/release/release.sh --notarize --keep-version --no-feishu`：**通过（exit 0）**，含全量门禁 `test-all.sh`（23 段：构建、单测、集成、候选窗视觉证据、语音、剪贴板、短语、截图、快速翻译、AI、同步、Caps Lock、热键、设置、图标、菜单、设计系统、universal 校验、性能、资源、产物新鲜度）。
  - 第一次在沙箱内运行失败于 `codesign ... errSecInternalComponent`；非沙箱重跑通过。已确认是沙箱阻断钥匙串访问（同一命令在沙箱内复现、在沙箱外成功），不是代码问题。
- 产物：`dist/Durn-0.1.37-notarized.pkg`、`dist/Durn-0.1.37-macos-universal.zip`、`dist/SHA256SUMS-0.1.37.txt`、`dist/appcast.json`。
- 校验：`spctl -a -vv dist/Durn.app` → `accepted / Notarized Developer ID`；`spctl -a -vv -t install` pkg → `accepted / Notarized Developer ID`；`shasum -c SHA256SUMS-0.1.37.txt` → 两项 OK。
- 包内版本 0.1.37，`DurnGitCommit` = `854a408` = `git rev-parse HEAD`。

### 桌面端重打（提交后，2026-12-20 12:42）

本轮改动提交为 `58fbd82` 后按同一套签名 / 公证脚本重打（**未跑** `test-all.sh`，其余阶段完整）：

- 版本 0.1.37，build `20261220124212`，`DurnGitCommit = 58fbd82`，`DurnVersionHashCode = 2466ee9b`。
- 三处逐一对齐（版本 / build / commit 完全相同）：`dist/Durn.app`、zip 内 `Durn-0.1.37/Durn.app`、pkg payload `Durn-component.pkg/Payload/Durn.app`。
- `spctl -a -vv` app 与 pkg 均 `accepted / Notarized Developer ID`；`xcrun stapler validate` app 与 pkg 均 `worked`；`shasum -c SHA256SUMS-0.1.37.txt` 两项 OK。
- 产物：`Durn-0.1.37-notarized.pkg` 35,779,797 B / sha256 `130d5730f1e54f1c2c602ad94750121d5906b1c6785c15f5590b037c51a942d1`；`Durn-0.1.37-macos-universal.zip` 47,850,457 B / sha256 `cc9302d1d451b7f9093f0ff7639acd7cf02b30135ec7f555414f3ba1839f2708`。

### Android

- `./gradlew :app:testDebugUnitTest --tests "com.durn.mobile.ime.*"`：**68 个单测全部通过**（含本轮新增断言）。
- `./gradlew :app:assembleRelease`：**BUILD SUCCESSFUL**，`versionName=0.1.37 / versionCode=137`。
- 产物：`dist/android/Durn-0.1.37-arm64-release.apk`（188,110,141 B，SHA-256 `26fd2491…ecf1b`）。
- **签名状态（如实）**：`apksigner verify --print-certs` 显示 `CN=Android Debug`——release 构建仍用 `signingConfigs.debug`（`mobile/android/app/build.gradle` 现状），不是生产发布密钥，可安装自用，不适合对外分发。
- **真机推送未完成（环境阻断）**：会话开始时 `adb devices` 能识别 `RFCRB0EG8XV`，12:00 之后设备从 USB 掉线（`adb devices` 为空，`system_profiler SPUSBDataType` 也查不到三星设备，`adb kill-server` 重连无效）。因此 **APK 未安装、未做真机浅色 / 深色 / 中文态的视觉截图**；键态与对比度证据来自单测与 token 复算，不是实机截图。
  - 12:45 折叠屏重新插上后复核：`adb devices -l` 仍为空，USB 层也查不到设备；`adb install -r -d dist/android/Durn-0.1.37-arm64-release.apk` 原文报错 `adb: no devices/emulators found`。

### RN 配套 App

- `npx jest`：`syncLog.test.ts` 3 项通过；`App.test.tsx` 失败——**预存在**（`NativeModules.DurnSync` 未在 jest 中 mock，用 HEAD 版本跑同样失败），本轮未修。
- `npx tsc --noEmit`：3 个**预存在**错误（`StatusBar.backgroundColor` 类型、`Linking.getInitialURL` 回调类型、`StyleSheet.absoluteFillObject`），均不在本轮改动行；本轮改动无新增类型错误。
- `npx eslint App.tsx src/theme.ts`：1 个**预存在** error（`VoiceScreen` 中 `_` 未使用）、33 条 inline-style warning；本轮改动无新增 error。

## 6. 未完成 / 风险 / 待确认

1. **已提交**：本轮改动提交为 `58fbd82`（15 个文件），提交后重打的桌面包 `DurnGitCommit` = `58fbd82`，与包内代码一致；`.workbuddy/perf-gate.log`（跑门禁产生的环境噪声日志）未纳入提交。
2. **真机验证缺口**：设备掉线导致 PR 前应有的实机核对缺失；设备重新连上后建议依次核对：中文 26 键（中/英键与回车键亮蓝）、按英文键（两键回落普通键色）、点 123（退回普通键色）、长按退格（按下底色保持）、深色与浅色各一遍。
3. **Android 签名**：如要正式分发，需要新建 release keystore 并改 `signingConfigs`（或走 Play App Signing）；本轮沿用现状并如实标注。
4. **历史包与缓存已清理**：`dist` 1.0G → 414M（删 0.1.36 全部包与日志、`Durn-component.pkg`、0.1.37 的 unsigned/signed 中间包、zip 暂存目录、过期 `SHA256SUMS-0.1.36.txt`）；`.build` 506M → 185M（删 `obj` / `module-cache` / lipo `slices`）；`mobile/android/app/build` 与 `mobile/android/build` 已 `clean`（1.8G → 0），APK 已另存到 `dist/android/`。
