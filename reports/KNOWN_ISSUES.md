# Known Issues & Blockers — 第二轮

- 日期：2026-11-24
- 原则：无法自动验证的系统行为不标记为通过；每项给出最小必要操作。
- 本轮变化：Rime 会话已接入并有真实会话证据；候选横向详情、中英切换快捷键已实现并测试；K-001/K-006 仍需用户在本机操作。

## P0 阻塞项

### K-001 输入法未出现在系统输入法列表 → 未解决（上一轮结论已撤回）

- **现象**：用户在自有终端重跑 `build-app.sh` + `install-dev.sh`，输出 `TISRegisterInputSource status=0`、`installed`，
  但仍打印 `NOT_FOUND com.durn.inputmethod.zh`；重启后「系统设置 → 键盘 → 输入法」仍看不到「启椟 Durn」。
- **撤回上一轮结论**：上一轮把「顶层 `TISInputSourceID` 与 mode ID 重复」当作唯一根因并宣称已修复，属于过早下结论。
  删除该键本身无害，但**没有证据表明它与现象存在因果关系**（删键后用户复验仍失败）。
- **本轮可观测证据（2026-11-25）**：
  1. **探针本身误报**：`TISRegisterInputSource` 返回 `0` 后，同一进程枚举仍只有 10（`includeAllInstalled=false`）/259（`true`）个源；
     用**已知可用**的 Squirrel.app 改写成 `com.durn.probe`（含 mode ID、连接名）后重签，同样返回 `0` 且枚举不到。
     → 该 API 返回值与紧随其后的枚举**不能**判定 bundle 是否有效；安装脚本此前打印的 `NOT_FOUND` 属于误报。
  2. **TIS 列表是登录时快照**：注册一个有效 bundle 后总数不变（10/259），不会因新写入的 bundle 即时刷新。
  3. **干净复验（用户沙箱外，2026-11-25）**：安装时刻 `06:05:41`，登录/开机 `06:06:39`（扫描晚于安装），
     `--verify` 仍输出 `NOT_FOUND com.durn.inputmethod.zh` 并 `FAIL`。
     → 探针误报已被排除：Durn 在登录扫描时**确实没有被 HIToolbox 接受**。
  4. **bundle 静态项均正常**：Mach-O x86_64、链接 `InputMethodKit 506`、`@objc(DurnInputController)` 导出
     `_OBJC_CLASS_$_DurnInputController`（可被 `NSClassFromString` 解析）、plist 16 键且 `plutil -lint` 通过、
     无任何扩展属性（无 quarantine）、ad-hoc 签名且 `codesign --verify --strict` 通过。
  5. **没有 HIToolbox/imklaunchagent 的拒绝或崩溃日志**（用 `/usr/bin/log` 查询，此前用被 shell 内建劫持的 `log` 得到空结果不可信）；
     仅有 `imklaunchagent: Refusing connection name ... NO Endpoint`，其出现时刻与“直接启动二进制 / 运行注册探针”吻合，
     是「该 bundle 尚未成为已注册输入源」的**结果**，不是原因。
  6. **LaunchServices**：同一 bundle ID 有 5 条记录（`dist/`、`dist/pkgroot/`、沙箱缓存、真实安装）；
     真实安装为 `launch-disabled(0x86)`，而 `/Library/Input Methods` 下可用的 Squirrel(0x04)、WeType(0x06) 无此标志。
     清掉重复记录后该标志仍在，故它**不是**已证实的根因；重复记录本身仍会被清理。
- **已排除（有证据）**：架构不匹配、复制过程损坏、quarantine、Gatekeeper/ad-hoc 签名（Squirrel 签名已损坏仍正常工作）、
  控制器类名不可解析、顶层 `TISInputSourceID` 重复（删后仍失败）。
- **2026-11-25 源码对照结论（详见 `reports/INSTALL_MECHANISM.md`）**：
  - Squirrel 与 HallelujahIM **都通过 pkg 安装到 `/Library/Input Methods`**；HallelujahIM 的 postinstall 还会主动
    `rm -rf ~/Library/Input Methods/hallelujah.app`（注释称其为 stale per-user copy）。
  - 两者都在 postinstall 里以登录用户身份完成 TIS 注册/启用/选中（Hallelujah 用 `launchctl asuser`，
    并注明 plain `sudo -u` 在用户 Aqua 会话外执行会让 TIS 变更不持久）。
  - 本机 `pkgutil --pkgs` 能查到两者的安装回执；Durn 的用户级 `ditto` 安装没有回执。
  - 本机 `lsregister -dump`：Squirrel `0x04`、WeType `0x06`，Durn 用户级安装为 **`launch-disabled(0x86)`**；
    `lsregister -f` 不能清除；**「成功 `open` 后变为 `0x06`」已降级为未证实**（至少一次来自
    `ls_flags` 子串误匹配，见 `INSTALL_MECHANISM.md` §15.3）。
  - ~~`lsd` 日志记录 `Failed to register <private> trusted: -67062`~~ —— **该归因已撤回**（2026-11-25 08:05 复查）：
    这条日志的进程是 `XProtectRemediatorMRTv3`，不是 `lsd`；`lsd` 对 Durn 的记录是
    `_LSServerRegisterItemInfo result = 0`。详见 `INSTALL_MECHANISM.md` §12.3。
  - 反例：本机 Squirrel 是 ad-hoc 且 `spctl` 报 sealed resource 缺失，仍正常工作 → 签名/公证不是本机注册的必要条件。
- **2026-11-25 08:00-08:30 新增证据（详见 `INSTALL_MECHANISM.md` §12）**：
  - **时间线**：安装 07:48:34，开机/登录 07:49:05 —— 登录扫描晚于安装 31 秒，故「扫描时 bundle 还没装好」不再成立；
  - **签名对照**：Durn 深校验**通过**、Squirrel 深校验**失败**（sealed resource 缺失）却可用、WeType 为 Developer ID；
    → 签名完整度与是否出现在列表**无相关性**；
  - **LaunchServices**：Installer 在 07:48:31 注册成功（`result = 0`），但用户域里该记录直到 08:01 被我们强制
    `lsregister -f` 才出现，且带 `launch-disabled`；
  - **HallelujahIM 无法在本机构建**：`xcodebuild` / `ibtool` 都要求完整 Xcode（本机只有 CLT），并依赖 CocoaPods、nib、librime 预编译包。
- **2026-11-25 09:18 新增证据（第四轮，详见 `INSTALL_MECHANISM.md` §14）**：
  - 五个 bundle（正式 Durn + 4 个变体）安装落地：存在、ID 匹配、可执行文件与严格签名校验通过、
    回执齐全（`install-time` 09:17:52 / 09:18:12），install.log 有 `Installed` 与 `Registered bundle … for uid 0`；
  - 登录 09:19 晚于安装 09:18:13 →「扫描时还没装好」再次被排除；
  - 正式 pkg 的 postinstall 以登录用户 `open` 一次：`open` 前无 LS 记录，`open` 后仍是
    `has-display-name + ui-element + launch-disabled (0x86)` → **「干净重装 + open」不足以清除该标志**；
  - 四个变体 ID 全部 `exact-id=no`，且与第三轮同形态不同结果 → 差异只能落在安装流程/环境
    （P1 对活路径 `lsregister -u`、P2 HIToolbox 改写、P3 正式 pkg 后装，见 §14.5）。
- **2026-11-25 09:53 第五轮证据（详见 `INSTALL_MECHANISM.md` §15）**：
  - postinstall 的 `open` 实测 `exit=1`、错误 `-600 procNotFound`，`pgrep` 有 pid 后被 `killall`
    → 「用 open 清 `0x86`」这条路不可用（I13 升级为事实，I16 新增）；
  - 改用**精确路径**读 LS 后，正式 `Durn.app` 的真实记录仍是 `0x86`；此前的 `0x06` 是
    `ls_flags` 子串命中了沙箱/临时路径记录 → 「成功 open 清成 `0x06`」撤回为未证实；
  - 09:55 登录扫描：`DurnHim` `exact-id=yes`（无精确路径 LS 记录），
    `DurnProbeLegacy/Modern/Binary` 全部 ABSENT，`Durn`（`0x86`）ABSENT
    → 身份字符串是当前最强候选；plist 形态与二进制实现已被这对同内容变体排除。
- **推断（未证实）**：HIToolbox 登录扫描会跳过 LaunchServices 标记为 `launch-disabled` 的 bundle；
  pkg 安装会让 Installer 把 bundle bless/trust，从而不产生该标志（I1/I2，见 INSTALL_MECHANISM.md 第 7 节）。
- **本轮修复（改为与上游一致的交付形态）**：
  - 新增 `packaging/scripts/postinstall` 与 `packaging/Distribution`（`RequireLogout`）；
  - `scripts/build-pkg.sh` 改为 component pkg（`--scripts`、`--install-location "/Library/Input Methods"`）+ productbuild；
  - `Sources/DurnIMK/main.swift` 增加 `--register-input-source` / `--enable-input-source` / `--select-input-source`；
  - `scripts/install-dev.sh` 改为系统级 pkg 安装，并清理用户级旧副本；`--verify` 校验 `/Library/Input Methods` 与安装回执；
  - 删除已被否决的 `scripts/experiment-user-level.sh`。
- **用户需要做的（必须在沙箱外执行，代理未验证）**：改用 K-020 的一次性变体实验（见下），
  它同时回答「launch-disabled 是否是原因」「plist 形态是否是原因」「本机是否接受 ad-hoc 新装输入法」。
- **状态**：OPEN（真实缺失已由用户目视确认；第四轮全 ABSENT 已核实为「安装落地但未被接受」，
  不是安装失败；第五轮 `DurnHim` 复现 FOUND、探针仍 ABSENT，等待用户回传正式 `--verify` 后，
  按 `INSTALL_MECHANISM.md` §15.6 再分离身份字符串；不伪造为通过）。

### K-020 变体对照实验（第五轮：DurnHim 复现 FOUND，探针仍 ABSENT）

- **第五轮结果（事实，`INSTALL_MECHANISM.md` §15.5；代理侧同一登录会话试跑，
  正式记录仍以用户回传为准）**：`DurnHim` `exact-id=yes`（无精确路径 LS 记录）；
  `DurnProbeLegacy` / `DurnProbeModern` / `DurnProbeBinary` 全部 `exact-id=no`；
  `Durn`（`0x86`）ABSENT。→ 身份字符串（bundle id / 名称 / 连接名）是当前最强候选；
  plist 形态与二进制实现已被 `DurnHim` vs `DurnProbeLegacy` 这对同内容变体排除。
- **第五轮暴露的测量问题（事实，§15.3）**：postinstall 的 `after open = 0x06` 是 `ls_flags`
  子串匹配命中了沙箱临时路径记录；精确匹配下正式 `Durn.app` 仍是 `0x86`。
  `ls_flags`（脚本与 postinstall）已改为精确路径相等，并打印「另有 N 条路径不同的记录」。
- **第五轮暴露的流程问题（事实，§15.2）**：`--prepare` 只在 `dist/Durn.app` 不存在时构建，
  正式 pkg 带上 08:49 的 `Info.plist`，Durn 单格 mtime 断言把整轮中止。
  已改为每次重建 `Durn.app`；`--verify` 改为「全局前置条件才中止 + 逐项断言不中止」。

- **第四轮结果（事实，原文见 `INSTALL_MECHANISM.md` §14.1）**：五个 ID 全部 `exact-id=no`；
  Durn 与 DurnProbeFlagged 为 `0x86`，其余 `<no record>`。与第三轮（DurnHim、DurnTrusted 被接受）矛盾。
- **已核实安装落地（事实，§14.2）**：五个 bundle 真实存在、ID/可执行文件/签名/回执齐全；
  `install-time` 为 09:17:52（四个变体）与 09:18:12（Durn）；install.log 有
  `Installed "Durn 变体实验"`、`Installed "启椟 Durn 0.1.0"` 与 5 条 `Registered bundle … for uid 0`；
  postinstall 于 09:17:55 被执行；`who` 的 console 登录 09:19 晚于安装。
  → **不是「没装上」，也不是「登录扫描太早」**。
- **本轮新增硬结论（事实，§14.3）**：该次 postinstall 中，`open` 之前无 LS 记录，`open` 之后为
  `has-display-name + ui-element + launch-disabled (0x86)`；该次 pkg 未记录 `open` 退出码
  （`grep -c 'postinstall: open exit='` = 0），故退出码未知。
  → **「干净重装 + postinstall open 一次」并不能消除 `0x86`，正式安装形态本身没有解决 K-001。**
- **矛盾归因（§14.5）**：`DurnProbeLegacy` 与第三轮被接受的 `DurnHim` 是同一生成器、同一二进制、
  同一 20 键 plist；`DurnProbeModern` 与 `DurnTrusted` 同为现代形态 → 内容/plist/签名/ad-hoc 已排除。
  差异只能落在安装流程或环境。第四轮独有而第三轮没有的三项：**P1** 对仍在磁盘上的
  `/Library/Input Methods/*.app` 执行 `lsregister -u`；**P2** 改写 `com.apple.HIToolbox.plist`；
  **P3** 正式 pkg 在变体之后、同一会话内安装。
- **第五轮矩阵（`scripts/experiment-variants.sh`）**：
  | 格 | ID | 二进制 | plist | 与阳性对照的差异 |
  |---|---|---|---|---|
  | **DurnHim（阳性对照）** | `com.durn.inputmethod.him` | Durn | 传统 | —（第三轮实测被接受，原样复现） |
  | DurnProbeLegacy | `com.durn.probe.legacy` | Durn | 传统 | 只差 ID 字符串 |
  | DurnProbeModern | `com.durn.probe.modern` | Durn | 现代 | 差 plist 形态 + ID |
  | DurnProbeBinary | `com.durn.probe.binary` | 最小 IMK（类名 `DurnInputController`） | 传统 | 差二进制实现/链接 + ID |
  | Durn（正式 pkg） | `com.durn.inputmethod` | Durn | 现代 | postinstall `open` 一次 |
- **第五轮流程变化（只改两处）**：① `lsregister -u` 收窄为「只清磁盘上已不存在的路径」，
  对仍存在的路径打印 `keep` 并保留登记；② postinstall 增加 `open exit=` / stderr / `pgrep` 取证，
  写入 `/var/log/install.log` 与 `/Library/Input Methods/.durn-postinstall.log`。
  HIToolbox 改写与安装顺序保持不变，以便 P2/P3 仍可被观测。
- **`--verify` 前置断言（§14.7）**：bundle 存在、已装 bundle id 匹配、可执行文件、`codesign --verify --strict`、
  `pkgutil --pkg-info` 的 `version` 与 `install-time`、`Info.plist` mtime、postinstall 取证中的 `open exit=` 行；
  任一项失败即打印「安装未落地，或装的是旧构建」并 `exit 2`，**不输出任何变体判定**。
  时间基准用安装开始时刻（`.durn-variants-start`），避免变体比正式 pkg 早落盘导致的误判；
  登录时刻用 `who` + `LC_ALL=C date` 解析，早于安装则 `exit 3`（`INCONCLUSIVE`）。
- **判读（只认 `exact-id=yes`）**：
  - `DurnHim` FOUND / `DurnProbeLegacy` ABSENT → 与 plist、二进制无关，差异在 **ID 字符串**；
  - `DurnHim` FOUND / `DurnProbeLegacy` FOUND → 第四轮全 ABSENT 是**安装流程/环境**造成的（H1 成立）；
  - `DurnHim` ABSENT → **第三轮结果不可复现**（H3），转去比较两次安装的环境差异，不再改 bundle；
  - `Durn` FOUND → 正式安装形态可行，K-001 可关。
- **执行**：本轮安装已完成且登录（09:55）晚于安装（09:53:52），**不需要再注销**，直接重跑
  `./scripts/experiment-variants.sh --verify` 即可；下次换矩阵时再走 `--prepare` + 重登。
- **局限**：bundle ID 无法在两个并存变体间保持不变；若出现 `Legacy` 与 `Binary` 差异，
  剩余混杂是「ID 字符串 + 连接名」，需要在同一 ID 上换二进制再跑一轮才能定死。
  下一轮已设计两格分离身份字符串（`com.durn.inputmethod.foo` vs `com.durn.probe.him`，
  其余与 `DurnHim` 完全一致），见 §15.6。
- **状态**：OPEN（等待用户回传正式 `--verify` 输出；不伪造为通过）。

### K-006 多应用与焦点兼容未验证（需要用户操作）

- 无 TextEdit/Safari/Xcode/终端等真实应用回归。
- 已准备人工清单（见 `RELEASE_READINESS.md` E 节），必须启用 K-001 后才能执行。
- **状态**：BLOCKED（依赖 K-001）。

## 已解决（本轮）

### K-002 Rime 会话未接入 → 已解决

- **事实**：
  - Squirrel 0.16.2 自带 `/Library/Input Methods/Squirrel.app/Contents/Frameworks/librime.1.dylib`，`LC_ID_DYLIB` current_version = **1.8.5**（`RimeLibraryInspector` 实测）。
  - 从官方 `rime/librime` 1.8.5 tag 取回 `src/rime_api.h`，内置到 `vendor/rime/rime_api.h`（SHA256 见文件旁记录）。
  - `~/Library/Rime` 与 Squirrel `SharedSupport` 均存在，`rime_ice` 已部署（table/prism/reverse 齐全）。
- **实现**：
  - C 边界 `Sources/DurnRimeC/durn_rime_shim.c`：dlopen + `rime_get_api`，调用 `RimeSetup` **和** `RimeInitialize`。
  - 关键坑：1.8.5 的 `RimeSetup` 只初始化 deployer/日志；缺 `RimeInitialize` 时 `create_session` 恒返回 0（已由 C 调试程序复现并修复）。
  - `RimeInputEngine`：打开前校验库版本必须等于 1.8.5，否则拒绝会话；会话内增量喂键，前缀不匹配时重建会话；失败回退 `PinyinEngine`。
- **证据**：
  - `Engines.rime_engine_creates_real_session_and_queries_candidates`：`nihao → [你好, 👋, 拟好, 你, 尼]`；`zhongguo → [中国, 🇨🇳, 种过, 中过, 中果]`；增量 `n→ni→nihao` 结果一致。
  - `Session.rime_engine_session_commits_nihao`：空格上屏 `你好`。
  - bench：`rime_engine_query_ceshi` P50 0.046ms / P95 0.050ms；`rime_session_full_pinyin_11_chars_commit` P50 15.854ms / P95 17.650ms。
- **限制**：Rime 会话只覆盖 `rime_ice` 已部署且版本为 1.8.5 的机器；其他版本会被拒绝并回退全拼（K-016）。

### K-003 候选横向详情未渲染 → 已解决（待真实 GUI 验证）

- `InputSession` 在 `.expanded` 时输出 `CandidateDetail`；Tab 展开/收起，Esc 从详情退回候选列表且不丢组合文本。
- `CandidatePanel` 新增横向详情条：主候选、描述、类型/来源/语言/标签、可用动作。
- **证据**：`Session.tab_toggles_horizontal_candidate_detail`（含详情指向、动作非空、收起后 detail 为空、Esc 保留组合）。
- **剩余**：面板真实渲染需 K-001 后人工确认。

### K-005 中英切换快捷键未绑定 → 已解决

- 选定 **Option+Space**，避开 Control+Space（系统输入源切换）与 Command+Space（Spotlight）。
- 按键映射抽离为 `KeyEventMapper`，控制器只传 keyCode/characters/modifiers。
- **证据**：`KeyEvents.option_space_maps_to_session_mode_toggle`、`Session.option_space_toggles_chinese_english`；切换清空组合文本，再次切换回中文。
- **剩余**：真实应用中 Option+Space 是否被目标应用优先拦截，需 K-001 后人工回归。

### 新增：IMK 控制器曾被链接器丢弃 → 已修复

- **问题**：`durn-imk` 只有 54,640 字节，`nm` 中无 `DurnInputController`；IMKServer 靠 Info.plist 类名反射创建控制器，入口代码未引用该类，静态归档成员被 dead-strip。
- **影响**：即使系统启用输入法，也找不到控制器类，输入法实际不可用。
- **修复**：`Sources/DurnIMK/main.swift` 启动时输出 `DurnInputController.self`，形成真实引用。
- **证据**：修复后 `durn-imk` 1,156,480 字节；`nm` 中 `DurnInputController` 符号 6 个、`durn_rime_open` 1 个；`dist/Durn.app` 内二进制同检查通过。

## P1 功能缺口

### K-004 个人词库 / Prompt / Settings 无管理 UI

- 数据层、CLI、Intent 匹配已具备；用户无法在界面创建/编辑/删除。
- 最小操作：先实现只读列表 + 导入，再补编辑；所有写入走现有部署事务。

### K-007 Core Service 查询不包含全拼/Rime 引擎

- `candidate.query` 只查询存储 Provider；引擎在 Input Service 进程内。
- 影响：外部调用 Core Service 无法获得全拼/Rime 候选。
- 最小操作：明确协议边界；如需服务化引擎，增加 engine 字段与超时降级，禁止阻塞基础输入。

## P2 质量与限制

### K-008 FTS5 中文分词限制

- `unicode61` 将连续中文作为单个 token，`输入` 无法命中 `输入法`。
- 最小操作：评估 ICU/自建分词或为中文建立二元组索引；先补检索质量基准。

### K-009 导入无大小/行数上限

- 大文件可能造成内存与事务压力。
- 最小操作：增加文件大小、行数、字段长度上限与明确错误码。

### K-010 分发签名与公证缺失

- 当前 ad-hoc 签名、未签名 pkg。
- 最小操作：Developer ID Application/Installer 证书签名，`notarytool` 公证并 stapler。

### K-011 无应用图标

- `packaging/Info.plist` 未配置 `CFBundleIconFile`，仓库已有 `docs/启椟Durn.png`。
- 最小操作：生成 `.icns` 并加入 `Contents/Resources`，配置 Info.plist。

### K-012 无卸载/升级自动化

- 只有 `install-dev.sh`。
- 最小操作：增加 `uninstall-dev.sh`（仅删除 `~/Library/Input Methods/Durn.app`）与升级前备份说明。

### K-013 输入法进程内无 Core Service 健康检查

- IPC 客户端支持失败重连，但 IMK 未使用 IPC。
- 影响：当前不是缺陷；若后续引入 Core 查询，必须加超时与降级。

### K-014 自动化环境限制

- 本机无完整 Xcode，CLT 无 `XCTest` 与 SwiftPM `ManifestAPI`。
- 影响：`Package.swift` 未验证；测试依赖自建运行器。
- 最小操作：安装 Xcode 后执行 `swift build` / `swift test`，并与脚本结果对比。

### K-015 测试沙箱内 Rime 用户库写入被拒

- **证据**：单元测试 stderr 出现 `level_db.cc: Error opening db 'rime_ice' ... ~/Library/Rime/rime_ice.userdb/LOCK: Permission denied`。
- **影响**：候选查询与会话仍成功（本轮 47 项测试通过），但用户词频不会在沙箱内持久化；真实 Durn.app 不受此沙箱限制。
- **最小操作**：真实 app 验证时检查 `~/Library/Rime/rime_ice.userdb` 是否可写；若不可写，检查文件属主。

### K-016 librime 版本绑定 1.8.5

- `RimeLibraryInspector` 在 dlopen 前读取 `LC_ID_DYLIB`，版本不等于 1.8.5 时拒绝建立会话并回退全拼。
- 影响：可避免 ABI 崩溃，但升级 Squirrel/librime 后需同步更新 `vendor/rime/rime_api.h`。
- 最小操作：升级时同时替换头文件、更新 `RimeInputEngine.supportedAPIVersion`，跑 Rime 单元测试与 bench。

### K-017 自动化输入注入缺辅助功能权限

- **证据**（2026-11-25）：
  - `AXIsProcessTrusted() = false`，`CGPreflightPostEventAccess() = false`；
  - `osascript` 经 System Events 发送按键被拒：`“osascript”不允许发送按键 (1002)`；
  - `screencapture` 可用（可截图取证），但无法合成键盘事件。
- **影响**：无法自动完成 TextEdit/Safari 的按键回归；TIS 注册检查与截图仍可自动完成。
- **最小操作**：在「系统设置 → 隐私与安全性 → 辅助功能」为 Trae（或执行脚本的终端）授权；否则由用户人工执行按键回归并反馈结果。

### K-018 系统级 pkg 安装（首次失败已定位并修复，待用户重跑）

- **依据**：Squirrel / HallelujahIM 都安装到 `/Library/Input Methods`，且 pkg 会写入安装回执；
  Durn 的用户级 `ditto` 安装没有回执，LaunchServices 记录带 `launch-disabled`（详见 `reports/INSTALL_MECHANISM.md`）。
- **首次失败（2026-11-25 06:57，用户执行）**：`installer` 报
  “运行软件包 Durn-0.1.0-unsigned.pkg 的脚本时出错”（`PKInstallErrorDomain Code=112`）。
- **根因（`/var/log/install.log` 确认）**：
  `PackageKit: Library/Input Methods/Durn.app relocated to Users/rye/work/durn/dist/Durn-0.1.0/Durn.app`，
  随后 `./postinstall: postinstall: missing /Library/Input Methods/Durn.app/Contents/MacOS/Durn` 并 `exit 1`。
  即：pkg 未声明 `BundleIsRelocatable=false`，PackageKit 按 bundle ID 把 payload 重定位到工作区里的旧副本，
  `/Library` 下根本没有装出 app，postinstall 的存在性检查失败并放大了整个安装。
- **修复**：新增 `packaging/Durn-component.plist`（`BundleIsRelocatable=false`）并在 `build-pkg.sh` 用 `--component-plist` 传入。
  本地已核对包元数据：修复前 `<relocate><bundle id="com.durn.inputmethod"/></relocate>`，修复后 `<relocate/>`。
- **用户重跑（必须由用户在沙箱外执行，代理不代跑）**：
  ```bash
  cd /Users/rye/work/durn
  sudo rm -rf dist/Durn-0.1.0          # 清理上次重定位留下的 root 副本（需要 sudo）
  ./scripts/install-dev.sh
  sudo ./scripts/install-dev.sh
  # 注销并重新登录（或重启）
  ./scripts/install-dev.sh --verify
  ```
- **判定**：`PASS` → 到「系统设置 → 键盘 → 输入法」添加；`FAIL` → 反馈整段输出，继续定位。
- **状态**：FIXED（根因已确认、修复已本地校验；系统级 PASS/FAIL 待用户重跑后观测）。

### K-019 已废止：用户级目录对照探针

- 用户已否决「复制成品 app 做探针」的路线；`scripts/experiment-user-level.sh` 已删除。
- 结论改由源码对照 + 系统级 pkg 复验给出，见 `reports/INSTALL_MECHANISM.md`。

## 当前不构成阻塞但需记录

- 输入日志不落盘，符合隐私原则；后续若增加日志，必须默认不含输入内容。
- `logs/` 目录已创建但未使用。
- 候选面板每次重建行视图，候选数增大时需优化。
- Rime 会话每次 `InputSession.reset()` 调用引擎 reset（清空组合），避免重建会话；bench 从 P50 76.853ms 降至 15.854ms。
- Rime 引擎首次查询有 ~24ms 冷启动峰值（bench max），属会话/数据懒加载。
