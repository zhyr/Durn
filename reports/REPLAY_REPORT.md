# Replay Report — 仿真输入日志重放

- 执行命令：`./scripts/test-replay.sh`
- 用例目录：`tests/replay/cases/`
- 原始报告：`dist/replay-report.json`
- 结果：**8/8 cases，49 events，0 failed**

## 1. 用例结果

| 用例 | 事件数 | 关键断言 | 结果 |
|---|---:|---|---|
| `chinese_pinyin_basic` | 7 | `n→ni→nih→niha→nihao` 组合增长；候选收敛到「你好」；空格上屏；再次空格不被消费 | PASS |
| `chinese_digit_selection` | 3 | `ni` 后数字 `2` 选择第 2 候选「你好」并上屏 | PASS |
| `chinese_prefix_growth` | 9 | `z→zh→zho→...→zhongguo`；`zhongguo` 收敛到「中国」；空格上屏 | PASS |
| `chinese_custom_dictionary` | 5 | 注入个人词条后 `qidu` 命中「启椟」并上屏 | PASS |
| `chinese_abbreviation` | 4 | `aif` 快捷码命中「人工智能转型」并上屏 | PASS |
| `chinese_backspace_cancel` | 11 | 退格缩短组合；Esc 清空；重新输入 `hao→好` 并上屏 | PASS |
| `english_completion` | 4 | `hel` 候选 `hello/help`；空格上屏 `hello` | PASS |
| `mode_switch` | 6 | 中文组合中切英文，组合重置；`hel→hello` 上屏 | PASS |

## 2. 延迟（真实运行，三轮）

| 指标 | 第一轮 | 第二轮 | 第三轮（本轮） | 全量 test-all 复跑 |
|---|---:|---:|---:|---:|
| P50 | 0.346 ms | 0.347 ms | 0.331 ms | 0.370 ms |
| P95 | 0.949 ms | 0.573 ms | 0.606 ms | 0.785 ms |
| P99 | 1.269 ms | 0.848 ms | 0.606 ms | 1.182 ms |
| Max | 1.269 ms | 0.848 ms | 0.606 ms | 1.182 ms |
| 事件总数 | 49 | 49 | 49 | 49 |

最大值来自 `chinese_custom_dictionary` 的首个按键（含临时数据库与词典注入后的首次查询），属于冷路径。

### 引擎范围说明

- 重放用例显式使用 `PinyinEngine`，保证用例确定性与跨机可重复。
- 真实 librime 会话由 `Engines.rime_engine_*`、`Session.rime_engine_session_commits_nihao` 与 `bench.sh` 的 Rime 场景单独覆盖。
- 尚未提供 `--engine rime` 重放模式；若需要，应新增引擎无关用例，避免用兜底期望值误判 Rime。

## 3. 覆盖矩阵（对照 Agent.md 第 6 节）

### 已覆盖

- 中文全拼、英文补全、中英文切换。
- 删除与重新输入、空格上屏、数字键选择。
- 自定义词汇、快捷码、多个相似候选（如 `zhong`）。
- 候选取消（Esc）、提交、重复提交防护（单元测试）。
- 候选切换（上下键）——单元测试覆盖；Tab 展开/收起与详情——`tab_toggles_horizontal_candidate_detail`。
- 回车确认——单元测试 `return_commits_raw_composition`。
- 中英切换——`option_space_toggles_chinese_english`（Option+Space）。
- 过期候选请求（乱序）——单元测试 `stale_async_result_is_rejected_and_fresh_is_accepted`。
- IPC 超时、协议不匹配——集成测试。

### 未覆盖（明确缺口）

- 输入过程中应用失焦 / 切换输入法。
- Core Service 崩溃、数据库暂时不可用、索引构建失败。
- 候选面板无法显示、目标应用拒绝提交。
- 真实 IMK 的 marked text 与焦点行为。
- 长短语/完整句子、横向候选详情、详情编辑。
- 慢速模型、语义候选延迟、远程 Provider 失败（Phase 0 不涉及）。
- 快速连续按键的独立压力用例（当前 49 事件规模不足以证明高频稳定性）。

## 4. 重放框架能力

- 用例为 JSON，包含事件序列、模式、期望组合文本、期望候选（子集/顺序）、期望上屏、期望 handled。
- 每个用例在临时 `DurnRuntime` 上运行，可注入个人词库，真实经过 SQLite/FTS5 与 CandidateManager。
- 事件级记录实际候选、组合文本、耗时、失败原因，并输出 P50/P95/P99。
- 与 IMK 共用 `InputSession`，避免模拟层与真实输入语义分叉。

## 5. 结论

重放已能稳定复现 Phase 0 的中文全拼主链路与关键候选交互，但尚未覆盖异常与多应用场景。
在补齐失焦、崩溃、数据库不可用和真实 IMK 场景前，不能把重放通过等同于 Phase 0 验收通过。
