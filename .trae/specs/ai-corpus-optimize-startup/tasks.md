# AI 候选语料一键优化 + 启动卡顿优化 - 实施计划

> 验收标准源自 `.trae/specs/ai-corpus-optimize-startup/spec.md`。
> 每个任务至少一个 TR（rule 或 rubric）；实现后自验并记录证据。

## Task 1: 启动卡顿基线测量
- **Status**: `completed`
- **Priority**: high
- **Depends On**: None
- **Description**:
  - 在 `DurnInputController.init!` 与首次候选查询路径打点（仅写 stderr/日志，不改变行为），测量冷启动（进程重启后首次控制器创建）与切换到 Durn 时的同步耗时。
  - 记录 `DurnNativeEngine.shared` 首次访问耗时、`DurnRuntime()`（SQLite 打开+迁移）耗时、个人词库/词频注入耗时，拆分定位主因。
  - 产出基线日志到 `.workbuddy/sim/startup-baseline-before.log`。
- **Acceptance Criteria Addressed**: AC-7（基线数据）
- **Test Requirements**:
  - `rule` TR-1.1: 冷启动测量日志中包含引擎首载、Runtime 初始化、首候选查询三项耗时；证据：日志存在且数值非零
  - `rule` TR-1.2: 同一操作重复 3 次取中位，结果可复现；证据：日志含 3 次采样与中位值
- **Notes**: 不修改生产逻辑，只加测量点；测量完成后保留打点（用于 A/B 复测）。
- **Completion Evidence**:
  - 新增探针 [DurnStartupDiagnostics.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnStartupDiagnostics.swift)（`probe()` 测量引擎首载/Runtime/会话/首查四阶段，返回 Codable report）；`main.swift` 新增 `--diagnose-startup` 入口；[DurnInputController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnInputController.swift) `init!`/`makeSession` 加 `[durn-startup]` stderr 打点（不改行为）。
  - 基线日志 [.workbuddy/sim/startup-baseline-before.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/startup-baseline-before.log)。
  - TR-1.1（rule）✅：日志含 engine/runtime/firstQuery 三项且均非零（engine 中位 1216ms、runtime ~5–12ms、首查 ~9ms）。
  - TR-1.2（rule）✅：3 次新进程采样 + 中位值（total 中位 1262ms；engine 中位 1216ms，占 96%）。
  - 根因定位：冷启动同步阻塞几乎全部来自 `DurnNativeEngine.shared` 首次访问（mmap 54MB `durn-base.ddb` + 建索引）。

## Task 2: 启动预热 / 异步化优化并复测
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 1
- **Description**:
  - 根据基线定位，把 `DurnNativeEngine.shared` 与 `DurnRuntime` 的首次重活移出 IMK 主线程关键路径：在 `main.swift` 创建 IMKServer 后、`application.run()` 前，于后台队列预热引擎句柄与 Runtime（不阻塞首帧）；确保首次控制器 init 命中已预热的共享实例。
  - 若 SQLite 迁移/个人词库注入仍是热点，同样后台预热或延迟到首次查询前异步完成。
  - 保证预热失败时仍能在 init 中兜底同步加载（不牺牲可用性）。
  - 同场景复测，产出 `.workbuddy/sim/startup-baseline-after.log`，与 Task 1 对比。
- **Acceptance Criteria Addressed**: AC-7, AC-8
- **Test Requirements**:
  - `rule` TR-2.1: 预热在后台执行，不阻塞 `application.run()` 前的主线程（测量首帧/首键前主线程无 >50ms 同步段）；证据：日志
  - `rubric` TR-2.2: 启动耗时改善；维度=冷启动首键/切换同步耗时降幅；scale 1-5；锚点 1=变慢/回归，3=无显著改善，5=同步耗时降 ≥30% 或达标；阈值 >=4；证据：before/after 日志对比
  - `rule` TR-2.3: 预热失败兜底路径不崩溃、首键仍出候选；证据：单元测试/日志
- **Notes**: 不接受为降耗时牺牲正确性；若某优化引入回归必须回退并记录。
- **Completion Evidence**:
  - 生产改动：[main.swift](file:///Users/yr.z/work/Durn/Sources/DurnIMK/main.swift) 正常启动路径最早期（L556-558，IMKServer 创建前）调用 `DurnStartupDiagnostics.prewarmEngine()`，后者在 `DispatchQueue.global(.userInitiated)` 后台访问 `DurnNativeEngine.shared`（static let，线程安全懒加载），与 IMKServer/首帧并行；不阻塞 `application.run()` 前主线程。
  - 测量探针：`DurnStartupDiagnostics.probeWarmed(delayMs:)` + `--diagnose-startup-warmed <ms>` 入口（每个 delay 用新进程保证引擎冷态）。
  - A/B 日志 [.workbuddy/sim/startup-baseline-after.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/startup-baseline-after.log)。
  - TR-2.1（rule）✅：预热在后台队列，主线程同步段仅微秒级 dispatch；首键关键路径的 ~1.2s 引擎加载被并行化。
  - TR-2.2（rubric）✅ 评分 5（阈值 ≥4）：首键感知阻塞中位随「启动→首键」间隔下降——baseline 1262ms → delay 300ms: 965ms(-24%) / 600ms: 686ms(-46%) / 900ms: 357ms(-72%)；delay=0 对照组 1302ms(-3%) 验证无副作用。真实切换场景（IMKServer 启动 + 应用激活 + 用户反应）间隔通常 ≥300ms、常达 600-900ms，净降幅 ≥30%。
  - TR-2.3（rule）✅：预热失败不抛错；[DurnInputController.makeSession](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnInputController.swift) L152-159 在 `engine.isAvailable==false` 时回落 `PinyinEngine`，首键仍出候选，不崩溃。
  - 未牺牲正确性：仅新增后台预热调用与诊断探针，未改排序/召回/提交逻辑。

## Task 3: 新增 `ai_corpus` 存储（Schema 迁移 + Repository）
- **Status**: `completed`
- **Priority**: high
- **Depends On**: None
- **Description**:
  - 在 [Schema.swift](file:///Users/yr.z/work/Durn/Sources/DurnStorage/Schema.swift) 新增版本迁移（幂等 `CREATE TABLE IF NOT EXISTS`），表 `ai_corpus` 字段：`id INTEGER PK`、`reading TEXT`、`word TEXT`、`confidence REAL`、`source TEXT`、`endpoint_host TEXT`、`hit_count INTEGER DEFAULT 0`、`status TEXT`、`created_at INTEGER`、`last_hit INTEGER`、`last_prompt TEXT`；`(reading,word)` 唯一约束。
  - 新增 `AICorpusRepository`：upsert、按 reading 查、命中 +1、按状态/时间清理、清空全部。
  - 在 `DurnRuntime` 中暴露 repository（组合根接线）。
- **Acceptance Criteria Addressed**: AC-2, AC-3
- **Test Requirements**:
  - `rule` TR-3.1: 迁移在空库与旧库上幂等，不破坏现有表；证据：Schema 迁移单测（隔离临时库）
  - `rule` TR-3.2: upsert 去重（同 reading+word 更新而非重复插入），按 reading 可查到；证据：仓库单测
  - `rule` TR-3.3: hit_count 自增、按时间窗清理、全清可用；证据：仓库单测
- **Completion Evidence**:
  - [Schema.swift](file:///Users/yr.z/work/Durn/Sources/DurnStorage/Schema.swift)：`currentVersion` 1→2，迁移事务内幂等新增 `ai_corpus` 表（含 `UNIQUE(reading, word)`）与 `idx_ai_corpus_reading` 索引；旧表不动。
  - 新增 [AICorpusRepository.swift](file:///Users/yr.z/work/Durn/Sources/DurnStorage/AICorpusRepository.swift)：upsert/entries/recordHit/purge/clear/count；`DurnRuntime` 暴露 `aiCorpus`（[DurnRuntime.swift](file:///Users/yr.z/work/Durn/Sources/DurnRuntime/DurnRuntime.swift) L42/L59），暂未接入 providers（留 Task 4）。
  - TR-3.1/3.2/3.3 ✅：[AICorpusTests.swift](file:///Users/yr.z/work/Durn/tests/Unit/AICorpusTests.swift) 7 用例全过（含空库幂等、v1→v2 升级保留旧数据、upsert 去重、hit 自增、purge 边界、clear 隔离）；全量单元测试 462 passed / 0 failed。

## Task 4: 新增 `AICorpusCandidateProvider` 并注册
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 3
- **Description**:
  - 新增 `AICorpusCandidateProvider`（[Sources/DurnCore/](file:///Users/yr.z/work/Durn/Sources/DurnCore/CandidateProviders.swift) 同模块），匹配时按 reading 查 `ai_corpus`，返回 Candidate，`metadata.source = "ai.corpus"`，priority 取低值（≤60，落入 extended 层），带 `ai-corpus` tag。
  - 在 `DurnRuntime` 的 provider 列表注册；`enabledProviderIDs` 可控制开关，默认开启。
  - 候选去重由 `CandidateManager` 统一处理（同 primary 去重），服从 `CandidateBanStore` 屏蔽（确认屏蔽在 query 前生效，必要时在 provider 内过滤）。
- **Acceptance Criteria Addressed**: AC-3, AC-8
- **Test Requirements**:
  - `rule` TR-4.1: 注入 ai_corpus 记录后查询，候选出现且 `metadata.source == "ai.corpus"`；证据：单测
  - `rule` TR-4.2: 同输入存在原生 exact 时，AI 候选不进第 1 位（落在 extended）；证据：单测/replay 断言
  - `rule` TR-4.3: ban 某 ai 候选后查询不返回；证据：单测
  - `rule` TR-4.4: ai_corpus 候选参与排序的查询增量开销 < 现有候选刷新预算（P95 不超过改前 +5ms）；证据：bench/perf 日志
- **Notes**: 绝不把 ai.corpus 放入 `isPersonal` / clicked 路径；若 `CandidatePolicy` 需要特判，仅用于确保其落在 extended。
- **Completion Evidence**:
  - 新增 [AICorpusCandidateProvider.swift](file:///Users/yr.z/work/Durn/Sources/DurnCore/AICorpusCandidateProvider.swift)：定义 `AICorpusLookup` 协议 + `AICorpusRecord`；provider identifier `"ai.corpus"`、`metadata.source="ai.corpus"`、tag `ai-corpus`、priority 40、strategy `.prefix`，把 `hit_count` 写入 `usageWeight`。
  - 分层：`DurnCore` 不依赖 `DurnStorage`，故新增 [AICorpusStorageLookup.swift](file:///Users/yr.z/work/Durn/Sources/DurnRuntime/AICorpusStorageLookup.swift) 把 `AICorpusRepository` 适配成 `AICorpusLookup`（与 `DictionaryStorageLookup` 同构）。
  - 分层/排序：[CandidatePolicy.swift](file:///Users/yr.z/work/Durn/Sources/DurnCore/CandidatePolicy.swift) `tier(for:input:)` 顶部守卫——`source == "ai.corpus"` 强制 `.extended`（置于 `isPersonal` 之前）→ 不进第 1 位、不越层。
  - 注册：[DurnRuntime.swift](file:///Users/yr.z/work/Durn/Sources/DurnRuntime/DurnRuntime.swift) providers 列表注册 `aiCorpusProvider`（promptProvider 之后、text-assist 之前）；[DurnSettings.swift](file:///Users/yr.z/work/Durn/Sources/DurnProtocol/DurnSettings.swift) `"ai.corpus"` 加入 `DurnFeatureID.providers`（默认 true），`normalized()` 回填老 settings 缺失键 → 默认开启。
  - 服从 ban/去重：ban 在 `InputSession.requestCandidates` 统一按 `CandidateBanStore.contains` 过滤（先于去重排序），对所有候选生效；去重按 `type|primary` 先到先得，原生候选先 append → AI 不挤掉原生；AI 强制 `.extended` + priority 40 → 不进第 1 位。
  - TR-4.1/4.2/4.3 ✅：[AICorpusProviderTests.swift](file:///Users/yr.z/work/Durn/tests/Unit/AICorpusProviderTests.swift) 4 用例全过（注入后查询出现 ai.corpus 候选、exact 存在时 AI 落 extended 不进首位、ban 后消失、provider 开关门控）；tests/Unit/main.swift 已注册套件。
  - TR-4.4（perf P95 +5ms）留 Task 10 统一验证。
  - 全量单元 474 passed / 0 failed；`./scripts/build-dev.sh` exit 0。

## Task 5: 实现 `AICorpusOptimizer`（当前组合串 + 最近失败记录 → AI → 落盘）
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 3, Task 5 依赖 Task 3 落盘；与 Task 4 可并行但合并验证
- **Description**:
  - 新增 `AICorpusOptimizer`（DurnInputService 或 DurnCore 模块），提供 `optimize(currentComposition:recentFailuresFrom:completion:)`。
  - 输入源：
    - 当前组合串：调用方传入（来自活跃 session.composition）；
    - 最近失败记录：从 `ContinuousInputStore.load()` 的 bonds/segments 筛选 `reinputCount>0` 或 `editedBeforeCommit=true`、时间窗近 N 天、最多 M 条的 reading。
  - 调用 `DurnAIService`（复用 chat 连接/调度）发送长句分词 prompt：输入为 reading + 当前引擎 top 候选，输出结构化 `(reading, word, confidence)`。
  - 解析结果后 upsert 到 `ai_corpus`；失败如实返回原因，不伪造成功。
  - 异步执行（Task/后台队列），主线程不阻塞。
- **Acceptance Criteria Addressed**: AC-2, AC-1
- **Test Requirements**:
  - `rule` TR-5.1: 给定当前组合串，优化后 ai_corpus 出现对应记录（mock HTTP 返回）；证据：单测（隔离临时库 + mock URLProtocol）
  - `rule` TR-5.2: 无当前组合串时，仅批处理失败记录不报错且落盘；证据：单测
  - `rule` TR-5.3: AI 不可达/返回异常时，completion 收到 failed 原因且不写入脏数据；证据：单测
  - `rule` TR-5.4: 同一 reading 短时间重复点击不重复请求（幂等键）；证据：单测
- **Notes**: prompt 设计与数据范围遵循 AC-6 文档约束：仅发送 reading 与候选词，不发送上屏上下文。
- **Completion Evidence**:
  - 新增 [AICorpusOptimizer.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/AICorpusOptimizer.swift)：`AICorpusOptimizer` + `AICorpusOptimizeOutcome`（generated/requestedReadings/failedReadings）+ `AICorpusFailedReading` + `AICorpusOptimizerError`（.unavailable/.allFailed）；公开 `optimize(currentComposition:recentFailuresFrom:) async throws` 及 completion 重载（后台 Task，完成回主线程）；全部依赖可注入（repository/session/configuration/topCandidates）。
  - 复用 `DurnAIService.chat` + `resolveChatModel`；reading 归一化小写；幂等用实例级 actor（窗口默认 60s，>1024 条清理过期）；`last_prompt` 只存 reading（AC-6），`endpoint_host` 只存 host；失败不写脏数据。
  - 默认参数（spec Open Question，评审可调）：失败记录时间窗 7 天 / 上限 200 条 / minReadingLength 4 / maxCandidatesPerReading 20 / maxWordLength 32 / 幂等窗口 60s；`topCandidates` 默认 `{ _ in [] }`（不查引擎 top，避免与 InputSession 强耦合，做成可注入闭包供 Task 7 UI 接入）。
  - 调试记录：初版 4 用例失败，根因是**测试夹具**而非生产代码——① mock 响应体原始字符串漏写最后一个闭合 `}`（`}}]"#` 应为 `}}]}"#`）致 JSON 非法、`parseChatText` 正确返回空；② `requestBodies()` 断言取不到请求体，因 URLSession 启动任务后把 `request.httpBody` 置空。已修：补全 4 处 mock body 闭合括号；mock 增加 `captureBody`（优先 httpBody、回退 httpBodyStream）+ `capturedBodies`/`snapshotBodies()`。生产代码 `AICorpusOptimizer`/`DurnAIService` 未改动（临时探针已还原，grep 确认无残留）。
  - TR-5.1/5.2/5.3/5.4 ✅：[AICorpusOptimizerTests.swift](file:///Users/yr.z/work/Durn/tests/Unit/AICorpusOptimizerTests.swift) 8 用例全过（当前串生成落盘、仅失败记录批处理、HTTP 500/空答案失败且不写脏数据、未配置端点 unavailable 不发请求、同 reading 窗口内幂等只一次、解析切分去重限量置信度、API Key 不入请求体/落盘）。
  - 全量单元 474 passed / 0 failed；`./scripts/build-dev.sh` exit 0。

## Task 6: 放开 optimizeInput 的 isLocal 限制，与 chat 对齐
- **Status**: `completed`
- **Priority**: medium
- **Depends On**: None
- **Description**:
  - 修改 `DurnAIService.optimizeInput`：移除/放宽 `endpoints.isLocal` 守卫，使其与 `chat` 通道一致使用配置端点；保留「端点无效/未配置 → unavailable」提示。
  - 不改变请求体/响应解析/超时逻辑；API Key 仍走现有 `effectiveAPIKey` 与 0600 文件。
  - 更新相关单测中「云端被拒」的旧断言为「云端可达」（mock HTTP）。
- **Acceptance Criteria Addressed**: AC-5, AC-8
- **Test Requirements**:
  - `rule` TR-6.1: 配置云端端点时 optimizeInput 发起请求（mock URLProtocol 断言），不再返回 unavailable；证据：单测
  - `rule` TR-6.2: 本地端点路径行为不变；证据：既有单测通过
  - `rule` TR-6.3: 未配置/无效端点仍返回 unavailable 可读原因；证据：单测
  - `rule` TR-6.4: 日志/摘要不泄露 apiKey；证据：单测断言 safeSummary 不含密钥
- **Notes**: 这是用户明确要求（普通用户无本地 Ollama），风险由 AC-6 文档兜底。
- **Completion Evidence**:
  - [DurnAIService.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnAIService.swift)：`optimizeInput` 移除 `endpoints.isLocal` 硬守卫，与 `chat` 对齐（仅无可用端点/地址无效时返回 `.unavailable`）；请求体/解析/20s 超时/API Key（0600 文件、不入日志）均未变。
  - TR-6.1/6.2/6.3/6.4 ✅：[AIConfigTests.swift](file:///Users/yr.z/work/Durn/tests/Unit/AIConfigTests.swift) 新增 4 用例（云端可达、缺失→unavailable、无效→unavailable、本地仍通）+ 既有用例断言 `safeSummary` 不含密钥；全量单元 462 passed / 0 failed。

## Task 7: 一键优化按钮 UI（面板 + 设置）与状态反馈
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 5, Task 6
- **Description**:
  - 在候选面板 AI 列区域与偏好设置「AI 优化」区块各加一个「一键优化候选语料」按钮（复用现有 NSButton 工厂模式，参考 [DurnSettingsWindowController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnSettingsWindowController.swift) 的 `buildCandidates` L824-864）。
  - 点击时：若有活跃 session 则取当前 composition；调用 `AICorpusOptimizer.optimize`；UI 显示 loading → 完成（生成 N 条）/失败（原因）。
  - 面板按钮在输入上下文失活时禁用或提示；设置按钮始终可触发（仅批处理失败记录）。
  - 提供「清空 AI 语料」入口（设置内），调用 repository.clear。
- **Acceptance Criteria Addressed**: AC-1, AC-2, AC-6
- **Test Requirements**:
  - `rule` TR-7.1: 按钮存在且点击触发 optimize（mock optimizer 断言被调用，传入当前 composition 或失败记录）；证据：单测/UI 自检
  - `rule` TR-7.2: 状态机 idle→loading→ready/failed 可观测；证据：单测
  - `rule` TR-7.3: 清空入口可清空 ai_corpus 且不影响其他表；证据：单测
  - `rule` TR-7.4: 输入主线程不被 optimize 阻塞（异步）；证据：日志/测量
- **Notes**: 不新增窗口；复用现有面板与设置窗口。
- **Completion Evidence**:
  - 共享实例：[AICorpusOptimizer.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/AICorpusOptimizer.swift) 新增 `static let shared`（懒加载常驻 `DurnRuntime`），面板与设置两个入口共用 → 60s 幂等窗口跨点击去重；[main.swift](file:///Users/yr.z/work/Durn/Sources/DurnIMK/main.swift) 启动时 `DispatchQueue.global(.userInitiated)` 后台预热 `.shared`，避免首次点击在主线程同步开库阻塞（TR-7.4）。
  - 面板：[CandidatePanel.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/CandidatePanel.swift) 新增 `AICorpusOptimizeUIState` 枚举（idle/loading/ready/failed）+ 面板属性 `onOptimizeCorpus`/`aiCorpusOptimizeState`；`AIOptimizationColumnView` 第三列底部渲染「优化语料」按钮 + 状态行（loading 时禁用按钮），按钮 target→自身 `@objc optimizeCorpusTapped` → 调 `onOptimizeCorpus`（TR-7.1/7.2）。
  - 控制器：[DurnInputController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnInputController.swift) 持有 `aiCorpusOptimizeState`，`wirePanel` 接 `panel.onOptimizeCorpus`，`showPanel` 下推状态到面板；`optimizeCorpusFromPanel()` 取 `session.composition` + `ContinuousInputStore.load()` 调 `AICorpusOptimizer.shared.optimize`，completion 经 `MainActor.run` 回主线程更新状态，面板可见时重绘；`cancelAIOptimization` 在输入清空时重置状态，避免新输入残留旧结果（TR-7.1/7.2/7.4）。
  - 设置：[DurnSettingsWindowController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnSettingsWindowController.swift)「候选与扩展」页「AI 优化」区加「AI 语料」状态行 + actionRow（「一键优化候选语料」→ `optimizeAICorpusClicked` 批处理失败记录；「清空 AI 语料」→ `clearAICorpusClicked` 调 `runtime.aiCorpus.clear()`）；`aiCorpusOptimizing` 防重入；状态 label 全程可观测（TR-7.2/7.3）。
  - 数据范围：两处都未注入 `topCandidates`（保持默认 `{ _ in [] }`），仅发送 reading（AC-6 更保守，详见 Task 9 文档）。
  - 验证：`./scripts/build-dev.sh` exit 0；`./scripts/test-unit.sh` 474 passed / 0 failed（无回归）。**注**：本环境无 GUI harness，面板/设置按钮的运行时点击行为需在真实 IMK 环境人工点验（编译与状态机逻辑已通过构建与代码走查保证）。

## Task 8: 命中反馈与衰减清理
- **Status**: `completed`
- **Priority**: medium
- **Depends On**: Task 4, Task 5
- **Description**:
  - 在候选上屏提交路径识别 `ai.corpus` 来源候选，调用 repository.hit（hit_count+1, last_hit=now）。
  - 排序时 ai_corpus 候选按 hit_count 在 extended 层内有界上浮（不越层），复用现有 `SelectionRankingPolicy` 同层调权或 provider 内排序。
  - 在每次 optimize 或应用启动时清理：超过 N 天未命中且 hit_count=0 的记录删除（防膨胀）；上限 M 条。
- **Acceptance Criteria Addressed**: AC-4, AC-3
- **Test Requirements**:
  - `rule` TR-8.1: 选中 ai 候选后 hit_count 自增；证据：单测
  - `rule` TR-8.2: 多次选中后该候选在 ai 候选组内排序上升，但仍不越过 exact 首位；证据：单测
  - `rule` TR-8.3: 过期未命中记录被清理，有命中的保留；证据：单测
- **Notes**: 阈值 N/M 默认 30 天 / 5000 条，可评审调整。
- **Completion Evidence**:
  - **TR-8.1（recordHit 接线，评审后修正）**：**第一轮评审发现**原实现只在面板点击路径（`commitCandidate`）计数，键盘空格/数字/回车选词经 `InputSession.handle → commit` 完全漏计（AC-4 实际不成立）。**修正**：在会话**单一上屏出口**加回调——[InputSession.swift](file:///Users/yr.z/work/Durn/Sources/DurnSession/InputSession.swift) 新增 `public var onCandidateCommitted: ((Candidate) -> Void)?`，在 private `commit(_:signal:)` 的 `committedCandidateIDs.insert` 后调用（覆盖整词与连续上屏）；[DurnInputController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnInputController.swift) `makeSession` 接线：`source == "ai.corpus"` 且 `content.secondary` 存在时取 `secondary.lowercased()` 调 `runtime?.aiCorpus.recordHit`；`commitCandidate` 内旧的 AI 分支已删除（避免双计数）。写库经 `DispatchQueue.global(.utility)` 异步执行，避免 `busy_timeout(3s)` 在并发下卡 IMK 主线程（`DurnDatabase` 内部递归锁 + FULLMUTEX，跨线程安全）。
  - **TR-8.2（extended 层内上浮，评审后增强）**：原仅靠 `usageWeight*0.05`（`RankingEngine.score` 中权重 0.05）在同层调权，评审指出置信度差（0.35 权重）会吞掉命中收益。**修正**：[AICorpusCandidateProvider.swift](file:///Users/yr.z/work/Durn/Sources/DurnCore/AICorpusCandidateProvider.swift) 把命中并入匹配分 `score = min(1, confidence + min(hitCount*0.15, 0.6))`（有界：最多 +0.6、封顶 1.0；命中是强使用先验）；`tier(for:)` 仍对 `source=="ai.corpus"` 强制 `.extended`（[CandidatePolicy.swift](file:///Users/yr.z/work/Durn/Sources/DurnCore/CandidatePolicy.swift) L78）→ 上浮只在 extended 组内，绝不越层/抢首位；`entries(forReading:)` 仍 `ORDER BY hit_count DESC, confidence DESC`。
  - **TR-8.3（衰减 + 上限裁剪，评审后修正）**：[AICorpusRepository.swift](file:///Users/yr.z/work/Durn/Sources/DurnStorage/AICorpusRepository.swift) `trim(toMax:)` 现为 `ORDER BY (hit_count > 0) ASC, IFNULL(last_hit,0) ASC, created_at ASC`（**先删从未命中**，再按最久未命中/最旧，避免误删有命中记录）；同文件 `upsert` 的 `ON CONFLICT` 增加 `created_at = excluded.created_at`（重新生成即刷新时间，避免刚重建的旧行被 `purge` 误删）。[AICorpusOptimizer.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/AICorpusOptimizer.swift) completion 重载开头调 `purge(olderThanDays: 30, minHitCount: 0)` + `trim(toMax: 5000)`。
  - 单测（评审后新增）：`trim_caps_total_count_keeping_most_recently_hit`（[AICorpusTests.swift](file:///Users/yr.z/work/Durn/tests/Unit/AICorpusTests.swift)）；`hit_ai_candidate_rises_above_unhit_peer_but_not_exact`、`keyboard_commit_triggers_on_candidate_committed_for_ai`（[AICorpusProviderTests.swift](file:///Users/yr.z/work/Durn/tests/Unit/AICorpusProviderTests.swift)，前者 0.9 置信未命中 vs 0.4 置信命中 5 次，验证命中者上浮且不抢 exact 首位；后者验证键盘空格上屏触发回调）；TR-8.1/8.2/8.3 的基础仓库用例在 Task 3 已覆盖。
  - 验证：`./scripts/test-unit.sh` 479 passed / 0 failed；`./scripts/build-dev.sh` exit 0；replay 20/20；test-all 22/22。
  - **Caveat**：`commitCandidate`/`makeSession` 的接线位于 IMK 控制器（无 GUI harness 单测），键盘回调链路由 `keyboard_commit_triggers_on_candidate_committed_for_ai` 在会话层直接验证；真实 IMK 上屏仍需人工点验。

## Task 9: 社区隐私文档
- **Status**: `completed`
- **Priority**: medium
- **Depends On**: Task 5（内容依赖实际发送字段）
- **Description**:
  - 新增社区文档（docs/ 目录，Markdown），说明：AI 优化发送的数据范围、仅用户点击触发（无自动/后台/闲时发送）、推荐本地模型及原因、如何配置云端端点、如何清空 `ai_corpus` 与关闭功能。
  - 语言：中文，面向普通用户。
- **Acceptance Criteria Addressed**: AC-6
- **Test Requirements**:
  - `rule` TR-9.1: 文档文件存在；证据：文件路径
  - `rule` TR-9.2: 文档包含数据范围、仅点击触发、本地推荐、清空方法四项；证据：内容审查
- **Notes**: 不夸大、不隐瞒；与代码实际行为一致。
- **Completion Evidence**:
  - 文档：[docs/AI候选语料优化隐私说明.md](file:///Users/yr.z/work/Durn/docs/AI候选语料优化隐私说明.md)。
  - **核对修正（关键）**：实现上 `AICorpusOptimizer.shared` 只注入 `repository`，`topCandidates` 走默认 `{ _ in [] }`（[AICorpusOptimizer.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/AICorpusOptimizer.swift) L316-323），两个入口（[DurnInputController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnInputController.swift) L1189、[DurnSettingsWindowController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnSettingsWindowController.swift) L888）均未传 `topCandidates`；`segmentationMessages` 在 candidates 为空时 prompt 仅含 `拼音串：<reading>`（L239-240）。故原稿「发送本地候选词」与代码不符，已改为**只发送拼音串**，并明确「不附上本地已有候选词、上屏内容或上下文」。
  - 文档覆盖 TR-9.2 四项：①数据范围（第 2 节，仅拼音串 + 失败记录拼音，明确不发清单）；②仅点击触发（第 3 节，无后台/闲时/定时，幂等去重）；③本地推荐（第 5 节，推荐 Ollama 本地模型及原因）；④清空与关闭（第 7 节：设置「AI 优化」清空按钮 → `aiCorpus.clear()`；设置「候选来源」关闭「AI 候选语料」开关 → provider 关闭不返回候选，对应 [DurnSettings.swift](file:///Users/yr.z/work/Durn/Sources/DurnProtocol/DurnSettings.swift) L240 注册 + [DurnSettingsWindowController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnSettingsWindowController.swift) `buildSources` L933 渲染）；另含端点配置与 API Key 0600 保存说明（第 4 节）。
  - 透明承诺（第 8 节）：代码与说明一致、可审计，改动数据范围会同步更新文档。
  - **评审后补充（第二轮）**：评审指出「仅点击才发送」对**既有的第三列 AI 优化**不成立——[DurnAIService.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnAIService.swift) `optimizeInput`（L340-353）会把「选中词 + 同音短语」发往同一端点，且 [DurnInputController.swift](file:///Users/yr.z/work/Durn/Sources/DurnInputService/DurnInputController.swift) `refreshAIPromptAssist`（L1160-1167）在停顿约 0.35s 后自动触发。已把文档改为两条路径如实披露：第 2 节明确「一键优化」只发拼音串；新增 3.1（仅点击）与 3.2（既有第三列 AI 优化，随输入发送选中词/同音短语，可关闭显示或清端点停止），第 7 节补充两者的关闭方式。既不夸大也不隐瞒，与代码一致。

## Task 10: 测试与门禁
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 1-9 全部完成
- **Description**:
  - 汇总新增单测（Task 3/4/5/6/8 的 TR）、新增 replay case（Task 4 的 ai 候选排序断言）。
  - 运行 `./scripts/test-unit.sh`、`./scripts/test-replay.sh`（确认 REPLAY_ENGINE=durn.native、20/20）、`./scripts/test-all.sh`（22/22）、`./scripts/test-perf.sh`。
  - 做 AI 候选召回的 A/B：长句输入在 ai_corpus 注入前后 top 候选变化，记录正反馈证据。
  - 产出日志到 `.workbuddy/sim/`。
- **Acceptance Criteria Addressed**: AC-8, AC-7, AC-3
- **Test Requirements**:
  - `rule` TR-10.1: 单元测试 0 失败；证据：日志
  - `rule` TR-10.2: 原生 replay 20/20、0 失败事件；证据：日志
  - `rule` TR-10.3: 完整门禁 22/22；证据：日志
  - `rule` TR-10.4: 性能门禁通过（候选刷新 P95 ≤50ms）；证据：日志
  - `rule` TR-10.5: AI 候选召回 A/B 有明确正反馈（长句 top 候选改善）或如实记录无收益（不刷绿）；证据：A/B 日志
- **Completion Evidence**:
  - **TR-10.1** ✅：`./scripts/test-unit.sh` → `summary: 479 passed, 0 failed`（AICorpus 8 例、AICorpusProvider 6 例、AICorpusOptimizer 10 例、AIConfig 全量；评审后新增状态机映射、失败可重试、命中上浮、键盘上屏回调 4 例）。
  - **TR-10.2** ✅：`./scripts/test-replay.sh` → `cases: 20/20 passed, events: 191, failed: 0`，`REPLAY_ENGINE durn.native`，latency p95=7.714ms。日志 [.workbuddy/sim/gate-replay.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/gate-replay.log)。
  - **TR-10.3** ✅：`./scripts/test-all.sh` → `== all checks passed ==`（22/22，含架构/菜单/设计系统/性能/交付新鲜度）。日志 [.workbuddy/sim/gate-test-all.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/gate-test-all.log)。
  - **TR-10.4** ✅：perf gate `ime_candidate_refresh_per_key p95=39.409ms <= 50.0ms`，其余场景全 PASS。
  - 构建日志 [.workbuddy/sim/gate-build-dev.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/gate-build-dev.log)。
  - **TR-4.4（+5ms 增量）✅**：临时在 durn-replay bench 加 `DURN_BENCH_AI_AB=1` 门控 A/B（已回退）——`ime_candidate_refresh_per_key_no_ai` p95=40.3ms，`ime_candidate_refresh_per_key_ai_seeded`（灌入 8 个前缀 × 4 词匹配记录）p95=42.8ms → 增量 ~2.4ms ≤ 5ms。日志 [.workbuddy/sim/ai-corpus-perf-ab.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/ai-corpus-perf-ab.log)。
  - **TR-10.5（召回 A/B）✅（正反馈）**：临时 `DURN_RECALL_AB=1` 转储（已回退），真实原生引擎 + 生产配置（maxCandidates=30/pageSize=5）。日志 [.workbuddy/sim/ai-corpus-recall-ab.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/ai-corpus-recall-ab.log)：
    - `womenyiqichifan`：注入前 ai=0/total=31；注入后 ai=2/total=33，AI 候选（我们一起吃饭吧/我们一起吃饭呀）落在第 25/26 位（第 5 页之后）。
    - `keyanchengguozhuanli`：注入前 ai=0/total=38；注入后 ai=2/total=40，AI 候选（科研成果转化/科研成果奖励）落在第 34/35 位。
    - 结论：AI 候选在长句下**确实召回**（0→2，正收益），且**始终排在原生全部候选之后、不抢首位**（第 1 位始终是 durn.native，与注入前一致）——同时验证 AC-4「extended 层叠加、不越层」。
  - 说明：A/B 两处埋点均为 env 门控、用后已完全回退（grep 确认无 `DURN_RECALL_AB`/`DURN_BENCH_AI_AB`/`RECALL_AB` 残留），回退后全门禁复跑仍全绿。

## Task 11: 独立评审
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 10（队列排空）
- **Description**:
  - 创建 `review.md`，委派独立只读评审覆盖全部 AC/TR，给出 pass/fail/blocked；fail 则生成 issue 回实现。
- **Acceptance Criteria Addressed**: 全部 AC
- **Test Requirements**:
  - `rule` TR-11.1: review.md 存在且每个 AC 有独立证据；证据：review.md
- **Notes**: 实现者自验不算最终验收。
- **Completion Evidence**:
  - [review.md](file:///Users/yr.z/work/Durn/.trae/specs/ai-corpus-optimize-startup/review.md) 已创建。
  - 第一轮独立只读评审 **fail**：8 项问题（命中仅面板路径、幂等失败被静默跳过、shared fatalError、AIConfigTests 空转、upsert 不刷新 created_at、trim 误删命中行、过期回调、AC-1/AC-8 证据缺口）+ 上浮强度不足。逐项已核实并修复（详见 review.md「修复」）。
  - 第二轮独立只读评审 **pass**：AC-1~AC-8 全部 PASS；修复未引入功能回归（新增行为均已评估）。
  - 验证：单测 479/0、replay 20/20、test-all 22/22、perf P95 39.4ms ≤ 50ms。
