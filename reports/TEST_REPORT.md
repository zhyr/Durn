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

## 6. 2026-11-25 系统级验收：输入法不出现的根因定位

### 6.1 事实核查

用户按 A 方案执行 `cd /Users/rye/work/durn & ./scripts/build-app.sh && ./scripts/install-dev.sh` 并注销重登后，系统输入法列表仍无「启椟 Durn」。

| 事实 | 实测 |
|---|---|
| `cd` 后的单个 `&` 是否让脚本跑错目录 | 否。两个脚本都用 `dirname "${BASH_SOURCE[0]}"` 推导仓库根目录，与 cwd 无关 |
| 安装目录 | `~/Library/Input Methods/Durn.app` 存在 |
| bundle 结构 | `Contents/MacOS/Durn`、`Contents/Info.plist`、`Contents/Resources`、`_CodeSignature` 齐全 |
| 架构 | `lipo -info` → x86_64；本机 `uname -m` = x86_64、无 `hw.optional.arm64` |
| 签名 | ad-hoc（`flags=0x2(adhoc)`），`codesign --verify --strict` 通过 |
| 安装 plist 与 dist 是否一致 | 一致（SHA256 相同），排除复制过程损坏 |
| 时间线 | 安装 04:52–04:53 → 重启 04:54:35 → 登录 04:55，**登录扫描晚于安装** |
| TIS 枚举 | 259 个输入源，`com.durn.inputmethod.zh` = `NOT_FOUND`；Squirrel 的 3 个源正常 |
| `AppleEnabledInputSources` / 进程 / 安装回执 | 均无 Durn |
| LaunchServices | 记录存在，但 `bundle flags` 含 `launch-disabled` |

关于 `launch-disabled`：把同一 bundle 复制到 `dist/`、`/tmp`，以及把 Squirrel.app 改 ID 后 ad-hoc 重签再复制到 `dist/`，全部同样带该标志；
未改动的 Squirrel 原位置则没有。因此它是“非标准目录 / 副本”的通用标记，不是签名或架构问题，也不是 Durn 独有的拒绝原因，不能作为根因。

### 6.2 IMK 要求逐项对照（实际 vs 期望）

| 项 | 实际值 | 期望 | 结论 |
|---|---|---|---|
| 安装位置 | `~/Library/Input Methods/Durn.app` | 用户级或系统级 `Input Methods` | ✅ |
| `Contents/MacOS` 可执行 | `Durn`，1,183,808B，带执行位，Mach-O x86_64 | 与 `CFBundleExecutable` 同名且可执行 | ✅ |
| `CFBundleExecutable` | `Durn` | 与实际文件名一致 | ✅ |
| `CFBundleIdentifier` | `com.durn.inputmethod` | 全局唯一 | ✅ |
| `CFBundlePackageType` | `APPL` | `APPL` | ✅ |
| `InputMethodConnectionName` | `Durn_1_Connection` | 唯一，与 `IMKServer(name:)` 一致 | ✅ |
| `InputMethodServerControllerClass` | `DurnInputController` | 可被 `NSClassFromString` 解析 | ✅（`@objc` + 入口显式引用） |
| 顶层 `TISInputSourceID` | 修复前 `com.durn.inputmethod.zh`，与唯一 mode ID 相同 | bundle 级源 ID 必须与 mode ID 不同（或不设） | ❌ → **已删除** |
| `ComponentInputModeDict` | `tsInputModeListKey` + `tsVisibleInputModeOrderedArrayKey`，单 mode | 结构完整 | ✅ |
| mode `TISInputSourceID` | `com.durn.inputmethod.zh` | 与 mode 字典键一致 | ✅ |
| mode `TISIntendedLanguage` | `zh-Hans` | BCP-47 语言 | ✅ |
| `tsInputMethodCharacterRepertoireKey` / mode `tsInputModeCharacterRepertoireKey` | `[Hans, Latn]` | 存在且为脚本代码 | ✅ |
| `tsInputModeScriptKey` / `PrimaryInScript` / `DefaultState` / `IsVisible` | `smUnicodeScript` / true / true / true | 与系统 IME 一致 | ✅ |
| `LSUIElement` | `true` | 输入法应为 UIElement | ✅ |
| `LSBackgroundOnly` | 未设置 | 不应设置（纯后台会抑制 UI） | ✅ |
| 代码签名 | ad-hoc | 本机开发可接受；Squirrel 本身也是 ad-hoc | ✅ |
| `TISRegisterInputSource` | 代理沙箱内调用返回 `0` 但未产生输入源（沙箱内结果不可作为结论） | 可触发注册 | 修复后由安装脚本在真实终端复验 |

### 6.3 根因

`packaging/Info.plist` 顶层 `TISInputSourceID` 与唯一输入模式的 ID 重复（都是 `com.durn.inputmethod.zh`）。
HIToolbox 以输入源 ID 为键建立输入源，同一 bundle 内 bundle 级源与 mode 级源 ID 碰撞，导致该 bundle 不产生任何可用输入源。

对照本机 20 个已安装输入法（`/System/Library/Input Methods`、`/Library/Input Methods`、`~/Library/Input Methods`）：

| 输入法 | 顶层 `TISInputSourceID` | mode 数 | 是否重复 |
|---|---|---|---|
| Squirrel.app | 无 | 2 | 否 |
| WeType.app | 无 | 1 | 否 |
| AinuIM.app | 无 | 1 | 否 |
| TamilIM.app | `com.apple.inputmethod.Tamil`（= CFBundleIdentifier） | 2 | 否 |
| Durn.app（修复前） | `com.durn.inputmethod.zh`（= mode ID） | 1 | **是** |

登录扫描确实发生过（时间线可证），被拒的是 bundle 自身，而不是“没重登”。

### 6.4 修复

1. `packaging/Info.plist`：删除顶层 `TISInputSourceID`，只保留 mode 级 `com.durn.inputmethod.zh`。
2. `scripts/install-dev.sh`：复制后强制校验可执行位、`plutil -lint`、`codesign --verify --strict`，新增输入源 ID 唯一性自检；
   安装后 `lsregister -f` 刷新、调用 `TISRegisterInputSource`，再用 `TISCreateInputSourceList` 探测系统是否已能看到该源。
3. 新增 `scripts/register-input-source.swift`（Carbon TIS 小工具，`register` / `find` 两个子命令）。

本地可验证部分：

```text
dist/Durn.app/Contents/Info.plist: OK
dist/Durn.app: valid on disk
ids = ['com.durn.inputmethod.zh'] duplicates = none
TISRegisterInputSource status=0
NOT_FOUND com.durn.inputmethod.zh   # dist/ 不是受支持目录，符合预期
```

注意：以上 TIS 调用都在代理沙箱内执行（`/private/tmp/.sboxcache_*/.../.sandbox_exec/`），
沙箱对 TIS 注册与 `~/Library/Input Methods` 写入都有影响，因此 `status=0 / NOT_FOUND` 只能说明接口可调用，
不能用来判定修复是否生效。真实结论必须由用户在自己的终端运行安装脚本得到。

未验证：代理沙箱禁止写 `~/Library/Input Methods`，真实安装与系统列表可见性必须由用户执行安装脚本后确认。


## 7. 测试结论

- 逻辑层、Rime 真实会话、详情与快捷键、数据、IPC、部署均有可重复的自动化证据。
- 系统集成层已定位“安装后系统看不到输入法”的根因（顶层与 mode 级 `TISInputSourceID` 重复）并完成修复与安装脚本自检；
  真实可见性需用户重新安装后确认（K-001）。
- 测试状态：自动化 47+4+8 全通过；Phase 0 系统级验收等待用户复验。
