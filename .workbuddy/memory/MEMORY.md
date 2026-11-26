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
