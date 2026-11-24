# Project Assessment — Durn Phase 0（第二轮）

- 评估日期：2026-11-24
- 评估对象：`/Users/rye/work/durn`
- 基线提交：`58cab76`（仓库原有内容仅 `docs/` 与 3 行 `README.md`）
- 本轮性质：在已有脚手架上处理 Phase 0 阻塞项，所有结论以实际构建/测试/调试输出为准。

## 1. Project Structure

| 模块 | 职责 | 状态 |
|---|---|---|
| `DurnProtocol` | Candidate V1.0、IPC 信封、按键/重放模型、Schema 校验 | 完整 |
| `DurnRimeC` | 官方 1.8.5 `rime_api.h`、dlopen C 边界 | 完整，含版本校验 |
| `DurnEngines` | 引擎协议、全拼、英文、`RimeInputEngine` | 真实 Rime 会话可用，失败回退全拼 |
| `DurnCore` | 候选提供者、合并排序、Intent 匹配、Action 分发、候选详情 | 完整（无 UI） |
| `DurnSession` | 组合文本、候选选择/详情、上屏、中英切换、过期结果过滤 | 完整，IMK 与 Replay 共用 |
| `DurnStorage` | SQLite/FTS5、仓储、导入、部署/回滚 | 完整，含事务与快照 |
| `DurnIPC` | UDS 长度前缀帧、客户端、服务端、同 uid 校验 | 完整 |
| `DurnRuntime` | 组合根：存储 → Core 提供者适配 | 完整 |
| `DurnInputService` | IMK 控制器、竖向候选 + 横向详情、按键映射 | 完整，待真实 GUI 验证 |
| `DurnIMK` / `DurnCoreService` / `DurnDataCLI` / `DurnReplayCLI` | 四个可执行目标 | 全部构建成功 |
| `scripts/`、`tests/`、`packaging/`、`vendor/rime/` | 构建/测试/重放/打包/安装、Rime 头文件 | 完整 |

## 2. Implemented Features

以下均有代码与至少一次真实执行证据：

- macOS InputMethodKit 目标可编译、组装 `Durn.app`，`plutil -lint`、ad-hoc 签名、`codesign --verify --strict` 通过。
- **真实 librime 1.8.5 会话**：`nihao→你好`、`zhongguo→中国`、空格上屏；打开前校验库版本，不匹配拒绝建立会话。
- 中文全拼（兜底）：组合文本增长、候选收敛、空格/数字键/回车上屏。
- 英文模式：前缀补全与空格上屏。
- 候选状态机：上下键、Tab 展开/收起横向详情、Esc 收起详情或取消、退格、重复提交抑制、过期异步结果过滤。
- 中英切换：Option+Space，避让系统快捷键；映射逻辑 `KeyEventMapper` 可单测。
- 统一 Candidate Object + V1.0 校验器（含 Agent 动作必须确认规则）。
- SQLite WAL + FTS5 + 快照、JSON/CSV 导入（规范化、去重、严格校验）。
- 事务式部署：`stage → integrity check → activate → backup → rename`；失败不触碰 active；回滚可用。
- UDS IPC：长度前缀、超时、协议版本、`getpeereid` 同 uid、`SO_NOSIGPIPE`。
- 真实 Core Service 子进程：health、candidate.query、candidate.commit 往返通过。
- Replay：8 个用例、49 个事件、逐事件断言。
- 打包：zip（含 SHA256）与未签名 pkg 均成功生成。

## 3. Partially Implemented Features

| 功能 | 已完成 | 缺口 |
|---|---|---|
| 个人词库 | 表、仓储、导入、召回、FTS | 无创建/编辑/删除 UI |
| Prompt Library | 表、仓储、Intent 匹配、Action 预览/上屏 | 无管理 UI；无真实语义召回 |
| 候选详情 | 模型、会话输出、面板横向详情条、键盘交互 | 真实 GUI 显示未验证 |
| Settings | `user_preferences` 读写、Option+Space | 无设置界面；快捷键不可配置 |
| Rime | 真实会话、版本校验、增量喂键、兜底 | 仅支持 1.8.5；方案固定 `rime_ice` |
| Core Service 查询 | 存储候选查询与反馈写入 | 查询不包含全拼/Rime 引擎 |
| 多应用兼容 | IMK 生命周期代码 | 未做真实应用回归 |

## 4. Missing Features

- Prompt 创建/编辑/分类 UI。
- 词库管理 UI、设置 UI。
- 输入法模式指示（中/英状态标识）。
- 语音、AI、Agent、翻译、同步等后续阶段能力（按 PRD 不属于当前阶段）。
- 卸载/升级自动化、正式签名与公证。

## 5. Architecture Deviations

1. **构建系统**：本机 CLT 缺 `PackageDescription.swiftmodule` 与 `XCTest`，`swift build/test` 不可用。
   实际验证使用 `scripts/lib.sh` 的 `swiftc` + `clang` + `ar` + 自建测试运行器；`Package.swift` 已同步新增 C target，但未在本机验证。
2. **Rime 链接方式**：内置官方 1.8.5 头文件，运行时 dlopen Squirrel 自带 `librime.1.dylib`；不使用 Homebrew 构建（体积大、版本不匹配）。
3. **输入引擎进程内运行**：IMK 控制器直接持有 `InputSession`，不依赖 Core Service/IPC，符合低延迟与故障隔离目标。
4. **Rime 失败降级**：引擎不可用/版本不匹配/上下文失败时返回全拼结果，基础输入不被阻塞。
5. **候选详情复用同一面板**：不新增第二套窗口，详情作为候选面板内的横向条。

## 6. Critical Bugs（本轮发现并修复）

| 问题 | 证据 | 处理 |
|---|---|---|
| Rime `create_session` 恒返回 0 | C 调试程序输出 `session=0`，无异常日志；1.8.5 源码显示 `RimeSetup` 不启动 Service | C 边界补 `RimeInitialize`；真实会话建立 |
| IMK 控制器被链接器丢弃 | `durn-imk` 54,640B，`nm` 无控制器符号 | 入口输出 `DurnInputController.self`；1,156,480B 且符号齐全 |
| 候选详情对引擎候选不可用 | 改前测试 `manager.expand` 返回 nil | Session 输出详情并回退候选自身字段 |
| 中英切换不可用 | 改前 Option+Space `handled=false` | `InputSession` 处理 Option+Space；映射抽离 |
| Rime 每次 reset 后重建会话 | bench P50 76.853ms | `InputSession.reset()` 调引擎 reset；P50 15.747ms |
| 详情类型无法跨模块构造 | 编译错误 `initializer is inaccessible` | `CandidateDetail` 增加 public init |
| 上轮：提交返回态不一致 | 单元测试失败 | `finishCommit` 先置 idle |
| 上轮：回滚误选安全备份 | 代码审查 | 过滤 `-pre-rollback/-pre-restore` |

## 7. Performance Risks

- 候选查询 P95 0.648ms、FTS5 P95 0.504ms、兜底会话 P95 6.930ms、Rime 会话 P95 17.671ms，均低于 50ms。
- Rime 每键一次 `process_key + get_context`，整句约为兜底 2.5 倍；词频增长后需复测。
- Rime 首次查询有 24.5ms 冷启动峰值。
- FTS5 `unicode61` 对连续中文只生成整段 token，中文子串检索受限。
- 候选面板每次重建全部行视图；当前最多 9 个候选，风险低。

## 8. Stability Risks

- IMK 在真实应用中的焦点切换、marked text、面板定位尚未人工验证（K-001/K-006）。
- Rime 仅绑定 1.8.5，升级系统输入法后会自动回退全拼（不会崩溃，但能力下降）。
- 沙箱内 Rime 用户库不可写，用户词频不持久化；真实 app 待确认。
- Core Service 与 Input Service 无健康检查联动（IMK 未使用 IPC）。
- 应用崩溃恢复依赖 IMK 重建控制器，未做故障注入。
- SQLite 部署依赖同文件系统 `rename`；跨卷未支持。

## 9. Security and Privacy Risks

- 无网络请求、无剪贴板读取、无 API Key、无遥测。
- IPC `0600` + 同 uid 校验；同 uid 拒绝路径无自动化测试。
- SQL 参数绑定；FTS 查询转义。
- Agent 动作默认要求确认。
- 数据本地明文；ad-hoc 签名不满足分发信任要求。
- 导入严格白名单，但缺少文件大小/行数上限。

## 10. Build and Test Status

| 项目 | 命令 | 结果 |
|---|---|---|
| 开发构建 | `./scripts/build-dev.sh` | 8 Swift 库模块 + 1 C 模块 + 4 可执行文件 |
| 单元测试 | `./scripts/test-unit.sh` | 47 passed, 0 failed, 0.607s |
| 集成测试 | `./scripts/test-integration.sh` | 4 passed, 0 failed, 1.261s |
| 仿真重放 | `./scripts/test-replay.sh` | 8/8 cases, 49 events, 0 failed |
| 性能基准 | `./scripts/bench.sh 200` | 6 场景（含 Rime），详见性能报告 |
| App 组装 | `./scripts/build-app.sh` | plutil OK + codesign verify OK |
| 发布归档 | `./scripts/package.sh` | 984,969B zip + SHA256 |
| 安装包 | `./scripts/build-pkg.sh` | 347,787B unsigned pkg |

## 11. Recommended Next Actions

1. **P0（用户操作）**：安装、注销重登、系统设置启用，在 TextEdit/Safari 验证组合文本、焦点、面板定位、Option+Space、Tab 详情。
2. **P0**：真实 app 下确认 `~/Library/Rime/rime_ice.userdb` 可写与词频持久化。
3. **P1**：为 IMK 增加候选面板异常降级与（如引入 Core 查询时）超时/健康检查。
4. **P1**：实现个人词库/Prompt/Settings 管理 UI；快捷键可配置。
5. **P1**：卸载/升级脚本；多应用回归清单自动化。
6. **P2**：FTS5 中文分词方案；导入大小限制；面板行视图复用。
