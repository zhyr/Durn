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

## 6. 2026-11-25 系统级验收尝试（阻塞）

| 检查 | 方式 | 实际结果 |
|---|---|---|
| 用户级安装目录 | `ls ~/Library/Input Methods` | 仅 `.localized`，无 `Durn.app` |
| 系统级安装目录 | `ls /Library/Input Methods` | 仅 `Squirrel.app`、`WeType.app` |
| 输入源注册 | Carbon `TISCreateInputSourceList(nil, true)` | 259 个输入源，`com.durn.inputmethod` = `NOT_FOUND` |
| 已启用输入源 | `defaults read com.apple.HIToolbox AppleEnabledInputSources` | 无 Durn |
| 运行进程 | `pgrep -fl Durn` | 无 |
| 安装回执 | `pkgutil --pkgs`、`/var/db/receipts` | 无 |
| 仓库产物 | `dist/Durn.app` | 存在，签名校验通过，但未安装 |
| 输入注入权限 | `AXIsProcessTrusted()` / `CGPreflightPostEventAccess()` | 均为 false；System Events 拒绝发送按键 (1002) |

结论：本机当前未安装/未注册 Durn，无法执行真实按键、焦点、面板与多应用回归。
`install-dev.sh` 在沙箱内执行时删除目标成功、复制失败，若此前已安装需重新安装。
Rime 用户目录属主与权限允许用户写入（`rye:staff`，Squirrel 日志仍在更新），但代理沙箱拒绝写入，
不能据此判定产品缺陷（K-015/K-017）。

## 7. 测试结论

- 逻辑层、Rime 真实会话、详情与快捷键、数据、IPC、部署均有可重复的自动化证据。
- 系统集成层仍只到“app 可组装并可验证签名且包含控制器/Rime 符号”；真实输入法运行依赖用户启用（K-001）。
- 测试状态：自动化 47+4+8 全通过；Phase 0 系统级验收未完成。
