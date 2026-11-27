# durn 项目长期约定

## 输入法 bundle ID 的硬性规则（勿再违反）

`CFBundleIdentifier` 必须包含一个**非末段**的 `.inputmethod.` 子域，例如 `com.durn.inputmethod.durn`。
`com.durn.ime`、`com.qidu.durn`、`com.durn.inputmethod`、`com.durn.ime.inputmethod` 都不合规 ——
HIToolbox 不会把它们登记为键盘输入法，`TISCreateInputSourceList(..., true)` 永远枚举不到，
无论 pkg、签名、postinstall、`open`、注销重登怎么改都没用。

依据：苹果 `Carbon/HIToolbox/TextInputSources.h` 的 InputSourceID 构造规则，以及本机 21 轮安装实验
（全部 FOUND/ABSENT 结果由这一条规则统一解释）。详见 `reports/INSTALL_MECHANISM.md` §22。

`scripts/install-dev.sh --verify` 已内置该合规检查与「同 ID 双份」检测，回归时先看它的诊断输出，
不要再从签名 / LaunchServices 0x86 / postinstall / plist 形态重新猜根因。

## 图标只能用 readme 声明的原设计图（用户明确纠正，勿再自绘）

`docs/readme.txt:18-20` 声明了两张原始素材：`docs/启椟Durn.png` 与 `docs/启椟Durn icon.png`
（都是 1536×1536 白底、黑色卷轴 + 白色书法「启」字 + 右下 AI 水印）。**禁止用代码重画 logo**；
`scripts/make-icons.swift` 只允许做「自动检测黑色主体 bbox → 裁切正方形 → 缩放 → 白底/白字转 alpha」，
输出 18×18pt 透明底单色模板 `DurnMenuIcon.pdf`（tsInputMethodIconFileKey）与 `Durn.icns`。

两个坑：① 1536×1536 白底原图直接给 HIToolbox 会按原尺寸绘制，盖住菜单栏与输入源列表；
② CGContext 的 PDF 后端会把 `context.clear()` 写成 `0 0 18 18 re f` 整页实心填充 ——
菜单 PDF 里绝对不能调用 clear，PDF 页面默认透明，直接 draw 带 alpha 的位图即可。

**第三个坑（用户 2026-11-26 纠正「图标截图角度错了」）：裁切出的图形必须再做一次
垂直翻转 180°（上下翻面），否则「启」字是倒立的**。根因不是裁切算法，而是
`image(from:)` 用 `CGContext(data:)` 直接 `makeImage()`：该上下文默认原点在左下角，
而 `Bitmap.bytes` 是左上角原点，行序被解释反，净效果等于把设计图上下翻了一面
（圆轴从「右上+左下」变成「左上+右下」）。`make-icons.swift` 里的
`flippedVertically()` 在像素层面反转行序修掉它；**改 CTM 变换无效**，因为
`makeImage()` 只打包已有像素、变换只影响后续 `draw`。判定正立的可视标准：
白色「启」字顶部那个月牙点在上方、下方是口形，卷轴圆轴在右上与左下。

## 设计系统 / 主题

颜色只在 `Sources/DurnInputService/DurnDesignSystem.swift`（DS）里硬编码，其余 UI 消费语义 token；
三态外观 = `DurnSettings.appearanceMode` + `AppearanceManager`（同步 NSApp.appearance、监听
`AppleInterfaceThemeChangedNotification`、广播重绘）。layer 的 CGColor 是 NSColor 快照，主题变化必须重设。

## 中文引擎必须是自有内核（用户明确要求，勿再退回 librime）

`DurnSettings.chineseEngine` 默认 `.native`：`Sources/DurnEngineC/`（C++17 运行时）+
`tools/durn-dictc/`（Rust 构建期编译器，纯 std）产出 `durn-base.ddb`（DDB v1，mmap 零拷贝），
`DurnNativeEngine.swift` 只是薄封装。`RimeInputEngine` 仅保留为可选兼容路径。
**不要再拿 librime 能出候选当成 Durn 有输入引擎的证据**。

性能口径三层要分清，禁止混比：C ABI 单次查询（µs）、Swift 封装单次查询（µs，含桥接）、
整句会话（ms，含每键 process_key）。Rime `dict.yaml` 里 `...` 是 YAML 头结束符，
解析时不能 `break`；`durn-replay --bench` 的 JSON 报告是长期证据，见
`reports/PERFORMANCE_REPORT.md` 第三 / 四轮与 `reports/KNOWN_ISSUES.md` K-022 / K-023。

## 默认语料 = 三源合并（用户 2026-11-26 明确要求，覆盖旧约定）

用户要求开放语料生态 + 「Durn 一定有一个基础数据兜底」，把 squirrel /
hallelujahIM / rime-ice 的默认基础词库合并转换成 Durn 默认语料。
**本文件先前写的「不要随包分发第三方词库」已作废**，不要再据此把默认词库缩回 574 条。

- 清单 `assets/lexicon-sources.tsv`；定位 `scripts/fetch-lexicons.sh` →
  `vendor/lexicons/`（git 忽略，51MB 上游文本不进仓库，只交清单 + 转换脚本）；
  Rust `durn-dictc` 多源编译 → `dist/durn-base.ddb` 957,867 条 / 52.76 MB，
  逐源贡献 `dist/durn-base.sources.json`。tier 分层做 ln 词频归一化，
  上游量纲差 7 个数量级，直接合并会让单字权重碾压 Durn 自有 Prompt/缩写。
- `build-dict.sh` 默认 `DURN_LEXICON_TIER=2`；`=0` 才回到纯 Durn 自有 574 条
  （合规 / 体积兜底）；`=3` 并 tencent / 41448 / terra。
  `DURN_LEXICON_MANIFEST`、`DURN_EXTRA_LEXICON`、`ImportFormat.rime` 是用户导入三通道。
- **大词库索引是硬约束，不要退回全表遍历**：简拼用排序 `string_view` 数组 +
  `lower_bound` 前缀区间；DDB 自带有序，启动跳过全量 sort；精确组限流 8 条；
  1~3 字母短前缀建「全库高频 top-24」索引（否则 `ni` 的预算全耗在 `nia*`、
  漏掉 `nihao→你好`）。评分 `log10(freq)*0.0085+clamp(0.06)`，旧系数在
  1k~10M 新词频区间会把所有候选撞到上限。
- **GPL-3.0**：随包分发触发 copyleft 义务。已随包放 `LEXICON-SOURCES.md` /
  `GPL-3.0.txt` / `durn-base.sources.json`，但**许可证结论仍需法务确认**；
  当前 pkg 是 ad-hoc 未签名的开发评估产物，不要对外分发。
- hallelujahIM 的中文数据与 squirrel 同源（luna_pinyin + essay），别重复计数；
  它的 `cedict.json`（CC BY-SA 4.0）是中英释义，本轮 `raw.githubusercontent.com`
  超时未纳入，`EnglishGlossary` 已留 `english-glossary.json` 自动合并通道。

## 发布 / 版本 / 公证（参考 DAGit，2026-11-26 起）

- 版本唯一真源 `scripts/VERSION`；改版本只走 `scripts/bump-version.sh X.Y.Z`，
  它会同步 `packaging/Info.plist` 模板与生成文件
  `Sources/DurnProtocol/DurnReleaseConfig.swift`。**不要在各脚本里再各读 plist 版本**；
  动态 build number / commit / 发布 URL 只在 `build-app.sh` 注入 app 副本的 Info.plist。
- 所有签名/公证/发布参数只放 `scripts/release/.env`（gitignore、chmod 600），
  模板是 `env.example`；`check-config.sh` 只输出「已配置/缺失」，**绝不打印值**，
  也不要把 `APPLE_*` / `DURN_*` 凭据写进日志、报告或 Swift 常量。
- 公证顺序不可改：app 签名 → app 公证 staple → `DURN_REUSE_APP=1` 打 pkg →
  pkg 签名 → pkg 公证 → zip → appcast。重建 app 会用 ad-hoc 二进制覆盖 ticket。
- **`notarytool submit --wait` 退出 0 不代表公证通过**（可能 `status: Invalid`）。
  `notarize.sh` 必须解析日志确认 `status: Accepted`，且提交前检查 Developer ID 签名；
  调试一律用 `--preflight`，不要拿真实凭据做「试探性提交」（K-024 记录了一次 Invalid 事故）。
- 更新是 Local-first：只向 `DURN_UPDATE_FEED_URL` 发一个 HTTPS GET、不上传本机数据、
  不自动下载/安装；`DurnSettings.checkUpdatesOnLaunch` 默认 `false`。
  关于页社区固定 `https://haxitag.com/community/durn`，支持/反馈未配置时回退该页。

## 其它

- 安装验收只有一条确定路径：`sudo ./scripts/install-dev.sh` → 注销重登 → `--verify` PASS。
  `TISRegisterInputSource` 返回 0 不等于注册成功。
- 用户级 `~/Library/Input Methods` 也是苹果认可的安装目录；选系统级只是与上游 Squirrel / HallelujahIM 对齐。
- 实验脚本 `scripts/experiment-variants.sh`（K-020）已停用，不要再围绕它设计新轮次。

## 发布架构 / 兜底位 / 长度口径（K-025，2026-11-26 起）

- **产物必须是 universal binary（arm64 + x86_64）**。`scripts/lib.sh` 的 `DURN_ARCHS`
  默认已是 `arm64 x86_64`，本地调试才用 `DURN_ARCHS="$(uname -m)"`。
  `scripts/verify-universal.sh` 接在 build-app / package / test-all 第 6 步，
  缺任一 slice 直接 exit 1。zip 名由 `durn_arch_label()` 从实际 Mach-O 推断，
  **绝不用 `uname -m` 给产物命名**。苹果官方依据 `developer.apple.com/news/?id=w5ngl9k2`：
  macOS 26.4+ 对 Rosetta app 弹「需要更新 App」，27 是最后一版支持 Rosetta。
  输入法是被宿主进程加载的 bundle，缺 arm64 slice 比普通 App 更严重。
- **任何「兜底位」候选都必须低分**（当前 `priority 20 / score 0.35` + `raw-fallback` tag）。
  曾给原样 ASCII 兜底位 priority 84 / score 0.86，RankingEngine 算出 0.76 压过所有
  真实词库候选，一次打坏 5 条回归（点击调权改序 / 负反馈 / 上屏策略 /
  精确缩写自动上屏 / 英文补全）。`autoCommitExactShortcut` 判定要过滤兜底位。
- **组合串长度唯一真源** `ContinuousInputParameters.sharedMaxInputLength = 128`，
  与 C++ `kMaxCompositionLength`、C ABI `DURN_MAX_READING` 同源。
  不要再写 16 / 64 / 96 硬编码，长串会让纠错/模糊音「半截生效」。
- **Shift+D 与 Shift+字母大写的路由**：组合为空 → 上屏大写 D；组合非空且有右侧相关
  候选 → 进右侧焦点；其余 → 按中英混输继续。`→` 是稳定入口。
- 1~3 字母短前缀查询在 C++ 侧有「高频多字词保底 2 席位」，否则 `ni` 会被
  9 个 0.96 分同音单字把 `nihao→你好` 挤出 limit。
- librime 兼容判断是 **1.x ABI 基线比较**（`isCompatibleVersion`），不是版本字符串相等；
  本机 Squirrel 自带 1.16.0，旧写法会把兼容路径变成死路径。
- `scripts/release/*.env` 必须被 gitignore 且 chmod 600（含 `.notarize.env`），
  只检查键名、绝不打印或写进日志/报告。

## 提示词 / 常用语（K-033，2026-11-27 起）

- `test-all.sh` 现为 **10 步**（第 9 步 `test-snippets.sh`，第 10 步 universal）。
- 数据真源只有 `prompts` / `phrases` 两张 SQLite 表，**不要新建表或第二套数据文件**；
  rowID 格式 `kind:builtin.<code>` / `kind:user.<code>`，靠 `:builtin.` 判定内置，无 schema 迁移。
- **正文真源唯一**：`DurnProtocol/Candidate+Snippet.swift` 的 `Candidate.commitText`。
  `content.primary` 是候选栏显示名，**绝对不能改成模板全文**（去重键、点击调权、
  学单词模式、`CoreTests` 都依赖它）。`content.raw` 被拼音纠正 / DDB 编码复用，
  只有 `metadata.source == "personal_prompt_library"` 才能按 `context.template` 取全文。
  上屏 / 复制 / 预览 / 详情 / `InputSession.commit` / `ActionDispatcher` 必须全部走这一个真源。
- 内置清单由 `scripts/gen-snippet-builtins.py` 从 `assets/durn-base.tsv` 生成
  `DurnSnippetBuiltins.swift`（13 条、只取带 abbrev 的 prompt/phrase/sentence 行），
  `--check` 进门禁。**禁止手写或手改生成文件**。
- 内置项播种进 SQLite 只为补「中文标题召回」，triggerTerms 只放短标题；
  缩写 / 拼音由 DDB 独立召回，避免候选栏双份同义候选。内置项编辑 = 另存为自定义，
  删除真删，「恢复内置」只补缺失项。
- `IntentMatcher` 的 `record.name` 参与匹配（与 triggerTerms 取最高分），
  改这里必须同时跑 `CoreTests.intent_matcher_supports_exact_prefix_and_fuzzy`。
- 详情区全文区只在 `needsFullTextDetail` 时插入，普通中文词保持单行布局，
  否则 `--diagnose-panel` / `test-panel.sh` 的 `5→5 / 7→7` 门禁会破。
- 菜单唯一一级入口「提示词 / 常用语…」；两个「配置…Prompt…」是
  `DurnSettings` 模板字段（真实功能，不是提示词库），不要误删或合并。
- JSONEncoder 会把 `/` 写成 `\/`，BSD `grep -E` 的 `\/` 只匹配裸斜杠；
  门禁里断言含斜杠的字符串时只锁前缀（K-032、K-033 都踩过）。


## 真实性 / 证据链硬约束（K-026 ~ K-030，2026-11-26 起）

- 设置唯一真源是 `~/Library/Application Support/Durn/settings.json`（原子写），
  `UserDefaults(suiteName:)` 只是兼容镜像；跨 `--settings` 独立进程必须走
  `DistributedNotificationCenter` + `changeToken()` 文件轮询，不能只发进程内通知。
- 菜单只能有一个真源：`DurnMenuActions.makeMenu` + `NSMenuDelegate.menuNeedsUpdate`；
  每个配置项在整棵菜单树只出现一次；系统输入法菜单自带的项不要由 Durn 重复实现。
  设置窗口禁止用「打开时快照」整份写回，只写本次被点击的控件。
- **任何诊断截图都必须走 `DurnWindowCapture`**（像素级空白判定 + view-cache 兜底），
  报告输出 `screenshotSource`；`CGWindowListCreateImage` 会返回全透明白图，不能当证据。
- **验证脚本的退出码本身也是门禁**：EXIT trap 里绝不能用 `|| true` 覆盖 `$?`，
  必须 `trap 'code=$?; …; exit "$code"'`，否则脚本报错但 test-all 仍假 PASS。
- 录音笔 / 语音输入：只走系统 `SFSpeechRecognizer(on-device, zh-CN)` 或本机离线模型，
  **不启用在线识别、不伪造转写、不伪造 AI 总结**；音频与文本只存本机。
- 本地 ASR 兜底是**可插拔、不随包**（用户明确选择）：真实 `Process` 调 whisper.cpp CLI +
  `AVAudioConverter` 16kHz 重采样；缺 CLI/模型时必须显示「本地兜底未安装」，
  并附 `scripts/install-local-asr.sh`（随 app Resource 分发）。别把占位说成已验证。
- ASR 后处理参数唯一真源 `DurnASRParameters`（10/15/20/22 字、300ms、4 句分段）；
  YueliLibrary 移植的是纯算法层（清洗/合并/断句），**它的本地模型是 Android 专属、
  macOS 无法复用**；用户 10~15/20 字口径在 YueliLibrary 里不存在，别再据此推断。
  行业模型层（CT-Transformer / 标点预测 / VAD 声学）未落地，报告里必须与规则层分开写。
- composer 语音模式让 `canBecomeKey=true` 以支持编辑；普通候选窗永远 non-activating。
  回填 `NSTextView.string` 要用 `isProgrammaticUpdate` + 显式 `isEditingByUser`，
  不能用 firstResponder 判断（系统会自动把 NSTextView 设为 firstResponder）。

## 隔空传送 / 按键路由（K-031，2026-11-27 起）

- **`Sources/DurnSync/` 已是真实链路**（Bonjour NetService + POSIX TCP + MultipeerConnectivity
  + 接收端人工确认 + 审计）。隔空传送必须复用它，**不要再写第二套传输层或 mock 设备发现**；
  两个窗口共用 `DurnSettingsWindowController.shared.sharedSyncCoordinator()`，
  各自 `new LocalSyncCoordinator()` 会争抢同一 TCP 端口 / Bonjour 服务名。
- 设备名只能来自 `pairedDevices` / `discoveredPeers`，**绝不照抄参考图里的示例名**；
  空列表要写「未发现设备…不编造设备名」。地理位置只报系统授权状态，
  **不获取坐标、不用于识别设备、不上传**（项目无云端服务 / 坐标库）。
- 6 位连接码真源 `DurnAirTransferCode` / `DurnAirTransferCodeStore`：
  `ttlSeconds=300`、单次消费、错误摘要不误伤正确码、只传 `DeviceCode.digest` 摘要、
  原子写在 `~/Library/Application Support/Durn/sync/air-transfer-code.json`。
  `handlePairRequest` **必须同时**接受持久 `DURN-XXXX-XXXX` 摘要与临时连接码摘要，
  别把旧配对协议改死。
- `-` / `=` 只在**事件层**映射为 `up` / `down`，条件「候选池非空 + 面板可见」。
  `InputSession.handle(KeyInput(key:"-"))` 永远是标点，否则 `my-file.md` 与
  `InputBehaviorTests.punctuation_maps_symbols_and_hyphen_in_url` 会坏。
  事件层全路由抽成 `DurnInputController.keyInput(for: DurnKeyEventSnapshot)` 供单测驱动；
  PageUp/PageDown 才负责真翻页，Shift+- (`_`) / Option 组合不劫持。
- **插件开关不能只写偏好标志位**：`DurnPluginRegistry.runtimeState` 注入
  `DurnSyncPluginRuntimeState` 后，`sync` / `clipboard` / `airTransfer` 读写真实
  `SyncState.enabled`。`runtimeState` **必须强引用** —— weak 会让临时适配器立刻释放，
  又退回「点了没反应」的假实现。
- 诊断里 `Codable` 对 nil Optional 会**省略键**，门禁不要 grep `"xxx": null`，
  要输出显式布尔字段（如 `ssidNotRead`）。
- `test-all.sh` 现为 **9 步**（第 8 步是 `--diagnose-clipboard-history`）；新增 UI 功能
  要同时交「界面 1 + 界面 2」两张 `DurnWindowCapture` 真实取图，不要只交弹窗当全部证据。

## 剪贴板历史 = Perch 剪贴板历史（K-032，2026-11-27 起）

用户要求「完全复用 Perch 的列表 / 保存 / 搜索机制，Perch 其他功能不要」。
源码真源是 Perch 提交 `d3265bc`，**不是截图**。完整调研报告在会话工具结果
`chatcmpl-tool-81f3918a6a508610.txt`。

- **保留 `maintree + chunk` 两表**（含 `kind='clipboard'`、60s 聚合、4 个索引）。
  列表/保存/搜索 SQL 才能逐行等价复用；改成 flat 单表会破坏语义。
  只去掉 AI 打标的 `tag` / `item_tag`。
- 常量口径别混：`99` = `clipboardRecentLimit`（去重后列表上限，库里不删行）、
  `10` = `pageSize`（每屏）、`200` = 搜索上限、`800` = 行预览、`20` = 搜索预览、
  `5` = 过短清理、`60_000` = 聚合窗口、`3_000` = 自我复制窗口、`0.5s` = 轮询、
  `0.26s` = 输入即搜防抖。
- 搜索是 `LOWER(content) LIKE ? ESCAPE '\' OR LOWER(title)`，**不是 FTS**；
  `\` → `\\` → `%` → `\%` → `_` → `\_` 顺序不能换；搜索结果**不去重**，
  库里重复的 chunk 会在搜索页出现两行，这是真实状态不是 bug。
- **Perch 自带的测试在当前提交编不过**（仍调用已删除的
  `clipboardHistoryUpdatedMsDesc()` / `fetchClipboardHistoryPage(...)`）。
  不要声称「照搬 Perch 测试全绿」，Durn 的 `ClipboardHistoryTests.swift` 才是真源。
- 自我复制三层：采集层 3s pending、写入层 `performSelfCopy` 只更新
  `updated_at` / `last_copied_at`、列表层 `dedupeKey` 去重。缺一层历史就会自我增殖。
- 敏感剪贴板类型（Concealed / Transient / AutoGenerated / 1Password）绝不入库；
  附件删除必须校验 `images/` 前缀防路径穿越。
- 剪贴板数据只在 `~/Library/Application Support/Durn/clipboard-history/`；
  默认**不自动采集**，首次打开窗口才授权 0.5s 轮询，暂停选择写 `capture-config.json`，
  重开窗口不偷偷恢复。别把这点改回 Perch 的「启动即采集」。
- 「发送」必须复用 `LocalSyncCoordinator.sendText(_:scope:.clipboard)`；无配对设备时
  **如实回报失败**，绝不显示假成功。「上屏」走 `DurnRecorderActions.sendTextNotification`。
- 全部代码在 `Sources/DurnInputService/`，该模块已依赖 DurnStorage + AppKit，
  **不要为此新增 SwiftPM target**。

## K-034 截图 / 翻译 / 录屏长期约定（2026-11-27 起）

- socorin 是 Apache-2.0 真开源，但 `huystr/socorin` 已 404，真源是
  `NguyenDuyKy/socorin`。`vendor/socorin` 只作上游依据，**不要随包嵌入
  Tauri / Rust / WebView helper**；`share.rs` / `update.rs` / updater 插件 /
  `socorin.com` 域名白名单**一律不移植**。随包必须带
  `assets/third-party/socorin-APACHE-2.0.txt` 与 `socorin-NOTICE.txt`。
- `test-all.sh` 现为 **11 步**；K-034 代码全在 `Sources/DurnInputService/`，不新增 target。
- 部署目标仍是 macOS 12.0：`Locale.Language` 只能在 `#available(macOS 15/26)`
  分支内构造；`Translation` / `FoundationModels` 已由 `otool -L` 确认 weak link，
  不要去掉 availability 分级。
- 诊断 `probe` 必须 `@MainActor` + 全异步：普通 `Task {}` 会让 `NSWindow` 崩，
  主线程 semaphore 等 MainActor 会死锁。
- 窗口页面容器用**非翻转**坐标系（y 从底部算），只有图像画布 flipped；
  否则标题会跑到按钮下方、预览标题跑到图片下方（K-028 同款坑）。
- 导出标注**不能**复用 `store()`（会清空标注列表与译文），必须另存 PNG 保留编辑态。
- `DurnCaptureConfig.llmTimeoutSeconds = 90`：本机 qwen3.5 思考型实测 31s，
  不要改回 30 把真实成功误判成超时。
- `screencapture -v` 在 macOS 26 先写系统
  `~/Library/Group Containers/group.com.apple.screencapture/ScreenRecordings/`
  再移动到目标路径；必须捕获真实 stdout/stderr，并用 `recoverRecording()`
  **复制**本次 MOV 兜底，不要只报「没有文件」。
- 三通道失败一律如实 `status + detail`（`languagePackMissing` /
  `deviceNotEligible` / `requestFailed`），**绝不回填原文或伪造译文**；
  LLM API Key 写 0600，`safeSummary` 不泄密，诊断用真实 JSON 自检密钥未泄漏。
- 菜单唯一一级入口「截图 / 翻译 / 录屏…」；`screenshot` / `screenRecording`
  插件标 `requiresSetup` + `.screenCapture`，**不要在插件清单里放点了没效果的假开关**。

## K-035 快速翻译（2026-11-27 起）

- **系统「默认自带翻译」真源**：`pbs -dump_pboard` 与 `/System/Library/Services/`
  都没有翻译服务，唯一可编程入口是 Apple `Translation.framework`。
  `Ctrl+S` 只走 `appleTranslate`，语言包未装就如实 `languagePackMissing`，
  **绝不拿 LLM 译文冒充系统翻译**；`Ctrl+1` 才按 OCR → Apple → LLM 三级兜底。
- **Carbon 热键注册成功 ≠ 生效**：合成 `CGEvent` 会投递给前台应用，自动化进程
  `FIRED_IDS=[]`；报告必须把 `registered` 与 `callbackVerified` 分开，
  后者只能由实机物理按键验收，不要写「已验证」。
- **`Ctrl+S` 是保存键**：默认只全局注册 `Ctrl+1`；`Ctrl+S` 走 IMK 通道且只有
  AX 选中文字或剪贴板 `changeCount` 变化才消费，否则 `passThrough`。
  Carbon 是系统级消费、无法放行，全局 Ctrl+S 必须由用户显式开启并知情。
- **Ollama 默认端点必须走原生 `/api/chat` + `think:false`**（0.85s）：
  `/v1/chat/completions` 会忽略 `think:false`，思考型 qwen3.5 100s 超时且
  `content` 为空。其它 OpenAI 兼容端点保持标准 `/v1/chat/completions`。
- 诊断里「截图落盘」必须写隔离 root，不能污染用户
  `~/Library/Application Support/Durn/capture/`；`NSButton.tag` 默认值不是 0，
  统计设置开关要用已登记实例判断，不能用 `tag != 0`（否则按钮清单混入开关）。
- `grep -E` 里 `Ctrl+S` / `Ctrl+1` 的 `+` 是量词，校验含热键名的标题改用 `grep -F`。
- `test-all.sh` 现为 **12 步**；`scripts/lib.sh` 的测试二进制要链 `-framework Carbon`。

## K-036 统一 AI 配置（2026-11-27 起）

- **唯一真源** `~/Library/Application Support/Durn/ai-config.json`（0600）+
  `DurnAIConfiguration`。K-034 三通道、K-035 快速翻译、K-036 配置窗口全部读它；
  `DurnLLMConfigStore` 只是投影代理（生产走统一真源，隔离诊断仍写旧
  `capture/llm-config.json`，别把兼容层删掉，否则 K-034 门禁与用户数据都会坏）。
  保存后必须发 `DurnAIConfigActions.didChangeNotification`，`DurnCaptureCenter` 已监听。
- 32 个厂商预设（5 本地 / 27 远程）与 DocCraft `kVendors` 对齐；**不要用 33**。
  `DurnAIVendorCatalog.find` 必须同时比 `id / title / aliases`——只比 id+别名时
  用户输入「智谱」会选不中厂商，这是单测真实抓到的 bug。
- `base → chatURL / modelsURL` 有 `/v1`、阅粒官方 `/completions` 特例；
  Anthropic 原生 `/v1/messages` 不是 OpenAI chat，必须如实提示不能直连。
- 本机 Ollama 统一走 `DurnAIRequestStyle.ollamaNative`：`/api/chat + think:false`、
  `/api/tags`；其它端点标准 `/v1/chat/completions`。
- 响应解析只取可见答案，`reasoning_content / reasoning / thinking` 绝不当译文；
  `safeSummary` 与完整诊断 JSON 都不得出现密钥明文（`keyNotInReport` 门禁）。
- 诊断**只连 `127.0.0.1:11434`**，不向远程厂商发请求、不上传内容；
  因此「32 个厂商已联通」是假话，只能说本机 Ollama 真 HTTP 200。
- `JSONEncoder` 会把 URL 的 `/` 写成 `\/`，shell 门禁里校验完整 URL
  必须用 Python 解析 JSON 后精确比对，不能整串 `grep`。
- `test-all.sh` 现为 **13 步**；`scripts/test-ai.sh` 是 AI 配置门禁。

## UI 文案铁律（用户 2026-11-18 / 11-27 两次重申，跨界面通用）

- **一个提示只讲一个目标**：只写「当前状态会得到什么」，不写策略、原理、默认值、
  版本沿革、功能全景。禁止多头目标文案。
- **开关两态文案必须分离**：hint 由开关值驱动；开启态写开启后的效果，关闭态写关闭后的
  效果，**禁止一段文字混写两态**。删掉「默认开启：」「关闭后…」这类条件句。
- **禁止前后版本参照**：不写「回到旧版 / 相比之前 / 新版」，用户不知道也不需要知道旧版。
- **禁止黑话**：含行业术语与协作内部黑话（「思考折叠」「工具账本」「过程串联」
  「最终回答置尾」）。用「按先后顺序」「每一步」「回答在最后」「收起」这类用户语言。
- **不超范围提示**：交互引导（如「可展开细节」）放到控件就近处，不塞进设置项说明；
  非必要说明一律不显示；禁止大段教化式长文本。
- **label 锚点**：简短清晰无歧义，去掉「模式 / 开关 / 是否」等冗余后缀；与界面其他位置
  对同一功能的称呼保持一致，避免内涵外延冲突。
- **文案必须与真实 UI 状态一致**：关闭态若仍显示折叠思考与工具记录，就不能写
  「只显示回答」，否则又是一句假提示（同「不要假实现」）。

## 设计系统 / 三态外观新约定（K-043，2026-11-28 起）

- **原始色值唯一真源仍是 `Sources/DurnInputService/DurnDesignSystem.swift`**：
  `DS.Palette.*` 不得出现在 DS 文件之外。截图标注与框选叠层画在任意截图上、并随 PNG
  导出，颜色**不能跟随主题**，统一走 `DS.ExportInk`（stroke / highlight / labelText /
  labelBackground / outline / scrim / hintText）。app UI 一律 `DS.current.*`；承载信息的
  图形用 `theme.teal`（浅色取 `tealGraphicLight`；#0ABAB5 在白底只有 2.41:1，不达 3:1）。
- `Theme.contrastPairs` 现为 **27 对全矩阵**（双主题，含 surfaceAlt / 三种语义浅底 /
  onWarning / 图形色 / 边界色）；不要再缩回 10 对。`scripts/test-design-system.sh`
  从 Swift 源码解析色板后由独立 Python WCAG 复算，是交叉验证，不是第二套色值真源。
- `test-all.sh` 现为 **19 步**（第 18 步设计系统门禁，第 19 步 universal）。
- 主题切换后 `contentTintColor` / `textColor` / `layer.CGColor` 都是快照：新 UI 必须挂
  `DSView.themeStyle` 或监听 `AppearanceManager.didChangeNotification` 重设；只在 build
  时取一次 `DS.current` 不算三态生效。
- 本项目是 **AppKit + SwiftPM**，`ui-ux-pro-max-skill` 没有 AppKit stack；它的
  `--design-system` 输出是 Web 落地页模板，**不要套到输入法**。可用的是
  `references/pro-rules.md` 明暗对比 / token 规则与 `--domain ux|color` 检索结果。
