# Durn 桌面端「近键误击 / 主动纠错」调研与落地评估

> 范围：只做调研与方案评估，本次不改动任何纠错相关代码，不提交、不推送。
> 对应需求：用户反馈「电脑端键盘相似位置是否也能做误点纠错；参考其他输入法与拼音/英文拼写习惯，增强主动纠错」。
> 相关实现：`Sources/DurnSession/InputSession.swift`（会话与候选）、`Sources/DurnCore/PinyinHabitCorrector.swift`（拼音习惯纠错）、`Sources/DurnCore/FuzzyPinyinRules.swift`（模糊音/邻键组）、`Sources/DurnEngineC/durn_engine.cpp`（原生召回）、`Sources/DurnEngineC/rime_algebra.cpp`（Rime 派生规则）、`Sources/DurnEngines/EnglishEngine.swift`（英文补全/纠错）。
> 对照文档：`docs/durn手机端近键纠错调研与落地评估.md`（手机端已按「拼音合法性门控 + 空候选时左右邻键召回」落地）。

---

## 0. 结论摘要

| 方案 | 结论 | 优先级 | 理由一句话 |
|---|---|---|---|
| A. 把「拼音串是否可切分」作为纠错总门控 | **建议做** | P0 | 桌面已有大量纠错规则，但缺一个「只有明确打错才纠」的闸门 |
| B. 桌面触发条件从「空候选」改为「整串非法」 | **建议做** | P0 | 桌面几乎不会出现空候选：原生引擎会补原样位、前导音节词、回退链 |
| C. 非法整串下，纠错候选排到「前缀分段候选」之前 | **建议做，但需产品确认** | P0 | 实测 `zhonggup → 空格` 仍然上屏「中古」，纠错排在 4–7 位，等于没生效 |
| D. 同排左右邻键、末位优先、整串完全命中 | **建议做** | P0 | 与搜狗手机公开定义一致，误纠面最小；桌面当前是从左往右扫，不是末位优先 |
| E. 上下 / 斜向邻键 | **需要更多数据** | P1 | 英文转写研究里纵向邻键约占替换错误 8–16%，低于横向，但中文实际占比未知 |
| F. 把顺序颠倒 / 漏字 / 多打元音收敛到编码层 | **建议做（治理）** | P1 | C++ 的 Rime algebra 已离线覆盖同类错误，Swift 侧再跑一遍是重复查询 |
| G. 编码层邻键派生索引 | **需要更多数据** | P2 | 全词表派生会膨胀；只对高频词/音节级有界派生才有意义 |
| H. 模糊音（平翘舌、前后鼻音、n/l…） | **保持现状，独立开关** | P1 | 已有且默认开启；它是口音偏好，不是「误击」，不应与邻键纠错混在一起 |
| I. 个人邻键混淆矩阵（从 `raw→corrected` 计数学习） | **需要更多数据** | P2 | 桌面没有触点，但可以用「用户确认过的修正」学习个人易混键对 |
| J. 上屏后自动改正已落字文本 | **不建议做** | — | Durn 没有撤销/恢复原词的交互，静默替换会放大错误 |
| K. 纠错候选写入原生词频学习 | **不建议默认做** | P1 | 目前纠错上屏会走 `nativeEngine.learn`，错误纠错会自我强化 |
| L. 英文邻键加权编辑距离 | **需要更多数据** | P2 | 索引结构可衔接，但当前英文纠错的触发条件和词表质量先要修 |
| M. 物理 keyCode / 键盘布局感知的邻接表 | **需要更多数据** | P2 | 现在按字符查 QWERTY 表；Dvorak/Colemak 或非 QWERTY 布局会错位 |
| N. Gboard 式个性化空间模型 | **不适用 / 不建议** | — | 桌面没有触点坐标，无法训练落点高斯模型 |
| O. 云端 / LLM 纠错 | **不建议首版** | — | 延迟、隐私、离线优先的产品约束都不划算 |

**一句话结论：桌面端不是「没有纠错」，而是「纠错被前缀分段候选压在后面、触发条件又过宽」。先把 A+B+C+D 做对，比继续堆规则更重要。**

本次实测最关键的一条：在默认配置下输入 `zhonggup`，候选第一是「中古」，纠错命中的「中国」排第 7；按空格默认上屏的是「中古」，组合串只剩 `p`。`nihso` 同理：第一是「你」，「你好」排第 4；`womeb` 第一是「我么」，「我们」排第 5。也就是说，**用户感知不到主动纠错，不是因为规则不存在，而是因为默认上屏轮不到它。**

**与手机端文档的对照导航**（便于逐条对照）：

| 手机端文档章节 | 本文对应章节 |
|---|---|
| 0 结论摘要 | 0 结论摘要 |
| 1 主流输入法怎么做近键纠错 | 2 主流桌面输入法；另见 1 桌面端特殊性 |
| 2 汉语拼音/英文的天然纠错信号 | 3 汉语拼音信号分级；4 英文侧 |
| 3 Durn 现有链路：可接入点与风险点 | 5 Durn 现有链路与接入点 |
| 4 方案评估矩阵 | 6 方案矩阵 |
| 5 若落地 A+B 的最小改动草图 | 8 最小改动草图 |
| 6 如何验证「纠错是否值得」 | 9 验证指标与门禁 |
| 7 参考资料 | 10 参考资料 |
| — | 7 手机端方案在桌面是否适用（新增） |

---

## 1. 桌面端的特殊性：没有触点，只有确定的物理键

### 1.1 手机端是「触点 → 概率 → 解码」

Gboard 一类手机输入法的核心是**空间模型**：每次触摸不是「哪个键」，而是一组带坐标的落点；模型用高斯/混合分布估计「用户想按哪个键」的概率，再和语言模型联合解码。论文进一步做按用户的键心偏移个性化，在多语言上同时提升速度与准确率。它的前提是：

- 有连续的触点坐标（x/y/压力/时间）；
- 同一个键在不同用户、不同握姿下中心会漂移；
- 错误是「连续空间里的偏移」，不是离散的另一个键。

### 1.2 桌面端是「确定的键值 → 离散邻接」

桌面没有触点坐标。输入法拿到的是 `NSEvent` 的物理 `keyCode` 和布局映射后的 `characters`；一次按键要么是 `a`，要么是 `s`，不存在「0.7 个 a + 0.3 个 s」。因此：

- **邻接关系是确定的、离散的**：QWERTY 三排 `qwertyuiop / asdfghjkl / zxcvbnm`，左右、上下、斜向；
- **没有「落点半径」**，也就没有可训练的空间概率；
- **错误类型不同**：桌面更多是 off-by-one（按到相邻键）、双手换位（transposition）、漏键/重复键；手机更多是触点偏移导致的整词模糊；
- **错误会重复**：同一个用户可能长期把 `a` 打成 `s`，这可以用「修正历史」学习，但不需要触点坐标。

经典英文转写打字研究给出的量级是：替换错误中 **31%–59% 涉及水平相邻键，8%–16% 涉及垂直相邻键**（不同研究/受试者区间）。Automatic Whiteout++ 在 mini-QWERTY 上专门检测 off-by-one 邻键错误，能纠正约 32% 的错误。这说明：

1. **左右邻键是主战场**，上下邻键是补充；
2. 桌面可以做「邻键纠错」，但不能把手机的空间概率模型直接搬过来；
3. 桌面真正缺的是「离散邻接 + 词库整串命中 + 合法性门控」的组合，而不是高斯模型。

### 1.3 Durn 当前的键位信息现状

- 会话层只认识抽象按键：`KeyInput` 只有 `key: String` 和修饰键，没有物理 `keyCode`（`Sources/DurnProtocol/KeyInput.swift:L13-L23`）。
- 控制器拿到 `NSEvent.keyCode`，但只用于特殊键/复合快捷键识别（`Sources/DurnInputService/KeyEventMapper.swift:L126-L173`），字母键最终只保留字符。
- 因此当前 `PinyinHabitCorrector` 的邻键表是**按字符查 QWERTY 表**，不是按物理键位（`Sources/DurnCore/PinyinHabitCorrector.swift:L245-L260`）。

**结论**：桌面做邻键纠错是成立的，但模型应是「固定 QWERTY 邻接表 + 合法性门控 + 词库整串校验」，不是 Gboard 的触点概率模型。若后续要支持 Dvorak/Colemak 或非 QWERTY 布局，需要把物理 `keyCode` 或当前键盘布局传进会话层，这属于 P2。

---

## 2. 主流桌面输入法的实际做法与可观察行为

### 2.1 搜狗拼音（PC）

- 官方「高级」设置里有**拼音纠错**，公开规则是 `ign → ing`、`img → ing`、`uei → ui`、`uen → un`、`iou → iu`，即**顺序/韵母缩写**类错误，不是任意邻键替换；用户可以在设置里取消勾选。
- 搜狗手机输入法的官方帮助则明确写了「拼音全键盘下，把字母误输为**左右两侧**字母时，会把包含输入字母及其左右邻键的选项排在候选区」。
- 可观察行为：纠错结果出现在候选区，不偷偷改写用户输入；模糊音是独立设置。

**对 Durn 的启示**：搜狗 PC 公开的是「成体系的拼写/顺序错误」，邻键纠错在手机端有明确边界（左右两侧），PC 端未见同等公开的「全邻键」说明。Durn 不应把「所有相邻键」默认打开。

### 2.2 微软拼音

- 官方文档明确的是**模糊拼音**：允许拼音输入存在细微变化，识别键入时的常见错误或不确定之处，并结合上下文推荐正确字符；设置入口在「Microsoft 拼音设置 → 常规 → 模糊拼音」。
- 另有自学习、动态词频等设置；纠错结果以候选形式出现。
- 官方文档没有公开「相邻键替换」的具体规则。

**对 Durn 的启示**：微软把「模糊音」定位为口音/不确定性，而不是「误击」；Durn 现在把「QWERTY 相邻键误触」放在「模糊音」分组里，产品语义是混的，建议拆开。

### 2.3 macOS 系统拼音与系统英文更正

- Apple 官方对简体拼音提供两个独立开关：**纠正拼写**、**纠正模糊拼音**；另有「显示联想词语」「调整词频」。纠错在候选区体现，不静默替换。
- 系统级英文「自动改正拼写错误」是另一条路径：随键入检测并替换，依赖宿主的撤销能力；它不是输入法自己的候选层纠错。

**对 Durn 的启示**：中文纠错应留在候选区；英文若要自动替换，必须有撤销/回退，Durn 目前没有这套 UI，首版不做。

### 2.4 Rime 生态（含雾凇拼音）

- Rime 把纠错放在**编码/词典层**：在 `speller/algebra` 里用 `derive` 规则，把「用户可能键入的拼写」离线派生进词典。运行时仍是精确查表，**不增加逐键查询成本**。
- 雾凇（rime-ice）的 `custom.yaml` 里有大量 `derive` 规则，覆盖 ü/v、平翘舌、n/l、f/h、以及韵母换位/鼻韵尾换位等。
- Durn 已经把 54 条规则逐条移植进 C++ 内核（`Sources/DurnEngineC/rime_algebra.cpp:L241-L301`），并区分「等价规则」与「自动纠错规则」，后者只在候选不足时兜底。

**对 Durn 的启示**：桌面真正的「零成本纠错」在编码层。邻键替换如果要进编码层，必须控制派生规模；否则会把 957k 词库膨胀成不可接受的大小。

### 2.5 常见英文输入法的自动更正

- 系统级（macOS/iOS）英文自动更正：词典 + 编辑距离 + 词频 + 上下文，替换后保留下划线/可撤销。
- Gboard 英文：空间模型 + 语言模型联合解码，触点概率是核心。
- 桌面第三方英文工具（Grammarly 等）更多是「编辑器层」而非输入法层。

**共性**：英文的静默替换一定配撤销；中文的纠错一定在候选区。Durn 目前没有「上屏后恢复原词」的交互，所以中文只能做候选层，英文首版也不应做静默替换。

### 2.6 对照表

| 产品/生态 | 纠错层级 | 触发方式 | 是否静默替换 | 默认/可关闭 | 邻键 |
|---|---|---|---|---|---|
| 搜狗 PC | 候选层 + 规则 | 顺序/韵母错误、模糊音、长句 | 否 | 可关（拼音纠错勾选） | PC 公开说明未见；手机端明确左右邻键 |
| 微软拼音 | 候选层 + 规则/上下文 | 模糊拼音、常见错误 | 否 | 可关 | 未见公开规则 |
| macOS 拼音 | 候选层 + 规则 | 纠正拼写、模糊拼音、联想 | 否 | 两个独立开关 | 未见公开规则 |
| Rime/雾凇 | 编码/词典层 | `derive` 离线派生 | 否 | 规则可改 | 主要是拼写/换位，不是邻键 |
| macOS 英文 | 系统替换 | 拼写检查 | 是（可撤销） | 可关 | 词典/编辑距离为主 |
| Gboard | 解码层 | 触点概率 + LM | 英文可替换 | 可关 | 触点空间模型 |

---

## 3. 汉语拼音侧可用的纠错信号（按可靠性分级）

### 3.1 信号分级

| 信号 | 判定方式 | 精度倾向 | Durn 现状 | 典型误纠反例 |
|---|---|---|---|---|
| **整串不可切分为合法音节** | `PinyinSyllables.segmentation(input) == nil` / C++ `splitAll` 为空 | **高**（正常用户极少故意输入非法拼音） | 已有切分器，但纠错没有用它做门控 | `app`、`ok`、`vlog` 这类中英混输 token 也会「非法」，需要显式排除 |
| **变体是合法音节且词库整串完全命中** | `reading == variant` 且 `split(variant)` 合法 | **高** | 纠错映射已要求 `reading == correction.input`（`Sources/DurnSession/InputSession.swift:L2095-L2103`） | 变体只命中生僻词时仍可能误纠，需要词频/排名门槛 |
| **单字符邻键替换（左右/上下）** | 26 键邻接表 + 逐位替换 | 中高（左右）/ 中低（上下） | 已有，但默认开启、从左往右扫、包含上下/斜向 | `nihai`（合法且是「你还」）不能被改成别的词 |
| **顺序颠倒 / 漏字 / 多打元音** | 相邻交换、删除、插入 | 中 | 已有；C++ Rime algebra 也覆盖一部分 | `beijingg` 的目标「北京」可能因为贪心只查前 4 个变体而排不到 |
| **合法但无整词命中，变体命中更高频词** | 词频差/排名 | 中 | 部分（纠错候选固定 priority 66） | `zhonggu` 是「中古」的完整读音，不能被强行改成「中国」 |
| **双字词搭配 / 上下文** | 二元/三元词频、最近上屏词 | 中 | 已有 `ContextPrediction`，但默认只做扩展层预测 | 上下文不足时会强化错误搭配 |
| **个人高频词 / 个人易混键对** | 本机 `raw→corrected` 计数 | 中高（需数据） | 已有 `PinyinHabitStore`，只做 0.04/次、上限 0.18 的置信加成 | 一次错误确认会长期偏置 |
| **上下 / 斜向邻键** | 同左右邻键，方向更多 | 低 | 已有（混合在邻键表里） | 上下变体更容易命中另一个合法词 |
| **纯声母/韵母约束** | 音节表校验 | 高 | 已有 | 与简拼/混输冲突 |
| **触点键心偏移** | 采集触点坐标训练 | 高（需数据） | 无，桌面也不适用 | — |

### 3.2 高可靠信号的使用边界

真正安全的组合只有两种：

1. **原串非法 + 变体合法 + 变体整串命中词库**；
2. **原串非法 + 变体是明确的正字法等价**（`celue → celve`、`jv → ju`、`liou → liu`）。

除此之外，「合法但低频」不应主动纠正，只能排在候选后面让用户选。

### 3.3 典型误纠反例（必须在设计里写死）

| 输入 | 真实意图 | 为什么不能纠 | 当前实测 |
|---|---|---|---|
| `nihai` | 你还 | 合法拼音，且「你还」是完整词 | 首候选「你还」，未被改坏 |
| `zhonggu` | 中古 / 中国（未输完） | 合法前缀；「中古」是完整读音 | 首候选「中古」，「中国」第 2 |
| `xuexu` | 血虚 | 合法且是完整词 | 首候选「血虚」，纠错被 `hasCompleteOriginal` 挡住 |
| `wome` | 我么 / 我们（未输完） | 合法前缀 | 首候选「我么」，「我们」第 2 |
| `wangxiao` | 网校 / 王小姐 / 人名 | 合法人名/词 | 首候选「网校」，前 10 无异常纠错 |
| `lihua` | 梨花 / 李华 | 合法人名 | 首候选「梨花」，「李华」第 4 |
| `zhangwei` | 张伟 | 合法人名 | 首候选「张伟」 |
| `app` / `ok` / `vlog` | 英文 token | 中英混输，不是拼音 | `app` 首候选「挨批评」，`ok` 首候选「偶看」；这是简拼/混输碰撞，不是邻键纠错，但说明「非法即纠错」必须排除混输 |
| `nihso` | 你好 | 明确非法（`so` 不是音节） | 首候选「你」，「你好」第 4；空格上屏「你」，残余 `hso` |
| `zhonggup` | 中国 | 明确非法（`p` 结尾） | 首候选「中古」，「中国」第 7；空格上屏「中古」，残余 `p` |
| `womeb` | 我们 | 明确非法（`b` 结尾） | 首候选「我么」，「我们」第 5；空格上屏「我么」，残余 `b` |

**这张表就是「什么不能纠」的验收清单。**

---

## 4. 英文侧：邻键误击能解释多少，能做到什么程度

### 4.1 桌面英文错误构成

桌面英文输入常见错误分四类：

1. **相邻键替换**：`imput → input`（m/n 相邻）、`heklo → hello`（k/l 相邻）；
2. **换位**：`teh → the`、`recieve → receive`，双手交替时顺序颠倒，是桌面最典型的错误之一；
3. **漏字/重复**：`helo → hello`、`helllo → hello`；
4. **词典/上下文错误**：`their/there`、专有名词、代码标识符。

真正属于「相邻键替换」的比例没有想象中高：`helo` 是漏字、`teh`/`recieve` 是换位、`specifc` 是漏字。邻键权重只能解释其中一类，不能替代词典、词频和上下文。

其中「相邻键替换」在英文里确实存在，但**不如中文拼音那么适合用邻键表直接纠**：英文的合法词空间大、专有名词多、代码/URL 多，误改代价高。

### 4.2 Durn 现有英文索引能做什么

`EnglishEngine` 已有：

- **前缀补全**：生产词表按词频二分 top-K（`Sources/DurnEngines/EnglishEngine.swift:L226-L260`）；
- **编辑距离 ≤2**：先按词长分桶（`length ± 0/1/2`），再用 a–z 字母位掩码做 `xor.popcount ≤ 4` 的 O(1) 预筛，最后才跑 Damerau-Levenshtein（`Sources/DurnEngines/EnglishEngine.swift:L161-L194`）；
- **DP 预算 4096 次**，防止在 20 万词表上无界展开（`Sources/DurnEngines/EnglishEngine.swift:L172`）；
- **发音骨架兜底**：`kerrage → courage` 这类同音错拼（`Sources/DurnEngines/EnglishEngine.swift:L198-L216`）；
- **撇号还原**：`dont → don't`、`its → it's`（`Sources/DurnEngines/EnglishEngine.swift:L80-L92`）。

**它已经能做到**：单字符替换、漏字、换位、缺撇号、同音错拼，且成本可控（有界 DP）。

**它做不到/当前没做**：

- 没有「键盘邻接权重」：`a↔s` 与 `a↔z` 的替换代价一样；
- 触发条件太窄：`input.count >= 4` 且 `results.count < 3` 才纠错（`Sources/DurnEngines/EnglishEngine.swift:L451-L457`）；
- 词表里混入了高频错拼 token（`recieve`、`teh`、`adn` 都在词频表里），`containsWord` 会把它们当成「词」，导致不会被纠；
- 纠错候选统一 `score 0.55`、`fuzzy`，没有「原词是词典词就不纠」的强判定；
- 同步执行：实测 `specifc` 单键 **29.13ms**，已在主线程按键路径上。

### 4.3 与「词长分桶 + 字母掩码预筛 + DP 预算」如何衔接

如果要做**邻键加权的编辑距离**，现有索引结构是兼容的：

- 邻键替换仍然是「替换」，字母位掩码变化仍是 2 个 bit，`xor.popcount ≤ 4` 预筛不会漏；
- 词长分桶不变；
- DP 预算不变；
- 只需要把替换代价从 `0/1` 改成「相邻键 0.4、非相邻 0.9」之类的加权代价，并保留换位代价（如 0.5）。

**代价**：不增加扫描次数，DP 内部每次替换多一次 26×26 查表；相比 4096 次 DP 的总量，增量很小。真正的代价是：

1. **排序会变**：原来距离相同的候选，现在按邻键权重重新排；可能改变英文首候选；
2. **误改专有名词/代码**：加权后 `foo → too` 更容易被纠，必须限制「原词不是词典词」「变体是高频词典词」「不在 URL/标识符上下文」；
3. **触发时机**：目前逐键同步跑 DP，29ms 的最坏值不可接受；应改为「空格/回车提交前算一次」或异步补候选。

### 4.4 英文侧建议

- **首版不做**英文自动替换；
- 若做，先修三个前置：
  1. 纠错目标只用「真实词典词」`dictionaryWords`，不用原始词频表（避免 `recieve` 被当成正确词）；
  2. 触发条件从 `results.count < 3` 改为「前缀结果里没有词典词」；
  3. 把编辑距离纠错移出逐键同步路径（提交前或异步）。
- 再加邻键权重，作为排序微调，不作为唯一判定；
- 用 10–20 个真实错拼样本（`helo/teh/recieve/specifc/adn/imput`）做 A/B，确认不改变正常英文前缀补全。

---

## 5. Durn 现有链路的接入点评估

### 5.1 现有链路（桌面 IMK）

```
NSEvent
  → KeyEventMapper.keyInput()                 // keyCode 只用于特殊键/复合键
  → DurnInputController.handleInput()         // 主线程
      → InputSession.handle(KeyInput)         // 同步
          → appendCharacter()
              → requestCandidates()           // 同步召回
                  → cachedEngineCandidates()  // C++ durn_engine_query
                  → cachedProviderCandidates()// SQLite / Provider
                  → correctionCandidates()    // 拼音习惯纠错（本次重点）
                  → habitCandidates()         // 连续输入习惯
                  → contextPredictionCandidates()
                  → 最大子串回退链             // 逐字符缩短
                  → 首音节单字池
                  → 去重 → RankingEngine → CandidatePolicy 分层 → 截断
          → 面板渲染 / 空格默认上屏
```

关键位置：

- 会话入口与同步召回：`requestCandidates()` `Sources/DurnSession/InputSession.swift:L2329`；
- 主线程按键：`session.handle(input)` `Sources/DurnInputService/DurnInputController.swift:L892`；
- 纠错召回：`correctionCandidates()` `Sources/DurnSession/InputSession.swift:L2047`；
- 回退链：`Sources/DurnSession/InputSession.swift:L2413-L2449`；
- 首音节池：`Sources/DurnSession/InputSession.swift:L2456-L2482`；
- 去重与分层：`Sources/DurnSession/InputSession.swift:L2509-L2539`；
- 纠错固定到第一页：`Sources/DurnSession/InputSession.swift:L2591-L2605`；
- 引擎缓存：`Sources/DurnSession/InputSession.swift:L2666-L2677`；
- Provider 冷路径同步查询：`Sources/DurnSession/InputSession.swift:L2696-L2713`。

### 5.2 现有纠错实现（已经比手机端激进）

`correctionCandidates()` 的现状：

1. **门控**：`pinyinCorrectionEnabled` 开、中文模式、非英文输出、纯小写字母、长度 1–max(16, maxCompositionLength)（`Sources/DurnSession/InputSession.swift:L2051-L2058`）；
2. **完整原词保护**：如果已有 `reading == input` 的完整词或精确缩写，只允许正字法等价，不再跑 typo/邻键（`Sources/DurnSession/InputSession.swift:L2062-L2076`）；
3. **变体生成**：`PinyinHabitCorrector.corrections(limit: 4)`，内部最多生成 **192** 个变体（`Sources/DurnCore/PinyinHabitCorrector.swift:L169-L170`），包括：
   - 正字法等价（jv→ju、liou→liu、celue→celve）；
   - 平翘舌、前后鼻音、韵母混淆；
   - QWERTY 邻键（每字符最多 3 个替代，**从左往右**遍历，`Sources/DurnCore/PinyinHabitCorrector.swift:L252-L260`）；
   - 漏字、相邻换位、多打元音；
   - 音节级模糊音（n/l、r/l、f/h、o/uo…）。
4. **只取 4 个修正串**，逐个查引擎 + Provider，每个查 6 条（`Sources/DurnSession/InputSession.swift:L2078-L2091`）；
5. **只接受整串命中**：`reading == correction.input`，且 strategy 为 exact/engine/abbreviation，score ≥ 0.5（`Sources/DurnSession/InputSession.swift:L2094-L2103`）；
6. **第一个有结果的修正串直接返回**（`Sources/DurnSession/InputSession.swift:L2138-L2143`）——这是贪心，后面的修正串不再查；
7. **标记与排序**：加 `pinyin-correction` 标签，`priority 66`，`CandidatePolicy.isFuzzy` → **fuzzy 层（4）**（`Sources/DurnCore/CandidatePolicy.swift:L135-L139`、`Sources/DurnCore/CandidatePolicy.swift:L200`）；
8. **上屏学习**：纠错上屏会记 `PinyinHabitStore`（`Sources/DurnSession/InputSession.swift:L1778-L1783`）、`continuousInput` / `contextPrediction` / `selectionPolicy`，并且因为 source 仍是 `durn.native`，控制器还会 `nativeEngine.learn`（`Sources/DurnInputService/DurnInputController.swift:L1653-L1658`）。

默认设置：

- `pinyinCorrectionEnabled` 默认 `true`（`Sources/DurnProtocol/DurnSettings.swift:L407`）；
- `DurnFuzzyPinyin.defaultEnabledRules` 默认包含 `adjacent-key`、`typo`（`Sources/DurnProtocol/DurnSettings.swift:L91-L94`）；
- 设置页把「QWERTY 相邻键误触」「漏字/换位/多打元音」放在「模糊音」分组里（`Sources/DurnInputService/DurnSettingsWindowController.swift:L836-L847`）。

### 5.3 实测：纠错「存在，但默认上屏轮不到」

用 `durn-replay`（默认会话配置、957k 词库、纠错开启）回放：

| 输入 | 首候选 | 目标词位置 | 空格默认上屏 | 残余组合串 | 该键耗时 |
|---|---|---|---:|---|---:|
| `zhonggup` | 中古 | 中国 第 7 | 中古 | `p` | 3.63ms |
| `nihso` | 你 | 你好 第 4 | 你 | `hso` | 3.56ms |
| `womeb` | 我么 | 我们 第 5 | 我么 | `b` | 2.74ms |
| `beijingg` | 被禁 | 北京 第 10 | — | — | 4.11ms |
| `zhonggu` | 中古 | 中国 第 2 | — | — | 3.19ms |
| `nihai` | 你还 | — | — | — | 2.03ms |
| `xuexu` | 血虚 | —（被完整词保护） | — | — | 3.74ms |
| `helo`（英文） | helo | hello 未出现 | — | — | 0.59ms |
| `specifc`（英文） | special | specific 第 2 | — | — | **29.13ms** |

回放整体：中文按键 p50 约 **1.0–1.9ms**、p95 约 **4.2–6.3ms**；英文最坏 **29ms**。这与性能报告的口径一致：C ABI 单次查询 `nihao` P50 8.67µs、Swift 封装 76.75µs；SQLite Provider 查询 P50 572µs。

### 5.4 为什么纠错轮不到默认上屏（根因）

1. **桌面不存在「空候选」**
   C++ 引擎在候选不足时会补「拼音原样位」（`Sources/DurnEngineC/durn_engine.cpp:L1626-L1641`），会话还有最大子串回退链、首音节单字池。所以手机端「空候选才纠错」的触发条件在桌面几乎不会成立。

2. **前导音节词被标成 EXACT，直接压住纠错**
   当整串没有真实命中时，C++ 会把「最长可召回的前导音节段」并入，并以 EXACT 分数输出（`Sources/DurnEngineC/durn_engine.cpp:L1568-L1611`、`Sources/DurnEngineC/durn_engine.cpp:L1508-L1525`）。`zhonggup → 中古`、`nihso → 你` 都是这样来的。

3. **分层顺序：子串（3）在 fuzzy（4）之前**
   `CandidatePolicy` 的层级是 exact 2 → substring 3 → fuzzy 4 → composition 5 → extended 6 → raw 8（`Sources/DurnCore/CandidatePolicy.swift:L19-L31`）。纠错是 fuzzy，天然排在「前缀分段」之后。

4. **贪心只查前 4 个修正串**
   `PinyinHabitCorrector` 生成 192 个变体后按置信度排序取 4 个；`correctionCandidates` 遇到第一个有命中的修正串就返回。目标变体（例如 `beijingg → beijing`）可能根本不在前 4 个里。

5. **从左往右扫邻键，不是末位优先**
   手机端明确「从输入串末尾往前替换，最后一次按键最可能按错」（`mobile/android/app/src/main/java/com/durn/mobile/ime/NearKeyCorrection.kt:L49-L65`）。桌面当前是 `for (index, ch) in chars.enumerated()` 正向遍历（`Sources/DurnCore/PinyinHabitCorrector.swift:L252`），前面的字符先占用可信度排序。

6. **Provider 冷查询在按键路径上**
   每个修正串的 `MatchRequest.input` 都是新串，Provider 缓存必然冷启动，同步走 SQLite（报告 P50 572µs）。最多 4 个修正串 × 2 个来源，最坏是毫秒级叠加。

7. **纠错上屏会进入原生学习**
   纠错候选复制了 `durn.native` 的 source，上屏后 `nativeEngine.learn` 会提升该词词频。一次错误纠错会被长期强化；手机端文档明确建议「纠错上屏不计入学习」。

8. **邻键表混在「模糊音」里，且包含上下/斜向**
   用户想关「邻键纠错」时，会在「模糊音」里找一个不直观的开关；默认还包含 `typo`，与 Rime algebra 的离线规则重复。

9. **按字符而非物理键**
   当前邻接表固定 QWERTY；Dvorak/Colemak 用户按物理相邻键产生的字符不同，纠错会指向错误方向。

### 5.5 可接入点评估

| 层级 | 接入方式 | 能否接 | 风险/代价 |
|---|---|---|---|
| **会话候选层（推荐）** | 非法整串 + 末位左右邻键 + 整串命中 + 只查引擎 | **可以** | 改动集中在 `correctionCandidates`；可控、可开关；不影响 809 引擎门禁 |
| **C++ 编码层** | 离线派生邻键变体（类 Rime `derive`） | **有界可以** | 全词表派生会膨胀；只对高频词/音节级有界派生才可行；改 C++ 必须重跑 809 门禁 |
| **引擎查询路径** | 在 `queryPlain` 里加相邻键扩展 | **不建议** | 会污染精确/前缀语义、影响所有调用方和 809 门禁 |
| **Provider 层** | 把变体交给个人词库/SQLite | **不建议** | 冷查询 572µs × 变体数；且个人词库读音不一定标准 |
| **逐键热路径** | 在 `onLetter` 同步生成/查询变体 | **不可以** | 一次误按放大成 N 次查询；主线程卡顿 |
| **学习回路** | 纠错上屏写入 native 词频 | **不建议默认** | 错误纠错自我强化；建议只记 habit 计数或仅显式点选才学 |
| **809 门禁** | 改 C++ 召回/排序 | **必须重跑** | 门禁是引擎级 top1 正确率 ≥99.5%、19 条 complaint 全首位、无 deep miss |
| **英文路径** | 编辑距离/邻键加权 | **可以，但独立** | 触发条件、词表质量、同步 29ms 三个前置要先修 |

### 5.6 明确不能碰的点

1. **精确匹配 / 前缀回退的语义**：纠错不能插到「整串完全匹配」之前，也不能改变 `queryWithPrefixFallback` 的分段消费预期。
2. **809 排序质量门禁**：`tests/Unit/RankingQualityGateTests.swift` 直接测引擎，要求 809 条查询 top1 ≥99.5%、19 条 complaint 全首位、不得有 deep miss。会话层纠错不影响它，但任何 C++ 召回改动都必须重跑。
3. **回退链取词条件**：回退链明确排除 `strategy == .fuzzy/.engine`（`Sources/DurnSession/InputSession.swift:L2426-L2433`），纠错不能伪装成「某层有词」。
4. **候选新鲜度**：桌面 IME 目前没有使用 `applyAsyncResult` 的异步补候选通道；若引入异步纠错，必须带自己的 generation/query 校验，不能把上一轮结果写回当前组合。
5. **中英混输 / 字面符号**：`app`、`ok`、`vlog` 在中文模式下不是拼音；纠错必须先排除混输 token 与含符号串，否则会与简拼/英文补全打架。
6. **T9 / 双拼**：桌面当前没有 T9 数字键盘模型，也没有双拼引擎；不要复用 26 键邻接表去处理数字序列。

---

## 6. 方案矩阵

### 6.1 建议做（A–D 为 P0；F 为 P1 治理）

**A. 合法性门控：只有整串不可切分才做「猜测式纠错」**

- **做法**：以 `PinyinSyllables.segmentation(composition) == nil`（或 C++ `splitAll` 为空）作为邻键/漏字/换位/多打元音的闸门；正字法等价（celue→celve、jv→ju、liou→liu）不受此限，继续在合法串上生效。
- **效果**：`zhonggu`、`wome`、`beijin`、`nihai` 这类合法前缀不再触发邻键纠错，既减少误纠，也减少每键查询。
- **误纠风险**：低。真正被打错的合法串（例如 `nihai` 其实想打 `nihao`）不会被纠，这是有意的取舍，符合「合法但低频不主动纠正」。
- **性能**：大部分按键不再生成/查询变体，收益明显。
- **复杂度**：S。

**B. 桌面触发条件：用「非法整串」替代「空候选」**

- **做法**：不再等「候选为空」；只要整串非法、且没有精确缩写命中、且不是混输/含符号，就允许纠错。
- **效果**：与桌面真实状态匹配；`nihso`、`zhonggup`、`womeb` 都能触发。
- **误纠风险**：低（非法串本来就没有正确整词可命中）。
- **性能**：只在非法串上触发，正常输入零开销。
- **复杂度**：S。

**C. 非法整串下，纠错候选排到「前缀分段候选」之前**

- **做法**：整串非法时，带「经过合法性校验的邻近键修正」标签的候选进入一个高于 substring/partial、低于 exact/abbrev 的位置；或者至少排在第一页、`空格` 默认选中的位置。合法串下纠错仍留在 fuzzy 层。
- **效果**：直接解决 `zhonggup → 中古`、`nihso → 你`、`womeb → 我么` 的默认上屏错误。
- **误纠风险**：中。因为空格会隐式上屏，必须要求「变体整串命中 + 词频/排名门槛」；建议同时保留「原样」候选，用户可改选。
- **性能**：无额外查询。
- **复杂度**：S–M（需要新增层级或排序规则，并补会话级回归）。
- **需要产品确认**：这是本次最关键的取舍——是否允许「非法串下空格默认上屏纠错词」。如果不允许，纠错只能靠用户翻选，用户感知仍然很弱。

**D. 同排左右邻键、末位优先、整串完全命中**

- **做法**：只替换单个字符为同排左/右邻键；从输入串末尾往前遍历；每个位置先左后右；最多 6–8 个变体；只查引擎，只接受 `reading == 变体`；不递归前缀回退。
- **效果**：覆盖 `nihso → nihao`、`zhonggup → zhongguo`、`womeb → women`、`shurufs → shurufa` 这类「最后一两个键按偏」。
- **误纠风险**：低。双条件（原串非法 + 变体整串命中）把误纠关在笼子里。
- **性能**：≤8 次引擎查询；单次 Swift 封装约 77µs，总量 <1ms；不查 Provider。
- **复杂度**：S。

**F. 收敛重复的 typo / 换位规则（P1，治理）**

- **现状**：C++ 的 `rime_algebra` 已经在编码层离线覆盖 zh/ch/sh 顺序误触、韵母元音换位、鼻韵尾换位等（`Sources/DurnEngineC/rime_algebra.cpp:L241-L301`）；Swift 侧 `PinyinHabitCorrector` 又用运行时查询跑了一遍漏字/换位/多打元音。
- **做法**：把「换位/漏字/多打元音」的运行时规则收敛成只保留 C++ 已覆盖之外的少数情形，避免同一错误在两层重复召回、重复计入置信度。
- **风险**：改 C++ 必须重跑 809 门禁；建议先只删 Swift 侧重复规则，不动 C++。
- **复杂度**：S–M。

### 6.2 需要更多数据（P1/P2）

**E. 上下 / 斜向邻键**

- **未知量**：中文输入里上下邻键误按占比；上下变体命中另一个合法词时的歧义率。
- **建议**：先只开左右；用埋点（纠错候选出现/采纳/上屏后 3 秒内退格）收集 1–2 周，再决定是否默认纳入上下。
- **复杂度**：S。

**G. 编码层邻键派生索引**

- **做法**：像 Rime `derive` 一样，离线为「高频词/音节」派生邻键拼写，运行时零成本。
- **风险**：全词表派生规模爆炸（957k × 每词多个变体）；只能对 tier0/tier1 或词长 ≤4 的词有界派生。
- **建议**：先不做；等 A+B+C+D 的真实数据证明「邻键纠错值得常驻」再评估。
- **复杂度**：M–L。

**I. 个人邻键混淆矩阵**

- **做法**：用 `PinyinHabitStore` 的 `raw→corrected` 计数，统计「用户经常把 x 打成 y」的键对，给邻键替换加权；仍然本机、离线。
- **优点**：桌面没有触点，但可以用「确认过的修正」替代 Gboard 的个性化键心。
- **风险**：一次错误确认会偏置；需要置信度门槛与时间衰减。
- **复杂度**：M。

**L. 英文邻键加权编辑距离**

- 见第 4 节。前置条件：词表只认真实词典词、触发条件改为「无词典词前缀」、纠错移出逐键同步路径。
- **复杂度**：M。

**M. 物理 keyCode / 布局感知**

- **做法**：把 `NSEvent.keyCode` 或当前键盘布局传入会话，按物理位置生成邻接，而不是按字符查 QWERTY 表。
- **风险**：需要改 `KeyInput` 协议与回放格式；收益只对非 QWERTY 用户明显。
- **复杂度**：M。

**O. 上下文 / 双字搭配参与纠错**

- **做法**：纠错候选命中后，用 `ContextPrediction` 的最近上屏词做二次排序。
- **风险**：上下文模型目前主要做扩展预测，直接参与纠错会放大误纠；需要评测。
- **复杂度**：M–L。

### 6.3 不建议做

**J. 上屏后自动改正**

- **原因**：Durn 没有「撤销上屏/恢复原词」的交互；静默替换一旦错，用户只能手动删改。主流中文输入法的纠错都在候选区，英文自动更正一定配撤销。
- **替代**：纠错只做候选；非法串保留「原样」位。

**K. 纠错结果默认写入原生词频**

- **原因**：当前 `learnFromCommit` 会对 `durn.native` 的纠错候选执行 `nativeEngine.learn`；错误纠错会长期抬高该词。
- **建议**：纠错候选不进入 `nativeEngine.learn`；`PinyinHabitStore` 可保留但低权重；只有用户**显式点选**纠错候选时才学习。

**N. Gboard 式个性化空间模型**

- **原因**：桌面没有触点坐标，无法训练落点高斯；硬套只会增加复杂度而没有数据支撑。

**P. 云端 / LLM 纠错**

- **原因**：延迟、隐私、离线优先的产品约束；首版不做。

**Q. 全邻键（左右+上下+斜向）默认全开**

- **原因**：误纠率未知；先把左右做准，再逐步放开。

### 6.4 推荐的第一步

**先做 A+B+C+D 的最小闭环：**

1. 规则分层：正字法等价恒开；邻键/漏字/换位/多打元音只在「整串非法 + 无精确缩写 + 非混输」时启用；
2. 变体生成：末位优先、同排左右、≤8 个；只查引擎；只接受整串命中；
3. 排序：非法串下，经过校验的邻键修正排在前缀分段候选之前；合法串下完全不生成；
4. 学习：纠错候选默认不进 `nativeEngine.learn`；只保留 habit 计数；只有用户**显式点选**纠错候选（不是空格默认上屏）时，才允许写入低权重学习；
5. 设置：把「相邻键纠错」从「模糊音」分组拆出来，独立开关；
6. 埋点与门禁：补 `zhonggup/nihso/womeb` 的会话级回归，确保 809 引擎门禁不变。

### 6.5 不做清单（首版）

- 不做上屏后自动替换；
- 不做全词表邻键派生索引；
- 不做上下/斜向默认开启；
- 不做英文自动替换；
- 不做云端/LLM 纠错；
- 不做 T9/双拼邻键；
- 不把纠错候选写入原生词频；
- 不改 `queryWithPrefixFallback` / 回退链 / 809 门禁语义。

---

## 7. 手机端方案在桌面是否适用

| 手机端做法 | 桌面是否适用 | 桌面需要怎么改 |
|---|---|---|
| 拼音合法性门控（`PinyinOrthography.isLegal`） | **适用** | 用 `PinyinSyllables.segmentation == nil`；但要排除简拼、混输 token、含符号串 |
| 「直接候选为空」才触发 | **不适用** | 桌面几乎不会空：前导音节词、原样位、回退链都会补候选；改为「整串非法」触发 |
| 只做同排左右邻键 | **适用，且应作为首版** | 桌面横向邻键占比更高；上下/斜向放 P1 |
| 末位优先、从后往前 | **适用** | 当前桌面是从左往右，需要改为从末尾往前 |
| 变体必须整串完全命中 | **适用** | 桌面已有 `reading == correction.input`，保留 |
| 纠错追加到候选尾部 | **不适用** | 桌面有「前缀分段/部分上屏」层；非法串下必须排到它之前，否则空格仍然上屏错的 |
| 纠错不学习 | **部分适用** | 桌面纠错会进 `nativeEngine.learn`；建议改为只记 habit、显式点选才学 |
| 引擎未就绪直接返回空 | **不适用** | 桌面引擎常驻共享；冷启动由 `warmUp` 预热 |
| 最多 12 个变体 | **适用** | 桌面建议 ≤8 个，且只查引擎 |
| 固定 26 键三排 | **适用（QWERTY 假设）** | 非 QWERTY 布局需要物理 keyCode/布局感知，P2 |

**一句话**：手机端的「合法性门控 + 左右邻键 + 整串命中」三条原则在桌面同样成立；但「空候选触发」和「追加到尾部」这两条必须改，否则在桌面上等于没做。

---

## 8. 最小改动草图（仅描述，不含代码）

1. **新增判定**：`isIllegalPinyin = PinyinSyllables.segmentation(composition) == nil`，并排除 `abbreviation` 精确命中、`MixedInputDetector` 混输、含非字母字符。
2. **规则分层**：
   - 正字法等价：始终参与；
   - 邻键/漏字/换位/多打元音：仅 `isIllegalPinyin` 时参与；
   - 模糊音：保持现有独立组开关，不参与邻键判定。
3. **变体生成**：
   - 从末尾往前，每个位置只取同排左/右邻键；
   - 每位置先左后右，总量 ≤8；
   - 变体必须通过 `PinyinSyllables.isValidSequence`。
4. **查询与校验**：
   - 只查原生引擎（不走 Provider）；
   - 只接受 `reading == 变体`；
   - 要求该变体命中的首条候选静态词频/排名达到门槛（阈值需数据校准）；
   - 查询预算：≤8 次、总耗时上限 20ms；超预算放弃。
5. **排序**：
   - 非法串：加 `near-key-correction` 标签，放在 substring/partial 之前、exact/abbrev 之后；
   - 合法串：不生成，保持现状；
   - 保留「原样」候选，用户可改选。
6. **学习**：
   - 纠错候选不进入 `nativeEngine.learn`；
   - `PinyinHabitStore` 继续记录，但只作为弱先验；
   - 显式点选纠错候选时才进入 `selectionPolicy` 正向记录。
7. **设置**：
   - 把「相邻键纠错」从「模糊音」分组拆出，放到「输入习惯」；
   - 文案明确：「按到相邻键时，在候选区给出修正后的词；不会自动替换已上屏文本」。
8. **埋点**：
   - `illegal_input`、`near_key_variant_count`、`near_key_hit`、`near_key_shown`、`near_key_commit`、`near_key_revert_backspace`、`near_key_latency_ms`。

---

## 9. 验证指标与门禁

### 9.1 指标

| 指标 | 定义 | 目标 |
|---|---|---|
| 误按恢复率 | 非法输入中出现邻键纠错候选的比例 | 观察基线 |
| 纠错采纳率 | 纠错候选被点选/空格上屏 ÷ 出现次数 | > 30% 才有价值 |
| 误纠率 | 纠错上屏后 3 秒内被退格或改选的比例 | < 5% |
| 非法串默认上屏正确率 | `zhonggup/nihso/womeb` 等标注集，空格上屏目标词的比例 | > 80% |
| 逐键延迟 | 纠错开启前后 `refreshCandidates` P95 增量 | < 5ms；P99 < 20ms |
| 首候选稳定性 | 合法输入（`nihai/zhonggu/xuexu/wome/wangxiao/...`）top1 变化率 | 0 |
| 混输稳定性 | `app/ok/vlog/email` 候选变化 | 0（纠错开启/关闭一致） |
| 809 门禁 | 引擎 top1 ≥99.5%、19 条 complaint 全首位、无 deep miss | 保持通过 |

### 9.2 必补的会话级回归

- `zhonggup + 空格 → 中国`（而不是「中古」+ 残余 `p`）；
- `nihso + 空格 → 你好`（而不是「你」+ 残余 `hso`）；
- `womeb + 空格 → 我们`（而不是「我么」+ 残余 `b`）；
- `shurufs + 空格 → 输入法`（目标行为；当前首候选是「输入」，纠错命中的「输入法」在第 5 位）；
- `nihai/zhonggu/xuexu/wome/wangxiao/lihua/zhangwei` 候选与现状完全一致；
- `app/ok/vlog/email` 不被新增中文纠错污染；
- 英文 `helo/teh/recieve/specifc` 单独回归，确认不改变正常前缀补全；
- 809 引擎门禁原样通过（如果只改会话层，预期不变）。

### 9.3 灰度建议

- 先用独立开关/内测通道跑 1–2 周，观察误纠率与采纳率；
- 达到「采纳率 >30%、误纠率 <5%、P95 增量 <5ms」再考虑默认开启；
- 若达不到，回退到「只做候选、不改默认上屏」。

---

## 10. 参考资料

1. 搜狗拼音 PC「高级」设置·拼音纠错（`ign→ing`、`img→ing`、`uei→ui`、`uen→un`、`iou→iu`）：<https://pinyin.sogou.com/help.php?list=4&q=6>
2. 搜狗手机输入法帮助·按键纠错（左右邻键）：<https://shouji.sogou.com/bangzhu.php?pid=8&cid=95>
3. Microsoft 简体中文输入法·模糊拼音：<https://support.microsoft.com/zh-CN/Windows/Hardware/Input-Devices/microsoft-simplified-chinese-ime>
4. Apple 支持·使用简体拼音输入法（纠正拼写 / 纠正模糊拼音 / 联想词语 / 调整词频）：<https://support.apple.com/zh-cn/guide/chinese-input-method/cimpys11836/102/mac/10.13>
5. Apple 支持·在 Mac 上更改中文和粤语输入法的设置：<https://support.apple.com/zh-cn/guide/chinese-input-method/aside/cim21aa5fa50>
6. Apple 支持·在 Mac 上获得键入建议及纠正错误：<https://support.apple.com/zh-cn/guide/mac-help-cn/mchlp2299/mac>
7. Rime 拼写运算（`derive` 实现模糊音/容错）：<https://rimeinn.github.io/zh-Hant/rime/spelling-algebra.html>
8. oh-my-rime·模糊拼音（Rime `speller/algebra` 示例）：<https://www.mintimate.cc/zh/guide/fuzzyPinyin.html>
9. Perceptual, Cognitive, and Motoric Aspects of Transcription Typing（替换错误中水平邻键 31%–59%、垂直邻键 8%–16%）：<https://uva.theopenscholar.com/files/vcap/files/perceptual_cognitive_and_motoric_aspects_of_transcription_typing_8.pdf>
10. Automatic Whiteout++: correcting mini-QWERTY typing errors（off-by-one 邻键错误，纠正约 32%）：<https://dl.acm.org/doi/abs/10.1145/1357054.1357147>
11. Sivek & Riley, *Spatial model personalization in Gboard*, MobileHCI 2022：<https://arxiv.org/abs/2209.11311>
12. 雾凇拼音能力概览（自动纠错、模糊音等）：<https://xsime.com/news/draft-fa3ef151-c210-4a9b-8281-800750a049ad/>

> 说明：竞品的「可观察行为」来自官方帮助文档与公开资料；未公开的内部实现以「推断」标注，不作为结论依据。本次实测数据来自本机 `durn-replay`（默认会话配置、957k 词库），用于判断相对行为与量级，不等同于全部真实宿主环境。
