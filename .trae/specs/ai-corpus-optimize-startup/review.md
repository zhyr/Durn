# 独立评审记录：AI 候选语料一键优化 + 启动卡顿优化

- 规格：[spec.md](file:///Users/yr.z/work/Durn/.trae/specs/ai-corpus-optimize-startup/spec.md)（AC-1~AC-8）
- 实施：[tasks.md](file:///Users/yr.z/work/Durn/.trae/specs/ai-corpus-optimize-startup/tasks.md)
- 评审方式：委派**独立只读评审代理**（未参与实现，只读代码与证据），两轮；实现者自验不作为验收依据。
- 最终结论：**pass**（AC-1~AC-8 全部 PASS）

## 第一轮：fail

独立评审逐条核实代码后判 fail，理由与发现（均已被核实为真实问题）：

| # | 严重度 | 问题 | 位置 |
|---|---|---|---|
| 1 | 高 | AC-4 命中只在面板点击路径计数；键盘空格/数字/回车选词经 `InputSession.handle→commit` 漏计 | DurnInputController `commitCandidate`、InputSession `commit` |
| 2 | 中 | 幂等键在请求前标记，失败后 60s 内重试被静默跳过，面板误报「已生成 0 条」 | AICorpusOptimizer `markAndShouldSkip` |
| 3 | 中 | `shared` 用 `fatalError`，启动后台预热一旦开库失败会让输入法启动即崩 | AICorpusOptimizer `shared`、main.swift |
| 4 | 中 | AIConfigTests 的 `if let payload = httpBody` 在 httpBody 为 nil 时整块空转（假绿） | tests/Unit/AIConfigTests.swift |
| 5 | 中低 | `upsert` 冲突时不刷新 `created_at`，反复重生成但零命中的旧行会被 `purge` 误删 | AICorpusRepository `upsert` |
| 6 | 低 | `trim` 不保护 `hit>0` 行，超量时可能删命中记录 | AICorpusRepository `trim` |
| 7 | 低 | 输入清空后异步 completion 仍写回过期 ready 状态 | DurnInputController |
| 8 | 验收 | AC-1 无状态机单测；AC-8 门禁日志未落在 `.workbuddy/sim/` | tests / 证据 |

另：AC-4 上浮强度不足——`usageWeight` 权重仅 0.05，置信度差（权重 0.35）会吞掉命中收益。

## 修复

1. **命中闭环**：InputSession 新增 `onCandidateCommitted`，在单一上屏出口 `commit(_:signal:)` 触发；控制器 `makeSession` 接线 `runtime?.aiCorpus.recordHit`（reading 取 `secondary.lowercased()`，与 provider 口径一致），删除 `commitCandidate` 旧 AI 分支避免双计数；写库移到 `.utility` 后台队列，避免主线程被 `busy_timeout(3s)` 卡住。
2. **上浮增强**：provider 将命中并入匹配分 `score = min(1, confidence + min(hitCount*0.15, 0.6))`（有界）；tier 仍强制 extended，不越层。
3. **幂等可重试**：失败/空解析时 `idempotency.unmark(reading)`。
4. **启动安全**：`shared` 改为可重试的 `static var`（锁保护，不缓存 nil），两个入口 `guard let` 后提示「本机存储不可用」，预热不再崩溃。
5. **存储**：`upsert` 冲突刷新 `created_at`；`trim` 改为先删从未命中（`(hit_count>0) ASC`）。
6. **测试**：AIConfigTests mock 用 `httpBody/httpBodyStream` 捕获请求体，断言无条件执行；新增状态机映射、失败可重试、命中上浮、键盘上屏回调 4 例。
7. **文档**：如实区分「一键优化」（仅拼音串、仅点击）与既有「第三列 AI 优化」（随输入发送选中词/同音短语）。
8. **过期回调**：控制器加代次号，取消后丢弃在途完成结果。
9. **证据**：门禁日志落到 `.workbuddy/sim/gate-*.log`。

## 第二轮：pass

独立只读代理复核修复后判定 **AC-1~AC-8 全部 PASS**：

- AC-1 PASS：两处入口 + 状态机映射有单测覆盖（CandidatePanel `AICorpusOptimizeUIState.after`）。
- AC-2 PASS：当前组合串/失败记录落盘有隔离测试。
- AC-3 PASS：`tier(for:)` 强制 extended；召回 A/B 日志中 AI 候选 @25/@34，不抢首位；ban/去重/开关测试通过。
- AC-4 PASS：空格/数字/回车均走单一 commit 出口触发 `onCandidateCommitted`；命中上浮有界且不越层；键盘回调与上浮均有单测。
- AC-5 PASS：`isLocal` 守卫已移除，云端/本地/缺失/无效四例齐备，请求体非空且不含 key。
- AC-6 PASS：隐私文档四项齐全，且两条发送路径如实披露。
- AC-7 PASS（rubric 4/5）：启动 before/after 日志齐全，600ms/900ms 场景同步耗时降 45.6%/71.7%。
- AC-8 PASS：单测 479/0、replay 20/20（0 失败事件）、test-all 22/22、perf P95 39.4ms ≤ 50ms。

## 验证证据

- 单测：`summary: 479 passed, 0 failed`
- Replay：`cases: 20/20 passed, events: 191, failed: 0`（[gate-replay.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/gate-replay.log)）
- 全门禁：`all checks passed`（[gate-test-all.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/gate-test-all.log)）
- 构建：exit 0（[gate-build-dev.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/gate-build-dev.log)）
- AI 召回 A/B：注入后 AI 候选 0→2，落 @25/26、@34/35（[ai-corpus-recall-ab.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/ai-corpus-recall-ab.log)）
- AI 增量开销：+2.4ms ≤ 5ms（[ai-corpus-perf-ab.log](file:///Users/yr.z/work/Durn/.workbuddy/sim/ai-corpus-perf-ab.log)）
- 启动 A/B：[before](file:///Users/yr.z/work/Durn/.workbuddy/sim/startup-baseline-before.log) / [after](file:///Users/yr.z/work/Durn/.workbuddy/sim/startup-baseline-after.log)

## 已知限制（不影响验收，如实记录）

- UI 按钮点击、IMK 真实上屏后 hit 自增与候选上浮，本环境无 GUI harness，需在真实 IMK 环境人工点验；数据层/会话层行为均有单测覆盖。
- 启动 A/B 为「启动→首键」间隔模拟（delay=0 对照组 -3.2%），真实切换间隔通常 ≥300ms、常达 600–900ms，净降幅统计见 AC-7 证据。
- 第二轮评审提出的改进项已处理（主线程写库、shared 一次性 nil、0 条文案、隐私文档口径）；命中链路的 IMK 端到端仍需人工点验。
- 启动预热点会另建一个 SQLite 连接（与控制器各自的 runtime 同库），在极端冷启动瞬间可能短暂竞争迁移锁；迁移是事务化且幂等的，且 `shared` 已改为可重试（失败不再永久失效），故不影响正确性，仅列为已知取舍。
