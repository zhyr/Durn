# AI 候选语料一键优化 + 启动卡顿优化 - PRD

## Overview
- **Summary**：为 Durn 增加一个用户主动触发的「一键优化候选语料」入口（按钮），针对长句连续输入的候选质量问题，调用现有的 AI 连接/调度生成更优的分词候选，持久化到运行时可叠加的 `ai_corpus` 语料层，在下次同输入时以低优先级参与排序、靠用户选词自然上浮；同时分析并优化「冷启动后首次按键」与「切换到 Durn 输入法时」的卡顿。
- **Purpose**：长句连续拼音（如 `nengguanxitong`）的候选切分/组词质量受限于本地词库，AI 可补充更自然的分词；但必须由用户可控、可感知地触发，不做闲时自动后台调用。启动卡顿影响首屏体验，需定位并优化。
- **Target Users**：使用 Durn 中文输入、希望改善长句连续输入候选的普通用户（含无本地 Ollama 环境、使用云端 AI 配置的用户）。

## Goals
- 用户可一键触发 AI 优化：优化当前组合串（若正在输入）+ 最近重输/编辑过的失败长句记录，结果落盘并在后续输入中生效。
- AI 生成的候选进入独立叠加层，初始低优先级，不抢首位；被用户选中后通过既有点击学习上浮，可被负反馈删除。
- AI 能力沿用现有连接与调度（支持用户配置的云端/本地端点），不新增闲时自动调用；调用风险与数据范围在社区文档中明确说明。
- 测量并降低冷启动首键 / 切换到 Durn 时的同步初始化耗时，以同场景 A/B 证明净收益。

## Non-Goals
- 不做闲时检测、不做后台自动/定时调用 AI。
- 不修改编译期词库 `durn-base.ddb`（已签名/只读/mmap），AI 候选只走运行时叠加层。
- 不改变现有第三列 AI 优化展示的交互语义（仅放开端点限制使其与 chat 通道一致）。
- 不做跨设备同步 `ai_corpus`（仅本机）。
- 不重新打包/公证（本轮为源码改动，验证通过后再单独发版）。

## Background & Context
- 现有 AI 候选优化 `DurnAIService.optimizeInput`（[DurnAIService.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnAIService.swift)）在面板第三列按需触发，但结果只展示、不落库；且硬编码 `endpoints.isLocal` 守卫，导致无本地 Ollama 的普通用户无法使用。`DurnAIService.chat` 通道已支持用户配置的任意端点，二者应对齐。
- 运行时叠加层已存在：`durn.habit`（连续输入学习）、`personal_dictionary`、`phrase_library` 在 [CandidatePolicy.swift](file:///Users/yr.z/work/Durn/Sources/DurnCore/CandidatePolicy.swift) 参与分层，AI 候选可直接注入同层，无需改 DDB。
- 学习结果已能持久化：`ContinuousInputStore.load()`、`PinyinHabitStore`（本机文件，不联网不同步），`CandidateBanStore` 提供负反馈通道。
- 启动卡顿根因（初判，待测量确认）：`DurnInputController.init!` 在切到 Durn / 首键时由 IMK 触发，同步访问 `DurnNativeEngine.shared` → `durn_engine_create` mmap 54MB `durn-base.ddb` + 建索引（代码注释标注单次约 320ms），并同步打开 SQLite + 跑迁移 + 注入个人词库/词频，全部在 IMK 主线程。`DurnNativeEngine.shared` 是 `static let`，首次之后很快，故「冷启动首键 / 首次切换」卡顿、后续不卡，与用户感知吻合。
- 已完成 0.1.10 公证包（不含本轮改动）；本轮先源码实现 + 验证，发版另行打包。

## Functional Requirements
- **FR-1**：候选面板与偏好设置中各提供一个「一键优化候选语料」入口，点击后用户可见 loading / 完成 / 失败状态。
- **FR-2**：点击时若存在当前未上屏的长拼音组合串，则对该组合串调用 AI 生成分词候选；同时扫描本机最近一段时长内重输（`reinputCount>0`）或编辑后重输（`editedBeforeCommit`）的长句失败记录，批量生成候选。
- **FR-3**：AI 生成的 `(reading, word)` 对持久化到新的 `ai_corpus` 存储（SQLite），带置信度、来源端点、命中计数、生成时间、状态。
- **FR-4**：新增 `AICorpusCandidateProvider`，查询时把匹配的 `ai_corpus` 词条作为候选返回；初始归入 `extended` 层（低优先级），绝不进入 `personal/clicked/exact` 抢首位；同轮去重、服从 `CandidateBanStore` 屏蔽。
- **FR-5**：用户选中 `ai_corpus` 候选后，命中计数 +1 并走既有点击学习路径使其在后续输入中上浮；长期未命中的词条可衰减/清理。
- **FR-6**：放开 `optimizeInput` 的 `isLocal` 硬限制，使其与 `chat` 通道一致，使用用户在 `DurnAIConfigStore` 配置的端点（本地或云端）；API Key 仍以 0600 权限文件保存，不进入日志。
- **FR-7**：在社区文档中说明：AI 优化会向配置端点发送哪些数据（拼音串 + 候选词，不上屏上下文）、仅在用户点击时发送（无自动/后台发送）、推荐本地模型、以及如何清空 `ai_corpus`。
- **FR-8**：测量冷启动首键与切换到 Durn 时的同步耗时，实施预热/异步化优化后同场景复测，证明净收益且不回归正确性。

## Non-Functional Requirements
- **NFR-1（性能）**：一键优化不阻塞输入主线程（AI 调用与写盘异步）；AI 生成的候选参与排序的查询开销在既有 P95 候选刷新预算内（<50ms）。
- **NFR-2（隐私）**：AI 调用数据范围最小化，仅发送拼音与候选词；无自动后台发送；`ai_corpus` 本机存储且可一键清空。
- **NFR-3（安全）**：不引入新的密钥存储方式；沿用现有 0600 配置文件与环境变量兜底。
- **NFR-4（兼容）**：不破坏现有 replay / 单测 / 集成测试；AI 关闭或端点不可用时优雅降级为「功能不可用，如实提示」。

## Constraints
- **Technical**：候选排序分层由 `CandidatePolicy` 统一裁决，AI 候选只能落在 `extended`；不能重写 `durn-base.ddb`。
- **Business**：AI 端点风险与数据范围必须在社区文档公示，不得静默发送用户内容。
- **Dependencies**：复用 `DurnAIService` 的 HTTP 连接/调度、`DurnAIConfigStore` 配置、`CandidateManager` Provider 注册、`CandidateBanStore`、`ContinuousInputStore`。

## Assumptions
- 「最近失败记录」可从 `ContinuousInputStore` 持久化的 bonds/segments 中按 `reinputCount` / `editedBeforeCommit` 与时间窗筛选；若字段不足则在实现中补齐记录。
- 启动卡顿主因是 `DurnNativeEngine.shared` 首次同步加载；以实测为准，若实测指向其他热点则调整方案。
- 用户已在偏好中配置可用 AI 端点（本地或云端）；未配置时按钮给出「先配置 AI 服务」的提示，不报错崩溃。

## Acceptance Criteria

### AC-1: 一键优化入口存在且状态可感知
- **Type**: `rule`
- **Given**: Durn 已安装并配置了可用 AI 端点
- **When**: 用户在候选面板或偏好设置点击「一键优化候选语料」
- **Then**: UI 显示 loading→完成(含生成条数)/失败(含可读原因)，全程不阻塞输入
- **Pass Condition**: 单测/UI 自检能观察到按钮触发后状态机从 idle→loading→ready/failed，且输入主线程未被阻塞超过一帧
- **Evidence**: 新增单测覆盖状态机；`--diagnose-panel` 或设置窗口自检日志

### AC-2: 优化覆盖当前组合串 + 最近失败记录并落盘
- **Type**: `rule`
- **Given**: 存在未上屏长拼音组合串，且本机有重输/编辑过的失败记录
- **When**: 点击一键优化
- **Then**: 对当前组合串与最近失败记录均生成 AI 候选，写入 `ai_corpus`，可查询到对应 `(reading,word)` 记录
- **Pass Condition**: 注入测试数据后运行优化，`ai_corpus` 中出现预期记录；无当前组合串时仅批处理失败记录不报错
- **Evidence**: 单元测试（隔离临时库）+ 日志

### AC-3: AI 候选低优先级叠加、不抢首位、可被屏蔽去重
- **Type**: `rule`
- **Given**: `ai_corpus` 存在某 reading 的词条，且同输入有原生 exact 候选
- **When**: 查询该输入候选
- **Then**: AI 候选出现在 `extended` 层，排在 exact/clicked/personal 之后；被 ban 时不出现；与已有同 primary 候选去重
- **Pass Condition**: replay/单测断言 AI 候选不进入前 1 位（除非无更高层候选），ban 后消失
- **Evidence**: 新增 replay case + 单元测试

### AC-4: 选中 AI 候选后命中计数与上浮生效
- **Type**: `rule`
- **Given**: `ai_corpus` 有候选 A
- **When**: 用户在输入中选中 A 并上屏
- **Then**: A 的 `hit_count` +1，后续同输入中 A 排序相对未选中的 AI 候选上升（有界，不越过 exact）
- **Pass Condition**: 连续选中后复测顺序变化可观测，且仍不抢 exact 首位
- **Evidence**: 单元测试

### AC-5: AI 端点与 chat 通道对齐（支持云端配置）
- **Type**: `rule`
- **Given**: 用户配置了一个云端厂商端点（非 127.0.0.1）且有密钥
- **When**: 触发 AI 优化
- **Then**: 请求发往配置的云端端点（与 chat 同口径），不再被 `isLocal` 守卫拒绝；本地端点仍可用
- **Pass Condition**: 移除 isLocal 守卫后，配置云端端点时优化路径可达（mock HTTP 服务断言请求发出）；本地路径不回归
- **Evidence**: 单元测试（mock URLProtocol）+ 既有 `--diagnose-ai` 通过

### AC-6: 社区隐私文档存在且内容完整
- **Type**: `rule`
- **Given**: 本仓库
- **When**: 查看文档目录
- **Then**: 存在一份面向社区的说明文档，写明：发送的数据范围、仅点击触发（无自动发送）、推荐本地模型、清空 ai_corpus 的方法
- **Pass Condition**: 文档文件存在且包含上述四项要点
- **Evidence**: 文档文件路径 + 内容审查

### AC-7: 启动卡顿优化有可验证的净收益
- **Type**: `rubric`
- **Dimension**: 冷启动首键 / 切换到 Durn 的同步初始化耗时改善
- **Scale**: 1-5
- **Anchors**: 1 = 未测量或优化后反而变慢/回归；3 = 测量了基线但无显著改善；5 = 同场景 A/B 显示同步耗时显著下降（如控制器 init 或首候选查询 P95 降低 ≥30% 或绝对值达标）且无功能回归
- **Pass Threshold**: >= 4
- **Evidence**: 优化前后测量日志（同一机器、同一构建配置），`--diagnose-panel` 候选生成耗时，完整门禁通过

### AC-8: 无回归
- **Type**: `rule`
- **Given**: 本轮全部改动完成
- **When**: 运行 `./scripts/test-all.sh`
- **Then**: 22/22 通过；原生 replay 仍 20/20、0 失败事件；单元测试 0 失败
- **Pass Condition**: 完整门禁日志全部通过
- **Evidence**: `.workbuddy/sim/` 下门禁日志

## Open Questions
- [x] 按钮优化范围：当前组合串 + 最近失败记录（已确认）。
- [x] 卡顿时机：冷启动后首次按键 + 切换到 Durn 输入法时（已确认）。
- [ ] 「最近失败记录」的时间窗与条数上限取何值（实现时默认近 7 天 / 最多 200 条，可在评审时调整）。
- [ ] AI 候选初始置信度阈值：低于阈值是否不落盘（默认 >0 即落盘但低优先级，评审确认）。
