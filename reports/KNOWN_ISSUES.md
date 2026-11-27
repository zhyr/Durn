# Known Issues & Blockers — 第二轮

- 日期：2026-11-24
- 原则：无法自动验证的系统行为不标记为通过；每项给出最小必要操作。
- 本轮变化：Rime 会话已接入并有真实会话证据；候选横向详情、中英切换快捷键已实现并测试；K-001/K-006 仍需用户在本机操作。

## P0 阻塞项

### K-001 输入法未出现在系统输入法列表 → 未解决（正式 pkg 传统形态仍 FAIL；postinstall 假设待判定）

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
- **2026-11-25 10:43 第六轮证据（详见 `INSTALL_MECHANISM.md` §17）**：
  - `DurnHim` / `DurnTmpLoc` / `DurnRepoLoc` 三格全部 `exact-id=yes`，且精确路径上都没有 LS 记录
    → **位置假设被否证**：仓库构建副本记录、`/tmp` 构建都与是否被接受无关；
  - 正式 `Durn` 仍 ABSENT，仍是唯一在精确路径上带 `0x86` 的一格；postinstall 的 `open` 后读数为 `0x06`，
    重登后 verify 又读到 `0x86`（LS 记录的 `reg date` 同步更新）→ `open` 至多临时改变标志，不是修复手段；
  - 剩余候选只有两个：(a) 该 ID 的持久残留（回执 / HIToolbox / 其它同 ID 的 LS 记录）；
    (b) postinstall 的 `open`/TIS 注册造成的 0x86 记录。
- **2026-11-25 12:45 第七轮证据（详见 `INSTALL_MECHANISM.md` §18）**：
  - `DurnHim`（`com.durn.inputmethod.him`）`exact-id=yes`；`DurnCleanId`（`com.durn.inputmethod`）
    `exact-id=no`。两格内容逐项一致，清场彻底（HIToolbox 0 条、LS 0 条、构建副本删除、活路径未碰），
    都无 `open` → **同一内容仅 ID 不同，结果不同**；
  - (b) 被否证：本轮没有 postinstall、没有 open，`com.durn.inputmethod` 仍不被接受；
  - (a) 的子候选（回执、HIToolbox、LS 同 ID 记录）也已被清空，仍未定位到具体残留介质。
  - **决定**：不再追这个字符串，改用新 ID 收尾。**这是绕过，不是修复根因**；根因仍未定位。
- **2026-11-25 13:16 第八轮证据（详见 `INSTALL_MECHANISM.md` §19）**：
  - `DurnHim`（传统）`exact-id=yes`；`com.durn.ime` / `com.qidu.durn` / `com.durn.ime.inputmethod`
    三个**现代形态**格全部 ABSENT（bundle 与 `.zh` 都没有）；四格 LS 精确路径均无记录，清场彻底；
  - 本轮设计缺陷已承认：候选格同时改了 ID 与 plist 形态，结果无法归因；
  - **连接名冲突假设否证**：逐格实际装入的 plist 分别是
    `DurnHim_Connection` / `DurnIdIme_Connection` / `DurnIdQidu_Connection` / `DurnIdImeIm_Connection`，
    互不相同；`Sources/DurnIMK/main.swift:55` 从 plist 读取连接名、`:83` 传给 `IMKServer(name:)`，
    两者按构造一致；
  - 现代三格的 `ComponentInputModeDict` 键、`TISInputSourceID`、visible 数组也互不相同；
    只有语言集合（`tsInputMethodCharacterRepertoireKey`）相同，不构成标识冲突；
  - 现状矛盾：「ID 被污染」只解释第七轮；「现代形态不被接受」只解释第八轮与正式 Durn。
    现代形态成为新的主嫌疑，由第九轮单格实验检验。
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
- **2026-11-25 13:48 第九轮证据（详见 `INSTALL_MECHANISM.md` §20）**：
  - 唯一在场格 `DurnImeSolo`（`com.durn.ime`，现代 `.zh`，连接名 `DurnImeSolo_Connection`）仍 `exact-id=no`；
    bundle id 与 `.zh` 都不在 TIS 列表；LS 精确路径无记录、HIToolbox 清空、`com.durn.*`/`com.qidu.*` 全部清除；
  - 登录 13:48:03 晚于安装 13:44:30，且 `PROD_INSTALL=0`（无 postinstall、无 `open`）；
  - → **现代 `ComponentInputModeDict` 形态在单一变量下仍不被接受**。按用户决定执行分支 B：
    交付形态降级为传统单模式（与 `DurnHim` 同构）。
- **正式 pkg 复验（2026-11-25 14:28，详见 `INSTALL_MECHANISM.md` §21）**：
  - 传统单模式 `com.durn.ime` 经正式 pkg 安装，登录 14:29:46 晚于安装 14:28:51，
    `--verify` 仍 `NOT_FOUND com.durn.ime`、`bundle=com.durn sources=0` → FAIL；
  - 历史汇总出现干净分界：**被接受的格全部来自不带 scripts 的变体 pkg；来自带 postinstall 的正式 pkg 的格全部被拒绝**；
  - 正式 pkg 的 postinstall 日志中 `source not found yet: …` 连续两次，说明在输入源尚不存在时就调用了 enable/select；
  - → `postinstall` 从「已排除」改为**唯一未拆分的差异**，由 §21 的单一变量实验检验。
- **当前处理（2026-11-25，§21 实验）**：**形态降级 + postinstall 去 TIS 化；根因待判定**。
  - `packaging/Info.plist` 删除 `ComponentInputModeDict`，`CFBundleIdentifier=com.durn.ime`，
    `InputMethodConnectionName=DurnIme_Connection`；ID 与模式标识合一；
  - `DurnInputController`、候选查询、Rime 适配、候选面板逻辑未改动；
  - postinstall 移除 `open` 段与全部 TIS 注册/启用/选中、cfprefsd/imklaunchagent 重启，只保留清理与日志，退出码恒 0；
  - **仍未排除**：postinstall 的 TIS 抢跑是否造成持久状态（待 `--verify` PASS/FAIL）；
  - **已排除项（仍有证据）**：签名/公证、架构、安装位置、权限、安装方式、连接名冲突、标识重复、ID 污染（单因素）、`open` 本身；
  - **状态**：OPEN（等待用户执行 `sudo install-dev.sh` → 注销重登 → `--verify`；PASS 才把 postinstall 写成已证实根因）。
    注：第 7 轮 `DurnCleanId`（无 scripts）仍 ABSENT，说明去 postinstall 不保证所有格通过，
    因此本轮只检验「正式 pkg 的 postinstall 是否为拒绝的充分原因」。

- **2026-11-25 14:50 根因定位（`INSTALL_MECHANISM.md` §22，取代上面两项阶段性推断）**：
  - **根因**：`CFBundleIdentifier` 缺少一个「非末段」的 `.inputmethod.` 子域。苹果 `TextInputSources.h`
    把 `.inputmethod.` 定义为输入法 ID 的结构分隔符，且 `TISInputSourceID` 缺省就等于 BundleID；
    本机 Squirrel / WeType / HallelujahIM 及开源 KEYI 的 ID 全部符合，Durn 的 `com.durn.ime` 不符合。
    一条规则重算 21 轮实验全部命中，无例外，包括第 3 轮**现代形态**的 `DurnTrusted` FOUND
    （否证「现代形态被拒」）与第 7 轮无 postinstall 仍 ABSENT（否证 H-postinstall）。
  - **现场污染**：`/Library/Input Methods/DurnImeSolo.app` 是第九轮残留，与 `Durn.app` 共用
    `com.durn.ime`，此前从未被记录/清理。
  - **改动**：ID 改为 `com.durn.inputmethod.durn`；pkg 标识同步；`--verify` 增加 ID 合规性与
    同 ID 冲突诊断；TIS 探针改为全量精确匹配。已本地构建并静态校验通过。
  - **状态**：根因已定位，修复效果待用户执行
    `sudo rm -rf "/Library/Input Methods/DurnImeSolo.app"` → `sudo ./scripts/install-dev.sh`
    → 注销重登 → `./scripts/install-dev.sh --verify` 的 PASS 验证；PASS 前不写成已修复。
  - §21 的「postinstall 去 TIS 化」实验已无判读价值，不要再围绕它设计新轮次。

### K-020 变体对照实验（第九轮：只装一格，现代形态 + 唯一连接名）

- **第八轮回传（事实，`INSTALL_MECHANISM.md` §19.1）**：`DurnHim`（传统）`exact-id=yes`；
  `com.durn.ime` / `com.qidu.durn` / `com.durn.ime.inputmethod` 三格现代形态全部 ABSENT；
  四格 LS 精确路径均无记录，清场彻底。候选格同时改了 ID 与形态 → 无法归因（设计缺陷，已记录）。
- **连接名与标识核对（§19.2/§19.3）**：逐格实际装入的 plist 中
  `InputMethodConnectionName` 分别为 `DurnHim_Connection` / `DurnIdIme_Connection` /
  `DurnIdQidu_Connection` / `DurnIdImeIm_Connection`（互不相同）；
  `Sources/DurnIMK/main.swift:55` 从 plist 读取、`:83` 传给 `IMKServer(name:)`；
  三格现代 plist 的模式键、`TISInputSourceID`、visible 数组也互不相同。
  → **连接名冲突不成立**，标识重复不成立。
- **第九轮矩阵（`scripts/experiment-variants.sh`）**：只装一格。
  | 格 | bundle id | mode id | 连接名 | 形态 | open |
  |---|---|---|---|---|---|
  | DurnImeSolo | `com.durn.ime` | `com.durn.ime.zh` | `DurnImeSolo_Connection` | 现代 | 无 |

  `PROD_INSTALL=0`：不装正式 pkg，没有 postinstall、没有 `open`；变体 pkg 不带 scripts。
  安装前：按 bundle id 扫掉 `/Library/Input Methods` 与 `~/Library/Input Methods` 下所有
  `com.durn.*` / `com.qidu.*` 的 app；forget 所有同前缀回执；删除
  `dist/variants/{root,stage-*}`、`dist/Durn.app`、`dist/pkgroot`；清 HIToolbox 的 `com.durn*`；
  LS 只注销已不存在路径的记录。全文留在 `/Library/Input Methods/.durn-purge.log`。
- **判据**：只看 `exact-id=yes`（bundle id 或 `.zh` 精确出现）。
- **分支 A（FOUND）**：把 `packaging/Info.plist`（bundle id、模式键、`TISInputSourceID`、
  visible 数组、连接名）、`packaging/Distribution`、`scripts/build-pkg.sh`、
  `scripts/install-dev.sh`、`packaging/scripts/postinstall` 一次性改到 `com.durn.ime`；
  装正式 pkg；三步：注销重登 → `install-dev.sh --verify` → 系统设置添加。
- **分支 B（ABSENT）**：交付形态**降级为传统单模式**（同 `DurnHim`：顶层
  `TISIntendedLanguage` / `tsInputMethodCharacterRepertoireKey` / `tsInputMethodIconFileKey`、
  `InputMethodServerControllerClass = DurnInputController`，无 `ComponentInputModeDict`），
  bundle id 仍为 `com.durn.ime`，候选查询与 Rime 适配不变；同样改到正式 pkg 并给三步。
  报告写明「形态降级、原因未定位」，不写成已修复。
- **执行（一次 prepare + 一次重登 + 一次 verify）**：
  ```bash
  cd /Users/rye/work/durn
  ./scripts/experiment-variants.sh --prepare   # 提示 sudo；清场 + 装 1 格（无 open）
  # 注销 → 重新登录
  ./scripts/experiment-variants.sh --verify
  ```
  `--verify` 会按实际探针输出给出 FOUND/ABSENT，并直接指向分支 A 或 B。
- **第九轮结果（用户回传，`INSTALL_MECHANISM.md` §20.1）**：唯一在场格 `DurnImeSolo`（现代 `.zh`）仍
  `exact-id=no`；清场彻底、无 `open`、登录晚于安装 → 现代形态不是可交付形态。
- **处理**：执行分支 B，交付降级为传统单模式（`com.durn.ime`，连接名 `DurnIme_Connection`）；
  正式 pkg 已重建并核对。
- **分支 B 复验（`INSTALL_MECHANISM.md` §21）**：传统形态经正式 pkg 安装仍 `NOT_FOUND com.durn.ime`；
  历史汇总显示「被接受的格全部无 scripts、正式 pkg 的格全部被拒」→ postinstall 成为唯一未拆分差异，
  由 §21 的「postinstall 去 TIS 化」单一变量实验检验。
- **状态**：CLOSED（矩阵实验结束；后续判定见 K-001 与 §21）。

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

## K-021 P0：候选列表不显示（`hidesOnDeactivate` 让窗口永不映射）

- **现象（用户实机截图）**：输入 `shuru` 后菜单栏图标、组合文本（下划线 marked text）都正常，
  说明事件流、Rime/拼音引擎、IMK 组合文本三段均正常；唯独候选面板完全看不到。
- **候选数据链路单独取证**：用真实 `RimeInputEngine(fallback: PinyinEngine())` 查询截图里的
  `shuru`，得到 6 个候选（输入 / 书 / 📖 / 📚 …），fallback 另有 2 个；`nihao` 5 个、
  `fy` 5 个、`code` 5 个、`aif` 命中「人工智能转型」。由此排除「引擎返回空候选」，
  问题只会落在窗口显示段。（探针输出见本条，重跑 `scripts/test-all.sh` 亦可复现。）
- **实证方法**：不是从代码猜测，而是构造真实 `CandidatePanel` 在 `NSApplication.run()` 主循环里显示，
  用 `screencapture` 取屏幕像素，并逐项改写窗口属性做对照（`/tmp/durn-probe/probe4,5`）。
  对照结果：单独改 `level` / `collectionBehavior` / `becomesKeyOnlyIfNeeded` / `isFloatingPanel` 都无效，
  **只有把 `hidesOnDeactivate` 改为 `false` 的窗口能被截屏捕获**。
- **根因**：输入法进程是 `LSUIElement` / `NSApplication.setActivationPolicy(.accessory)`，
  永远不会成为 active app。`NSPanel.hidesOnDeactivate = true` 会让 WindowServer 在非 active 状态
  直接隐藏窗口。迷惑点在于：此时 `panel.isVisible == true`、`CGWindowListCopyWindowInfo` 里
  仍能查到 `layer=101`，只有 `CGWindowListCreateImage(..., .optionIncludingWindow, windowNumber, [])`
  返回 `nil` —— 常规「窗口是否显示」自检全部误报为正常。
- **修复**：`Sources/DurnInputService/CandidatePanel.swift` 设置 `hidesOnDeactivate = false`，
  候选生命周期仍由 `show/hidePanel` 与 `IMKInputController` 的组合状态控制；
  `collectionBehavior` 保留 `.canJoinAllSpaces / .transient / .fullScreenAuxiliary` 以覆盖全屏应用。
- **长期回归资产**（避免后续迭代重新踩坑）：
  - `Sources/DurnInputService/DurnPanelDiagnostics.swift`：以 `CGWindowListCreateImage` 判定真实映射，
    输出 `candidatesGenerated / engineIdentifier / dictionaryEntries / hidesOnDeactivate /
    panelIsVisible / windowMapped / frame / conclusion`。2026-11-26 起候选改由生产默认引擎
    `DurnNativeEngine`（C++17 + Bundle 内 `durn-base.ddb`）产出，仅在词库缺失时退回
    `PinyinEngine`；报告里 `engineIdentifier != "durn.native"` 直接判 FAIL，
    避免「兜底引擎能出候选」掩盖自有引擎或词库没进包。
  - `.build/manual/bin/durn-imk --diagnose-panel`：可直接在已安装 app 上自检，失败退出码 1。
    对打包后的 `dist/Durn.app/Contents/MacOS/Durn` 实测：
    `candidatesGenerated=5`、`engineIdentifier=durn.native`、`dictionaryEntries=957867`、
    `windowMapped=true`（K-023 合并语料后复测），证明随包词库与原生内核在 app 内可用。
  - `scripts/test-panel.sh` + `scripts/test-all.sh` 第 5 步：默认严格断言；
    无 GUI 的 CI 用 `DURN_SKIP_PANEL_PROBE=1` 显式跳过。注意不能用 `screencapture`
    探测窗口服务器可用性：全屏截屏额外依赖「屏幕录制」权限，未授权时会失败，
    但 `CGWindowListCreateImage(按窗口号)` 仍可成功（本机实测：截屏失败而诊断 PASS）。
  - 单测 `LocalSync.candidate_panel_window_configuration_is_safe`：无窗口服务器环境下兜底断言配置。
- **状态**：FIXED（本机 `--diagnose-panel` 与单测均 PASS；最终视觉确认仍需用户
  `sudo ./scripts/install-dev.sh` → 注销重登 → `--verify`）。

## K-022 中文引擎自研替换：不再以 librime 为主引擎

> **后续变更（2026-11-26，K-023）**：用户随后要求把 squirrel / hallelujahIM /
> rime-ice 的默认基础词库合并转换成 Durn 的默认语料。因此本条中
> 「不打包第三方词典」「不随包分发任何第三方词库」「默认包只有 574 条，不受影响」
> 等结论**已被 K-023 覆盖**；本条保留为 2026-11-26 上午的状态记录与性能基线，
> 不作为当前交付包的描述。许可证义务见 `reports/LEXICON_SOURCES.md`。

- **用户指出的真实状态**：此前 Durn 的中文主引擎是 `RimeInputEngine`，
  通过 `dlopen` 加载系统已安装 Squirrel 的 `librime.1.dylib` 与 `rime_ice` 方案；
  Durn 自有代码只有 `PinyinEngine` 这个 60 条词表的兜底。这与 Local-first、
  数据自主权、可编程可扩展的产品定义不符，也不该把「候选能出来」当成自有引擎的证据。
- **参考结论**：hallelujahIM 的中文拼音同样调用 librime（英文侧是 SQLite 前缀召回 +
  自绘网格候选面板），Squirrel 是 librime 的 macOS 前端；两者都不提供可直接使用的
  自有中文引擎内核。因此按其公开设计思路自研，不复制代码、不打包第三方词典。
- **实现（2026-11-26）**：
  - `Sources/DurnEngineC/`（C++17）：音节表与歧义切分 DP、全拼精确/前缀、
    自动简拼与自定义缩写、短语/句子组合 DP、平翘舌模糊音、词频与用户上屏学习、
    分层评分与去重；通过 C ABI 暴露给 Swift，词典用 `mmap` 零拷贝加载。
  - `tools/durn-dictc/`（Rust，纯 std 无第三方 crate）：构建期把 TSV / 用户自有的
    Rime `dict.yaml` 编译为 DDB v1（固定 32 字节条目 + UTF-8 字符串池，按 reading 排序），
    带 `--verify` 回读校验。运行期不解析任何文本词库。
  - `assets/durn-base.tsv`：Durn 自建基础词库（574 条：单字 / 常用词 / 短语 / 句子 /
    Prompt 快捷码），编译成 `durn-base.ddb` 随 app 放进 `Contents/Resources`。
    **不随包分发任何第三方词库**；用户可用 `durn-dictc --format rime` 导入自己拥有的词典。
  - `DurnNativeEngine.swift`：Swift 侧薄封装（Candidate Object 映射、个人词库注入、
    词频持久化）。`DurnSettings.chineseEngine` 默认 `.native`；Rime 降为可选兼容项，
    偏好设置「常规 → 中文输入引擎」可切换，切换时重建会话。
  - 导入词库 / 回滚 / 删除记录会广播 `reloadDataNotification` → 控制器重建原生引擎并
    重新注入 SQLite 个人词库，形成「导入 → 部署 → 生效」闭环。
- **本轮收尾修复（2026-11-26）**：
  - C++ 内核增加「拼音原样上屏位」：自建 574 条精简词库下，若整串是合法拼音且候选不足 3 条，
    追加一条低分（0.35）原样候选，如 `nihao → 你好 / nihao`、`shurufa → 输入法 / shurufa`；
    `code`、`aif` 等非拼音快捷码不追加，避免污染意图入口。新增单测
    `NativeEngine.raw_pinyin_candidate_is_low_priority_and_pinyin_only`。
  - Rust `durn-dictc` 解析 Rime `dict.yaml` 修正：`...` 是 YAML 头结束符而不是文件结束，
    初版在此 `break` 导致解析 0 条；改为跳过 `---` / `...` / `-` 行、只收含 tab 的数据行，
    并用 `has_hanzi()` 过滤注音符号反查行。实测导入用户自有 `luna_pinyin.dict.yaml`
    得 54926 条，与默认词库合并 55099 条，`--verify` 回读通过。
  - `scripts/build-dict.sh` 增加 `DURN_EXTRA_LEXICON` / `DURN_EXTRA_FORMAT` 可选入口；
    大词库验证产物只写 `/tmp`，不进入默认包、不随包分发第三方词典。
  - `durn-replay --bench` 增加 `durn_native_engine_query_nihao` 场景，并把
    `rimeBenchmark` 结果合并进 `dist/bench-report.json`（此前只打印、不写进报告）。
- **性能证据（2026-11-26，同机实测，见 `PERFORMANCE_REPORT.md` 第三轮）**：
  - C ABI 直接查询 `nihao`，默认 574 条词库：`bench(nihao,3000)`
    `avg=5.11µs / P50=3.26µs / P95=5.69µs`；长串 `rengongzhinengzhuanxing`
    `P50=7.64µs`；`mmap` 载入 `2.05ms`。
  - Swift 封装 `DurnNativeEngine.candidates(for:limit:)`（`durn-replay --bench 200`）：
    `P50=21.41µs / P95=23.34µs / P99=115.61µs`，含 Swift↔C 桥接与 Candidate 构造。
  - 同机 librime 1.8.5 / `rime_ice` 对照：单次查询 `nihao`
    `avg=199.87µs / P50=97.01µs / P95=394.82µs`；`durn-replay` 的
    `rime_engine_query_ceshi` `P50=45.22µs`，整句 11 字符会话 `P50=16.34ms`
    （含每键 `process_key`）。**口径不同不可直接相除**：同为单次查询时原生内核约快 30 倍，
    整句会话是另一条链路，不能拿 µs 与 ms 比。
  - 用户自有 55099 条大词库：`bench(nihao,3000)` `P50=122.23µs / P95=850.03µs`，
    `mmap` 载入 `193ms`。规模上来后前缀线性扫描成为瓶颈，属已知可优化项
    （倒排索引 / trie）；默认包只有 574 条，不受影响。
- **全量回归（上述改动后重跑）**：`scripts/test-all.sh` → 单测 `89 passed / 0 failed`、
  集成 `4 passed / 0 failed`、仿真重放 `8/8`、候选窗 `windowMapped: true`；
  `scripts/bench.sh 200` 重新生成 `dist/bench-report.json`。日志里的
  `rime_ice.userdb/LOCK: Resource temporarily unavailable` 来自系统 Squirrel 占用用户库，
  不影响兼容路径回归。
- **口径说明**：`RELEASE_READINESS.md`、`REQUIREMENT_TRACEABILITY.md`、
  `REPLAY_REPORT.md`、`PROJECT_ASSESSMENT.md` 中「中文引擎 = 真实 librime 会话」
  是 2026-11-24 当时的状态记录，自本条起已被 Durn 自研内核取代；
  Rime 相关单测/重放用例保留为兼容路径回归。
- **状态**：IMPLEMENTED（单测、集成回归、重放、窗口自检、性能基准均已产出证据）。

## K-023 默认语料生态：合并三个开源项目的基础词库 + 大词库索引重构

- **用户要求**：Durn 要建立开放的语料生态、支持用户导入，但「一定有一个基础数据兜底」；
  把 squirrel / hallelujahIM / `iDvel/rime-ice` 的默认基础词库合并转换成 Durn 的默认输入法语料。
  此前默认词库只有 574 条 Durn 自建词条，覆盖不了日常全拼输入。
- **来源辨析**：hallelujahIM 的中文候选**不自带独立词库**，其拼音模式直接用
  librime + rime-luna-pinyin + rime-essay，与 Squirrel SharedSupport 的
  `luna_pinyin.dict.yaml` / `essay.txt` 同源；因此三源在数据层是同源去重，不重复计数。
  它的中英释义来自 `dictionary/cedict.json`（CC-CEDICT），是另一种语料。
- **实现**：
  - `assets/lexicon-sources.tsv`：声明 14 个源的格式 / tier / 许可证 / 路径；
    `scripts/fetch-lexicons.sh` 从本机已安装的 Rime / Squirrel 定位到
    `vendor/lexicons/`（git 忽略）并输出 SHA256 清单，保证换机器可复现。
  - `tools/durn-dictc`（Rust）重写为多源编译器：新增 `rime` / `rime-freq` /
    `rime-auto` / `rime-en` / `rime-phrase` / `rime-cnen` 六种解析器；
    去声调与数字声调、空格拼音连写并生成简拼、无注音词条按单字表自动注音；
    按源做 `ln` 词频压缩并映射到互不重叠的 tier 频段（上游量纲差 7 个数量级）；
    按 `(reading, word)` 去重且高 tier 优先；DDB flags 写入 tier；
    输出 `dist/durn-base.sources.json` 逐源贡献统计。
  - `scripts/build-dict.sh`：默认 `DURN_LEXICON_TIER=2`；`=0` 回退纯 Durn 自有词库
    （合规 / 体积兜底），`=3` 并入 tencent / 41448 / terra 超大词库；
    支持 `DURN_LEXICON_MANIFEST` 自定义清单与 `DURN_EXTRA_LEXICON` 单文件导入。
  - `ImportFormat.rime`：偏好设置 → 数据管理 → 导入词库现可直接导入上游
    `dict.yaml`（去声调、跳过 YAML 头与注音符号反查行），走版本化部署与回滚。
  - `build-app.sh` 随包分发 `LEXICON-SOURCES.md` / `GPL-3.0.txt` /
    `durn-base.sources.json`，满足 GPL-3.0 的署名与许可证随附义务。
- **大词库索引重构（`Sources/DurnEngineC/durn_engine.cpp`）**：
  - 简拼索引从 `unordered_map` + 每键全表遍历，改为按 key 排序的
    `vector<pair<string_view,uint32_t>>` + `lower_bound` 前缀区间（O(logN+K)）；
    只存 `string_view`，不复制 93 万个字符串。
  - DDB 契约保证按 reading 有序，启动跳过全量 `stable_sort`；注入个人词条后
    只对用户区排序并 `inplace_merge`。模糊音索引只覆盖 tier<=1 高频词条。
  - 新增 1~3 字母「全库高频 top-24」短前缀索引：纯字典序扫描会让 `ni` 的预算
    全耗在 `nia*` 组里、漏掉 `nihao→你好`；精确组限流 8 条，避免几十个生僻
    同音字（兒/擬/膩/暱…）挤掉常用词。
  - 评分：`log10(freq)*0.024 + clamp(0.10)` 在 1k~10M 的新词频区间会让所有候选
    撞到上限，改为 `*0.0085 + clamp(0.06)` 并按 tier 加成；tier0 的自定义缩写 /
    Prompt 快捷码 / 个人词条在缩写策略上优先于英文原词与词库简拼。
- **默认产物**：957,867 条 / 52.76 MB，Rust 编译 5.4s；
  `tier0=574, tier1=594303, tier2=362990`。逐源贡献见 `dist/durn-base.sources.json`。
  原始上游文本 51 MB 不进 git，只提交清单与转换脚本。
- **性能证据（2026-11-26，同机 C ABI `durn_engine_bench`，见 `PERFORMANCE_REPORT.md` 第四轮）**：
  `mmap` 载入 806ms / RSS 169MB；`nihao` P50 `8.67µs`、`shurufa` `4.44µs`、
  `ni` `19.14µs`、`a` `69.33µs`、`zongguo` `4.98µs`。
  重构前 `a` P50 `902µs`、`ni` `782µs`（前缀全表扫描），分别改善 13× / 40×。
- **候选质量回归**：`nihao→你好`、`code→代码审查 Prompt`（第 1 位）、
  `aif→人工智能转型`、`rgzn→人工智能`、`ni→你好`（第 9 位，不再被生僻同音字挤出）、
  `zongguo→中国` 模糊音、个人词条 `qdc→启椟测试` 注入后回到首位。
  精简词库下的「拼音原样上屏位」改用 `dist/durn-minimal.ddb` 单独回归，
  避免该能力随默认大词库合并失去测试覆盖。
- **全量回归**：`scripts/test-all.sh` → 单测 `91 passed / 0 failed`（新增 2 个
  Rime 导入用例）、集成 `4/0`、仿真重放 `8/8`、候选窗 `windowMapped=true`。
- **合规提示**：GPL-3.0 词库数据进入默认包会触发 copyleft 义务，当前交付包是
  **未做许可证结论的开发/评估产物**，pkg 亦为 ad-hoc 未签名包，不应直接对外分发。
  正式分发前需法务评估，或改用 `DURN_LEXICON_TIER=0` / 仅用户自行导入。
- **状态**：IMPLEMENTED（工程与回归完成；许可证结论与用户实机视觉验收待办）。

## K-024 版本 / 更新 / Apple 签名公证链路（参考 DAGit）

- **需求**：参考 DAGit 的版本号、更新与公证方法；环境变量文件与数据流程由工程提供，
  参数由维护者填写；关于页增加版本号、社区 `https://haxitag.com/community/durn`、
  帮助支持与反馈。
- **实现**（详见 `reports/RELEASE.md`）：
  - 版本真源 `scripts/VERSION` → `sync-version.sh` 同步 `packaging/Info.plist` 模板与
    `Sources/DurnProtocol/DurnReleaseConfig.swift`；`build-app.sh` 注入动态
    `CFBundleVersion` / commit / 渠道 / 各 URL；`DurnBuildInfo.current` 运行时读取。
  - `scripts/release/`：`.env`（gitignore + chmod 600）、`env.example`、`common.sh`、
    `check-config.sh`、`sign.sh`、`notarize.sh`、`release.sh`、`make-appcast.sh`、`publish.sh`。
  - 更新：`appcast.json` → `DurnUpdateChecker` 纯 HTTPS GET + 语义化版本比较，
    不上传本机数据、不自动下载/安装；`DurnSettings.checkUpdatesOnLaunch` 默认 `false`。
  - 关于页：版本标签、社区 / 帮助 / 反馈三个入口（留空回退社区）、复制诊断信息、
    检查更新；CLI 新增 `--print-version` 与 `--check-update`。
- **事故与修复（务必保留）**：首次探测 `notarize.sh --app` 时维护者已填好 Apple ID 组凭据，
  而 app 仍是 ad-hoc 签名；脚本只校验「凭据齐备」就真的向 Apple 提交了一次，
  返回 `status: Invalid`，`notarytool submit --wait` 却退出 0，导致脚本继续 staple 并以
  Error 65 失败。修复三层：① 提交前检查 app 必须 `Developer ID Application` 签名、
  pkg 必须 `Developer ID Installer` 签名；② 解析提交日志，必须出现 `status: Accepted`
  才 staple；③ 增加 `--preflight`（只检查、不提交）。**任何会触发 Apple 服务的脚本，
  都必须提供不联网的 preflight，并且不能把 notarytool 的退出码等同于公证通过。**
- **签名顺序约束**：app 公证 staple 之后，`build-pkg.sh` / `package.sh` 必须用
  `DURN_REUSE_APP=1` 复用同一个 app；重建会用 ad-hoc 二进制覆盖签名与 ticket。
- **回归证据（2026-11-26）**：`release.sh` ad-hoc 全链路 exit 0；单测 `98 passed / 0 failed`
  （新增 `VersionUpdate` 7 例）、集成 `4/0`、重放 `8/8`、候选窗 `windowMapped=true`、
  `--print-version` 注入值正确、`appcast.json` 回读校验通过。
- **待办**：维护者填 `DURN_SIGN_IDENTITY` / `DURN_PKG_SIGN_IDENTITY` /
  `DURN_UPDATE_FEED_URL` / `DURN_DOWNLOAD_BASE_URL` 后运行 `release.sh --notarize`；
  真实签名、公证与线上更新源回包本次未验证（本机无 Developer ID 证书）。
- **状态**：IMPLEMENTED（ad-hoc 链路与客户端逻辑已验证；正式签名公证待参数）。

## K-025 Apple Silicon「需要更新 App」告警 + 候选窗/上屏回归（2026-11-26 第十二轮）

### ① 现象与官方依据

用户在 M1 Mac 上打开 Durn 后系统弹窗：
「需要更新 App — 此版本的『启椟 Durn』将无法在下个主要版本 macOS 28 中打开。
开发者网站上可能有适用于 Apple 芯片的更新可用。」

Apple 官方口径（本轮核对）：
- `developer.apple.com/news/?id=w5ngl9k2`《对基于 Intel 的 macOS App 的 Rosetta 支持即将发生变化》：
  **macOS 26.4+ 启动依赖 Rosetta 的 App 会弹更新通知；macOS 27 是最后一版支持
  Rosetta，此后 Intel-only App 在 Apple 芯片上无法运行**；官方要求「以通用二进制
  文件的形式构建和分发」。
- `support.apple.com/102527`：通知中的 macOS 28 / Apple 芯片措辞出处，并说明
  Finder「显示简介 → 种类」可看到 `应用程序（Intel）` / `（通用）` / `（Apple 芯片）`。
- 《Building a universal macOS binary》：按架构分别编译再 `lipo -create` 合并，
  静态库、命令行工具、插件同样要有对应架构。

输入法多一层特殊性：IMK bundle 由宿主进程加载，宿主是 arm64 原生时不会为一个
x86_64 插件整体降级到 Rosetta，缺 arm64 slice 的后果比普通 App 更严重（候选窗
不可见 / 输入源不可用）。

### ② 根因（闭环证据）

| 环节 | 事实 |
|---|---|
| 构建 | `scripts/lib.sh:20` 旧默认值 `DURN_ARCHS="${DURN_ARCHS:-$DURN_HOST_ARCH}"`，且全仓没有任何脚本/`.env` 设成 `arm64 x86_64`；`:191-197` 单 slice 走 `cp`，`lipo -create` 分支根本不执行 |
| 构建机 | 历史交付在 Intel x86_64 上完成；`tools/durn-dictc/target/release/durn-dictc` 实测 `Mach-O 64-bit executable x86_64`，`.rustc_info.json` 为 x86_64 |
| 分发 | `scripts/package.sh:15-17` 用 `uname -m` 命名 `Durn-0.1.0-macos-x86_64.zip`；`packaging/Distribution:4` 却声明 `hostArchitectures="x86_64,arm64"`，允许 arm64 主机装上 x86_64-only payload |
| 门禁 | `codesign --verify --strict` / `notarytool` / `check-config.sh` 全程不检查架构，单架构包能通过所有门禁 |
| plist | `packaging/Info.plist` 无 `LSArchitecturePriority` 等架构键，**该告警由 Mach-O slice 决定，与 plist 无关** |

`scripts/lib.sh:6-11` 的注释其实预警过此问题，但末行声称「打包默认双架构」在代码里
从未落地 —— 注释与实现不符，是这次漏掉的根源。

### ③ 修复

- `scripts/lib.sh`：`DURN_ARCHS` 默认改为 `arm64 x86_64`；修正注释并写入官方依据；
  本地调试可显式 `DURN_ARCHS="$(uname -m)"` 缩到单架构。
- 新增 `scripts/verify-universal.sh`：对主程序与三个随包 CLI 逐个 `lipo -info`，
  缺任一 slice 直接 `exit 1`。接入 `build-app.sh`（签名前）、`package.sh`（归档前）、
  `test-all.sh` 第 6 步。
- `scripts/release/common.sh` 新增 `durn_arch_label()`（从 Mach-O 实际 slice 推断）
  与 `durn_release_zip()`（兼容旧命名）；`package.sh` / `make-appcast.sh` / `publish.sh`
  不再用 `uname -m` 冒充产物架构，zip 名改为 `macos-universal.zip`。
- README / `reports/RELEASE.md` 同步环境与产物名。

### ④ 同轮发现：当前 HEAD 全量回归是红的（142 passed / 8 failed）

上一提交 `698b0da` 引入新功能但**未新增任何单测、未跑全量回归**。基线实测
`test-all.sh` = 142/8。8 个失败中 5 个同源：

- `MixedInputDetector.candidate` 给原样 ASCII 兜底位 `priority 84 / score 0.86 /
  personalWeight 0.4`，`RankingEngine.score` 算出 0.76，**压过所有真实词库候选**：
  `hel` 压过 `hello`、`abc` 插到固定引擎候选前面。连带破坏
  `session_commit_feedback_changes_next_query_order`（点击调权改序）、
  `session_skip_records_negative_feedback`（负反馈）、
  `commit_policies_change_space_return_and_digits`（上屏策略）、
  `exact_shortcut_can_autocommit_when_enabled`（精确缩写自动上屏）、
  `mode_switch_uses_english_engine`。
- 修复：兜底位降到 `priority 20 / score 0.35` 并打 `raw-fallback` tag；
  英文模式不再注入混输兜底位；`autoCommitExactShortcut` 判定忽略兜底位。
- `right_key_and_shift_d_focus_first_related_candidate`：`shiftInsertsUppercase`
  抢在 Shift+D 焦点分支之前，导致后者成为死代码。按输入阶段分流：
  组合为空 → 直接上屏大写 D；组合非空且有相关候选 → 进右侧焦点；其余按混输继续。
  同步修正菜单 tip / 设置页说明，不再写「Shift+D 已失效」。
- `prefix_recall_prefers_frequent_words`：真实 DDB 实测 `ni` 返回 9 个 0.96 分
  同音单字，`nihao→你好`（PREFIX 0.78）被纯分数排序挤出 limit=9。
  C++ 增加「短前缀保底席位」：1~3 字母输入时强制为高频多字词留 2 个席位。
- `rime_library_version_matches_vendored_header`：本机 Squirrel 自带 librime 1.16.0，
  旧代码用**版本字符串相等**判断，直接拒绝兼容路径（等于把可选引擎变成死路径）。
  改为 1.x ABI 基线比较 `RimeInputEngine.isCompatibleVersion(_:)`，测试同步改为
  「不低于 rime_api.h 基线」。

### ⑤ 连续输入长度口径

旧实现散落 16 / 64 / 96 三档硬编码：typo 纠错 `<=16`、音节级模糊音 `<=64`、
音节切分与 C++ `splitAll` `<=96`，长串输入时算法「半截生效」，与用户要求的
「连续输入长度扩大 + 算法完整协调匹配」不自洽。统一到
`ContinuousInputParameters.sharedMaxInputLength = 128`（与 C++ `kMaxCompositionLength`、
C ABI `DURN_MAX_READING` 同源），typo 规则加 `generated.count < 192` 早退护栏控制开销。

### ⑥ 仍未解决 / 边界（不粉饰）

- **英文释义覆盖率**：右侧详情现在对 `修复 → repair`、`意义` 等能显示英文 +
  例句，但内置表只有约 126 条手工释义，95 万条词库候选里绝大多数仍显示
  「本地词表暂未收录 + 导入通道 + 读音」。**不伪造释义**；要全覆盖需接入
  CC-CEDICT 等真实中英对照数据（本机 `hallelujahIM/cedict.json` 未取到）。
  `EnglishGlossary.init` 里「随包分发 english-glossary.json」的旧注释已改为
  与现状一致的真实描述。
- **模糊音与鼠须管的差距**：已有 10 组音节级变换 + `celue→celve` 习惯规则 +
  本机习惯计数，但**没有** Rime schema 的 `speller/algebra` 规则引擎、
  `fuzzy_pinyin` 配置解析与 `spelling_hints` 候选注释；默认只开 6 组，
  `initial-nl / initial-rl / initial-fh / final-o` 需用户在偏好设置里手动开。
- **混输是「给候选让用户选」而非自动替换**：`upan → U盘` 由个性化词表词条提供，
  `prompt` 由英文词库 + 原样兜底位提供，不做自动字符串改写。
- 截图里的候选窗是 11-25 的旧安装；本轮行为需
  `sudo ./scripts/install-dev.sh` → 注销重登 → `--verify` 才能实机验收。
### ⑦ 回归证据（2026-11-26，HEAD `698b0da` 之上未提交的改动）

- `./scripts/test-all.sh` **6 步全绿、exit 0**：单测 `161 passed / 0 failed`
  （新增 `FeatureParity` 11 例）、集成 `4/0`、仿真重放 `11/11 · 113 事件 · 0 失败`、
  候选窗两列 / 三列真实映射 `438 → 634 pt`、
  **universal 架构门禁 4/4 PASS**（durn-imk / durn-core-service / durn-replay / durn-data）。
  基线对照：改动前 `142 passed / 8 failed`。
- `./scripts/release/release.sh`（ad-hoc）**exit 0**；app / pkg / zip 三处架构门禁全 PASS。
- 打包后实测：`lipo -info dist/Durn.app/Contents/MacOS/Durn` → `x86_64 arm64`；
  zip 内 3 个 CLI 同为 universal；`codesign --verify --deep --strict` OK。
- 候选窗定位实测（打包后的 app，`DURN_DIAG_INPUT=xiufu`）：
  `frame = 645,123,438,314` —— 1728pt 宽屏下 `x = (1728-438)/2 = 645` 横向居中，
  `y = 123` 正是要求的底部边距；`windowMapped=true`、`engineIdentifier=durn.native`、
  `dictionaryEntries=957906`。
- 视觉核对：右侧详情区显示「英：repair / 修理；修复（软件缺陷 / 系统） /
  例：We shipped a fix to repair the input… / 扩展：fix / repair tool / bugfix」，
  **「上屏」按钮已不存在**；左侧首项附 `(repair)` 英文 brief。
- 产物：`dist/Durn-0.1.0-unsigned.pkg`（23MB, sha256 `c5fa239ffb4ad2e7…`）、
  `dist/Durn-0.1.0-macos-universal.zip`（26MB, sha256 `b73dcc5e33177100…`）、
  `dist/appcast.json`（回读校验 OK）。
  ⚠️ `dist/` 里仍留有 17:28 的旧 `Durn-0.1.0-macos-x86_64.zip`（x86_64-only 旧包），
  **不要用它**；未删除是因为删除属于不可逆操作，需你确认。
  产物内 `gitCommit` 仍是 `698b0da`，因为本轮改动尚未提交。

### ⑧ 顺带修掉的凭据泄露风险

`scripts/release/.notarize.env` 含真实 `APPLE_ID` / `APPLE_TEAM_ID` /
`APPLE_APP_SPECIFIC_PASSWORD`，权限原本是 644 且**未被 `.gitignore` 忽略**
（旧规则只写 `scripts/release/.env`，不匹配 `.notarize.env`）。已新增
`scripts/release/*.env` 忽略规则并 `chmod 600`。
本轮只检查键名并改忽略 / 权限，未读取、未输出、未删除任何凭据值。

### ⑨ 已知边界

- 本轮全部改动**未提交**（`git status` 有 22 个修改文件 + 2 个新文件），
  也没有执行 `install-dev.sh` 安装到系统；实机验收仍需
  `sudo ./scripts/install-dev.sh` → 注销重登 → `./scripts/install-dev.sh --verify`。
- 包仍是 **ad-hoc 未签名 / 未公证**，`DURN_UPDATE_FEED_URL` 与
  `DURN_DOWNLOAD_BASE_URL` 未配置，appcast 的下载 URL 为空；GPL-3.0 词库的
  许可证结论仍需法务确认，不可直接对外分发。
- 沙箱提示：单测里 Rime 兼容路径访问 `~/Library/Rime/rime_ice.userdb` 的临时文件
  被沙箱拒绝删除，相关用例按既有逻辑优雅跳过，**不影响 161/0 与 exit 0**。
- **状态**：FIXED（代码、回归、产物架构均已验证；用户实机视觉验收待办）。

---

## K-026 菜单重复 /「设置候选为 7 完全无效」/ 假实现

**用户反馈（原话）**：「设置候选为 7，完全无效啊.你这是假装实现了吗.」「配置项目都是重复的啊,
你不要想当然…确保每一个界面\配置和交互均是有效的,不要用假实现了来忽悠人」。

**结论**：不是旧安装包问题，是三条真实链路缺陷叠加；已全部修掉并用「真点击、真写盘、真跑会话」的契约测试锁住。

| # | 根因 | 修复 |
|---|---|---|
| ① | 版本标题下挂了一整套与主菜单**完全重复**的配置子菜单 | `DurnMenuActions.makeMenu` 改为单一真源；版本行改成纯展示，系统级项（表情/虚拟键盘/键盘设置）不再由 Durn 重复实现 |
| ② | `NSMenuItem.state` 只在构造时按入参算一次，菜单改 7 后勾选还在 5 | `NSMenuDelegate.menuNeedsUpdate` + `state(for:settings:)` 唯一真源；`commit` 写盘后立刻 `refresh` 整棵树 |
| ③ | 设置窗口 `controlChanged` 从「打开时的旧快照」出发跑遍所有 writers 整份写回，会把菜单刚设的 7 覆盖回 5 | writers 改成 `[(NSControl, (inout DurnSettings) -> Void)]`，`mergedSettings(from:sender:writers:)` 只应用本次真正被点击的控件；窗口重新成为 key 时重读并保留当前 tab |

其它真实修复：

- 设置真源从 `UserDefaults(suiteName:)`（`cfprefsd` 托管）改为
  `~/Library/Application Support/Durn/settings.json` 原子写，旧偏好域仍写一份兼容镜像。
- `--settings` 是**不含 IMKServer 的独立进程**，进程内 `NotificationCenter` 到不了正在输入的进程：
  新增 `DistributedNotificationCenter` 广播 + `changeToken()`（文件 mtime/size）按键兜底轮询。
- `pageSize` 语义澄清：它是**每页显示上限**，不是「至少生成 7 条」。菜单选 7 时同步
  `maxCandidates = max(maxCandidates, 7)`，保证候选池能填满一页。
- `DurnPanelDiagnostics` 不再硬编码 `engine.candidates(limit: 5)`，改为走
  `DurnSettingsStore → SessionConfiguration → InputSession → CandidatePanel` 生产链路。
- `scripts/test-panel.sh` 断言「设 5 → 5 行，设 7 → 7 行」。
- 新增 `tests/Unit/MenuContractTests.swift`：8 个用例真点菜单、真写盘、真刷新勾选、
  真跑会话；`MenuLayoutTests` 重写为「整棵菜单树无重复标题 / 无系统项伪造」。

**回归证据**：`PASS: 每页候选数真实生效（5 → 5 行，7 → 7 行）`；单测 177/0。

---

## K-027 候选窗默认居中 + 可拖拽保持位置 + 顶部显示输入字符

- 默认锚点仍是 `NSScreen.main.visibleFrame` 横向居中 + `panelBottomInset = 123`；
  `caretRect` 参数保留只为兼容，不参与定位。
- 新增 `DurnPanelPosition.swift`：进程内保存拖拽后相对 `visibleFrame` 的 offset，
  **不写盘** —— 所以「重新启用启椟输入法 / 重新初始化」会自然复位，符合用户口径。
  `origin(for:defaultOrigin:panelSize:)` 负责映射并夹回可见区；偏好锚点变更或菜单
  「重置候选窗位置」主动 `reset()`。
- 顶部新增 preedit 条：显示当前组合串（如 `tuozhuai`），右侧 `⋮⋮` 是拖拽把手；
  候选行 `mouseDown` 延迟到 `mouseUp` 判定，避免拖拽误触发选中。
- 证据：`dist/candidate-panel-tuozhuai.png`；`--diagnose-panel` 报告 `compositionText`；
  `RecorderTests.panel_position_remembers_drag_and_resets`。

---

## K-028 录音笔两阶段界面与本机转写

- 菜单「录音笔笔记…」→ 界面 1 真实检测麦克风权限 / 输入设备 / 本机中文识别模型 /
  存储目录（`AVCaptureDevice.authorizationStatus`、`SFSpeechRecognizer.authorizationStatus`、
  `DiscoverySession`、`supportsOnDeviceRecognition`）。
- 点红色麦克风 → 界面 2：笔记列表 + 转写结果区（可编辑 / 复制 / 发送 / 清空）、
  计时、真实 RMS 波形、停止按钮；清空是两步确认。
- 采集链路 `AVAudioEngine.inputNode.installTap` 一帧三用：feed
  `SFSpeechAudioBufferRecognitionRequest`、写本机 `.caf`、算 RMS。
  `requiresOnDeviceRecognition = true` 强制仅设备端，**不启用在线识别、不上传音频**。
- 笔记落盘 `~/Library/Application Support/Durn/recorder/notes.json`；
  「发送」通过 `DurnRecorderActions.sendTextNotification` → `IMKTextInput.insertText`。
- **不伪造 AI 总结**：界面明确写「AI 实时总结未接入模型，本窗口不生成总结内容」。
- 证据：`dist/recorder-prepare.png` / `dist/recorder-workspace.png`、
  `--diagnose-recorder`、`RecorderTests`。

---

## K-029 诊断截图全透明白图 + 门禁假通过

两件都是「证据本身失真」，比功能 bug 更危险：

1. `CGWindowListCreateImage` 在窗口被遮挡时返回**尺寸正确但 alpha 全 0** 的 backing store，
   `dist/candidate-panel-tuozhuai.png` 一度变成一张什么都没有的白图仍被当证据。
   新增 `Sources/DurnInputService/DurnWindowCapture.swift` 作唯一取图真源：
   12×12 采样网格判定全透明 / 纯色 / 可见像素 <2%，空白时改走真实
   `contentView.cacheDisplay` 重绘，报告输出 `screenshotSource`
   （`window-server` / `view-cache` / `blank` / `none`）。
   `--diagnose-panel` / `--diagnose-recorder` / `--diagnose-voice` 全部共用；
   `test-panel.sh` 断言来源有效且 PNG 真实 >2KB。
2. `test-voice.sh` 末尾因全角括号触发 `unbound variable`，但 EXIT trap 里的 `|| true`
   **把失败退出码覆盖成 0**，导致「脚本报错、test-all 仍打印 all checks passed」。
   已改为 `trap 'code=$?; …; exit "$code"'`，`test-panel.sh` 同步修复，
   并用 `bash -c '…; false'` 验证 trap 确实返回 1。

**这一条的教训**：门禁自己也会假通过，验证脚本的退出码必须与它断言的内容同等可信。

---

## K-030 composer 整体切换语音输入 + ASR 后处理 / 断句标点（本轮）

### ① 用户口径与参考项目核查结论（先说事实，不粉饰）

只读核查 `/Users/yr.z/work/YueliLibrary` 后的**硬事实**：

- 它的本地 ASR 只有 **Android 专属 Moonshine Tiny ZH（ORT，约 72MB）**，
  `ai.moonshine:moonshine-voice:0.0.59` AAR；模型文件 `encoder_model.ort` /
  `decoder_model_merged.ort` / `tokenizer.bin` **未随仓库入库**（assets 为空，发版前脚本下载）。
- **macOS / iOS 侧只用系统 `SFSpeechRecognizer`**（`tools/rn-asr/Voice.m`）：
  `shouldReportPartialResults=YES`、`addsPunctuation=YES`、`taskHint=Dictation`、
  直喂硬件采样率（禁止强制 48k→16k，否则 tap format 不匹配）。iOS 完全没有本地模型兜底。
- 「系统 ASR 优先、失败回本地模型」的降级只在 Android RN 侧存在，判定条件为错误码集合
  `{1,2,11,12,13}`、`languageFailStreak>=2`、`API>=35`、`modelReady && runtimeSupported`。
- **用户给的「最长 20 字 / 正常 10~15 字 / 每隔 10~15 字加逗号句号段落」在 YueliLibrary
  全库不存在**。它真实的 ASR 分句常量是 `ASR_PHRASE_MAX_CHARS=22` / 呼吸 7000ms /
  硬上限 12000ms / VAD 句末 ≥2 字，且**不做标点插入**（只交给 iOS 系统 `addsPunctuation`）。
  20～80 字是 **TTS** 切段窗口，与 ASR 无关。
- 占位必须剔除：`LocalSpeechService.transcribe()` 直接返回失败、`asr.ts` 是纯 stub、
  `MockSpeechKit.ets` / `SpeechKitAdapter.ets` 是未被业务引用的死 mock、
  `@pura/harmony-speech` 只声明未 import。
- 文档里**没有任何 VAD / 标点恢复 / 流式 ASR 论文引用**；协作规则反而明确
  「不编造最佳实践：无法核实则标待验证」。多份被引用的语音 UX 文档根本不在仓库里。

**因此**：YueliLibrary 可移植的是 `packages/yueli-core/src/utils/` 的**纯 TS 算法层**，
不是模型与运行时。用户在方案选择中确认：**本地兜底做「可插拔通道，不随包」**。

### ② 本轮真实实现

| 层 | 实现 | 文件 |
|---|---|---|
| 菜单 | 新增一级「语音输入」（`voiceMode:toggle`，带动态勾选），点一次进入 / 再点一次退出；插件清单排除 `voiceInput` 与 `aiRecorder`，避免重复配置 | `DurnMenuActions.swift` |
| composer | `CandidatePanel.showVoiceInput(...)` 把**同一个 NSPanel** 整体换成左「状态 + 实时转译」(标注 3) / 右「本次会话累积结果」(标注 4)，复用固定居中 / 拖拽位置 / 主题；`canBecomeKey` 仅语音模式为 true 以支持编辑；Esc 或「返回键盘输入」退出 | `CandidatePanel.swift` / `DurnVoiceInputPanelView.swift` / `DurnInputController.swift` |
| 后端路由 | 系统 `SFSpeechRecognizer(zh-CN)` 优先；不可用 → 本机离线模型；都没有 → **只录音 + 手动编辑**，明确显示「本地兜底未安装」，绝不伪造转写 | `DurnASRBackends.swift` / `DurnVoiceInputSession.swift` |
| 本地兜底 | 真实 `AVAudioConverter` 重采样到 16kHz 单声道 PCM WAV，真实 `Process` 调 `whisper-cli -m … -l zh --no-timestamps -otxt -of …`，读输出 txt；失败按 `localUnavailable/localFailed/localEmpty` 区分 | `DurnLocalASRBackend` |
| 安装脚本 | `scripts/install-local-asr.sh`（brew 装 whisper-cpp + 下载 ggml tiny/base/small/medium，装到 `~/Library/Application Support/Durn/{bin,models}`），随 app 放进 Resources；界面「安装本地兜底」把可运行命令复制进剪贴板 | `install-local-asr.sh` / `build-app.sh` |
| 四个动作 | 编辑（`NSTextView` 可编辑，改回写会话真源）/ 复制（真实写剪贴板）/ 发送（复用 K-028 上屏链路）/ 清空（两步确认），四处读同一个 `DurnASRTranscriptBuffer` | `DurnVoiceInputSession.swift` |
| 后处理 | YueliLibrary 算法 Swift 移植 + 用户口径增强，见下 | `Sources/DurnCore/DurnASRText.swift` |

**YueliLibrary → Swift 移植清单**（`asrInputSanitize.ts` / `asrInputMerge.ts`）：
CJK ≥40% 判据与中英混排空格、噪声双字 `(.{4,})(你它|它你|啊啊|嗯嗯)(.{4,})`、
连续重复折叠 unit 3…24（递归）、近距重复 n-gram 4…22（2.5× 窗口）、
短窗高频 stutter（w 4…16、≥3 次、span ≤ w·n·1.35）、
后缀-前缀重叠拼接、单调增长 `pickMonotonicPartial`、三态 `baseText/partialText/displayText`、
final 才落盘、引擎分流（离线整行只做去空格 + exact repeat）。
断句 5 级优先级（force > 硬时长 > VAD 句末 > 字数 > 呼吸时长）保留，字数阈值换成
`10 / 15 / 20 / 22`。

**本轮新增的断句与标点规则**（`DurnASRParameters` 是唯一参数真源）：

- `softBreathChars=10`（正常口语下限）、`targetPhraseChars=15`（收句）、
  `maxPhraseChars=20`（用户「理论上最长 20 字」）、`hardCapChars=22`（上游硬护栏）、
  `breathMs=7000`、`hardCapMs=12000`、`silenceBoundaryMs=300`、`paragraphSentences=4`。
- macOS 没有鸿蒙的 VAD 事件码，用「partial 文本稳定超过 300ms 且 ≥10 字」近似句末线索。
- `punctuate`：保留系统 ASR 已给的标点；≥10 字在最后一个语义边界（连词 / 语气词）后插
  逗号；疑问句末问号、感叹词末叹号；≥15 字收句号；不改任何正文汉字。
- `segment`：离线模型整段返回时，在 [10, 20] 字窗内优先于连词 / 语气词处切，
  找不到边界则 20 字硬切，切完逐句补标点；每 4 句插空行分段。
- 诊断实测：`"今天天气很好我们去公园散步然后顺便买点水果回来"` →
  `["今天天气很好我们去公园散步，", "然后顺便买点水果回来，"]`。

### ③ 行业算法最佳实践与研究成果（口径与出处，区分已实现 / 未实现）

| 结论 | 出处 | 本轮状态 |
|---|---|---|
| 「规则优先 + 模型修正」两阶段：CRF/规则先处理确定性标点，剩余交深度模型；实测较纯模型降 35% 错误率、减 60% 算力 | 百度智能云《智能文本后处理：为语音识别结果精准添加标点符号》《…注入标点生命力》 | ✅ 规则层已实现；**模型层未随包** |
| CT-Transformer（上下文感知 Transformer）做字符级标点预测；`ct-punc-online` 流式增量推理 <50ms，配合 VAD | FunASR 标点恢复模型介绍（CSDN 转载，属二手资料，非论文原文） | ⚠️ 仅作架构参考，未接入 |
| 融合声学/韵律特征 F1 较纯文本模型 +12%；Focal Loss 缓解标点类别不平衡；INT8 量化约 3× 加速；chunk 增量解码延迟 <150ms | 同上百度智能云文章 | ⚠️ 未接入（无本地模型） |
| 静音段 >300ms 常对应句末；基频下降提示陈述句终结、语调上升提示疑问 | 同上 | ✅ 用 `silenceBoundaryMs=300` + partial 稳定时长近似；**未做真实音高/基频分析** |
| 用开源中文纠错语料去标点构造训练数据、多语料加权微调 CT-Transformer 做实时标点恢复 | 中国专利 CN120998203B《一种基于高效语料筛选的实时标点恢复方法》 | ⚠️ 未接入 |

**诚实边界**：上表所有「模型层」结论本轮**均未落地**，仓库里没有标点预测模型、没有
VAD 声学模型、没有论文原文引用（来源为厂商技术文章 / 专利摘要 / 二手转载）。
本轮只交付可验证的规则层，并在 UI / 报告里明确标注，不把「参考了某算法」说成「实现了某模型」。

### ④ 回归证据

- `test-all.sh` 7 步全绿：`summary: 186 passed, 0 failed`、
  集成 `4 passed, 0 failed`、候选窗 `5→5 / 7→7`、universal 四可执行文件 `arm64 + x86_64`。
- `--diagnose-voice` `healthy=true`：两栏真实渲染、`renderedTranscript == expectedTranscript`、
  五个动作按钮在真实 UI 树里、`copyWorked/clearWorked=true`、`screenshotUsable=true`、
  `flushAt15=target_15_chars`、`flushAt20=max_20_chars`、`hasPunctuation=true`、
  `recordingStarted=false`（诊断不占麦克风）。
- 证据图 `dist/voice-composer.png`（172KB，window-server 取图）。
- `scripts/test-voice.sh` 门禁逐字段断言；`tests/Unit/VoiceInputTests.swift` 10 个用例。

### ⑤ 已知边界（不粉饰）

- 本机 `speechAuthorized=false`（语音识别权限「待授权」），所以当前 `route=unavailable`，
  诊断截图如实显示「无可用识别引擎 · 本地兜底未安装」。点「申请权限…」后才会走系统 ASR。
- **本地兜底通道本轮没有真实离线推理证据**：CLI / ggml 模型按用户选择不随包，本机也未安装。
  已提供可执行安装脚本与真实 `Process` 推理代码，但未跑过一次真模型推理，不能宣称「兜底已验证可用」。
- composer 语音模式为支持编辑会让面板成为 key window；「发送」上屏到宿主输入框仍需实机验证
  IMK 焦点切换后的 `client()` 是否有效；「复制」是不依赖焦点的可靠通道。
- 未做真实鼠标拖拽、真实语音录音、编辑/复制/发送/清空的全链路实机验收；
  未执行 `sudo ./scripts/install-dev.sh` → 注销重登 → `--verify`。
- 仍是 ad-hoc 未签名 / 未公证包；本轮改动未提交 git。

**状态**：代码 + 单测 + 诊断门禁 FIXED；**系统 ASR 授权后录音、本地兜底模型安装后推理、
以及实机焦点行为仍待验收**。

---

## K-031 隔空传送（真实设备发现 + 6 位连接码）与 `-`/`=` 方向键语义

**触发**：用户要求「隔空传送第一界面列举连接设备和对应功能，以蓝牙 / Wi-Fi / 地理位置等信息
识别协作共享机器，点击生成当前设备的连接码，其他机器输入连接码即可连接到当前机器」；
参考图为设备列表页、设置页、以及「本机匹配码 5 分钟内有效 · 779512」6 位数字弹窗。
同时要求「composer 选择翻页支持 `-` 等效向上键、`=` 等效向下」。

### ① 关键判断：复用已有真实链路，不重写假链路

调研确认 `Sources/DurnSync/` 已是一套真实实现：Bonjour `NetService` / `NetServiceBrowser` +
POSIX TCP socket + `MultipeerConnectivity` + 接收端人工确认 + 审计日志 + 冲突保留两份。
因此本轮**不新建传输协议**，只补「独立窗口 / 设备功能列表 / 6 位 TTL 连接码 / 环境探测」。
默认 `SyncState.enabled=false`，打开窗口是一次显式授权动作，此时才真正 `start()` 广播与端口。

### ② 真实实现清单

| 文件 | 内容 |
|---|---|
| `Sources/DurnSync/DurnAirTransferCode.swift` | 6 位 ASCII 数字、5 分钟 TTL（`ttlSeconds=300`）、单次消费、错误摘要不误伤正确码、原子写 `~/Library/Application Support/Durn/sync/air-transfer-code.json` |
| `Sources/DurnSync/LocalSyncCoordinator.swift` | `handlePairRequest` 同时接受持久串码摘要与临时连接码摘要（保持旧协议兼容）；新增 `issueAirTransferCode` / `activeAirTransferCode` / `invalidateAirTransferCode` / `connect(withAirTransferCode:peerKey:)` / 定向 `sendText(_:to:note:)` |
| `Sources/DurnSync/DurnAirTransferEnvironment.swift` | `CBManager.authorization`、`CWWiFiClient` 接口名、`CLLocationManager().authorizationStatus`、LAN/蓝牙通道真实运行状态；SSID 默认不读（避免触发定位授权弹窗） |
| `Sources/DurnInputService/DurnAirTransferWindowController.swift` | 界面 1：环境线索 + 已关联设备 + 附近设备 + 关联其他设备 + 传给其他人；界面 2：本机匹配码弹窗（6 格数字、倒计时、复制 / 重新生成 / 作废、反向输入连接码连接） |
| `Sources/DurnInputService/DurnAirTransferDiagnostics.swift` | `--diagnose-air-transfer` 探针，隔离临时目录，真实打开两页并取图 |
| `Sources/DurnInputService/DurnSyncPluginRuntimeState.swift` | 修复 K-026 遗留假配置：`sync` / `clipboard` / `airTransfer` 插件开关改为读写 `SyncState.enabled` |
| `Sources/DurnInputService/DurnMenuActions.swift` | 唯一「隔空传送…」入口；插件子菜单排除同名开关 |
| `Sources/DurnInputService/KeyEventMapper.swift`、`DurnInputController.swift` | `-`/`=` 事件层方向键映射 + 可测的 `DurnKeyEventSnapshot` 全路由 |
| `scripts/test-air-transfer.sh`、`tests/Unit/AirTransferTests.swift` | 门禁与 13 个新用例 |

### ③ 反「假实现」的三条硬约束

1. **设备名不编造**：列表只来自 `SyncState.pairedDevices` 与 `LocalSyncCoordinator.discoveredPeers`；
   空列表明确写「未发现设备 · 需在另一台 Mac 打开…；列表不会编造设备名」。诊断把参考图里的
   `Zhang 的 MacBook Pro` / `Rye'ZFold` / `Macbook2015-1T` 列为黑名单逐项断言。
2. **功能列表只对真实方法负责**：`sendText` / `syncNow` / `confirmPending` / 通道状态；
   离线设备不会显示「可传送」，未配对设备只列「输入连接码配对」。
3. **地理位置不假装能识别设备**：项目没有云端服务、没有坐标库。只读取系统授权状态作为
   「为什么没发现设备」的线索，UI 与 `boundaryNote` 原样写明「不获取坐标、不用于识别设备、不上传」。
   这比按参考图编一个 proximity 更诚实。

### ④ `-`/`=` 的分层（本轮最容易踩的坑）

`InputSession.handle(KeyInput(key: "-"))` **必须继续当标点**，否则 `my-file.md` 会坏，
且 `InputBehaviorTests.punctuation_maps_symbols_and_hyphen_in_url` 会反向失败。
因此只在**事件层**加条件：

```swift
// DurnInputController.keyInput(for: DurnKeyEventSnapshot)
let selectionActive = candidateSelectionActive(
    candidateCount: snapshot.candidateCount, panelVisible: snapshot.panelVisible)
let directional = selectionActive
    ? KeyEventMapper.directionalKey(for: snapshot.keyCode,
                                    characters: snapshot.characters,
                                    modifiers: snapshot.modifiers)
    : nil
if directional == nil, !snapshot.composition.isEmpty,
   let symbol = snapshot.characters, symbol.count == 1,
   KeyInput(key: symbol).isPunctuation {
    return KeyInput(key: symbol, modifiers: mapped)
}
```

- 选词态（有候选 + 面板可见）：`-` → `up`、`=` → `down`，覆盖旧的 `prevpage/nextpage`。
- 非选词态 / Shift+- (`_`) / Option 组合：仍是字面标点。
- `PageUp` / `PageDown` 继续承担真正的翻页；footer、设置页、关于页文案同步改成
  「↑↓ 或 - / = 选择 · PageUp/PageDown 翻页」。

### ⑤ 回归证据（2026-11-27）

- `test-all.sh` 扩到 **8 步**全绿：单测 `200 passed, 0 failed`、集成 `4/0`、候选窗 `5→5 / 7→7`、
  语音 composer `healthy=true`、隔空传送两页 `healthy=true`、universal `4/4 arm64+x86_64`。
- 打包 app 内 `--diagnose-air-transfer`：`healthy=true` / `windowMapped=true` /
  `devicesScreenshotUsable=true` / `screenshotUsable=true` / `menuHasSingleEntry=true` /
  `codeTTLSeconds=300`；`--print-menu` 中「隔空传送…」只出现 1 次（第 66 行）。
- `Info.plist` 实测含 `NSLocationWhenInUseUsageDescription`；
  `scripts/build-dev.sh` / `lib.sh` / `Package.swift` 均补齐
  `CoreBluetooth` / `CoreWLAN` / `CoreLocation` 链接。
- 证据图 `dist/air-transfer-devices.png`（487KB）、`dist/air-transfer-code.png`（522KB），
  均来自 `DurnWindowCapture` 的 `window-server` 真实取图。
- 最终产物：
  - `dist/Durn-0.1.0-macos-universal.zip` sha256
    `f5981bd71c3337067f5bf1c8960ff15be85c04895cdb6d3e454a239689421522`
  - `dist/Durn-0.1.0-unsigned.pkg` sha256
    `ec2e0bfe0963c13ca2fa80f38090c1175985eb7f9721d85a61cbedc2b77d4c02`

### ⑥ 已知边界（不粉饰）

- **两台 Mac 的真实连线尚未实机验收**：本机诊断里 `discoveredCount=0 / pairedCount=0`，
  是「未启动发现」的真实状态。连接码校验、消费、配对请求入队与旧串码兼容都有单测覆盖，
  但没有跨两台机器的 Bonjour/MPC 握手证据。
- 6 位连接码是短时身份确认码，不是加密密钥；网络只传 FNV 摘要，配对仍需接收端人工确认。
- 蓝牙/Wi-Fi/定位只提供环境线索，不用于设备识别；未接入任何地理位置服务。
- 仍是 ad-hoc 未签名 / 未公证包；本轮改动未提交 git；
  `dist/Durn-0.1.0-macos-x86_64.zip` 旧 x86_64-only 包仍在，不要使用。

**状态**：代码 + 单测 + 8 步门禁 + 打包 app 诊断 FIXED；**双机实机配对仍待验收**。

---

## K-032 剪贴板历史：完全复用 Perch 的列表 / 保存 / 搜索机制（2026-11-27）

用户要求：「剪贴板同步，完全复用 github.com/zhyr/perch 的剪贴板历史功能，
包含列表、保存机制、搜索机制等，Perch 的其他功能不需要」。

### ① 调研结论（真源码，不是照着截图仿列表）

浅克隆 `/tmp/perch-src-69620`，当前提交
`d3265bc "Clipboard <99, save all history in base, but list on UI latest 99"`。
完整调研报告见会话工具结果 `chatcmpl-tool-81f3918a6a508610.txt`。

**关键坑**：Perch 当前 `DataStore.swift` 已把分页改成
「SQL 分批取行 + 内存去重取 99 条」，但 `DataStoreTests` / `PaginationLogicTests`
仍调用已被删除的 `clipboardHistoryUpdatedMsDesc()` 与
`fetchClipboardHistoryPage(startMs:endMs:limit:offset:)`。也就是说
**Perch 自己的测试在当前提交上编不过**，不能声称「照搬测试全绿」。
本轮以当前源码为真源，测试按新 API 重写。

### ② 「完全复用」与「不复用」的边界

**逐行等价复用**（`Sources/DurnInputService/DurnClipboardHistory{Core,Store,Monitor}.swift`）：

| 机制 | Perch 真源 | Durn 实现 |
|---|---|---|
| 表结构 | `maintree` + `chunk` + 4 个索引 | 同 schema（去掉 AI 打标的 `tag`/`item_tag`） |
| 保存 | `externalInsert` 60s 聚合、过短复制先入库再清理 | `insertExternal` + `recordExternalText` |
| 自我复制 | `performSelfCopy` 只更新 `updated_at`/`last_copied_at` | 同名方法，不新增 chunk |
| 列表 | `fetchClipboardRecentUnique(limit:)`，`batch=limit+100` 分批 + `dedupeKey` 去重 | 同名 SQL 与分批算法 |
| 总数 | `COUNT(*) ... WHERE m.kind='clipboard'`（含重复行） | `totalCount()` |
| 搜索 | `LOWER(content) LIKE ? ESCAPE '\' OR LOWER(title)`，`\`/`%`/`_` 三级转义，`LIMIT 200` | `search(keyword:)` |
| 分页 | 按天分桶 → `PageUnit` → 内存切片，四级游标回退 | `DurnClipboardPager` |
| 采集 | 0.5s `Timer` 加 `.common`、`changeCount`、3s pending 窗口、敏感类型过滤、图片 PNG 存档 | `DurnClipboardMonitor` |
| 常量 | 60_000 / 5 / 10 / 99 / 200 / 800 / 20 / 0.26s | `DurnClipboardConfig` |
| 文案 | 「共 N 条 · 显示最近 M 条」「共 X 条 · 第 p/N 屏」 | `DurnClipboardHistoryCenter` |

**明确不复用**（用户要求）：记录树 UI / 笔记、AI 打标 `TagAIService`、Markdown 归档、
iCloud `SyncWatcher`、全局快捷键 `HotkeyManager`、`KeychainStore`、`RecordEditor`、
SwiftUI 外壳。视图层按 Durn 的 AppKit + `DS` 设计系统重写。

**两处如实记录的实现差异**（不假装一致）：
1. Perch 用 `journal_mode=DELETE + synchronous=FULL` 是为 iCloud 整文件替换设计的；
   Durn 没有 iCloud 同步，复用项目已有的 `DurnDatabase`（WAL / NORMAL）。
2. Perch 启动即自动采集剪贴板；Durn 按插件权限分级，**默认不采集**，
   第一次打开「剪贴板历史…」窗口视为一次明确授权才启动 0.5s 轮询；
   用户手动暂停后写进 `clipboard-history/capture-config.json`，重新打开窗口不偷偷恢复。
3. Perch 的「返回」回到笔记主列表；Durn 没有笔记列表，因此搜索态「返回」退回历史、
   历史态关闭窗口，两处都是真实动作，不做空壳按钮。
4. 行尾图标按 Durn 的真实能力做成三个明确按钮「复制 / 上屏 / 发送」：
   `发送` 复用 `LocalSyncCoordinator.sendText(_:scope:.clipboard)`，
   `上屏` 复用录音笔/语音输入共用的 `DurnRecorderActions.sendTextNotification`，
   不新造第二套同步协议。

### ③ 反假实现的硬约束

- 菜单「剪贴板历史…」**只出现一次**，指向真实 `openClipboardHistory`；
  `--print-menu` 第 66 行实测唯一。
- 「清空」是 `NSAlert` sheet **二次确认**后调 `store.clearAll()`；
  诊断断言按钮的 `toolTip` 与 selector，不允许直接删。
- 「发送」在没有在线已配对设备时**如实显示** `没有在线的已配对设备`，
  绝不显示「已发送」的假成功。
- 「开始/暂停记录」真的 `Timer.start()/stop()`，配置原子写盘并可被新进程读到。
- 「复制」写真实 `NSPasteboardItem` + `com.durn.selfcopy.clipboard` 标记，
  monitor 识别后只回写时间戳；历史不会因反复复制而自我增殖。
- 敏感剪贴板类型（Concealed / Transient / AutoGenerated / 1Password）绝不入库。
- 附件删除有路径穿越校验，只允许删本 root 下 `images/` 前缀的文件。
- 搜索结果页两行「项目周报 50% 完成度」是**真库里的两条重复 chunk**，
  Perch 的 `searchChunks` 本来就不去重，不是复制粘贴的假数据。

### ④ 落地文件

- `DurnClipboardHistoryCore.swift`：路径、常量、TimeUtil、CaptureFilter、Preview、
  SearchQuery 转义、SensitiveTypes、CapturePolicy、Models、Pager。
- `DurnClipboardHistoryStore.swift`：schema / insert / selfCopy / delete / clear /
  recentUnique / totalCount / treeCount / search / savePNG。
- `DurnClipboardMonitor.swift`：Session + 0.5s 采集 + 图片解码。
- `DurnClipboardHistoryCenter.swift`：唯一状态真源与全部动作。
- `DurnClipboardHistoryWindowController.swift`：AppKit 两页视图（历史 / 搜索结果）。
- `DurnClipboardHistoryDiagnostics.swift` + `--diagnose-clipboard-history`。
- `tests/Unit/ClipboardHistoryTests.swift`（21 例）、`scripts/test-clipboard-history.sh`、
  `test-all.sh` 扩到 **9 步**。
- 数据落在 `~/Library/Application Support/Durn/clipboard-history/`：
  `clipboard-history.sqlite`、`images/<yyyy-MM-dd>/img_<ms>_<hex>.png`、`capture-config.json`。

### ⑤ 回归证据（2026-11-27）

```text
TESTALL_EXIT=0
== 2/9 unit tests ==       summary: 221 passed, 0 failed
== 3/9 integration tests== summary:   4 passed, 0 failed
== 8/9 clipboard history == PASS（列表页 513165B / 搜索页 353702B，window-server）
== 9/9 universal ==        PASS: 4 个可执行文件均为 universal binary
== all checks passed ==
```

`--diagnose-clipboard-history` 用隔离临时库播种 20 条真实 chunk（昨天 3 + 今天 14 + 重复 3），
断言：`共 20 条 · 显示最近 17 条`、2 个日期桶、三屏 `10 / 4 / 3`、
「共 14 条 · 第 1/2 屏」、`50%`→2 命中、`user_`→只命中 `user_id`、`HELLO`→1、
空词→0、复制/标记/自我复制不增行/上屏通知/发送诚实回报/清空 20 行/采集开关/菜单唯一。

最终打包 app 内重跑：`healthy=true`、`windowMapped=true`、
`screenshotUsable=true`、`searchScreenshotUsable=true`、`menuHasSingleEntry=true`。

证据图 `dist/clipboard-history.png`（600KB）、`dist/clipboard-history-search.png`（354KB），
均为 `DurnWindowCapture` 的 `window-server` 真实取图。

### ⑥ 已知边界（不粉饰）

- **只在本机进程内采集**：输入法进程退出 / 重新启用输入法后，轮询随配置恢复；
  停止期间发生的外部复制不会补录（与 Perch `stop()` 语义一致）。
- **没有跨设备剪贴板同步的实机证据**：发送走的是已交付的 transferRequest 通道，
  但本机诊断没有在线已配对设备，只验证了「如实回报失败」；双机握手仍沿用 K-031 待验收项。
- **搜索页大块空白**是真实状态（只有 2 条命中），不是布局 bug。
- 仍是 ad-hoc 未签名 / 未公证包；本轮改动未提交 git；
  `dist/Durn-0.1.0-macos-x86_64.zip` 旧 x86_64-only 包仍在，不要使用。

**状态**：代码 + 21 条单测 + 9 步门禁 + 打包 app 诊断 FIXED；
**双机剪贴板同步实机验收仍待做**。

---

## K-033：AI 提示词 / 常用语管理窗口、标题与编码召回、正文上屏（2026-11-27）

### ① 用户诉求与只读审计结论

用户要求：「可以打开一个窗口，在这里添加和保存；用户输入标题或者编码时，右侧窗口直接显示
指令或者常用语；选中直接将对应的内容详情插入输入框中。」并延续 K-026 的硬约束：
**每一个界面 / 配置 / 交互都必须真实有效，不接受假实现。**

审计确认**已有真实现**：`user_dictionary` / `phrases` / `prompts` 三张 SQLite 表 +
完整 CRUD + 索引迁移；`phrase.personal` / `prompt.library` 两个 Provider 真读库出候选；
设置页数据管理有添加 / 删除 / 导入 / 回滚 / 刷新。

**真实缺口 4 个**：

1. 数据管理页**没有编辑**：表格是只读 label，`upsert` 永远用新 UUID。
2. 右侧详情**只显示 `content.primary` 单行截断**，`content.raw` / `context.template` 从不进 UI。
3. **上屏的是名称不是正文**：prompt 候选 `primary = record.name`，正文只在 `raw` / `template`；
   phrase 候选 `primary` 恰是全文，所以只有 phrase 天然满足。
4. **输入标题召回 prompt 完全没有**：`PromptStorageLookup` 忽略 input 返回全部，
   `IntentMatcher` 只匹配 `triggerTerms`；「配置 AI 助手的提示词…」菜单只编辑
   `DurnSettings` 的两个自由文本模板，与 `prompts` 表无关。

### ② 设计决策（为什么这样改）

- **不新增表 / 不新增数据文件**：管理窗口直接读写已有 `phrases` / `prompts`，
  保存后既有 Provider 立刻召回，没有第二段同步。rowID 用
  `\(kind):\(builtin ? "builtin." : "user.")\(code)` 编码类型与内置标记，**不需要 schema 迁移**。
- **绝不改 `content.primary`**：去重键、点击调权词、学单词模式、既有单测都依赖它。
  新增唯一真源 `Candidate.commitText`（`Sources/DurnProtocol/Candidate+Snippet.swift`）：
  `personal_prompt_library` → `context.template`（回退 `content.raw`），其余 → `primary`。
  `InputSession.commit` / `ActionDispatcher`（commit / preview / copy）/ 控制器 copyText
  **全部走这一个真源**，所以空格 / 数字 / 回车 / 双击 / 动作按钮一致。
- **`content.raw` 不能全局当全文**：拼音习惯纠正用它存原始串，DDB 候选更把它写成输入编码。
  判定严格按 `metadata.source`；`durn.native` 的 prompt/phrase 候选 primary 已是整句正文。
- **内置清单单一真源**：`scripts/gen-snippet-builtins.py` 从 `assets/durn-base.tsv` 中
  `type=prompt|phrase|sentence` **且带第 5 列 abbrev** 的 13 行生成
  `Sources/DurnInputService/DurnSnippetBuiltins.swift`；`--check` 强制一致，门禁会跑。
  没有缩写码的 phrase 行是普通词库词条，不是快捷指令，不进管理窗口。
- **内置项播种到 SQLite**（首次打开窗口）是为了补齐「输入中文标题」召回；
  缩写 / 拼音召回仍由 DDB 负责，因此内置项 triggerTerms **只放短标题**，
  避免候选栏同时出现 DDB 与 SQLite 两条同义候选。
- **内置项编辑 = 另存为自定义**（不覆盖 TSV 种子），删除是真删，
  「恢复内置」只补回缺失项。所有按钮都有真动作，没有禁用占位。
- **菜单**：新增唯一一级入口「提示词 / 常用语…」；旧「编辑自定义短语…」重定向到
  同一个真管理窗口（原先只开 `.data` 页，只有增删不能编辑）。两个
  「配置…Prompt…」保留，它们真实写 `DurnSettings` 的两个模板字段，与提示词库不是一回事，
  `--print-menu` 全树 91 行 `duplicate titles: NONE`。
- **详情区**：只有 `needsFullTextDetail` 的候选才插入 `NSScrollView + NSTextView` 全文区。
  两种情况：① 显示名 ≠ 正文（提示词库候选）；② 输入**内置缩写码**由 DDB 召回的长指令
  （`durn.native` 的 prompt/phrase/sentence 且正文 >12 字，`primary` 已是整句但
  240pt 单行标签会截断）。普通中文词保持原单行布局，
  `--diagnose-panel` / `test-panel.sh` 的 `5→5 / 7→7` 门禁不破。
  诊断断言 `nativeDetailFullText == "请审查以下代码并给出改进建议"`。

### ③ 反假实现硬约束

- 新增 / 编辑 / 删除 / 恢复内置 / 复制为自定义 / 上屏选中 / 搜索 / 刷新 / 关闭
  全部是真写库或真动作；「上屏选中」走 `DurnRecorderActions.sendTextNotification`
  （与录音笔、剪贴板同一 IMK 通道），并支持**单击行选中**，诊断验证切到不同行
  发出的正文确实不同。
- 编码校验（字母数字 `._-`、≤64 字符）、空标题 / 空正文、编码全局唯一（两张表合并查）
  都在 `save()` 里真抛错；「把 A 的编码改成 B」不再静默覆盖 B。
- `--diagnose-snippets` 用隔离临时 `DurnRuntime`，不碰真机
  `~/Library/Application Support/Durn/database/durn.sqlite`；
  召回走生产 `CandidateManager`，详情走真实 `CandidateDetailView`，
  上屏走真实 `ActionDispatcher` / `InputSession`。
- 两页截图由 `DurnWindowCapture` 取图并输出 `screenshotSource`；
  `scripts/test-snippets.sh` 的 EXIT trap 保留真实退出码，不会「报错但 PASS」。

### ④ 落地文件

- 新增：`DurnProtocol/Candidate+Snippet.swift`、
  `DurnInputService/DurnSnippetBuiltins.swift`（生成）、`DurnSnippetLibraryCore.swift`、
  `DurnSnippetLibraryWindowController.swift`、`DurnSnippetDiagnostics.swift`、
  `tests/Unit/SnippetLibraryTests.swift`（9 例）、
  `scripts/gen-snippet-builtins.py`、`scripts/test-snippets.sh`。
- 修改：`DurnCore/IntentMatcher.swift`（名称参与匹配）、`ActionDispatcher.swift`、
  `DurnSession/InputSession.swift`、`DurnInputService/DurnInputController.swift`、
  `CandidatePanel.swift`、`DurnMenuActions.swift`、`DurnIMK/main.swift`、
  `tests/Unit/main.swift`、`tests/Unit/MenuLayoutTests.swift`、`scripts/test-all.sh`（**10 步**）。
- 证据图：`dist/snippet-library.png`（515KB）、`dist/snippet-library-editor.png`（343KB）。

### ⑤ 回归证据（2026-11-27）

```text
TESTALL_EXIT=0
== 2/10 unit tests ==     summary: 230 passed, 0 failed
== 3/10 integration ==    summary:   4 passed, 0 failed
== 5/10 candidate panel == PASS: 5 → 5 行，7 → 7 行
== 9/10 snippet library == PASS（列表页 515103B / 表单页 343368B，window-server）
== 10/10 universal ==      PASS: 4 个可执行文件均为 universal binary
== all checks passed ==
```

打包 app 内 `--diagnose-snippets`：`healthy=true`、`windowMapped=true`、
`listScreenshotUsable=true`、`editorScreenshotUsable=true`、`menuHasSingleEntry=true`、
`statsText="内置 13 条 · 自定义 0 条 · 当前显示 13 条"`。`--print-menu` 91 行无重复，
「提示词 / 常用语…」恰好 1 次。

### ⑥ 已知边界（不粉饰）

- **内置项与 DDB 是两份物理数据**：内置清单播种到 SQLite 后，DDB 里同文条目仍由
  `durn.native` 独立召回（按拼音 / 缩写）。这是刻意的：管理窗口要可编辑副本，
  DDB 是只读引擎词库。用户输入缩写时看到的是 DDB 候选（primary 已是正文全文），
  输入中文标题时看到的是 SQLite 候选（primary 是名称、右侧显示全文）。
- **「AI 助手 / 边写边译 Prompt」两个菜单项**仍只编辑 `DurnSettings` 的本地模板字段，
  第三列明确标注「未接入模型、不发起网络请求」，它们**不是**提示词库条目，本轮没有伪装成 AI 执行。
- **设置页 `.data` tab 仍可看到内置项**（同一张 SQLite 表），在那里删除后
  用管理窗口「恢复内置」可补回；两处入口操作的是同一真源。
- 未做：内置项的版本升级迁移（TSV 改了但已播种的同 code 行不会自动更新，
  需删后恢复）；提示词内的 `{text}` 变量插值；跨设备同步提示词库。
- 实机验收仍待做：装机后在宿主输入框里输入标题 / 编码 → 看右侧全文 → 选中插入正文；
  以及管理窗口真实鼠标点击新增 / 编辑 / 删除 / 拖拽滚动 / 上屏选中。
- 仍是 ad-hoc 未签名 / 未公证包；本轮改动未提交 git。

**状态**：代码 + 9 条单测 + 10 步门禁 + 打包 app 诊断 FIXED；
**实机输入法宿主内「标题/编码 → 右侧全文 → 正文上屏」仍待人工验收**。

---

## K-034：截图 / 截图翻译 / 录屏 + socorin 完全本地集成（2026-11-27）

### ① 用户诉求

新增截图、截图翻译（mac 系统自带翻译 AI API 与 LLM API 两种）、录屏；
把 `https://github.com/huystr/socorin`（Tauri + Rust，截图 / 标注 / 录屏，文件默认本地保存）
的代码拖到本地「完全本地代码集成到新的 Durn」，且**前置条件是确认为真正的开源软件**。
延续 K-026 起的强约束：每个界面 / 配置 / 交互都必须真实有效，不接受占位或假实现。

### ② 开源合规核查（前置条件，先做再动手）

- `github.com/huystr/socorin` 当前 **404 / Repository not found**；`huystr` 账号存在但
  `public_repos = 0`。没有把不明来源代码直接合进 Durn。
- 真源判定：`NguyenDuyKy/socorin` 首个提交作者邮箱
  `160384947+huystr@users.noreply.github.com`，且 README CI badge / `package.json` /
  `Cargo.toml` 仍指向 `huystr/socorin` —— 原作者换账号后的真源，不是第三方盗版。
- `LICENSE` 是完整 **Apache-2.0**（202 行），`NOTICE` 为
  `Socorin / Copyright 2026 Socorin`；README 明确 "released under the Apache License 2.0"。
- 拖取到 `vendor/socorin/`：123 文件 / 11MB，HEAD
  `5f2f2e0ee7889301516d50a0f56730906497b42a`（Dau Ngoc Huy，Version 1.2.1）。
  clone 的 `.git` 元数据加入 `.gitignore`；`LICENSE` / `NOTICE` 复制为
  `assets/third-party/socorin-APACHE-2.0.txt`、`socorin-NOTICE.txt` 入库，
  并由 `scripts/build-app.sh` 随包放进 `Durn.app/Contents/Resources/`。
- 隐私审计：`socorin.com` 当前 302 到 `https://erp-686899.stringee.io/myrequest`
  （DNS `198.18.6.232`），官网 / 下载 / 更新 / 上传端点全部不可信。
  联网通道集中在 `share.rs`、`update.rs`、`tauri.conf.json` updater endpoints 与域名白名单。
  **完全本地集成一律不移植这些在线行为**。

### ③ 架构决策（用户明确选择）

| 决策 | 结论 |
|---|---|
| 集成形态 | **Swift 原生移植**：`vendor/socorin` 只作算法语义与许可证依据，不随包嵌入 Tauri / Rust / WebView helper，不新增构建链 |
| 翻译通道 | **三通道都要**：Apple Translation + OpenAI 兼容 LLM API + Apple Foundation Models |
| 权限归属 | **输入法进程内**：`CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`，不另起 helper，拒绝时如实降级 |

移植的语义来自 `capture.rs`（区域 / 全屏、显示器几何、本地 PNG）、`macos.rs`
（权限预检、App Translocation / 磁盘镜像导致授权失败）、`record.rs`
（系统 `screencapture -v`、一次只录一个、停止后落盘）、`src/editor/*`
（矩形 / 箭头 / 文字 / 高亮 / 画笔 / 编号 / 像素化七种标注）。

### ④ 本机系统 API 实测（不靠猜）

```text
macOS 26.7.3 / Xcode 27.2，DURN_MACOS_TARGET=12.0
Vision VNRecognizeTextRequest → OCR "Hello World 你好世界" 真实可用
CGPreflightScreenCaptureAccess → true；CGDisplayCreateImage → 3456×2234 真图
/usr/sbin/screencapture → 支持 -v / -R / -g / -G，真录出 MOV
Apple Translation → supportedLanguages=21、en→zh status=supported，
  但 TranslationSession(installedSource:target:) 报 notInstalled（语言包未下载）
Foundation Models → unavailable(deviceNotEligible)（本机 Apple Intelligence 不可用）
本机 Ollama qwen3.5 → OpenAI 兼容 HTTP 200；思考型模型单次翻译实测 30.8s
swiftc -target arm64-apple-macos12.0 -typecheck → 新框架 import + availability 分级可编译
otool -L → FoundationModels / Translation 为 weak link，旧系统不会启动即崩
```

两个真实的部署目标坑：
`Locale.Language` 是 macOS 13+ 类型，不能出现在返回类型里，否则整个翻译模块被抬到 13；
改成纯字符串 `DurnLanguagePair`，只在 `#available(macOS 15/26)` 分支内构造 `Locale.Language`。
`TranslationSession(installedSource:target:)` 仅 macOS 26+，15–25 走 `requiresOS26` 如实降级。

### ⑤ 落地文件

| 文件 | 职责 |
|---|---|
| `DurnCaptureCore.swift` | 路径 / 权限 / 真抓屏 / PNG / Vision OCR / 七种标注渲染 / `screencapture` 进程与落盘兜底 |
| `DurnTranslationProviders.swift` | 三通道翻译、语言对、LLM 配置 0600 持久化、失败状态不伪造 |
| `DurnCaptureCenter.swift` | 唯一状态真源：截图 / 标注 / OCR / 翻译 / 录屏 / 复制 / 上屏 / 清空全部动作 |
| `DurnRegionSelector.swift` | 透明全屏 overlay、鼠标拖拽选区、Esc 取消、坐标归一化 |
| `DurnCaptureWindowController.swift` | 三页 AppKit 窗口：截图与录屏 / 标注 / 截图翻译；每个按钮都调 Center 真动作 |
| `DurnCaptureDiagnostics.swift` | `--diagnose-capture`：隔离临时库、真 OCR、像素指纹、三通道、真录屏、菜单、两页截图 |
| `DurnMenuActions.swift` / `DurnPlugin.swift` | 唯一一级入口「截图 / 翻译 / 录屏…」；两个插件改 `requiresSetup` + `.screenCapture` |
| `tests/Unit/CaptureTests.swift` | 12 条单测 |
| `scripts/test-capture.sh` / `test-all.sh` | 新门禁；全量回归扩到 **11 步** |

### ⑥ 反假实现硬约束（逐条有证据）

- `CGDisplayCreateImage` 未授权返回 nil 就报错，**绝不返回空白图冒充截图**；OCR 识别不到就是空。
- 标注用 CGContext **真的烧进像素**，诊断用 12×12 像素指纹断言渲染前后不同；
  导出另存渲染图且**保留标注编辑态**（复用 `store()` 会清空标注列表，已修）。
- 三通道失败分别返回 `languagePackMissing` / `requestFailed` / `deviceNotEligible`，
  附真实原因；**不回填原文、不伪造译文**。本机 LLM 真返回「你好，世界」。
- LLM API Key 原子写 0600；`safeSummary` 只暴露主机 / 模型 / 是否已配置；
  诊断用**真实 JSON 编码结果**自检密钥未泄漏，门禁再 grep 一遍输出。
- 录屏不只验证参数：真起 `screencapture -v`、录 1.5s、SIGINT、检查 MOV 字节数。
  捕获真实 stdout/stderr；macOS 26 会先写系统 `ScreenRecordings` 再移动，
  沙箱 / TCC 拦住移动时主动**复制**本次 MOV 到目标路径，让本地保存真正成立。
- 菜单只保留一个一级入口；`screenshot` / `screenRecording` 已有真窗口入口，
  **不在插件清单里放一个点了没效果的假开关**（K-026 去重口径）。
- 诊断全异步且绑定 `@MainActor`：普通 `Task {}` 会把 `NSWindow` 建在 cooperative
  thread 上直接抛 `NSInternalInconsistencyException`（已修，不是放宽断言）。
- 页面容器用 AppKit 默认非翻转坐标系，只有图像画布 flipped —— 避免 K-028 的整页倒置。

### ⑦ 回归证据（2026-11-27）

```text
TESTALL_EXIT=0，test-all.sh 11 步全绿
== 2/11 unit tests ==   summary: 242 passed, 0 failed（新增 12 条 Capture）
== 3/11 integration ==  summary:   4 passed, 0 failed
== 10/11 capture ==     PASS（截图页 475083B / 翻译页 491164B，window-server）
== 11/11 universal ==   PASS: 4 个可执行文件均为 universal binary
```

最终打包 app 内 `--diagnose-capture`（`healthy=true`）：

```text
statuses            : languagePackMissing / ok / deviceNotEligible
translatedTexts     : "" / "你好 世界" / ""
ocrText             : "Hello World 你好世界"
annotatedPixelsChanged : true      realCapture : 3456×2234
recordingLiveStatus : mov-written   recordingLiveBytes : 398617   finalSaved : true
llmFileMode : 600    llmKeyNotInReport : true    menuCount : 1
captureScreenshotSource / translateScreenshotSource : window-server
```

`--print-menu` 92 行 `duplicate titles: NONE`，「截图 / 翻译 / 录屏…」恰好 1 次。
证据图 `dist/capture.png`（474758B）、`dist/capture-translation.png`（490853B）已人工审查：
录屏标题在按钮上方、预览标题在图片上方、三条状态说明完整、三对复制/上屏按钮均可见。

### ⑧ 已知边界（不粉饰）

- **系统翻译语言包未下载**：本机 `status=supported` 但 session `notInstalled`，
  Apple 通道如实返回 `languagePackMissing`，需到「系统设置 → 通用 → 语言与地区 →
  翻译语言」下载；**Foundation Models 本机 `deviceNotEligible`**，两条都不能假装成功。
- **LLM 默认走本机 Ollama** `http://localhost:11434/v1/chat/completions` / `qwen3.5`。
  思考型模型实测 30.8s，超时从 30s 放宽到 90s；endpoint / model / API Key 可在窗口里改。
- **WorkBuddy bash 沙箱**会拦 `screencapture` 把系统临时 MOV 移动到 `/tmp` 等路径
  （`Failed to save to final location` + file-delete 被拒）。已加「复制兜底」并在
  报告里区分 `recordingFinalSaved` 与 `recordingLiveOK`；**装机后非沙箱环境仍需人工验收**。
- 区域选区 overlay 的真实鼠标拖拽、权限拒绝后的降级、多显示器 / HiDPI 坐标、
  标注七种工具逐个手绘、录屏麦克风，均只有代码 + 参数 / 像素级证据，**待实机验收**。
- `vendor/socorin` 只作本地上游依据，**未随包分发 Tauri/Rust/WebView 代码**；
  随包只有 Apache-2.0 全文与 NOTICE。GPL-3.0 词库许可证结论仍待法务确认。
- 仍是 ad-hoc 未签名 / 未公证包；本轮改动未提交 git。

**状态**：代码 + 12 条单测 + 11 步门禁 + `--diagnose-capture` 打包 app 诊断 FIXED；
**实机截图 / 拖拽标注 / 三通道翻译 / 录屏落盘待人工验收**。

---

## K-035 选中/复制翻译 `Ctrl+S`、截屏翻译 `Ctrl+1`（2026-11-27）

### ① 用户诉求

> 「选中/复制翻译(Ctrl+s) 使用系统默认自带翻译，于截屏翻译(快捷键 ctrl+1)，使用系统自带翻译 api / ocr api、llm api 翻译兜底。」

延续 K-026 起的硬约束：每个界面、配置、交互必须真实有效，不接受「注册成功就当生效」的假实现。

### ② 只读调研：三个决定性事实

1. **「系统默认自带翻译」没有 Services 入口**。本机
   `/System/Library/CoreServices/pbs -dump_pboard | grep -i translat` 为空，
   `/System/Library/Services/` 里没有任何翻译服务；唯一可编程系统翻译 API 是
   `/System/Library/Frameworks/Translation.framework`。所以 `Ctrl+S` 只能复用 K-034 的
   Apple Translation 通道，**不能拿 LLM 译文冒充系统默认翻译**。
2. **合成事件无法验证 Carbon 热键回调**。`k035_probe4.swift` 实测：
   `InstallEventHandler(GetApplicationEventTarget())=0`、
   `RegisterEventHotKey Ctrl+S / Ctrl+1 = 0`（注册成功），但
   `frontmost=nil`、`LOCAL_KEYS=[]`、`FIRED_IDS=[]`——合成 `CGEvent` 被投递给真正的
   前台应用，命令行 probe 进程根本收不到。`GetEventDispatcherTarget()` 同样如此。
   **结论：注册 status=0 只证明系统接受了热键，回调必须由实机物理按键验收**。
3. **`AXIsProcessTrusted()=false`**，`AXUIElementCopyAttributeValue(kAXSelectedTextAttribute)`
   返回 `-25211`。选中文本需辅助功能授权，剪贴板读取无需授权 → 双通道设计。

### ③ 架构决策（含一处刻意的产品取舍）

| 决策 | 理由 |
|---|---|
| **IMK 事件层为主通道** | `handle(_:client:)` 原本把所有 control 按键放行；改为在放行前判定 `Ctrl+S / Ctrl+1`。该通道无需额外权限，且能用 `DurnKeyEventSnapshot` 纯函数单测 + 诊断完整验证。 |
| **Carbon 全局通道为辅** | 跨应用生效，但回调自动化不可验证；报告把 `registered` 与 `callbackVerified` 严格分开。 |
| **默认只全局注册 `Ctrl+1`** | Carbon 热键是系统级消费，回调里无法把按键「还给」宿主。`Ctrl+S` 是几乎所有应用的「保存」，全局接管会无条件破坏它。设置里保留显式开关并写明后果。 |
| **`Ctrl+S` 智能放行** | 只有 AX 读到选中文字、或剪贴板 `changeCount` 相对进程基线发生变化（用户刚复制）才消费；否则 `passThrough`，宿主照常保存。 |
| **350ms 双通道去重** | IMK 与 Carbon 可能同时命中同一次物理按键。 |
| **`Ctrl+S` 严格系统翻译** | 语言包未安装时如实显示 `languagePackMissing`，给「打开系统翻译设置」按钮；LLM 兜底默认关闭，用户显式开启才用。 |
| **`Ctrl+1` 三级链路** | 真抓屏 → Vision OCR → Apple Translation → 失败才走 LLM API，每级真实状态进 UI / 报告。 |

### ④ 落地文件

| 文件 | 职责 |
|---|---|
| `Sources/DurnInputService/DurnQuickTranslateCore.swift` | 路由、消费策略、双通道文本读取、设置 JSON 真源、去重、链路状态纯函数 |
| `Sources/DurnInputService/DurnGlobalHotKeys.swift` | Carbon 注册 / 注销、`EventHotKeyID` 分发、诚实的 `report`（回调验证单独字段） |
| `Sources/DurnInputService/DurnQuickTranslateCenter.swift` | 唯一状态真源；同步 `prepare`（消费决策）+ 异步 `execute`（真链路）；编辑后重新翻译仍走真 API |
| `Sources/DurnInputService/DurnQuickTranslateWindowController.swift` | 单页 AppKit 窗口：原文/译文可编辑、链路状态、6 个真设置开关、9 个真动作按钮 |
| `Sources/DurnInputService/DurnQuickTranslateDiagnostics.swift` | `--diagnose-quick-translate` 真探针 |
| `Sources/DurnInputService/DurnInputController.swift` | IMK 层把 `Ctrl+S / Ctrl+1` 从「control 一律放行」中豁免 |
| `Sources/DurnInputService/DurnMenuActions.swift` | 唯一一级入口「快速翻译…」 |
| `Sources/DurnIMK/main.swift` | 诊断子命令、启动前注册全局热键、usage |
| `tests/Unit/QuickTranslateTests.swift` | 15 条单测 |
| `scripts/test-quick-translate.sh` | 门禁脚本；`test-all.sh` 扩到 **12 步** |
| `scripts/lib.sh` | 测试二进制补 `-framework Carbon` |

### ⑤ 真实协议适配（K-034 代码同步修正）

`DurnTranslationProviders.llmTranslate` 原先对 `http://localhost:11434/v1/chat/completions`
发 `think:false`，实测 **Ollama 的 OpenAI 兼容端点会忽略该字段**：思考型 `qwen3.5 9.7B`
把 100 秒耗在 `reasoning` 上、`content` 为空，K-035 首次诊断如实报 `requestFailed`。
改用 Ollama 原生 `/api/chat` + `think:false` 后 **0.85 秒**返回真实译文。
现在只对「本机 Ollama 默认端点」自动切换协议，其它 OpenAI 兼容端点仍走标准
`/v1/chat/completions`；两条路径共用 `requestLLM`，失败一律返回真实 `status + detail`。

### ⑥ 回归证据

```text
TESTALL_EXIT=0，test-all.sh 12 步全绿
== 2/12 unit tests ==   summary: 257 passed, 0 failed（新增 15 条 QuickTranslate）
== 3/12 integration ==  summary:   4 passed, 0 failed
== 11/12 quick translate == PASS（窗口截图 627793B）
== 12/12 universal ==    PASS: 4 个可执行文件均为 universal binary
```

最终打包 app 内 `--diagnose-quick-translate`（`healthy=true`）：

```text
routerCtrlS / routerCtrl1 : selection / screenshot     routerStrict : true
passThroughWithoutText / passThroughStaleClipboard : true / true
consumeAXSelection / consumeFreshClipboard / consumeScreenshot : true / true / true
settingsPersisted / settingsAffectDecision / throttleDedupes : true / true / true
appleStatusSelection : languagePackMissing    appleHonest : true
selectionNeverUsedLLM : true（Ctrl+S 绝不用 LLM 冒充系统翻译）
ocrText : "Good morning, have a nice day"
chainStages : capture / ocr / apple / llm
llmStatus : ok   screenshotChannel : "LLM API"
screenshotTranslatedText : "早上好，祝您今天愉快。"
translationDiffersFromOriginal : true（不是回填原文）
screenshotSavedBytes : 12448（隔离目录真落盘，不污染用户目录）
carbonRegistered : ["Ctrl+1:screenshot"]   carbonCallbackVerified : false
systemServicesHaveTranslation : false   translationFrameworkPresent : true
menuCount : 1    editedTranslationCopied / sendTextNotificationText : true / "诊断编辑后的译文 ABC"
```

证据图 `dist/quick-translate.png`（613KB）已人工审查：标题 / 副标题 / 状态完整，
原文与译文两栏标题均在文本区上方，链路四级状态、6 个开关、两行 9 个按钮全部可见，
无倒置、无重叠、无截断。

### ⑦ 已知边界（不粉饰）

- **Carbon 全局回调尚未实机验收**：自动化环境无法合成真实 HID 按键，报告里
  `carbonCallbackVerified=false` 是如实的，绝不把 `RegisterEventHotKey status=0` 当生效。
  装机后必须物理按下 `Ctrl+1` 验证跨应用触发；`Ctrl+S` 全局化还需显式打开开关。
- **辅助功能未授权**：本机 `AXIsProcessTrusted=false`，选中文字读取不可用；
  未授权时窗口提示「复制后按 Ctrl+S」，剪贴板通道无需权限。
- **系统翻译语言包未下载**：`Ctrl+S` 在本机只会得到 `languagePackMissing` 与安装引导，
  **没有译文是真实状态**，不是失败实现；下载语言包后可直接得到系统译文。
- **`Ctrl+S` 与保存的产品冲突**：默认策略已最大程度保护（无明确意图就放行），
  但只要 AX 有选中文字或剪贴板刚变化，Durn 仍会接管。用户可在窗口关闭该热键。
- **LLM 兜底依赖本机 Ollama**：默认 `localhost:11434` + `qwen3.5`；未运行 / 模型缺失时
  如实 `requestFailed`，不伪造译文。原生 `/api/chat` 只对默认本机端点自动启用。
- 窗口「上屏译文」通过 `DurnRecorderActions.sendTextNotification` 发给 IMK 控制器，
  真实宿主输入框上屏效果仍待装机验收。
- **K-034 打包 app 复验本轮未跑完**：`--diagnose-capture` 在写出 `dist/capture.png`
  后卡在 `screencapture -v` 收尾（17 分钟无输出，已终止），
  `dist/capture-translation.png` 仍是 K-034 旧证据图。K-034 门禁在 `test-all.sh`
  第 10 步开发二进制里 PASS；该卡点需在非沙箱装机环境单独复验，不记为通过。
- 仍是 ad-hoc 未签名 / 未公证开发评估包；本轮改动未提交 git。

**状态**：代码 + 15 条单测 + 12 步门禁 + 打包 app 诊断 FIXED；
**全局热键物理按键、辅助功能授权、系统语言包安装后的 Apple 通道、宿主输入框上屏待实机验收**。

---

## K-036：AI API 配置与 AI 服务联通（2026-11-27）

### ① 用户诉求与真源核查

用户要求参考 DocCraft 的 AI 配置为 Durn 实现「AI API 配置 + AI 服务联通」，
并给出 `https://github.com/zhyr/doccfraft`。核查结论：

- `doccfraft` 拼写 404（GitHub API `Not Found`）；小写 `zhyr/doccraft` 的
  `git ls-remote` 能返回 HEAD `425913141ee71522df0c68d72a4cb1cf88353564`，
  但匿名 API 仍 404，判断为**私有仓库**。本地 `/Users/yr.z/work/DocCraft`
  的 remote 是 `https://github.com/zhyr/DocCraft.git`，以本地真实工作副本为真源。
- 参考文件：`src/core/llmendpoint.h/.cpp`、`src/settingsdialog.cpp`、
  `tests/tst_llmendpoint.cpp`。只借鉴设计语义，**DocCraft 的 Qt/C++ 代码不随 Durn 分发**。
- Durn 改前现状：K-034/K-035 只在截图翻译窗口里有 `endpoint / model / apiKey`
  三个字段，存 `capture/llm-config.json`；没有厂商预设、没有模型拉取、
  没有统一配置窗口、没有真 HTTP 连接测试。这够不上「AI API 配置 + 服务联通」。

### ② 架构决策（唯一真源，不新增第二套配置）

| 项 | 决策 |
| --- | --- |
| 配置真源 | `~/Library/Application Support/Durn/ai-config.json`，`0600`；`DurnAIConfiguration` 唯一定义 |
| 字段 | `vendor / apiBase / model / apiKey / embedModel / temperature / maxTokens / timeoutSeconds` |
| 厂商预设 | 与 DocCraft `kVendors` 对齐 **32 条**（5 本地 / 27 远程），含中文别名与本地/远程关键词搜索 |
| URL 规则 | `base → chatURL / modelsURL` 自动拼接，含 `/v1`、`/chat/completions`、`/models` 与阅粒官方 `/completions` 特例 |
| 密钥 | 密码态输入；留空回退 `DURN_AI_API_KEY` / `YUELIAI_API_KEY` / `VITE_YUELIAI_API_KEY`；`safeSummary` 与诊断 JSON 都不得出现明文 |
| 本机 Ollama | `DurnAIRequestStyle.ollamaNative` → `/api/chat` + `think:false`、`/api/tags`，避免 K-035 实测的 100s 思考链超时 |
| Anthropic | 原生 `/v1/messages` 不是 OpenAI chat，界面明确提示「不能直连」，**不假装可用** |
| 兼容层 | `DurnLLMConfigStore` 降级为投影代理：生产路径读写统一真源；诊断隔离目录仍读写旧 `llm-config.json`，不污染用户数据、不破坏 K-034 门禁 |
| 变更广播 | `DurnAIConfigActions.didChangeNotification`；`DurnCaptureCenter` 保存后立刻刷新 `llmConfig` |

新增 `Sources/DurnInputService/`：`DurnAIConfiguration.swift`、`DurnAIService.swift`、
`DurnAIConfigWindowController.swift`、`DurnAIConfigDiagnostics.swift`；
菜单新增唯一一级入口「AI API 配置…」；`main.swift` 新增 `--diagnose-ai`。

### ③ 服务联通是真 HTTP，不是状态位

- `DurnAIService.testConnection`：真 `GET modelsURL`、真状态码、真耗时、真模型列表。
- `DurnAIService.sendTestChat`：真 `POST chatURL`、真响应解析、真失败状态。
- `parseChatText` 只取 `content → output_text → choices[0].text`，
  `reasoning_content / reasoning / thinking` **绝不当答案**。
- 配置窗口 8 个按钮全部真动作：测试连接、拉取模型、发送测试对话、保存配置、
  恢复默认、打开配置文件…、在截图翻译里试跑、关闭。
- 诊断只连 `127.0.0.1:11434`，**不向任何远程厂商发请求、不上传内容**；
  门禁脚本显式断言 `chatDetail` 含 `127.0.0.1`。

### ④ 本轮真实修掉的问题

1. `--diagnose-ai` 首跑 `healthy=false`：断言写成 `catalog.count == 33`，
   而 DocCraft `kVendors` 实测 32 行。已把诊断、菜单 tip、注释统一改成 32。
2. 证据图里 API Key 显示一长串密码掩码圆点：`show()` 会 `render()` 回填控件，
   因此新增 `clearKeyDisplayForDiagnostics()` 并在 `showForDiagnostics()` **之后**调用；
   已保存的配置真源不动。最终 `dist/ai-config.png` 人工复核：密钥栏为空。
3. `AIConfigTests` 三处 `expect(...)` 漏了必填的第二个 message 参数，编译失败；已补齐。
4. `DurnAIVendorCatalog.find("智谱")` 返回 nil —— `find` 只比 id 与别名，
   漏了中文标题。单测真实暴露后改为 `id / title / aliases` 三者精确匹配，
   诊断 `aliasResolves` 同步恢复 true。
5. `test-ai.sh` 首跑误判「Ollama 对话端点不对」：`JSONEncoder` 把 URL 的 `/`
   写成 `\/`，不能用整串 grep。已改为 Python 解析 JSON 后比对精确值。

### ⑤ 回归证据

```text
TESTALL_EXIT=0，test-all.sh 13 步全绿
== 2/13 unit tests ==        summary: 274 passed, 0 failed（新增 17 条 AIConfig）
== 3/13 integration tests == summary:   4 passed, 0 failed
== 12/13 AI API 配置门禁 ==  PASS（窗口截图 512464B）
== 13/13 universal ==        PASS: 4 个可执行文件均为 universal binary
== all checks passed ==
```

最终打包 app 内 `--diagnose-ai`（`APP_DIAG_EXIT=0`，`healthy=true`）：

```text
vendorCatalogCount=32  local=5  remote=27  aliasResolves=true  urlRulesCorrect=true
anthropicNoteHonest=true  ollamaNativeStyle=true  configFileMode=600
configSaved/configLoaded=true  safeSummaryNoKey=true  keyNotInReport=true
legacyProjectionWorks=true
connectionOK=true  connectionHTTP=200  connectionModels=[embeddinggemma:300m, qwen3.5:latest]
modelChoicesAfterFetch=[embeddinggemma:300m, qwen3.5:latest]
chatOK=true  chatHTTP=200  chatAnswer="正常"  reasoningNeverAnAnswer=true
menuCount=1  menuActionIsReal=true  windowMapped=true  screenshotSource=window-server
```

证据图 `dist/ai-config.png`（512450B，最终打包 app 重拍）已人工复核：
标题/副标题/服务商搜索/预设/服务地址/空密钥栏/模型与向量模型/三参数/
解析后的真实端点/HTTP 200 状态/两行 8 个按钮/Anthropic 提示全部可见，
无倒置、无重叠、无截断。

### ⑥ 已知边界（不粉饰）

- 32 个厂商预设里只有**本机 Ollama 做过真 HTTP 联通验收**；其余 31 个是
  URL 拼接 + 别名 + 分类的规则级验证，未向远程厂商发任何请求，
  因此不宣称「已联通」。用户填好密钥后需自行点「测试连接」。
- `embedModel` 当前只是配置字段，**不参与对话**，界面已如实标注「预留」；
  没有把它伪装成已实现向量能力。
- Anthropic / 其它非 OpenAI chat 协议需要额外适配器，当前显示不兼容提示。
- `DurnCaptureWindowController` 里仍保留 endpoint/model/apiKey 三个旧控件，
  但已通过 `DurnLLMConfigStore` 投影到统一真源；后续可进一步收敛 UI，
  当前不存在第二份配置数据。
- 仍是 ad-hoc 未签名 / 未公证开发评估包；GPL-3.0 词库许可证结论待法务确认；
  本轮改动未提交 git。

**状态**：代码 + 17 条单测 + 13 步门禁 + 打包 app 诊断 FIXED；
**远程厂商真实联通、非 OpenAI 协议适配器、embedModel 实际用途待用户按需扩展**。

