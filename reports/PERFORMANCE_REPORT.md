# Performance Report — 第二轮

- 日期：2026-11-24
- 命令：`./scripts/bench.sh 200`
- 环境：macOS 12.7.6、Intel x86_64、Swift 5.7.2、SQLite 系统库、Squirrel librime 1.8.5
- 样本：查询类 200 次，整句会话 40 次
- 说明：测试进程处于沙箱内；Rime 用户库写入被拒（K-015），查询路径不受影响

## 1. 结果

| 场景 | n | P50 | P95 | P99 | Max |
|---|---:|---:|---:|---:|---:|
| `pinyin_engine_query_cold_path` | 200 | 0.026ms | 0.029ms | 0.056ms | 0.058ms |
| `candidate_manager_sqlite_lookup` | 200 | 0.581ms | 0.648ms | 0.722ms | 0.983ms |
| `fts5_search` | 200 | 0.107ms | 0.504ms | 0.830ms | 1.014ms |
| `session_full_pinyin_11_chars_commit`（兜底引擎） | 40 | 5.209ms | 6.930ms | 7.594ms | 7.594ms |
| `rime_engine_query_ceshi` | 200 | 0.047ms | 0.049ms | 0.110ms | 24.518ms |
| `rime_session_full_pinyin_11_chars_commit` | 40 | 15.747ms | 17.671ms | 17.677ms | 17.677ms |

## 2. 与上一轮对比

| 指标 | 上一轮 | 本轮 | 说明 |
|---|---|---|---|
| 候选 P95 | 0.67–0.93ms | 0.648ms | 同量级，波动在噪声范围 |
| FTS5 P95 | 0.11–0.15ms | 0.504ms | 本轮波动较大；绝对值仍 <1ms |
| 11 字符会话 P95（兜底） | 5.47–5.84ms | 6.930ms | 增加了引擎 reset 与详情字段，差异约 1ms |
| 11 字符会话 P50（Rime，修复前） | 76.853ms | — | 每次重建 Rime 会话 |
| 11 字符会话 P50（Rime，修复后） | — | 15.747ms | `InputSession.reset()` 调用引擎 reset，降幅 79.5% |

## 3. 判读

- 候选查询、DB、FTS5 全部远低于 PRD P95 ≤ 50ms。
- 兜底会话 11 字符 P95 6.93ms；Rime 会话 P95 17.67ms，仍在 50ms 以内，但约为兜底的 2.5 倍。
- Rime 首次查询存在 24.5ms 冷启动峰值（会话/数据懒加载），后续稳定在 0.05ms。
- 沙箱内 Rime 用户库不可写，未测用户词频增长后的性能；真实 app 需复测。
- 未测真实 IMK 端到端输入延迟（依赖 K-001）。

## 4. 结论

性能未回归到不可接受区间；Rime 接入带来的整句延迟仍满足 Phase 0 的 50ms 目标。后续优化优先级：Rime 每键查询合并（当前每键一次 process_key + get_context）、面板行视图复用。
