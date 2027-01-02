# 手机端近键纠错 / 主动纠错 + 键盘三态（2027-01-02）

本次改动在 `mobile/android`（DurnImeService / ImeLexicon / NearKeyCorrection / KeyboardGeometry / ImeMode）
与 `mobile/App.tsx`（设置「策略」页），未打发布包、未改版本号（仍为 0.1.46）。
验证环境：Android 模拟器（1080×2400，density 320；另测 2160×1920 分栏与 411dp 窄屏九宫格）。

## 一、近键纠错：改前 / 改后（真机输入序列）

| 输入 | 改前候选 | 改前空格上屏 | 改后候选 | 改后空格上屏 |
| --- | --- | --- | --- | --- |
| `zhonggup` | 中国（辅助候选，无首位高亮，提示「点击上屏，空格原样」） | `zhonggup` | **中国** 种过 中过 中果（中国首位高亮，提示「已纠错·空格上屏纠错词」） | **中国** |
| `shujuki` | 数据库 数据集 数据机（辅助候选） | `shujuki` | 数据库 数据集 数据机 数据里（按词频） | **数据库** |
| `monzhengju` | 无候选（空） | `monzhengju` | **民政局** | **民政局** |
| `hsha` | 或肃或艾 忽闪忽暗（低质简称占位） | `hsha` | **哈哈** 蛤蛤 或肃或艾 忽闪忽暗 | **哈哈** |
| `nihao`（合法拼音） | 你好 拟好 … | 你好 | 你好 拟好 …（完全不变） | 你好 |

截图（`reports/mobile-correction-2027-01-02/`）：

- 改前：`before_zhonggup_candidates.png` / `before_zhonggup_space.png`、`before_shujuki_*`、`before_hsha_*`
- 改后：`after_zhonggup_candidates.png` / `after_zhonggup_space.png`、`after_shujuki_*`、
  `after_monzhengju_candidates.png` / `after_monzhengju_space.png`、`after_hsha_*`
- 关闭「主动纠错」后：`after_hsha_no_proactive_candidates.png`（仍出纠错候选、无默认高亮、提示「点击上屏，空格原样」）
  + `after_hsha_no_proactive_space.png`（空格上屏原文 `hsha`）

## 二、为什么改前效果差（真机复现的四个根因）

1. **只在「直接候选为空」时才纠错**：`hsha` 有低质简拼「忽闪或艾/忽闪忽暗」、DP 拼接有产物时，近键整条通道被关掉。
2. **变体名额被非法变体吃掉**：`variants` 先生成 12 个再过滤合法性，`monzhengju` 的误击在第 2 位，永远到不了 → 无候选。
3. **纠错候选一律 `auxiliary`**：即使命中也只能点击，空格永远上屏原文，用户感知不到纠错。
4. **没有配置项**：设置里没有「策略」页，无法开关。

## 三、实现口径（与桌面一致，交互按手机重设计）

- 变体：同排左右邻键单字符替换、末位优先、**生成即过滤非法拼音**（不占名额）。
- 合法拼音永不纠错：`isEligible` 要求纯小写、长度 3..16（手机 2 字母多为缩写/版本号/验证码）、`isLegal == false`。
- 排序：静态词频 → 变体生成顺序 → 引擎原始次序 → 文本稳定；不使用点击/学习权重。
- 插入位置：exact 层（个人词条 / 词典整词 / 英文整词）与显式简称之后，前缀回退、DP 组句、模糊之前。
- 阻断规则：DP 拼接（策略 4）不阻断；自动简拼（含学习加成后实测 0.857）不阻断；用户显式简称/快捷码（≥0.88）阻断；
  个人词条、英文整词阻断。
- 手机差异：仅 26 键中文态参与；英文、数字符号、九宫格不参与；无数字序号选择，纠错是否抢空格由「主动纠错」开关决定；
  纠错上屏不写入学习词频；引擎回显的纯字母占位（如 `minzhengju`）已过滤。

## 四、设置「策略」页

- 入口：首页 PAGES 新增「策略」卡片，键盘设置页也新增「近键纠错 / 主动纠错 ›」入口。
- 两个开关写入 `durn_ime` 偏好（`near_key_correction` / `proactive_correction`，出厂均开启），
  键盘侧监听同一偏好并即时重建候选；实测关闭后写入 `proactive_correction=false`，键盘立即退化为「只能点击」。
- 截图：`policy_page.png`。

## 五、键盘三态（互斥）重构

| 状态 | 候选栏 | 语言键 | 标点/快捷行 | 底行 | 截图 |
| --- | --- | --- | --- | --- | --- |
| 中文 | 显示（品牌色激活描边） | 蓝色「中」 | ，。？！｜快捷 ：；、…｜表情 | 中 / 123 / 空格 / 语音(mic) / 粘贴 / 撤销 | `state_cn.png` |
| 英文 | 不显示 | 蓝色「EN」 | ? ! : ;｜快捷 , . " '｜表情 | EN / 123 / 空格 / 语音(mic) / 粘贴 / 撤销 | `state_en.png` |
| 数字/符号 | 不显示 | 无 | 0-9 / @#$%&*-+() / ，。？！：；“”、… | ABC / #+= / 空格 / Del / 完成 / 语音 | `state_symbol.png`、`state_symbol_more.png` |

- 三态互斥由 `ImeState` + `ImeModeSwitch`（纯 Kotlin，可单测）保证：`123` 进符号页，「ABC / 完成」回到进入前的字母态。
- 数字符号页第二页保留既有口径：`# < > | [ ] { } ~ $`、`+ - * / =` 相邻、`¥ £ €` 等。
- Del 在右上角、Enter 独立右侧跨二、三行，完全分离；符号页 Del 与完成同在底行（无重叠）。
- 分栏：中缝安全间隙增至 28dp，左右各 6 空格，Z Fold 展开态拇指区分居两侧（`state_split_fold.png`）。
- 外屏窄屏：九宫格沿用同一互斥逻辑，底行为 中/EN、26键、123、粘贴、撤销、语音（麦克风图标+「语音」），
  快捷行与底行文字均为单行 11–13sp，避免竖排折行（`state_t9_narrow.png`）。
- 「快捷」为常用成对符号/全角符号弹层，「表情」为常用表情弹层，「粘贴」读系统剪贴板，「撤销」优先
  `performContextMenuAction(undo)`、失败退回 Ctrl+Z；三者均在组合串未上屏时先原样落字再插入。

## 六、单测

```
cd mobile/android && ./gradlew :app:testDebugUnitTest :app:assembleDebug -x lint
tests=81 failures=0
```

新增/加强：`NearKeyCorrectionTest`（合法性门控、生成即过滤、靠前位置变体、词频/变体/引擎序排序、DP 与低质简称不阻断、
个人词条/英文整词/显式简称阻断、插入位置）、`ImeModeTest`（三态互斥与回收）、`LiteralPolicyTest`（主动纠错开关）、
`KeyboardGeometryTest`（底行六键后空格占比与最宽键、符号页底行）。

## 七、待确认

1. 「候选栏红色描边」按品牌规范用了品牌蓝（`DurnColors.accent`）；如必须字面红色，改一行常量即可。
2. 「快捷」目前是常用符号弹层，未接短语库/云快捷；需要的话可改为短语候选项。
3. 语音键仍为原有语音面板入口（图标+文案已按要求），未改语音链路。
4. 数字/符号页按最终稿底行为「ABC / #+= / 空格 / Del / 完成 / 语音」，**不再提供 Enter**；
   如需在符号页保留回车，可在底行加一个 Enter（需同时调整空格权重）。
5. 本次无 USB 真机可用（折叠屏 RFCRB0EG8XV 未连接，模拟器 HVF 不可用），验证均在软件模拟器完成：
   1080×2400 竖屏、2160×1920 分栏、411dp 窄屏三种形态。真机复测建议重点看 Z Fold 展开态中缝与拇指落点。
