# Test Report — 第二轮

- 执行日期：2026-11-24（Asia/Shanghai）
- 环境：macOS 12.7.6 (x86_64)、Apple Swift 5.7.2、Command Line Tools、Squirrel 0.16.2（librime 1.8.5）
- 构建方式：`scripts/lib.sh`（swiftc + clang + ar + 自建测试运行器），非 SwiftPM
- 原则：只记录实际执行结果；未执行的验证明确标记

## 1. 汇总

| 测试层 | 命令 | 结果 | 耗时 / 备注 |
|---|---|---|---|
| 开发构建 | `./scripts/build-dev.sh` | 8 Swift 模块 + 1 C 模块 + 4 可执行 | 通过 |
| 单元测试 | `./scripts/test-unit.sh` | **47 passed / 0 failed** | 0.607s |
| 集成测试 | `./scripts/test-integration.sh` | **4 passed / 0 failed** | 1.261s |
| 仿真重放 | `./scripts/test-replay.sh` | **8/8 cases，49 events，0 failed** | P50 0.331ms / P95 0.606ms |
| 性能基准 | `./scripts/bench.sh 200` | 6 场景（含 2 项 Rime） | 见性能报告 |
| App 校验 | `./scripts/build-app.sh` | plutil OK、codesign verify OK | 主二进制 1,183,808B |
| 归档 | `./scripts/package.sh` | zip 984,969B + SHA256 | 通过 |
| 安装包 | `./scripts/build-pkg.sh` | unsigned pkg 347,787B，payload 含 Durn.app | 通过 |

## 2. 单元测试（47）

| Suite | 数量 | 本轮新增覆盖 |
|---|---:|---|
| Protocol | 9 | 无变化 |
| Engines | 10 | Rime 库版本读取、真实会话创建/查询、增量喂键、reset 后查询 |
| Core | 4 | 无变化 |
| Session | 13 | Tab 详情展开/收起、Esc 收起保留组合、Option+Space 双向切换、Rime 会话上屏 |
| KeyEvents | 5 | 字母/数字/标点拒绝、11 个特殊键、修饰符传播、Option+Space 映射到会话 |
| Storage | 8 | 无变化 |

Rime 相关实际输出：

```text
[evidence] rime probe: library=/Library/Input Methods/Squirrel.app/Contents/Frameworks/librime.1.dylib version=1.8.5 shared=/Library/Input Methods/Squirrel.app/Contents/SharedSupport
[evidence] rime library .../librime.1.dylib current_version=1.8.5
[evidence] rime session: librime 1.8.5 · 方案 rime_ice schemaSelected=true
[evidence] rime nihao -> ["你好", "👋", "拟好", "你", "尼"]
[evidence] rime incremental n->ni->nihao -> ["你好", "👋", "拟好", "你", "尼"]
[evidence] rime after reset zhongguo -> ["中国", "🇨🇳", "种过", "中过", "中果"]
[evidence] rime session commit nihao -> 你好
summary: 47 passed, 0 failed, 0.607s
```

沙箱限制证据（不影响测试结论，见 K-015）：

```text
E20261124 ... level_db.cc:277] Error opening db 'rime_ice': IO error: /Users/rye/Library/Rime/rime_ice.userdb/LOCK: Permission denied
```

## 3. 集成测试（4）

| 用例 | 验证内容 | 结果 |
|---|---|---|
| `Deployment.stage_activate_rollback_restores_previous_dataset` | stage 不触碰 active；v1 激活；v2 激活；rollback 恢复 v1 且移除 v2 | PASS |
| `Deployment.failed_import_and_corrupt_staging_leave_active_data_intact` | 非法 JSON、未知版本、损坏 staging 均不破坏 active | PASS |
| `IPC.uds_roundtrip_protocol_mismatch_timeout_and_connect_failure` | health 往返、协议不匹配、超时、连接失败 | PASS |
| `IPC.core_service_process_serves_health_query_and_commit` | 真实 `durn-core-service` 子进程 health/query/commit/落库计数 | PASS |

## 4. 本轮失败与处理（真实过程）

| 阶段 | 失败现象 | 根因 | 处理 |
|---|---|---|---|
| Rime C 调试 | `create_session` 返回 0，无异常日志 | 1.8.5 `RimeSetup` 不加载模块、不启动 Service | C 边界补 `RimeInitialize`；会话创建成功 |
| 单元测试编译 | `CandidateDetail` 在 DurnSession 中不可构造 | 结构体仅有 internal memberwise init | 增加 public init |
| 单元测试编译 | `CandidatePanel` 找不到 `CandidateDetail` | 文件缺 `import DurnCore` | 补 import |
| 单元测试运行 | `propagates_modifier_flags` 失败 | 期望误用 `KeyModifier.allCases`（含未映射的 function） | 改为显式 5 个修饰符 |
| 会话/详情测试（改前） | `manager.expand` 对引擎候选返回 nil；Option+Space `handled=false` | 详情未接入输出；快捷键未实现 | 由失败证据驱动实现，改后通过 |
| IMK 链接 | `durn-imk` 仅 54,640B，无控制器符号 | 入口未引用控制器，静态归档被 dead-strip | 入口输出 `DurnInputController.self`；二进制 1,156,480B |
| bench | Rime 11 字符 P50 76.853ms | 每次 `session.reset()` 后输入非前缀，重建会话 | `reset()` 调用引擎 reset；P50 降至 15.854ms |

## 5. 构建产物验证

```text
dist/Durn.app/Contents/Info.plist: OK
dist/Durn.app: valid on disk
dist/Durn.app: satisfies its Designated Requirement
```

- `nm dist/Durn.app/Contents/MacOS/Durn`：`durn_rime_open` 1 个、`DurnInputController` 6 个符号。
- 启动冒烟：直接运行 `dist/Durn.app/Contents/MacOS/Durn`，进程存活 3 秒，stderr 输出
  `[durn-imk] controller=DurnInputController`，未出现 `failed to create IMKServer`；
  说明 `IMKServer(name:bundleIdentifier:)` 初始化成功、控制器类可解析。未注册输入源，真实按键仍未验证。
- `Package.swift` 已新增 `DurnRimeC` C target 与依赖，但本机仍无法执行 `swift build`（CLT 缺 `PackageDescription.swiftmodule`），**未计入通过项**。
- 未执行：真实 IMK 启用/切换、多应用输入回归、焦点切换、卸载/升级、Developer ID 签名与公证。

## 6. 2026-11-25 复验失败后的重新定位（上一轮结论已撤回）

用户在自己的终端重跑 `build-app.sh` + `install-dev.sh`，得到 `TISRegisterInputSource status=0`、`installed`，
但仍 `NOT_FOUND com.durn.inputmethod.zh`；重启后系统设置依旧看不到「启椟 Durn」。
上一轮把「顶层 `TISInputSourceID` 重复」当唯一根因，**本轮撤回该结论**：删键后复验仍失败，且没有因果证据。

### 6.1 七项必查证据

| # | 检查项 | 实测（2026-11-25） |
|---|---|---|
| 1 | `TISCreateInputSourceList` 的 `includeAllInstalled` 取值与全量对比 | `false` → 10 个源/7 个 bundle；`true` → 259 个源/21 个 bundle；两者均不含 `com.durn.inputmethod.zh`；以 `kTISPropertyBundleID=com.durn.inputmethod` 过滤返回 0 |
| 2 | macOS 版本/构建与用户级安装限制 | macOS 12.7.6（21H1320），Darwin 21.6.0，x86_64；用户级 `~/Library/Input Methods` 为 0700 + ACL `group:everyone deny delete`，属主 `rye:staff`，可读可执行 |
| 3 | 全量 Info.plist 与权限/Gatekeeper/架构 | 16 键、`plutil -lint` 通过；`Durn` 为 Mach-O x86_64、链接 `InputMethodKit 506`；属主 `rye:staff`；三个对象 `xattr -l` 均为空（无 quarantine）；`spctl -a` = rejected（但 Squirrel 也 rejected 且能工作）；与 Squirrel/WeType 逐键 diff 见 6.2 |
| 4 | 系统日志 | `/usr/bin/log` 查 24h/15m：无任何 HIToolbox 对 Durn 的扫描/拒绝/崩溃记录；仅 `imklaunchagent: Refusing connection name ... NO Endpoint`，时刻与“直接启动二进制/注册探针”吻合，属结果 |
| 5 | 直接启动已安装二进制 | 进程存活约 4s，stderr 仅 `[durn-imk] controller=DurnInputController`，无 `failed to create IMKServer`；但该现象只证明 IMKServer 初始化不失败，不代表被系统接受 |
| 6 | 系统级 `/Library/Input Methods` 对照 | **未执行**（需要 sudo，代理不得代跑）。最小用户命令见 K-018 |
| 7 | LaunchServices 与 HIToolbox 缓存 | 同 ID 有 5 条 LS 记录（dist、dist/pkgroot、沙箱缓存、真实安装）；真实安装 `launch-disabled(0x86)`，Squirrel(0x04)/WeType(0x06) 无；清重复后标志仍在；`AppleEnabledInputSources`/`com.apple.inputsources.plist` 均无 Durn |

### 6.2 与可用输入法的逐键差异

| 键 | Squirrel | WeType | Durn | 判断 |
|---|---|---|---|---|
| `CFBundleIconFile` / `CFBundleIconName` / `tsInputMethodIconFileKey` | 有（RimeIcon/rime.pdf） | 有（AppIcon/menu_icon.pdf） | **无** | 图标缺失（K-011）；未证实是注册阻塞项 |
| `InputMethodServerDelegateClass` | 有 | 有 | **无** | 可能可选，未证实必需 |
| `CFBundleSignature` | `????` | 无 | 无 | 非必需（WeType 也没有） |
| `CFBundleSupportedPlatforms` | `[MacOSX]` | `[MacOSX]` | **无** | 未证实必需 |
| `LSBackgroundOnly` / `LSUIElement` | 0 / 1 | 0 / 1 | 无 / 1 | 等价（缺省为 false） |
| mode 图标/快捷键键 | 有 4 个 | 有 4 个 | **无** | 未证实必需 |
| `TISIntendedLanguage`（mode） | 有 | 无 | 有 | 非必需（WeType 也没有） |
| mode `tsInputModeCharacterRepertoireKey` | 有 | 无 | 有 | 非必需（WeType 也没有） |

结论：Durn 的 plist **结构完整**，缺失项主要集中在**图标资源**；本轮**不**据此做猜测性补键。

### 6.3 已证实的关键事实：探针误报 + 登录快照

- 用**已知可用**的 Squirrel.app 改写为 `com.durn.probe`（bundle ID、两个 mode ID、`InputMethodConnectionName` 全部改写）并 ad-hoc 重签，
  在同一进程内 `TISRegisterInputSource` 仍返回 `0`，随后 `TISCreateInputSourceList(true/false)` 也**不出现**该源。
- 注册前后总数恒为 10/259 → TIS 列表是**登录时快照**，不随文件系统变化即时更新。
- 因此：`TISRegisterInputSource status=0` 与 `NOT_FOUND` **不能**用于判定 bundle 是否有效；安装脚本旧逻辑属误报。

### 6.4 时间线证据

| 事件 | 时间 |
|---|---|
| 最近一次开机（`kern.boottime`） | 2026-11-25 05:27:10 |
| 当前 `Durn.app` 内容写入 | 2026-11-25 05:30:07 |
| 历史已安装版本 + 开机 | 04:52 安装 → 04:54 开机 → 05:27 开机（当时仍是旧 plist） |

**当前这份安装晚于本次登录 3 分钟，从未被扫描过**。此刻 `NOT_FOUND` 是预期结果，不能作为失败证据；
而 04:54/05:27 两次登录扫描的是**旧 plist**，因此修复后的 bundle 到本轮为止**尚未经过任何一次登录扫描**。

### 6.5 本轮修复（只修可证伪的脚本缺陷）

1. `scripts/install-dev.sh`：删除「用 `TISRegisterInputSource`/枚举判定安装成功」的逻辑；
2. 安装时写入 `~/Library/Input Methods/.durn-install-stamp`，与 `kern.boottime` 比较，安装晚于登录时输出 `INCONCLUSIVE`；
3. 新增 `./scripts/install-dev.sh --verify`（不重新安装），只在登录扫描之后给出 PASS/FAIL；
4. 安装时注销指向 `dist/`、`dist/pkgroot/` 的同 ID LaunchServices 记录，再注册真实安装路径；
5. `packaging/Info.plist` 去掉顶层 `TISInputSourceID` 的改动**保留**（无害、符合 ID 唯一约定），但不作为根因结论。

### 6.6 仍需用户执行（代理未验证）

```bash
cd /Users/rye/work/durn && ./scripts/install-dev.sh   # 1. 安装
# 2. 注销并重新登录（或重启）
cd /Users/rye/work/durn && ./scripts/install-dev.sh --verify   # 3. 确定结论
```

`--verify` 只有在「开机时间晚于安装时间」时才给出结论；否则输出 `INCONCLUSIVE`，不会伪装成 PASS/FAIL。
系统级安装（改为 pkg，需要 sudo，用户执行，代理不代跑）：

```bash
cd /Users/rye/work/durn
./scripts/install-dev.sh
sudo ./scripts/install-dev.sh
# 注销并重新登录后执行 ./scripts/install-dev.sh --verify
```


### 6.7 干净复验 FAIL 与源码对照（2026-11-25）

用户在自己的终端跑完安装后**又重启了一次**，得到确定的 FAIL：

```text
安装时间戳: 1795557941 (2026-11-25 06:05:41)
本次开机:   1795557999 (2026-11-25 06:06:39)   ← 登录扫描晚于安装
NOT_FOUND com.durn.inputmethod.zh
FAIL: 已登录扫描仍未列出
```

结论：**探针误报已被排除**（这次是登录扫描之后的判定），Durn 在登录扫描时确实没有被 HIToolbox 接受。
本轮追加的系统日志也无 `imklaunchagent` 对 Durn 的任何记录（其 PlugInKit 只发现 11 个 `.appex` 类服务，不含经典 IMK app）。

按用户要求，停止使用成品 app 做探针，改为读上游源码（详见 `reports/INSTALL_MECHANISM.md`）：

- Squirrel：`pkgbuild --install-location '/Library/Input Methods' --scripts scripts`，`Distribution` 声明 `RequireLogout`；
  postinstall 执行 `killall` → `--register-input-source` → `--enable-input-source` / `--select-input-source`。
- HallelujahIM：同样 pkg 安装到 `/Library/Input Methods`；postinstall 用 `launchctl asuser` 以登录用户身份注册/启用/选中，
  并主动 `rm -rf ~/Library/Input Methods/hallelujah.app`（stale per-user copy）。
- 本机验证：两者都有 pkg 安装回执；Squirrel(0x04)/WeType(0x06) 的 LaunchServices 记录无 `launch-disabled`，
  Durn 用户级安装为 `0x86`，首次成功 `open` 后变 `0x06`；`lsd` 记录 `Failed to register trusted: -67062`。
- 反例：本机 Squirrel 为 ad-hoc 且 `spctl` 报 sealed resource 缺失仍可用 → 签名/公证不是本机注册的必要条件。

据此把交付形态改为系统级 pkg（postinstall + `RequireLogout`），并删除已被否决的 `scripts/experiment-user-level.sh`。
**系统级 pkg 的真实 PASS/FAIL 尚未观测，不做声明。**

## 7. 测试结论

- 逻辑层、Rime 真实会话、详情与快捷键、数据、IPC、部署均有可重复的自动化证据（47+4+8 全通过）。
- 系统集成层：上一轮「顶层 `TISInputSourceID` 重复」的根因结论**已撤回**。
  本轮证实：①安装脚本的 TIS 探针会误报；②TIS 输入源列表是登录时快照；③**在扫描晚于安装的干净复验中仍 FAIL**，
  说明 Durn 确实未被 HIToolbox 接受。
- 根因方向已按上游源码收敛：两个参考输入法都用 pkg 装到 `/Library/Input Methods` 并在 postinstall 注册，
  而 Durn 用 `ditto` 装到用户级目录、无回执、LaunchServices 记录带 `launch-disabled`。
  交付形态已改为系统级 pkg（见 `reports/INSTALL_MECHANISM.md`、KNOWN_ISSUES K-018）。
- 系统级 pkg 的真实 PASS/FAIL 需要用户在沙箱外执行一次安装 + 注销重登；**尚未观测，不声明通过**。
- Phase 0 系统级验收：**未通过**（K-001 仍 OPEN）。
