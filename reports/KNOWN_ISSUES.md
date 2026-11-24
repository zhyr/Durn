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
- **尚未证实**：Durn 被拒的**具体原因**。已用 `scripts/experiment-user-level.sh` 设计对照实验区分「用户级目录不可用」与「bundle 被拒」，见 K-019。
- **本轮修复（只修可证伪的脚本缺陷，不改 plist 做猜测性补键）**：
  - `scripts/install-dev.sh` 不再用 `TISRegisterInputSource`/枚举作为安装成功判据；
  - 安装时写入时间戳，并与 `kern.boottime` 比较；安装晚于登录时明确输出 `INCONCLUSIVE`；
  - 新增 `./scripts/install-dev.sh --verify`（不重新安装），只在登录扫描之后给出确定的 PASS/FAIL；
  - 安装时注销指向 `dist/`、`dist/pkgroot/` 的同 ID LaunchServices 记录，再注册真实安装路径。
- **用户需要做的（必须在沙箱外执行，代理未验证）**：
  1. `cd /Users/rye/work/durn && ./scripts/install-dev.sh`
  2. 注销并重新登录（或重启）；
  3. `cd /Users/rye/work/durn && ./scripts/install-dev.sh --verify`
     - `PASS`：到「系统设置 → 键盘 → 输入法 → 编辑」添加「简体中文 → 启椟 Durn」；
     - `FAIL`：把整段输出反馈；下一步做 K-019 的对照实验，或用 `/Library/Input Methods` 系统级安装对照（需要 sudo，见 K-018）。
- **状态**：OPEN（上一轮 FIXED 结论已撤回；干净复验 FAIL；不伪造为通过）。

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

### K-018 用户级安装不可见时，需用系统级安装做对照（需 sudo）

- **目的**：区分「`~/Library/Input Methods` 未被扫描」与「bundle 被拒」。若系统级安装后可见，问题在用户级目录/登录扫描；若仍不可见，问题在 bundle。
- **命令（必须由用户在沙箱外执行，代理不代跑）**：
  ```bash
  sudo ditto "/Users/rye/Library/Input Methods/Durn.app" "/Library/Input Methods/Durn.app"
  sudo chown -R root:wheel "/Library/Input Methods/Durn.app"
  # 重启后执行： ./scripts/install-dev.sh --verify
  ```
- **注意**：执行前先确认用户级实验结论（`--verify` 至少一次），否则两个变量会混在一起。
- **状态**：未执行（BLOCKED，等待用户）。

### K-019 对照实验：区分「用户级目录不可用」与「Durn bundle 被拒」（待用户执行）

- **前提（已证实）**：安装 06:05:41 → 登录 06:06:39 → `--verify` FAIL，说明扫描发生过而 Durn 未被接受；探针误报已排除。
- **脚本**：`scripts/experiment-user-level.sh`（`prepare` / `verify` / `cleanup`，支持 `DURN_IM_DEST` 用于自测）。
- **假设**
  - H1：本机 `~/Library/Input Methods` 未被 HIToolbox 有效扫描 → 已知可用的 Squirrel 改写副本也不会出现。
  - H2：用户级目录正常，Durn 的 bundle 内容（键/资源/代码）被拒 → 探针出现，Durn 不出现。
- **对照组**：`/Library/Input Methods/Squirrel.app` 的副本，改写为唯一 `CFBundleIdentifier=com.durn.probe`、
  `InputMethodConnectionName=DurnProbe_1_Connection`、mode ID `com.durn.probe.hans/hant`，ad-hoc 重签，放在用户级目录。
- **实验组**：`dist/Durn.app` 的副本，标识改为 `com.durn.experiment` / `DurnExp_1_Connection` / `com.durn.experiment.zh`，
  补上下列「两个可用输入法都有、Durn 缺失」的键，并生成真实图标资源：

| 键 | Squirrel | WeType | Durn（原） | 是否补 | 依据 |
|---|---|---|---|---|---|
| `tsInputMethodIconFileKey`（bundle） | 有 | 有 | 无 | 补 | 输入法图标；两者都有真实资源 |
| `tsInputModeMenuIconFileKey` / `Palette` / `AlternateMenu`（mode） | 有 | 有 | 无 | 补 | 输入菜单/调色板图标，两者都有 |
| `InputMethodServerDelegateClass` | 有 | 有 | 无 | 补 | IMKServer delegate 类名，两者都有 |
| `CFBundleSupportedPlatforms` | `[MacOSX]` | `[MacOSX]` | 无 | 补 | LaunchServices 标准键 |
| `CFBundleIconFile` / `CFBundleIconName` | 有 | 有 | 无 | 补 | 应用图标（有 `.icns` 时才写） |
| `CFBundleSignature` | `????` | 无 | 无 | **不补** | WeType 没有也能用 → 非必需 |
| `DT*` 构建键 | 无 | 无 | 无 | **不补** | Xcode 构建元数据，无运行时作用，避免堆键 |
| `LSBackgroundOnly` | false | false | 缺省 | **不补** | 缺省等价 false |
| `NSMainNibFile` | 有 | 无 | 无 | **不补** | WeType 没有也能用 |
| `TICapsLockLanguageSwitchCapable` | 有 | 有 | 无 | **不补** | 可选能力，与注册无关 |
| `NSPrincipalClass` / `LSMinimumSystemVersion` | — | — | 已有 | 不改 | 已满足 |

- **判定矩阵**（`verify` 输出）
  | probe | exp | 结论 |
  |---|---|---|
  | PASS | PASS | 用户级目录可扫描，补键足以注册；差异回到 Durn 原 bundle |
  | PASS | FAIL | 用户级目录可扫描，问题在 Durn 的键/资源/代码，需继续二分 |
  | FAIL | — | 本机用户级目录不可用/需系统级安装，转 K-018 的 `/Library` 对照（需 sudo） |
- **用户执行（沙箱外，代理未验证）**
  ```bash
  cd /Users/rye/work/durn && ./scripts/experiment-user-level.sh prepare
  # 注销并重新登录，或重启
  cd /Users/rye/work/durn && ./scripts/experiment-user-level.sh verify
  # 结束后清理：
  cd /Users/rye/work/durn && ./scripts/experiment-user-level.sh cleanup
  ```
- **已做的本地自测（不等同于真实结论）**：`DURN_IM_DEST=/tmp/exp-im prepare` 成功生成两个 bundle；
  plist 改写、图标生成、（probe→`CFBundleExecutable=Squirrel`、exp→新增键）均正确；`verify` 在「登录早于准备」时输出 `INCONCLUSIVE`。
- **状态**：READY（脚本与自测完成，真实判定等待用户在沙箱外执行一次重启）。

## 当前不构成阻塞但需记录

- 输入日志不落盘，符合隐私原则；后续若增加日志，必须默认不含输入内容。
- `logs/` 目录已创建但未使用。
- 候选面板每次重建行视图，候选数增大时需优化。
- Rime 会话每次 `InputSession.reset()` 调用引擎 reset（清空组合），避免重建会话；bench 从 P50 76.853ms 降至 15.854ms。
- Rime 引擎首次查询有 ~24ms 冷启动峰值（bench max），属会话/数据懒加载。
