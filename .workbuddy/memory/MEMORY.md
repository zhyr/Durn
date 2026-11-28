# Durn 项目长期约定（2026-11-28 精简去重）

> 细节与实验证据见 `reports/KNOWN_ISSUES.md` / `INSTALL_MECHANISM.md` /
> `PERFORMANCE_REPORT.md` / `RELEASE.md`。本文件只留「勿再违反」的硬约束与真源指针。

## 1. 总原则（用户反复强调）
- 不假实现：每个界面/配置/开关/快捷键/诊断都真实有效；注册成功≠回调验证；
  0 字节/未落盘不算成功；配置项不重复。
- 证据链：报告给真实 stdout / exit status；截图必须走 `DurnWindowCapture` 并输出
  `screenshotSource`，`CGWindowListCreateImage` 的全透明白图不算证据。
- 验证脚本退出码本身也是门禁：EXIT trap 必须 `trap 'code=$?; …; exit "$code"'`，
  禁止 `|| true` 覆盖 `$?`。
- UI 文案六原则（11-18 / 11-27 两次重申）：一个提示只讲一个目标；开关两态 hint
  由值驱动且分离；禁止版本参照、行业/协作黑话、超范围引导、大段教化；
  label 简短去「模式/开关/是否」等冗余后缀、全界面称呼一致；文案必须与真实 UI 状态一致。

## 2. 输入法本体
- `CFBundleIdentifier` 必须含**非末段** `.inputmethod.`（如 `com.durn.inputmethod.durn`）；
  其它形式 HIToolbox 永不登记。回归先看 `scripts/install-dev.sh --verify`。
- 安装验收唯一路径：`sudo ./scripts/install-dev.sh` → 注销重登 → `--verify` PASS；
  `TISRegisterInputSource` 返回 0 不代表成功。
- 中文引擎必须是自有内核 `Sources/DurnEngineC/` + `tools/durn-dictc/` → `durn-base.ddb`；
  `RimeInputEngine` 只是可选兼容，别拿 librime 出候选当证据。性能三层口径禁混比：
  C ABI µs / Swift 封装 µs / 整句会话 ms。
- 默认语料 = squirrel + hallelujahIM + rime-ice 三源合并（957,867 条 / 52.76MB）；
  `DURN_LEXICON_TIER=2` 默认，`=0` 才回到自有 574 条。`vendor/lexicons/` 不进仓库但**不能删**。
  索引硬约束：简拼 `lower_bound` 前缀区间、精确组限流 8、1~3 字母短前缀 top-24 +
  高频多字词 2 席位；评分 `log10(freq)*0.0085+clamp(0.06)`。GPL-3.0 结论待法务确认。
- 组合串长度唯一真源 `sharedMaxInputLength = 128`；兜底位候选必须低分
  （priority 20 / score 0.35 + `raw-fallback`），`autoCommitExactShortcut` 要过滤兜底位。

## 3. 图标
- 只用 `docs/黑色图标.png`（浅色）/ `docs/白色图标.png`（深色），**禁止代码重画**。
  `make-icons.swift` 只做 bbox 裁切→缩放→白底转 alpha，且必须 `flippedVertically()`
  翻转行序（`CGContext(data:)` 原点在左下，改 CTM 无效），否则「启」字倒立。
  菜单 PDF 默认透明，绝不调用 `clear()`；输出 18×18pt 模板 PDF + icns。

## 4. 设计系统 / 三态外观
- 色值只在 `DurnDesignSystem.swift`；`DS.Palette.*` 不得出现在 DS 文件之外。
  导出标注/框选叠层画在任意截图上并随 PNG 导出，颜色不随主题，统一 `DS.ExportInk`；
  app UI 一律 `DS.current.*`。浅色图形 teal 用 `tealGraphicLight`（#0ABAB5 白底仅 2.41:1）。
- `Theme.contrastPairs` = **27 对全矩阵**（双主题）；`scripts/test-design-system.sh`
  从 Swift 源码解析色板后由独立 Python WCAG 复算，是交叉验证、不是第二套真源。
- 主题切换后 `contentTintColor` / `textColor` / `layer.CGColor` 都是快照，必须挂
  `DSView.themeStyle` 或监听 `AppearanceManager.didChangeNotification` 重设。
- `ui-ux-pro-max-skill` 无 AppKit stack，`--design-system` 是 Web 落地页模板，**不要硬套**；
  只用 `pro-rules.md` 明暗对比 / token 规则与 `--domain ux|color` 检索。

## 5. 菜单 / 快捷键 / 窗口（K-041 之后）
- 菜单唯一真源 `DurnMenuActions.makeMenu`；两个一级父菜单「插件管理…」「数据与个性化」，
  17 个功能收到下一级，各带 `Ctrl+Option+字母`（真源 `DurnFunctionShortcuts.swift`）。
  每个配置项在整棵菜单树只出现一次。
- **所有诊断/单测查功能菜单项必须递归子菜单**：只查 `menu.items.first` 会假阴性。
  11-28 已修 `DurnClipboardHistoryDiagnostics` / `DurnTextAssistDiagnostics` /
  `DurnHotKeyDiagnostics` 与 3 个单测。`menuCarriesKeys` 的口径是「17 个功能项的
  keyEquivalent + modifier + action 与真源逐项对齐」，不是找 `Ctrl+A` 文字；
  四个输入态业务热键由设置窗口展示（`windowCarriesKeys`）。
- 窗口统一 `DurnWindowPresentation`；`hidesOnDeactivate=true` + `NSApp.activate` 会让
  输入法进程窗口被隐藏（「点击没反应」根因）。composer 语音模式才 `canBecomeKey=true`。
- 插件开关必须注入 `DurnPluginRegistry.runtimeState`（**强引用**），只写偏好位是假实现。
- `-`/`=` 只在事件层映射 up/down；PageUp/PageDown 才真翻页。
- **IMK 菜单点击的唯一真实入口是 `IMKInputController.doCommand(by:command:)`，
  不是 NSMenuItem.target/action**（K-042 实机根因）。系统把点击转成 selector +
  命令字典，父类默认只在 controller **self** 上找 selector；动作真源是
  `DurnMenuActions.shared`，必须在 `DurnInputController` override 并交给
  `DurnIMKMenuCommandRouter.handle`，且把 `kIMKCommandMenuItemName` 的 NSMenuItem
  作为 sender 传回（payload 全靠 representedObject）。未知 selector 交回 super。
  **任何菜单动作诊断都不许直接 `NSApp.sendAction` 绕过这条路径**——那会
  「全绿但实机点击静默失效」（K-040/K-041 曾因此误判为旧包 / 窗口隐藏）。
  `test-settings.sh` 有 `override func doCommand` 静态门禁与 5 个 imkMenu 字段。
- 事件日志唯一写法：POSIX `O_APPEND` 单次 write；禁止 `FileHandle(seekToEnd)`
  并发写（会产生 `sion` / ` session` 撕裂行，取证不可靠）。诊断里「点菜单→读回」
  必须先把隔离域设成**与目标不同**的基线，否则断言恒真（K-042 修过的假阳性）。

## 6. 发布 / 签名 / 公证（2026-11-28 实跑更新）
- 版本唯一真源 `scripts/VERSION`（当前 **0.1.0**）；改版本只走 `bump-version.sh X.Y.Z`。
  `sync-version.sh` 的 PlistBuddy `Set` 会重排 plist 并丢注释，跑完要还原模板。
- 凭据只放 `scripts/release/.env` / `.notarize.env`（gitignore + **chmod 600**）；
  `check-config.sh` 只输出键名，绝不打印值、不写进日志/报告/Swift 常量。
  `spctl` 输出里的 Team ID / 证书名是公开字段，不算泄露；Apple ID 与专用密码不得入日志。
- 顺序不可改：app 签名 → app 公证 staple → `DURN_REUSE_APP=1` 打 pkg → pkg 签名 →
  pkg 公证 → zip → appcast。重建 app 会用 ad-hoc 覆盖 ticket。
- `notarytool submit --wait` 退出 0 不代表通过，必须解析 `status: Accepted`；
  调试一律 `--preflight`，不拿真实凭据试探提交（K-024）。
- **本机只有 `Developer ID Application: chunfeng zhang (YHR6R2GD5V)`，
  两个 keychain 里都没有 Developer ID Installer 证书** → pkg 无法签名/公证。
  `sign.sh --app` 已改为只校验 app 身份（钥匙串命中 fail-fast），不被 pkg 身份缺失阻断；
  `check-config.sh --strict` 仍要求两者齐备。补齐证书后只需
  `sign.sh --pkg` + `notarize.sh --pkg` + `make-appcast.sh`，**不要重建 app**。
- 产物必须 universal（arm64+x86_64）；zip 名由 `durn_arch_label()` 从实际 Mach-O 推断，
  绝不用 `uname -m`。`DURN_UPDATE_FEED_URL` / `DURN_DOWNLOAD_BASE_URL` 未配置时
  appcast 的 url 为空；客户端只发一个 HTTPS GET、不上传数据、不自动下载安装。
- pkg payload 里的 `._*` 是 pkgbuild 对 xattr 的 AppleDouble 编码，磁盘上没有这些文件、
  安装也不会落成可见垃圾；app 已通过公证即非致命。若要消除，把图标复制改 `cp -X`
  后需重新签名 + 重新公证（不要为这点额外消耗一次真实提交）。

## 7. 门禁 / 清理
- `test-all.sh` = **19 步**（历史文件里 9/10/11/12/13 步的说法全部作废）；
  11-28 基线：331 passed / 0 failed、11/11 重放、4 个 universal 二进制。
- `Codable` 对 nil Optional 省略键，门禁别 grep `"x": null`；`JSONEncoder` 把 `/` 写成
  `\/`，含斜杠断言用 Python 解析或只锁前缀；BSD grep 用 `-E` 不用 `\|`，
  含 `+` 的热键名用 `grep -F`。
- 清理用 `/usr/bin/trash`（可逆）；只清明确可再生项。交付物 / `durn-base.ddb` /
  `vendor/lexicons` / `dist/icons` / 被 reports 引用的 PNG / `.workbuddy/` 一律保留。
  项目根 `.DS_Store` 被 git 跟踪，删会产生待提交删除。trash 只移进废纸篓，
  **真正释放空间需用户自行清空废纸篓**。
- 沙箱会拦截 `~/Library/Rime/...` 与 `~/Library/Application Support/Durn/...` 的删除，
  表现为 stderr 噪声，不影响门禁 RC。

## 8. 模块指针（细节见对应 K 编号报告）
- K-032 剪贴板：Perch `d3265bc` 真源，maintree+chunk 两表、LIKE 非 FTS、默认不自动采集、
  自我复制三层去重、敏感类型不入库、发送复用 `LocalSyncCoordinator`。
- K-031 隔空传送：复用 `Sources/DurnSync/`，两窗口共用一个 coordinator；
  6 位码 `DurnAirTransferCodeStore`（300s 单次消费）；设备名不编造、坐标不获取。
- K-034 截图/翻译/录屏：socorin 真源 `NguyenDuyKy/socorin`，只移植算法层；
  三通道失败如实 `status+detail` 绝不回填原文；`llmTimeoutSeconds=90`；
  `screencapture -v` 先写系统 ScreenRecordings 再移动，必须 `recoverRecording()` 复制兜底。
- K-035 快速翻译：系统翻译唯一入口 `Translation.framework`；Carbon 注册成功 ≠ 回调生效
  （只报 `registered`，`callbackVerified` 需实机物理按键）；Ollama 走 `/api/chat + think:false`。
- K-036 AI 配置：唯一真源 `~/Library/Application Support/Durn/ai-config.json`(0600)，
  32 个预设（不是 33），`find` 比 id/title/aliases；诊断只连 `127.0.0.1:11434`。
- K-030 语音：只用 on-device `SFSpeechRecognizer` 或本机离线模型，不伪造转写/总结；
  本地 ASR 兜底可插拔不随包；`DurnASRParameters` 是后处理参数唯一真源。
- K-033 提示词：正文真源唯一 `Candidate.commitText`；`content.primary` 绝不能改全文；
  内置清单由 `gen-snippet-builtins.py` 生成，禁止手改。
