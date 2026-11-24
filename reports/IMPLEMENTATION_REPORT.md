# Implementation Report — 第二轮（Phase 0 阻塞项）

- 日期：2026-11-24
- 范围：Rime 真实会话接入、候选横向详情、中英切换快捷键、IMK 链接修复

## 1. 交付结构

| 层 | 交付物 | 说明 |
|---|---|---|
| 协议 | `DurnProtocol` | Candidate V1.0、JSONValue、IPC 信封、KeyInput/ReplayEvent、Validator |
| Rime C 边界 | `DurnRimeC` | 官方 1.8.5 `rime_api.h` + dlopen + 稳定 C API，Swift 不接触 Rime 内部结构 |
| 引擎 | `DurnEngines` | `InputEngine` 协议、`PinyinEngine`、`EnglishEngine`、`RimeInputEngine`、版本探测/转换器 |
| 核心 | `DurnCore` | Dictionary/Phrase/Prompt Provider、`CandidateManager`、`RankingEngine`、`IntentMatcher`、`ActionDispatcher` |
| 会话 | `DurnSession` | 组合文本、候选合并、键盘选择、上屏、状态机、异步结果过期过滤 |
| 数据 | `DurnStorage` | SQLite WAL、FTS5、Schema v1、仓储、导入、快照、部署/回滚 |
| IPC | `DurnIPC` | UDS 帧、客户端重连、服务端同 uid/协议检查 |
| 组合根 | `DurnRuntime` | 存储记录 → Core 查询协议适配 |
| 输入法 | `DurnInputService`、`DurnIMK` | IMK 控制器、纯代码竖向候选 + 横向详情面板、`KeyEventMapper`、可执行入口 |
| 服务 | `DurnCoreService`、`DurnDataCLI` | health/query/commit；import/deploy/activate/rollback/status/list |
| 质量 | `DurnReplayCLI`、`tests/` | 8 个重放用例、47 单元、4 集成、6 项 bench |
| 工程 | `scripts/`、`packaging/` | 构建、测试、重放、bench、app、zip、pkg、安装 |

## 2. 关键设计决策

1. **构建路径以脚本为准**：本机无 Xcode、CLT 无 XCTest 与 SwiftPM ManifestAPI。采用
   `swiftc -parse-as-library -emit-module` + `swiftc -c` + `ar rcs`，可执行文件静态链接各模块。
   收益：在当前机器上可真实构建与测试；代价：`Package.swift` 在本机不可验证。
2. **中文输入先保证可用性**：Rime 会话未接入前使用确定性全拼引擎，输入主链路不依赖
   librime、网络、模型或 IPC。符合 PRD“Reliable by Design”。
3. **单一输入语义源**：IMK 控制器与 Replay 共用 `InputSession`，避免“回放通过但真实输入不同”。
4. **候选协议先行**：所有来源（词典、短语、Prompt、Rime 转换）都产出经过校验的 Candidate。
5. **部署事务化**：在 staging 快照上导入与校验，`rename` 原子切换；失败只清理 staging。

## 3. 本轮修复记录（问题 → 复现 → 根因 → 修复 → 验证）

### 3.1 提交后输出状态错误（P1）

- **问题**：`SessionOutput.state` 返回 `.committing`，而 `session.state` 已是 `.idle`。
- **复现**：单元测试 `Session.full_pinyin_composition_and_space_commit` 断言 `output.state == .idle` 首轮失败。
- **根因**：`commit()` 在 `finishCommit()` 生成输出后才把状态改为 `.idle`。
- **修复**：`finishCommit()` 内先 `resetComposition()`、再置 `.idle`、最后生成输出；删除调用方重复赋值。
- **文件**：`Sources/DurnSession/InputSession.swift`。
- **验证**：37 项单元测试全通过；8/8 重放用例通过；提交行为无回归。

### 3.2 部署回滚可能选中安全备份（P0 数据完整性）

- **问题**：`latestBackupPath()` 可能返回 `*-pre-rollback.sqlite` / `*-pre-restore.sqlite`，
  导致“回滚到回滚后的状态”。
- **根因**：备份目录按文件名排序时未区分普通部署备份与回滚安全备份。
- **修复**：过滤包含 `-pre-rollback` / `-pre-restore` 的文件，再取最新。
- **文件**：`Sources/DurnStorage/DeploymentManager.swift`。
- **验证**：集成 `stage_activate_rollback_restores_previous_dataset` 通过（v2 回滚后 v1 恢复、v2 消失）。

### 3.3 `ImportedBundle` 公开 API 不可构造（P1 集成阻塞）

- **问题**：`DeploymentManager.stage(bundle:)` 是 public，但 `ImportedBundle` 只有 internal init。
- **复现**：集成测试编译报错 `initializer is inaccessible`。
- **修复**：增加 public init。
- **文件**：`Sources/DurnStorage/ImportParser.swift`。
- **验证**：集成测试编译并通过。

### 3.4 Rime 探测信息与事实不符（P2 可诊断性）

- **问题**：本机存在 `~/Library/Rime`，但状态消息声称“缺少 Rime 用户数据”。
- **修复**：探测默认 `~/Library/Rime`，消息只声明真正缺失的 `rime_api.h`，并附数据目录。
- **文件**：`Sources/DurnEngines/RimeAdapter.swift`。
- **验证**：`Engines.rime_runtime_probe_reports_actionable_status` 通过。

### 3.5 Rime 会话未接入（P0）→ 真实接入

- **前置确认**：
  - Squirrel 0.16.2 的 `librime.1.dylib` `LC_ID_DYLIB` 为 **1.8.5**；
  - 从官方 `rime/librime` 1.8.5 tag 获取 `rime_api.h` 并内置到 `vendor/rime/rime_api.h`；
  - `~/Library/Rime`（含已部署 `rime_ice`）与 Squirrel `SharedSupport` 均存在。
- **复现**：自写 C 调试程序调用 API，`create_session` 恒返回 0，无异常日志。
- **根因**：librime 1.8.5 的 `RimeSetup` 只配置 deployer/日志，必须再调用 `RimeInitialize` 才加载模块并启动 Service。
- **实现**：
  - `Sources/DurnRimeC/durn_rime_shim.c`：dlopen + `rime_get_api`，`RimeSetup` + `RimeInitialize`，暴露 open/session/schema/process_key/context/commit/clear/destroy/close。
  - `RimeInputEngine`：打开前读取 Mach-O `LC_ID_DYLIB`，版本 ≠ 1.8.5 直接拒绝；增量喂键；失败回退全拼。
  - `InputSession.reset()` 调用当前引擎 reset，避免每次重建 Rime 会话。
- **验证**：`nihao→你好`、`zhongguo→中国`、增量 `n→ni→nihao`、空格上屏 `你好`；bench P50 15.747ms。

### 3.6 候选横向详情未渲染（P0）

- **复现（改前）**：Tab 仅置 `.expanded`；`CandidateManager.expand` 对引擎候选返回 nil。
- **实现**：`SessionOutput.detail` 在 `.expanded` 时输出详情，引擎候选回退为自身字段构造；Tab 展开/收起；Esc 仅收起详情，保留组合文本；`CandidatePanel` 增加横向详情条。
- **验证**：`Session.tab_toggles_horizontal_candidate_detail`；真实面板显示待人工。

### 3.7 中英切换快捷键缺失（P0）

- **复现（改前）**：Option+Space 走修饰符拦截，返回 `handled=false`。
- **实现**：`InputSession` 对 Option+Space 切换 `.chinese/.english` 并清空组合；控制器只拦截 Command/Control；按键映射抽离到 `KeyEventMapper`。
- **选择理由**：Control+Space 被系统输入源切换占用，Command+Space 被 Spotlight 占用。
- **验证**：`KeyEvents.option_space_maps_to_session_mode_toggle`、`Session.option_space_toggles_chinese_english`。

### 3.8 IMK 控制器被链接器丢弃（P0，本轮新发现）

- **复现**：`durn-imk` 仅 54,640B，`nm` 无 `DurnInputController`。
- **根因**：IMKServer 通过 Info.plist 类名反射创建控制器，入口未引用该类，静态归档成员被 dead-strip。
- **修复**：`Sources/DurnIMK/main.swift` 启动时输出 `DurnInputController.self`，形成真实引用。
- **验证**：二进制 1,156,480B；`nm` 控制器符号 6、`durn_rime_open` 1；`dist/Durn.app` 同样通过。

## 4. 明确拒绝 / 未保留的改动

| 候选改动 | 拒绝原因 |
|---|---|
| 手写 librime 结构体并猜测 ABI | 已改为内置官方 1.8.5 头文件，并在 dlopen 前校验库版本；手写结构体仍然拒绝 |
| 把 IMK 主链路改为 IPC 请求 Core Service | 增加输入延迟与故障面，违背基础输入可靠性；当前 Core Service 独立提供数据能力 |
| 为详情另造一套面板/窗口 | 直接复用同一候选面板增加详情条，避免双路径 |
| 用 Control+Space 作为中英切换 | 与 macOS 输入源切换冲突，无法保证收到事件 |
| 修改 `docs/` 或推送远程 | 用户明确要求文档为规范来源、不推送 |

## 5. 构建与验证结果（真实执行）

```text
./scripts/build-dev.sh        → 8 Swift modules + 1 C module + 4 executables
./scripts/test-unit.sh        → 47 passed, 0 failed, 0.607s
./scripts/test-integration.sh → 4 passed, 0 failed, 1.261s
./scripts/test-replay.sh      → 8/8 cases, 49 events, 0 failed
./scripts/bench.sh 200        → 6 scenarios completed (3 rounds)
./scripts/build-app.sh        → plutil OK, codesign verify OK (binary 1,183,808B)
./scripts/package.sh          → zip 984,969B + sha256
./scripts/build-pkg.sh        → Durn-0.1.0-unsigned.pkg (347,787B)
```

## 6. 修改收益对比

| 指标 | 本轮前 | 本轮后 |
|---|---|---|
| 中文引擎 | 仅内置全拼兜底 | 真实 librime 1.8.5 会话 + 全拼兜底 |
| Rime 11 字符会话 P50 | 76.853ms（每次重建会话） | 15.747ms |
| 候选详情 | 无输出、面板不渲染 | Session 输出详情 + 面板横向详情条 |
| 中英切换 | 无 | Option+Space，映射可单测 |
| IMK 可执行文件 | 54,640B，无控制器符号 | 1,156,480B，控制器与 Rime 符号齐全 |
| 自动化测试 | 41 项（37+4） | 51 项（47+4） |
| 性能证据 | 4 场景 | 6 场景（含 2 项真实 Rime） |

## 7. 结论

Rime 会话、候选详情、中英切换与 IMK 链接均已真实修复并有自动化证据。
系统级启用、真实应用焦点/多应用回归仍被 K-001 阻塞，Phase 0 不能宣称验收通过。
