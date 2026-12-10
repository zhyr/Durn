# 点击调权 / 连续输入粘接 / 拼音习惯纠错 —— 策略说明与对齐结论

> 2026-11-26 本轮实现。所有计算与持久化都在本机，不联网、不上传输入内容。
> 代码入口：`Sources/DurnCore/InputBehavior.swift`（条件化选词）、
> `Sources/DurnCore/PinyinHabitCorrector.swift`（拼音习惯纠错）、
> `Sources/DurnCore/ContinuousInput.swift`（连续输入与 offset 模型）、
> `Sources/DurnSession/InputSession.swift`（会话唯一接线点）。

## 0. 先纠正一个事实：celue 与 celve 的方向

用真实 `dist/durn-base.ddb`（957,867 条）实测：

```
celue   n=1  | celue(celue, 0.35, 原样上屏位)          ← 没有词条
celve   n=8  | 策略(celve, 0.96, exact) | 策略性 …     ← 词库用 v 表示 ü
```

所以本轮要修的是 **`celue → celve → 策略`**（用户按 `u` 输入习惯敲字，词库按 `v` 存 ü），
不是反过来。两个方向都保留了容错规则：`u-to-v`（0.90，主路径）与 `v-to-u`（0.86）。
早期注释里写反的方向已全部校正。

## 1. 点击调权：五个开放项的对齐结论

| # | 开放项 | 结论 | 落地点 |
|---|---|---|---|
| ① | 点击后立即重排 | **默认不重排**。参数 `immediateReorder=false`；开启后列表会跳动，实现里会把选中项重新定位到新页的对应行，避免用户刚点中的行跑掉 | `Parameters.immediateReorder` / `InputSession.reorderRendered(keeping:)` |
| ② | C++ 全局 learn 降级或关闭 | **降级，不关停**。C++ `durn_engine_learn` 仍记录 `word` 全局次数，但新增 `durn_engine_set_learn_scale`，默认缩放 **0.382**；`globalLearnEnabled=false` 时控制器完全跳过 learn 调用并把系数置 0 | `durn_engine.cpp` / `DurnNativeEngine.setLearnScale` / `DurnInputController.learnFromCommit` |
| ③ | 是否引入负反馈 | **引入两类**：上屏非首位候选时，同一页、位于所选位置之前、且用户实际移动经过的最多 3 项记 `.skip`（-0.6）；Esc 放弃组合时对首位候选记 `.abandon`（-0.25），触发条件是独立的「移动过但未上屏」标记，而不是 `userExplicitlySelected`。降权有 `minScore=-3` 下限和 `maxDemotion=2` 位上限 | `Signal.skip/.abandon`、`SelectionRankingPolicy.reorder` 的降位循环、`InputSession.visitedCandidateRanks` / `selectionMovedWithoutCommit` |
| ④ | 30 天半衰 / 2 次确认 / 前移 3 位 | **保持默认，但全部数据化**。`selection-rank.json` 里的 `parameters` 可直接改：`halfLifeDays`、`minHitsForPermanentBoost`、`maxPromotion`；旧 JSON 缺键时逐键回退，不会清空已学记录 | `Parameters` 自定义解码器 + `--print-behavior-config` 可查生效值 |
| ⑤ | 同音跨串泛化 | **只泛化正向反馈**。`readingKey` 把 zh→z、ch→c、sh→s、ng→n、v→u 归一化；精确 key 无记录时，同词且读音等价的其他串继承 `0.30` 的提权，仅共享前 3 字母时再减半。负反馈不跨输入串继承；同绝对值按 `lastUpdated` 再按 key 稳定选择 | `Parameters.homophoneGeneralization` / `boost(input:word:reading:)` |

终分公式（未变，扩展了负号）：

```
S      ← clamp(-3…8, S·0.5^(Δt/30天) + w_signal·(1 + 0.25·log2(1+rankBefore)))
conf   ← hits ≥ 2 ? 1 : 0.35
boost  ← sign(S) · 0.08·log2(1+|S|)·conf   # 不再叠加 maxRank 位置加成
final  ← RankingEngine.score(candidate) + boost
护栏   ← 单次前移 ≤ 3 位 / 后移 ≤ 2 位，且不能越过分数更优的候选
```

## 2. 连续输入粘接与「offsite / offset」的计算口径

用户原文里的 `offsite` 按两层实现，若指的是别的含义请直接指出：

- **按键时间偏移（key offset）**：每轮组合串记录逐键时间戳，上屏时算相邻按键平均间隔
  `keyOffsetMs`，写入 `keyOffsetSamplesMs`（滚动 240 个样本）。
- **片段间隔与自适应断句（segment gap offset）**：相邻两次上屏的间隔写入
  `segmentGapSamplesMs`；样本 ≥ 6 时，断句阈值 = `median(gap) × 2.5`，钳制在
  450…2400 ms；样本不足时默认 1200 ms。停顿超阈值、标点、空格、中英切换、会话 reset
  都会断开粘接链，不会把两句话拼成词。
- **离线习惯统计**：`bonds`（新词 → 确认次数 / 置信度 / 时间）、`bigrams`（相邻上屏词共现）
  全部本机计算，用于展示排序与重新组词，不调用模型、不联网。

`Durn --print-behavior-config` 会打印 `offsets`（median / p75 / 阈值 / 样本数）与所有阈值。

### 自动成词算法

1. 只记录**用户显式上屏**的中文片段；原始拼音串、标点、未选中的候选都不进模型。
2. 取尾部连续「单字片段」窗口（长度 2…4），必要时把前面紧邻的多字词一起粘进去：
   `点击(dianji) + 调(tiao) + 权(quan)` →
   `调权 / tiaoquan` 与 `点击调权 / dianjitiaoquan`。
3. 置信度 `0.32 + 0.22·confirmations + 0.12·reinputCount`，上限 1.0。
   **删除后重输入**（组合串内退格，或 5 秒内删空重打）算一次更强的确认。
4. 首次出现的词只做弱展示；第 2 次确认后 `takePendingInjections()` 把它注入
   C++ 个人词条并落 SQLite `user_dictionary`，重启后仍在。
5. 下次输入的拼音是已学新词读音的前缀时，该词**显式置顶**（最多 3 条），
   而不是靠把评分调到荒谬的高——个人词库候选自带 priority 95 + usageWeight，
   纯评分排序压不过它。
6. 习惯展示权重 = `0.55·置信度 + 0.30·min(1, log2(1+确认次数)/3) + 共现习惯`，
   再乘 `0.5^(Δt/30天)` 衰减。

示例（重放用例 `behavior_learning_bond`）：`dianji` ␣ → 点击、`tiao` ␣ → 调、
`quan` ␣ → 权，再输入 `dianji` 时第一候选是「点击调权」。

## 3. 拼音习惯纠错算法

不用通用 Levenshtein。`celue` 与 `celve` 在汉语音节表里都合法
（`ce|lu|e` 与 `ce|lv|e`），编辑距离会给出一堆合法却无词条的拼写，塞满候选栏。
改成**有语言学成因的规则 + 音节切分 DP 校验**：

| 规则 | 先验置信度 | 例子 |
|---|---|---|
| u→v（l/n 后 ü 写作 v） | 0.90 | `celue → celve`（策略） |
| v→u 反向容错 | 0.86 | `lve → lue` |
| 平翘舌 zh/z、ch/c、sh/s | 0.78–0.80 | `zang → zhang` / `zhang → zang` |
| 前后鼻音 ng→n、in/ing、en/eng、an/ang | 0.76–0.78 | `zheng → zhen` |
| 韵母混淆 iu/ui、ian/iang、uan/uang、ie/ei、ou/uo | 0.72 | — |
| QWERTY 相邻键误触 | 0.60 | `l → k` |
| 漏字 / 相邻换位 / 多打元音 | 0.52–0.60 | 仅 16 字以内且音节合法才保留 |

触发条件：中文模式、组合串 4…32 个 ASCII 字母、且原串**没有** `exact && score ≥ 0.85`
的候选。此时最多取 3 条修正读音，用同一批数据源（引擎 + 个人词库 / Provider）再查一次，
把命中的词条标为 `pinyin-correction`（`strategy=.engine`、priority 66、分数 ≤ 0.84），
排在正常词条之后、模糊兜底之前。底部提示会显示「拼音修正 celue → celve」。

用户把修正候选上屏后，写一条 `原始串|修正串` 计数到本机
`~/Library/Application Support/Durn/pinyin-habit.json`，
下次同一修正的置信度按 `min(0.18, 0.04·次数)` 增加。

## 4. 本机数据文件（Local-first，不随同步上传）

| 文件 | 内容 | 是否含输入内容 |
|---|---|---|
| `Durn/selection-rank.json` | `input\|word` 条件化选词记录、参数 | 是（用户自己的选词历史） |
| `Durn/continuous-input.json` | 新词、片段、offset 统计、共现、参数 | 是（用户自己的新词） |
| `Durn/pinyin-habit.json` | `原始串\|修正串` 计数 | 是（拼写修正对） |
| `Durn/logs/durn.log` | 菜单 / 配置动作与时间戳 | **否**，绝不写输入内容 |

菜单「输入习惯 → 查看学习习惯模型…」可直接打开 JSON 手工调阈值；
偏好设置「常规 → 输入习惯」有两个开关；「中 / 英文切换」等原有分组保持不变。

## 5. 验证证据（本轮）

- 单测 **150/0**（新增 `BehaviorLearning` 24 例），集成 **4/0**，仿真重放 **11/11**
  （新增 `behavior_learning_bond`、`behavior_learning_celue`），
  候选窗真实映射 PASS（`durn.native` / 957,867 条 / 438→634 pt）。
- `Durn --print-behavior-config` 输出 `celue` 的第一修正为 `celve`（0.90，`u-to-v`）。
- 真实 DDB 端到端单测 `native_engine_celue_maps_to_celve` 通过。
- 重放延迟 p50 0.51 ms / p95 5.49 ms（含纠错二次查询），未出现每键全表扫描。

## 6. 仍需你确认的点

1. `offsite` 是否就是「按键/片段时间偏移 + 离线习惯统计」这两层；若你指的是
   「离线训练」或「候选列表位移 offset」，需要改口径。
2. `immediateReorder` 默认关；如要「点一下就重排」可在 `selection-rank.json` 改 `true`。
3. 断句阈值 1200 ms（样本充足后自适应）、二次确认入词库、最多置顶 2 条习惯词。
4. 修正候选目前是**补充召回**，不会替换原串候选；是否要在唯一命中时直接自动替换。
