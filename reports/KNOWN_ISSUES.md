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
