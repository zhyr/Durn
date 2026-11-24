# Requirement Traceability Matrix — Durn V1.0 / Phase 0

- 更新日期：2026-11-24
- 需求来源：`docs/启椟 durn 产品技术设计.md`（3.1 V1.0 必须实现、Phase 0 验收、第 24 节发布标准）
- 状态定义严格遵循 `docs/Agent.md`：`NOT_IMPLEMENTED / IN_PROGRESS / IMPLEMENTED / TESTED / VERIFIED / BLOCKED / DEFERRED`
- `IMPLEMENTED` 不等于通过验收；只有存在可复现证据的条目才标记 `VERIFIED`。

## 1. V1.0 功能需求

| ID | 需求 | 优先级 | 模块 | 实现状态 | 源码 | 测试 / 验证证据 | 结果与已知问题 |
|---|---|---|---|---|---|---|---|
| REQ-IC-001 | macOS 输入法接入（安装、启用、切换） | P0 | Input Service | IMPLEMENTED | `Sources/DurnIMK/main.swift`、`Sources/DurnInputService/`、`packaging/Info.plist` | `build-app.sh`：plutil OK、codesign verify OK；`nm` 含 `DurnInputController` 6 个符号 | 控制器曾被链接器丢弃，已修复；真实启用与切换需人工注销重登并添加输入源，**BLOCKED** |
| REQ-ZH-002 | 基于 Rime 的中文全拼 | P0 | Engines / Rime Adapter | TESTED | `Sources/DurnEngines/RimeAdapter.swift`、`Sources/DurnRimeC/`、`vendor/rime/rime_api.h` | `Engines.rime_engine_creates_real_session_and_queries_candidates`；`Session.rime_engine_session_commits_nihao`；replay 4 用例 | 真实 librime 1.8.5 会话：`nihao→你好`、`zhongguo→中国`、空格上屏；真实 IMK 待人工 |
| REQ-EN-003 | 英文输入、补全和基础纠错 | P0 | Engines | TESTED | `Sources/DurnEngines/EnglishEngine.swift` | 单元 `english_prefix_completion_is_deterministic`；replay `english_completion`、`mode_switch` | 前缀补全通过；无拼写纠错 |
| REQ-CAND-004 | 统一 Candidate Object 协议 | P0 | Protocol | VERIFIED | `Sources/DurnProtocol/Candidate.swift`、`CandidateValidator.swift` | 单元 3 项校验 + Codable 往返；引擎/Intent 产物全部过校验 | Schema 字段、score 范围、Agent 确认规则均通过 |
| REQ-DICT-005 | 用户自定义词库 | P0 | Storage / Core | IN_PROGRESS | `Repositories.swift`、`CandidateProviders.swift`、`ImportParser.swift` | 仓储单元测试；replay `chinese_custom_dictionary`（qidu→启椟） | 数据层与召回可用；无创建/编辑/删除 UI |
| REQ-ABBR-006 | 缩写与快捷码展开 | P0 | Engines / Core | TESTED | `PinyinEngine.swift`、词典 `abbreviation` | replay `chinese_abbreviation`（aif→人工智能转型）；仓储 lookup 单元测试 | 通过 |
| REQ-PHRASE-007 | 常用词、短语和完整句子 | P0 | Storage / Core | TESTED | `Repositories.swift`、`CandidateProviders.swift` | 仓储 upsert/lookup 单元测试；全拼词条包含多字词 | 数据与召回通过；无短语管理 UI |
| REQ-UI-008 | 竖向候选列表 | P0 | Input Service | IMPLEMENTED | `Sources/DurnInputService/CandidatePanel.swift` | 代码路径被 IMK 控制器调用；无 GUI 自动化 | 面板可构建；真实应用显示 **BLOCKED**（人工） |
| REQ-UI-009 | 选中候选后横向展开 | P0 | Input Service / Core | TESTED | `CandidateDetail`、`SessionOutput.detail`、`CandidatePanel.CandidateDetailView` | `Session.tab_toggles_horizontal_candidate_detail`；Esc 收起保留组合 | 逻辑与渲染代码完成；真实 GUI 显示待人工 |
| REQ-DATA-010 | 词库、缩写和配置导入 | P0 | Storage | TESTED | `Sources/DurnStorage/ImportParser.swift` | 单元 JSON/CSV/非法输入；集成失败导入不破坏 active | YAML 未实现 |
| REQ-DEPLOY-011 | 索引构建、测试、激活和回滚 | P0 | Storage | VERIFIED | `Sources/DurnStorage/DeploymentManager.swift` | 集成 stage/activate/rollback；损坏 staging 拒绝；active 保持 | 回滚恢复上一版本，active 未被失败操作污染 |
| REQ-PROMPT-012 | Prompt 创建、编辑和分类 | P1 | Storage / Core | IN_PROGRESS | `Repositories.swift`、`CandidateProviders.swift` | 仓储 enabled 单元测试 | schema/数据层完成；无 UI，无分类管理 |
| REQ-INTENT-013 | 精确、前缀、关键词、模糊召回 | P1 | Core | TESTED | `Sources/DurnCore/IntentMatcher.swift` | 单元 exact/prefix/fuzzy（promt→prompt） | 通过；中文模糊受编辑距离限制 |
| REQ-CTX-014 | Prompt 内容预览和上屏 | P1 | Core | IN_PROGRESS | `ActionDispatcher.swift` | 单元 preview 不执行、commit 执行 | 无候选详情 UI，用户无法在界面预览 |
| REQ-SET-015 | 基础配置、快捷键和个人偏好 | P0 | Storage / Input Service | IN_PROGRESS | `PreferenceRepository`、`InputSession.setMode`、`KeyEventMapper` | preferences 单元测试；`Session.option_space_toggles_chinese_english`；`KeyEvents` 5 项 | 中英切换 Option+Space 已可用；无设置 UI，快捷键不可配置 |
| REQ-IPC-016 | Input Service ↔ Core Service IPC | P0 | IPC | TESTED | `Sources/DurnIPC/`、`DurnCoreService/main.swift` | 集成：真实子进程 health/query/commit；超时、协议不匹配、连接失败 | 同 uid 拒绝路径未自动化；IMK 当前不依赖 IPC |
| REQ-ARCH-017 | Input Service 与 Core Service 清晰边界 | P0 | Runtime / IPC | TESTED | `Sources/DurnRuntime/`、四个可执行目标 | 集成测试以独立进程启动 core service | 输入主链路进程内完成（见架构偏差），满足“Core 异常不影响输入” |
| REQ-PERF-018 | 普通候选 P95 ≤ 50ms 等指标 | P0 | 全链路 | TESTED | `DurnReplayCLI` bench | 6 场景：候选 P95 0.648ms，FTS5 0.504ms，兜底会话 P95 6.930ms，Rime 查询 P95 0.049ms，Rime 会话 P95 17.671ms | 均低于 50ms；未做真实 IMK 端到端延迟 |
| REQ-SEC-019 | 隐私与权限策略 | P0 | 全仓库 | IN_PROGRESS | IPC/SQL/输入路由 | 代码审查 + 检索无网络/剪贴板/密钥 | 需正式安全审查与同 uid 测试；本地明文存储 |
| REQ-TEST-020 | Input Replay 框架 | P0 | Replay | VERIFIED | `Sources/DurnReplayCLI/`、`tests/replay/cases/` | 8 cases / 49 events 全通过，逐事件断言 | 异常场景覆盖不足，见 REPLAY_REPORT |
| REQ-PKG-021 | 安装、卸载、升级和恢复测试 | P0 | scripts | TESTED | `build-app.sh`、`package.sh`、`build-pkg.sh`、`install-dev.sh` | zip + SHA256、unsigned pkg payload 校验 | 系统级安装/卸载/升级需人工；无卸载脚本 |
| REQ-COMPAT-022 | 多应用回归 | P0 | Input Service | NOT_IMPLEMENTED | — | 无 | 需 TextEdit/Safari/Xcode 等人工回归 |

## 2. Phase 0 验收标准

| 验收项 | 状态 | 证据 / 缺口 |
|---|---|---|
| 正常安装、启用和切换输入法 | BLOCKED | app 构建、签名、pkg 通过；控制器与 Rime 符号已确认；系统设置启用与切换需人工 |
| 完成完整中文输入流程 | TESTED | Rime 真实会话 `nihao→你好→空格上屏`，兜底 `zhongguo→中国` |
| 候选展示和提交正确 | TESTED | 重放候选序列与 committedText 断言；横向详情单元测试；GUI 展示待人工 |
| 不同应用组合文本行为符合预期 | NOT_IMPLEMENTED | 无多应用测试（K-001 阻塞） |
| 无明显焦点丢失和重复提交 | TESTED（逻辑层） | 重复提交单元测试；焦点切换待人工 |
| 输入法异常后能恢复 | IN_PROGRESS | 控制器 `activate/deactivate` 重置；Rime 失败回退全拼；无故障注入 |

## 3. 结论

- Phase 0 的“逻辑链路 + 真实 Rime 会话 + 构建/打包”已具备可复现证据。
- 系统级启用、真实应用焦点/多应用仍是阻塞项，不能宣称 Phase 0 已验收。
- 下一轮唯一最高优先级：用户执行 K-001 并提供真实应用回归结果，再据此修复焦点/定位问题。
