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

---

# 第三轮 — 自研 C++17 输入引擎（2026-11-26）

> 以上第 1–4 节是 2026-11-24 的历史基线，当时中文主引擎仍是 librime。
> 本节为 K-022 自研内核落地后的复测；`dist/bench-report.json` 已由本轮覆盖。

- 命令：`./scripts/bench.sh 200`、`/tmp/durn-engine-check/bench`、
  `/tmp/durn-engine-check/probe <ddb>`、`./scripts/test-all.sh`
- 环境：同机 macOS、Intel x86_64、librime 1.8.5（方案 `rime_ice`）
- 词库：默认 `dist/durn-base.ddb` 574 条（23,823 字节）；
  大词库 `/tmp/durn-with-rime.ddb` 55,099 条（仅验证导入能力，不随包分发）

## 1. 正式基准（`durn-replay --bench 200`）

| 场景 | n | P50 | P95 | P99 | 备注 |
|---|---:|---:|---:|---:|---|
| `durn_native_engine_query_nihao` | 200 | 21.41µs | 23.34µs | 115.61µs | 经 Swift 封装 + Candidate 构造 |
| `pinyin_engine_query_cold_path` | 200 | 28.79µs | 29.30µs | 42.49µs | 60 条词表兜底 |
| `candidate_manager_sqlite_lookup` | 200 | 573.30µs | 756.48µs | 1,088.43µs | 真实 SQLite 链路 |
| `fts5_search` | 200 | 103.38µs | 108.66µs | 171.92µs | |
| `session_full_pinyin_11_chars_commit` | 40 | 5,208.43µs | 7,022.92µs | 8,765.44µs | 兜底引擎会话 |
| `rime_engine_query_ceshi` | 200 | 45.22µs | 59.80µs | 148.57µs | Max 23.40ms 冷启动 |
| `rime_session_full_pinyin_11_chars_commit` | 40 | 16,338.34µs | 19,666.80µs | 21,007.11µs | 每键 process_key |

本轮起 `rimeBenchmark` 的场景也写进 JSON 报告（此前只在终端打印）。

## 2. C ABI 内核直测（`durn_engine_bench`）

| 词库 | 输入 | avg | P50 | P95 | mmap 载入 |
|---|---|---:|---:|---:|---:|
| 默认 574 条 | `nihao` ×3000 | 5.11µs | 3.26µs | 5.69µs | 2.05ms |
| 默认 574 条 | `rengongzhinengzhuanxing` ×1000 | 11.06µs | 7.64µs | 13.39µs | — |
| 用户自有 55,099 条 | `nihao` ×3000 | 262.96µs | 122.23µs | 850.03µs | 193ms |
| 用户自有 55,099 条 | 长串 ×1000 | 255.20µs | 119.84µs | 791.33µs | — |

同机 librime `nihao` 单次查询：`avg=199.87µs / P50=97.01µs / P95=394.82µs`
（Swift 侧 `DispatchTime` 计时，输入与原生内核一致）。

## 3. 判读

- 同一口径（单次查询）下，默认词库的 C++ 内核 P50 3.26µs，比 librime 的 97.01µs
  快约 30 倍；Swift 封装后 21.41µs，仍低于 librime。**不要把 µs 级单次查询与
  ms 级整句会话相除**得出「10⁴ 倍」这类错误结论。
- 大词库下 P50 升到 122µs、P95 850µs：当前按 `reading` 排序 + 前缀区间线性扫描，
  规模线性相关。后续若要把用户自有大词库作为常态，应补倒排索引或 trie；
  默认包 574 条不受影响。
- 大词库候选质量未退化：`shuru → 输入/输入法/输入效率/宿儒`、
  `zhongguo → 中国/中國大陸/中國內地/…`；精确命中仍跳过组合 DP。
- 自建精简词库同音词少，新增低分「拼音原样上屏位」：`nihao → 你好/nihao`，
  非拼音快捷码 `code` / `aif` 不追加。
- 全量回归 `scripts/test-all.sh`：单测 89/0、集成 4/0、重放 8/8、候选窗
  `windowMapped: true`。日志中 `rime_ice.userdb/LOCK` 报错是系统 Squirrel 占用用户库，
  兼容路径用例仍全部 PASS。

---

## 第四轮：合并 95 万条默认语料后的索引重构（K-023）

> 第三轮的「默认包只有 574 条，不受大词库影响」是当时的状态。
> 本轮按用户要求把 squirrel / hallelujahIM / rime-ice 的基础词库合并成默认语料，
> 规模从 574 条跃升到 957,867 条，因此**大词库性能从「可优化项」变成必须解决的问题**。
> 来源与许可证见 `reports/LEXICON_SOURCES.md`。

- 命令：`/tmp/durn-lex/probe dist/durn-base.ddb`（C ABI 直测 + `/usr/bin/time -l`）、
  `./scripts/bench.sh 200`、`./scripts/test-all.sh`
- 词库：`dist/durn-base.ddb` 957,867 条 / 52.76 MB；
  `tier0=574 / tier1=594,303 / tier2=362,990`；Rust 编译 5.4s

### 1. C ABI 单次查询（`durn_engine_bench`，同机 ×2000）

| 输入 | 重构前 P50 | 重构后 P50 | 重构后 P95 | 说明 |
|---|---:|---:|---:|---|
| `nihao` | 9.51µs | **8.67µs** | 15.27µs | 精确命中 |
| `shurufa` | 4.65µs | **4.44µs** | 7.56µs | 精确命中 |
| `zongguo` | 5.00µs | **4.98µs** | 5.30µs | 模糊音兜底 |
| `ni` | 781.92µs | **19.14µs** | 31.71µs | 短前缀高频索引，约 40× |
| `a` | 902.78µs | **69.33µs** | 154.48µs | 单字母最坏情况，约 13× |

「重构前」= 首次合并语料、尚未改索引时的实测（简拼仍走全表遍历、
前缀按字典序扫 4096 条）。三项剪枝共同起效：简拼索引改排序数组 + 二分、
精确组限流 8 条、前缀扫描预算 512→128 并用短前缀高频索引兜底。

### 2. 载入与内存

| 指标 | 值 |
|---|---:|
| `durn_engine_create` 冷启动 | **805.7ms** |
| 最大常驻内存 RSS | 168.99 MB |
| peak memory footprint | 113.21 MB |
| 简拼索引 | 933,890 个 key（只存 `string_view`） |
| 模糊音索引 | 357,321 个 key（仅 tier<=1 且 freq>=300k） |

冷启动主要花在建索引；DDB 契约保证按 reading 有序，已跳过全量 `stable_sort`。
一次性 0.8s 的输入法进程启动可接受；若后续要压到 200ms 内，可把短前缀索引
在 Rust 编译期预生成并随 DDB 分发。

### 3. 正式基准（`durn-replay --bench 200`）

| 场景 | P50 | P95 | 备注 |
|---|---:|---:|---|
| `durn_native_engine_query_nihao` | **76.75µs** | 118.11µs | Swift 封装 + Candidate 构造，词库变大后比第三轮 21.41µs 高 |
| `pinyin_engine_query_cold_path` | 26.46µs | 26.90µs | 兜底引擎 |
| `candidate_manager_sqlite_lookup` | 572.40µs | 715.82µs | 真实 SQLite 链路 |
| `rime_engine_query_ceshi` | 44.73µs | 74.86µs | 兼容路径 |
| `rime_session_full_pinyin_11_chars_commit` | 17,348.74µs | 27,313.66µs | 每键 process_key，整句会话口径 |

Swift 封装 P50 76.75µs 仍低于同机 librime 单次查询 97.01µs（第三轮同机基线），
但差距从 30× 收窄到约 1.3×；瓶颈已从 C++ 查询转移到 Swift 侧 Candidate 构造
与数组拷贝，是下一轮可优化点。**口径仍然分开**：µs 级单次查询不得与 ms 级
整句会话、SQLite 链路相除。

### 4. 候选质量与回归

`nihao→你好`、`code→代码审查 Prompt`（首位）、`aif→人工智能转型`、
`rgzn→人工智能`、`ni→你好`（第 9 位）、`zongguo→中国`、
个人词条 `qdc→启椟测试` 注入后回到首位。精简词库下的拼音原样上屏位
改用 `dist/durn-minimal.ddb` 单独回归。

`scripts/test-all.sh`：单测 **91/0**、集成 **4/0**、重放 **8/8**（49 events）、
候选窗 `dictionaryEntries=957867 / windowMapped=true`、`== all checks passed ==`。

---

## 第五轮：Rime 策略数据迁入自有内核，移除 Rime 实例（2026-12-02）

> 前四轮的 `rime_engine_query_*` / `rime_session_*` 场景由 librime 实例产生。
> 本轮按用户要求把 Rime 的 speller algebra **规则与算法**搬进 C++ 内核，
> 运行期不再创建 Rime 实例、不再读取用户 `~/Library/Rime`。

### 1. 策略数据与算法落在哪里

- `Sources/DurnEngineC/rime_algebra.cpp` + `include/RimeAlgebra.h`：
  逐条移植 `rime_ice.schema.yaml` / `rime_ice.custom.yaml` 中生效的
  **54 条 derive 规则**（ü/v 双向、zh/ch/sh ↔ z/c/s、l↔n、f↔h、
  zh/ch/sh 顺序误触、40 余条韵母换位）。规则以字符串数据表保存；
  求值器是只支持 Rime algebra 实际语法的受限正则子集。
- 派生方向与 Rime 一致：从词典标准读音 → 用户可能键入的拼写，
  在加载期建 `algebraEquivalentIndex` / `algebraTypoIndex` 两张索引。
- 简拼（`abbrev`）由内核既有 `abbrevKeys` 覆盖；`erase` / `xlit`
  对小写 ASCII 输入无作用，未移植。
- 词库数据（rime-ice / squirrel / hallelujahIM）此前已合入
  `dist/durn-base.ddb`，本轮未改动 DDB。

### 2. 功能正反馈（C ABI 探针，同一份 957k 词库）

| 输入 | 移植前内核返回 | 移植后内核返回 |
|---|---|---|
| `hzi` | 空 | **之 / 只 / 知** |
| `wia` | 空 | **外 / 歪 / 舀** |
| `qni` | 空 | **亲 / 親 / 秦** |
| `qnig` | 空 | **请 / 清 / 情** |
| `dnog` | 空 | **动 / 东 / 動** |
| `lui` | Luis | **流 / 留 / 劉** |
| `lng` | 列宁格勒… | **狼 / 浪 / 廊** |
| `zih` | 滓穢 / 自豪 | **之 / 只 / 知** |
| `dna` | DNA / 电脑爱好者 | **但 / 单 / 單** |
| `nihao` | 你好 | 你好（未变） |

调试中两次负收益已修掉：① 对全部高频词条做多音节笛卡尔派生会产生
390 万个索引 key、冷启动 55 秒；改为只索引单音节词条 + Durn 自建词条后
索引仅 1,570 个 key。② 派生候选若按 FUZZY 0.48 计分会被 EXACT 候选挤满
limit，`zih/dna/lng` 依然看不到；Rime 的派生拼写本就与标准拼写同层，
改用 EXACT 分数带后全部命中。

### 3. 延迟标准与实测

标准取自 PRD：普通候选查询 P95 ≤ 50ms、本地模糊召回 P95 ≤ 100ms。
`scripts/test-perf.sh`（`test-all.sh` 第 21 步）按此断言，且禁止报告里
出现任何 `rime_*` 场景。

| 场景 | P95 | 上限 | 判定 |
|---|---:|---:|---|
| `ime_candidate_refresh_per_key`（按键→候选） | 15.29ms | 50ms | PASS |
| `ime_text_commit`（选中→提交，只计 space） | 0.026ms | 50ms | PASS |
| `durn_native_engine_query_nihao` | 0.027ms | 50ms | PASS |
| `durn_native_engine_query_typo_dna` | 0.025ms | 100ms | PASS |

热路径无回归：`nihao` C ABI 查询 4.65µs → 4.61µs（噪声内）。
冷启动 mmap+建索引约 1.08s → 1.13s（+约 50ms，一次性进程启动成本，
algebra 索引构建块实测 51.7ms）。重放 20/20、191 events、P95 4.91ms。

### 4. Rime 实例清理

删除 `Sources/DurnEngines/RimeAdapter.swift` 与 `Sources/DurnRimeC/`，
同步清理 `Package.swift`、`scripts/lib.sh`、bench 与三个引用 Rime 类型的
单测；生产路径本来就是 `DurnNativeEngine`，本次把兼容路径也清零。

### 5. 边界（如实记录）

- 多音节词条的 algebra 派生未全量建索引；只覆盖单音节词条与 tier0 自建词条，
  长串误拼仍由内核既有 DP 组合通道逐音节召回。
- 规则文本来自 GPL-3.0 的 rime-ice 配置；`reports/LEXICON_SOURCES.md` 里
  关于词库 GPL 义务的说明同样适用于这些规则数据。
- 真机 IMK 端到端延迟仍未测；这里的选词/上屏是 `InputSession` + 真实词库
  的仿真口径，不是物理按键到屏幕的墙钟时间。

---

## 第五轮：召回/显示拆分与连续输入刷新（2026-12）

> 本轮目标：低频但正确的词不再被「字典序先扫 4096 条」截掉；连续输入 11/15/20 键
> 时缩短整段刷新。以下数据同机单轮实测，`load1≈12 / 10 核`，属于**高负载 noisy 口径**，
> 优先看 P50 与相对变化，保守值不要当空载基线。

### 1. C ABI 单次查询（500 次，P50 / P95）

| 输入 | 优化前 P50 | 优化后 P50 | 优化前 P95 | 优化后 P95 | 说明 |
|---|---:|---:|---:|---:|---|
| `n` | 605.92µs | **72.71µs** | 691.12µs | **99.50µs** | 单字母最长同音区间 |
| `ni` | 499.04µs | **11.75µs** | 590.46µs | **12.62µs** | 短前缀频率索引 |
| `zhon` | 439.54µs | **4.25µs** | 515.00µs | **4.38µs** | 4 字母前缀不再扫字典序 |
| `zhong` | 576.75µs | **9.29µs** | 673.54µs | **10.50µs** | 完整音节索引 |
| `zhongg` | 214.96µs | **26.29µs** | 260.17µs | **27.79µs** | 6 字母非音节走有界 top-K |
| `zhongguo` | 186.29µs | **22.88µs** | 219.58µs | **23.96µs** | 前缀区间只构造最终候选 |
| `rengongzhinengzhuanxing` | 155.71µs | **156.75µs** | 181.83µs | 174.71µs | 23 键整串，长串路径未回退 |

实现口径：

- 召回上限与显示上限拆开：精确同音召回上限 16→**128**；1~5 字母前缀与完整音节
  用按词频的 top-48 索引，6 字母以上非音节前缀用有界 top-K 选择，只为最终 ≤48 条
  构造 `Scored`。
- 前缀索引包含全部 tier，词频自然把 tier0/tier1 排在前面；只有该前缀缺高频词时
  才轮到扩展层低频词，避免「低频但正确」在召回阶段消失。
- 前导音节段探测改为只查 `reading == prefix` 的精确词条，不再为每个前导段重复跑
  前缀 / 缩写 / 模糊 / 组句。

### 2. 会话级连续输入（`durn-replay --bench 40`，P50 / P95）

| 场景 | 优化前 P50 | 优化后 P50 | 优化前 P95 | 优化后 P95 |
|---|---:|---:|---:|---:|
| 8 键整段刷新 | 18.00ms | **9.01ms** | 18.78ms | **13.19ms** |
| 11 键整段刷新 | 24.93ms | **15.42ms** | 25.85ms | **19.32ms** |
| 15 键整段刷新 | 42.36ms | **31.62ms** | 43.19ms | **40.75ms** |
| 20 键整段刷新 | 71.66ms | **58.48ms** | 98.77ms | **71.45ms** |
| 逐键（8 键口径） | 2.13ms | **1.41ms** | 4.14ms | **1.75ms** |
| 逐键（11 键口径） | 2.08ms | **1.56ms** | 4.15ms | **2.58ms** |
| 11 键整句含上屏 | 46.55ms | **38.20ms** | 47.88ms | **42.99ms** |

「优化后」为最终单轮；三轮门禁中负载一度冲到 `load1=85~243`，门禁按 noisy 规则只告警。
上屏动作本身 `ime_text_commit` P95 为 0.062ms。

### 3. 门禁

- 809 条查询质量门禁、1.4× 静态词频主导、简繁降权、低置信前置均保持通过。
- `scripts/test-perf.sh` 新增 `ime_phrase_refresh_11/15/20_keys` 与
  `ime_per_key_latency_11_keys`；高负载时按既有规则标记 `noisy=true`，P95 超标只告警。
