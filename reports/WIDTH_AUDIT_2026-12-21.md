# Durn 全角 / 半角宽度一致性审计（只读）

- 审计日期：2026-12-21
- 工作树：`/Users/zhyr/work/Durn`
- 代码基线：`64abc73`（“全角只作用于标点；个人数据支持逐条编辑删除；版本 0.1.39”）。审计读取代码期间，另一会话正在出 0.1.39 包并随后提交；提交完成后 `git diff HEAD` 为空，说明本报告引用的行号与 HEAD 一致。
- 审计方式：只读源码 + 回放真实会话二进制 + 静态提取 Android 映射表
- 本报告是本次审计唯一写入工作树的文件（untracked）；未修改代码、未提交、未构建

## 0. 证据基线（可复核）

| 项 | 值 |
| --- | --- |
| 回放二进制 | `.build/manual/bin/durn-replay`（mtime 2026-12-21 08:01:37，由 0.1.39 出包会话重建；已包含宽度修复） |
| 探针用例 | 106 个 JSON、300 个事件（生成于 `/tmp/durn-width-audit/cases`） |
| 探针结果 | 106/106 case PASS、0 failed（用例故意不写期望值，只读取实际输出） |
| 结果 JSON | `/tmp/durn-width-audit/report6.json` |
| 用例生成器 | `/tmp/durn-width-audit/gen_cases.py` |
| Android 表提取 | `/tmp/durn-width-audit/mobile_tables.py` |
| 复核命令 | `.build/manual/bin/durn-replay --cases /tmp/durn-width-audit/cases --json /tmp/durn-width-audit/report6.json` |

二进制新鲜度自检：探针 `seq_decimal` 中 `3` 后按 `.` 返回 `handled=false`，与工作树新逻辑一致；旧逻辑会返回全角 `．` 且 `handled=true`。最终二进制重建前后各跑过一次全部探针，300 个事件的 `committedText / handled / composition` 逐项对比 **0 差异**，因此下面的回放结论对应 0.1.39 最终代码，不是旧包行为。

判定标记：

- **已证实**：回放实际输出或静态表/代码逐行可复核。
- **已证实（代码）**：路径唯一、无外部变量，但没有可回放的宿主行为。
- **推断**：依赖宿主 / 真机 / 未在回放中建模的环节，已给出依据。
- **一致**：已验证两种宽度下输出相同且符合设计。

---

## 1. 结论摘要

当前宽度实现存在三类根因：

1. **两条互相冲突的“符号宽度”规则同时存在**：`fullWidthPunctuationTable` 认为 `？ ！ ： （ ） < > @ # $ % + …` 都应全角；但 `handleShiftSymbol`（Shift + 符号）先一步拦截并强制 ASCII。美式键盘上这些符号本来就必须按 Shift，因此**全角模式在真实键盘上大面积退化为半角**；中文键盘布局送来“全角符号 + Shift”时也会被二次降级为 ASCII。
2. **“数字后 `.` 保持半角”只覆盖了 ASCII `.` 与 ASCII 数字这一条路径**：千分位 `,`、日期 `- /`、负号、范围号、等号、百分号在数字上下文仍变全角；全角 `.`（U+FF0E）还会因 `handled=false` 交还宿主而原样插入全角点。数字状态变量 `lastCommitWasDigit` 只在一个上屏出口更新，多个直通/部分上屏路径会留下陈旧状态。
3. **“字面串保持 ASCII”只在 ASCII 符号上成立**：`。`、`、`、`‘ ’ “ ” …` 不在 `U+FF01...U+FF5E` 归一范围内，进入字面组合串后不会被还原；Android 端有 `asciiSymbol` 专门还原，桌面端没有，形成跨端差异。

最高优先级：**W-01/W-02/W-03（全角模式被 Shift 规则击穿）**、**W-21（Shift+@ 把邮箱前段按拼音上屏）**、**W-08/W-09（数字状态陈旧导致 `.` 宽度错误）**。

---

## 2. 主清单

> 场景均为“中文模式 + 显式全角（punctuationWidth=fullWidth）”，除非另注。  
> “实际输出”来自回放事件的 `committedText` 序列；`∅/h=0` 表示会话不处理、由宿主按原始按键插入。

| ID | 场景 | 输入序列 | 实际输出 | 期望输出 | 严重度 | 归属文件位置与判定依据 | 证据 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| W-01 | 空组合、Shift+符号（真实美式键盘路径） | `?`/`!`/`:`/`(`/`)`/`<`/`>`/`@`/`#`/`$`/`%`/`^`/`&`/`*`/`+`/`_`/`{`/`}`/`\|`/`~` + Shift | `? ! : ( ) < > @ # $ % ^ & * + _ { } \| ~`（全部 ASCII） | `？ ！ ： （ ） 《 》 ＠ ＃ ＄ ％ ＾ ＆ ＊ ＋ ＿ ｛ ｝ ｜ ～` | 高 | [InputSession.swift](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1013-L1021) 先判 `shiftSymbols` → [handleShiftSymbol](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1502-L1518) 固定 `prefix + symbol`；[shiftSymbols 集合](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1590-L1595)；而 [fullWidthPunctuationTable](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1781-L1788) 又声明这些符号应全角。两条规则互斥，Shift 分支先执行 | 已证实（`sym_*_shift`） |
| W-02 | 合法拼音 + Shift 符号 | `zhang` + `!`/`:`/`(` + Shift | `张!`、`张:`、`张(` | `张！`、`张：`、`张（` | 高 | 同 W-01；`handleShiftSymbol` 在标点分支之前，不区分组合串是否为中文候选语境（[L1016-L1021](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1016-L1021)、[L1504-L1514](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1504-L1514)） | 已证实（`cand_exclam_shift` / `cand_colon_shift` / `cand_lparen_shift`） |
| W-03 | 中文键盘布局送全角标点 + Shift | `？`/`！`/`：`/`（` + Shift | `? ! : (` | `？ ！ ： （` | 高 | [handle()](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L971-L977) 先归一为半角，但保留 `.shift`；随后仍命中 `shiftSymbols` | 已证实（`sym_fw_question_shift` 等） |
| W-04 | 数字千分位 | `1 , 0 0 0` | `1` `，` `0` `0` `0` → `1，000` | `1,000` | 中高 | [numericDotLiteral](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1758-L1764) 只处理 `.`；`,` 走全角表 `，`（[L1782](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1781-L1788)） | 已证实（`seq_thousands`） |
| W-05 | 日期 / 负号 / 范围 / 等号 | `2026-12`、`-5`、`3-5`、`2026/12`、`1=1` | `2026－12`、`－5`、`3－5`、`2026／12`、`1＝1` | `2026-12`、`-5`、`3-5`、`2026/12`、`1=1` | 中高 | `-`/`=`/`/` 非 Shift 符号，直接查全角表（[L1782-L1787](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1781-L1788)）；数字上下文没有通用例外 | 已证实（`seq_date_dash` / `seq_date_slash` / `seq_negative` / `seq_range` / `seq_equals_formula`） |
| W-06 | 百分号 / 货币符号随修饰键改变宽度 | `5` + `%`（无 Shift）／`5` + `%`（Shift）；`5` + `$`（无 Shift）／`5` + `$`（Shift） | `5％` ／ `5%`；`5＄` ／ `5$` | 数字上下文统一 `5%`、`5$` | 中 | 同一个字符由“是否带 Shift”决定走全角表还是 `handleShiftSymbol`（[L1016-L1021](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1016-L1021) vs [L1711-L1725](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1711-L1725)）；`numericDotLiteral` 仅覆盖 `.` | 已证实（`seq_percent_*` / `seq_dollar_*` / `seq_fullwidth_percent_after_digit`） |
| W-07 | 全角数字输入后的小数点（修复漏洞） | `3` + `．`(U+FF0E) | 会话 `∅ / handled=false`；宿主按原始事件插入 `．` → 视觉上 `3．` | `3.` | 中高 | [L1715-L1723](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1715-L1725)：`numericDotLiteral` 返回 `"."`，与归一后的 `symbol` 相等 → `guard mapped != symbol else { return .ignored }`；但原始按键是全角 `．`，交还宿主后宿主插入的是原始字符。半角模式反而有 `commitHalfWidth` 兜底（同段 L1715-L1718） | 已证实（会话输出 `handled=false`）+ 推断（宿主插入原始 `．`，IMK 返回 false 的标准语义） |
| W-08 | 状态陈旧：Shift+字母直通后 | `H`(Shift) `3` `.` | `H` `3` `。` → `H3。` | `H3.` | 中 | [lastDirectASCII 数字直通](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1040-L1048) 与 [handleShiftLetter](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1520-L1529) 都不更新 `lastCommitWasDigit`；`3` 因此没有把标志置真，`.` 走普通全角句号 | 已证实（`stale_after_shift_letter`） |
| W-09 | 状态陈旧：全角符号不更新标志 | `3` `!`(Shift) `.`；`3` `,` `.` | `3!.`；`3，.` | `3!。`；`3，。` | 中 | `handleShiftSymbol` 直通、不更新标志；`3` 置真的 `true` 一直保留，`.` 被当成“数字后小数点”交还宿主（[L2109-L2111](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L2104-L2111) 只在 `finishCommit` 写） | 已证实（`stale_after_shift_symbol` / `stale_after_comma`） |
| W-10 | 状态陈旧：上一段数字影响中文组合串 | `3` `n` `i` `.` | `3` `你.` | `3` `你。` | 中 | 判定用的是“上一次上屏”而不是“当前组合串末字符”（[L1743-L1750](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1727-L1752)）；`lastCommitWasDigit` 在 `3` 后为真，`ni` 不会清除 | 已证实（`stale_after_candidate`） |
| W-11 | 跨输入框残留 | `3` → 切换宿主/失焦 → `.` | `.`（半角，交还宿主） | `。` | 中 | [reset()](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L893-L903) 不清 `lastCommitWasDigit`；只有 [setMode](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L560-L567) 清。宿主失焦/切换输入源会调用 `session.reset()`（[DurnInputController.swift](file:///Users/zhyr/work/Durn/Sources/DurnInputService/DurnInputController.swift#L1095-L1103)、[L1054](file:///Users/zhyr/work/Durn/Sources/DurnInputService/DurnInputController.swift#L1046-L1059)） | 已证实（代码）+ 推断（需真机失焦复现） |
| W-12 | 部分上屏路径不更新数字标志 | 数字后接“候选读音是组合串真前缀”的部分上屏，再按 `.` | 残余组合串 + `.`（半角） | 残余候选 + `。` | 低中 | [performPartialCommit](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L2265-L2315) 返回 `committed` 但从不写 `lastCommitWasDigit` | 已证实（代码）；触发序列未在回放中稳定构造 |
| W-13 | 字面串被中文标点污染（桌面） | `phase` + `。` + 回车；`www` + `。` + 回车 | `phase。`；`www。` | `phase.`；`www.` | 中 | [L1170-L1178](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1170-L1178)：非拼音组合串里的标点直接 `appendCharacter(key.key)`；[KeyInput.halfWidthCharacter](file:///Users/zhyr/work/Durn/Sources/DurnProtocol/KeyInput.swift#L31-L42) 只归一 `U+FF01...U+FF5E` 与 `U+3000`，不处理 `。`(U+3002)、`、`(U+3001)、弯引号、`…` | 已证实（`literal_pollution_cjk_period` / `literal_pollution_www_cjk_period`） |
| W-14 | 字面锁仍做宽度转换 | 三击左 Shift 上锁 → `１`；→ `　`(U+3000) | `1`；` `（ASCII 空格） | 契约称“按真实字符直通、不做全角转换”，应为 `１` / `U+3000` | 中 | 归一发生在[字面锁判断之前](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L971-L981)；锁内[直接上屏 `key.key`](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1492-L1499) | 已证实（`lock_fullwidth_digit` / `lock_ideographic_space`） |
| W-15 | U+3000 在普通路径与锁内行为不同 | 普通中文态按 `　`；字面锁内按 `　` | `handled=false`（宿主插入原 `　`）；锁内主动上屏 `" "` | 两种状态一致（要么都原样、要么都 ASCII） | 低中 | 归一后变成 `" "`，`switch key.key` 不匹配 `"space"`，落空后 `.ignored`（[L1077-L1094](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1077-L1094)）；锁内则命中字符直通 | 已证实（`sym_ideographic_space` / `lock_ideographic_space`） |
| W-16 | 引号宽度不一致 | 空组合 `'`；空组合 `"`(Shift)；空组合 `"`(无 Shift) | `‘`/`’`；`"`；`“`/`”` | 同一“全角”设置下应同宽（要么都弯引号、要么都 ASCII） | 中 | `shiftSymbols` 含 `"` 不含 `'`（[L1590-L1595](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1590-L1595)），所以真实键盘的双引号永远走 ASCII，单引号走[curly 交替](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1766-L1775) | 已证实（`quote_double_shift` / `quote_double_noshift` / `quote_single`） |
| W-17 | 括号 / 书名号随修饰键改变 | 空组合 `[` / `]`；`<` / `>`(Shift)；`(` / `)`(Shift) | `【】`；`<>`；`()` | `［］`/`【】` 与 `《》`、`（）` 应成体系 | 中 | 方括号、书名号、圆括号全在 `shiftSymbols` 中（[L1590-L1595](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1590-L1595)）；表格却分别映射 `【】`、`《》`、`（）` | 已证实（`sym_lbracket` / `sym_lt_shift` / `sym_lparen_shift`） |
| W-18 | 手机数字页小数点为全角 | 中文全角 + 数字页 `3` `。` `1` `4` | `3。14` | `3.14`（与桌面 0.1.39 修复一致） | 中 | [ROW2_FULL](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/PunctuationMap.kt#L27-L30)；数字页复用同一符号行（[DurnImeService.kt](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/DurnImeService.kt#L530-L543)）；符号上屏无数字例外（[L1319-L1338](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/DurnImeService.kt#L1311-L1338)） | 已证实（静态表 + 路径） |
| W-19 | 手机 / 桌面全角符号集合不一致 | 全角模式下分别按 `;`、`"`、`'`、`(`、`?`、`!` | 手机：`、`、`"`、`'`、`（`、`？`、`！`；桌面：`；`、`"`(Shift)、`‘`、`(`(Shift)、`?`(Shift)、`!`(Shift) | 跨端同键同字 | 中 | [PunctuationMap.ROW2_FULL](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/PunctuationMap.kt#L27-L30) vs [W-01/W-16/W-17](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1781-L1788) | 已证实（静态表 + 回放） |
| W-20 | 货币符号三套输出 | 全角模式按 `$` | 手机 `¥`；桌面无 Shift `＄`；桌面 Shift `$` | 统一一种货币策略 | 中 | [ROW1_FULL](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/PunctuationMap.kt#L27-L30)；[全角表](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1781-L1788)；Shift 分支 | 已证实（`sym_dollar_shift` / `seq_dollar_noshift` + 静态表） |
| W-21 | 邮箱 `@` 被 Shift 分支按拼音上屏（宽度无关，但两种宽度都错） | `wang` + `@`(Shift) + `ni` + 空格 | `网@` + `你` → `网@你` | `wang@ni`（字面邮箱） | 高 | [handleShiftSymbol](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1502-L1518) 在 `isPinyinKeyContext`（[L1619-L1631](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1619-L1631)）为真时取“当前候选”作为前缀；`@` 后组合串被清空，`ni` 重新成为拼音（[L1016-L1021](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1016-L1021)）。无 Shift 的 `@` 则正确留在组合串（`wang@ni`） | 已证实（`email_after_at_shift`、`hw_email_after_at_shift`、`email_after_at_noshift`） |
| W-22 | UI 提示与注释仍宣称“字母/数字全角” | 切换全/半角提示；设置页说明 | 提示文案：“中文态字母、数字与标点使用全角” | “中文态标点使用全角；字母/数字始终 ASCII” | 低 | [DurnInputController.swift](file:///Users/zhyr/work/Durn/Sources/DurnInputService/DurnInputController.swift#L1542-L1548)；[DurnSettingsWindowController.swift](file:///Users/zhyr/work/Durn/Sources/DurnInputService/DurnSettingsWindowController.swift#L1113-L1119)；[DurnSettings.swift 注释](file:///Users/zhyr/work/Durn/Sources/DurnProtocol/DurnSettings.swift#L200-L202) 仍写“字母 / 数字 / 符号共用” | 已证实（代码文案） |
| W-23 | 注释与实现相反 | 阅读 `finishCommit` / 数字标志 | 注释：“数字后的 `.` 仍映射为全角小数点 `．`”“上一次以全角数字结尾（０-９）” | 与 0.1.39 决策一致：半角 `.`、ASCII 数字判断 | 低 | [L2106-L2111](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L2104-L2111)、[L373-L376](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L373-L376) | 已证实（代码） |
| W-24 | 全角标点测试使用“无 Shift”事件，形成假绿 | 单测 `full_width_symbol_keys_map_to_chinese_punctuation` | 测试通过；真实键盘（带 Shift）为 ASCII（W-01） | 测试应带真实修饰键，或断言真实路径 | 中 | 测试逐键调用 `KeyInput(key: "?")` 等且不带 `.shift`（[InputBehaviorTests.swift](file:///Users/zhyr/work/Durn/tests/Unit/InputBehaviorTests.swift#L856-L879)）；相邻符号测试同样无 Shift（[L933-L966](file:///Users/zhyr/work/Durn/tests/Unit/InputBehaviorTests.swift#L933-L966)）；真实事件层会保留 Shift（[KeyEventMapper.swift](file:///Users/zhyr/work/Durn/Sources/DurnInputService/KeyEventMapper.swift#L161-L168)） | 已证实（对比测试输入与回放） |
| W-25 | 全角表把下划线映射成破折号 | 空组合 `_`（无 Shift，中文键盘布局路径） | `——` | `＿`（宽度语义）或按字面 `_` | 低中 | [fullWidthPunctuationTable](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1781-L1788) 中 `"_": "——"`；真实美式键盘 Shift+`-` 会先走 `shiftSymbols` 输出 `_`，所以该表项只在无 Shift 的全角事件下可达 | 已证实（`sym_underscore_noshift`） |

---

## 3. 已核实一致（无需修复，供回归基线）

| ID | 场景 | 输入 | 实际 | 判定依据 | 证据 |
| --- | --- | --- | --- | --- | --- |
| C-01 | 数字本身始终 ASCII | `123`；全角 `１２３`；`H` 后 `3`；字面锁内 `１` | `123`；`1 2 3`；`3`；`1` | [L1201-L1205](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1201-L1205)、[L971-L977](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L971-L977)；`fullWidthWord` 已删除 | 已证实 |
| C-02 | 数字后 ASCII `.` 保持半角 | `3` `.` `1` `4`；`0` `.` `1` `.` `4` | `3`+宿主`.`+`1`+`4`；版本号同理 | [numericDotLiteral](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1758-L1764) + `guard mapped != symbol` | 已证实（`seq_decimal` / `seq_version`） |
| C-03 | URL / 路径 / 代码字面串保持 ASCII | `www.baidu.com` 回车；`a/b_c-d?id=1` 回车 | `www.baidu.com`；`a/b_c-d?id=1` | 字面串续接与 Shift 符号直通（[L1125-L1145](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1125-L1145)） | 已证实（`literal_url` / `literal_code`） |
| C-04 | 无 Shift 的 `@` 邮箱路径 | `wang@ni` 回车 | `wang@ni` | `shouldKeepLiteral` + `containsLiteralSymbol` | 已证实（`email_after_at_noshift`） |
| C-05 | 候选上屏不二次改宽度 | `zhang` + 空格/数字/点击候选 → `.` | 候选原样 + `。`；候选内的 ASCII 不被转全角 | 所有候选出口统一到 [commit → finishCommit](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1999-L2082)；`finishCommit` 只做脚本归一（[L2104-L2111](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L2104-L2111)） | 已证实（`cand_*`；点击路径为同一函数，代码级一致） |
| C-06 | 半角模式收到全角标点会主动换 ASCII | 半角模式按 `，` / `；` / `：` | `,` / `;` / `:` | `commitHalfWidth` 分支（[L1712-L1718](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1711-L1725)） | 已证实（代码）；回放覆盖了半角模式空组合标点交还宿主（`hw_*`） |
| C-07 | 字面串内的空格 / CLI 分隔空格为 ASCII | `hello world`；终端命令片段 + 空格 | `hello world`；`git ` | [L1083-L1093](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1077-L1094)；[DurnInputController.swift](file:///Users/zhyr/work/Durn/Sources/DurnInputService/DurnInputController.swift#L1277-L1300) | 已证实（`chinese_fullwidth_characters` 现有用例 + 代码） |
| C-08 | 语音 / 录音笔 / 剪贴板上屏不做宽度转换 | 听写文本、剪贴板“上屏”、翻译“上屏” | 原文插入 | 全部走 `insertText` / `sendTextNotification`（[L587-L603](file:///Users/zhyr/work/Durn/Sources/DurnInputService/DurnInputController.swift#L586-L604)、[L371-L379](file:///Users/zhyr/work/Durn/Sources/DurnInputService/DurnInputController.swift#L370-L380)、[L1609-L1616](file:///Users/zhyr/work/Durn/Sources/DurnInputService/DurnInputController.swift#L1609-L1620)）；Android 语音 `commitText(transcript)`（[L1002-L1008](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/DurnImeService.kt#L1002-L1008)） | 已证实（代码） |
| C-09 | 手机候选上屏不做宽度转换 | 中文候选点击 | `candidate.commitText` 原样 | [DurnImeService.kt](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/DurnImeService.kt#L1449-L1462) | 已证实（代码） |
| C-10 | 手机字面串内的全角标点会还原 ASCII | `phase` + `。`；`www` + `。` | `phase.`；`www.` | [LiteralPolicy.asciiSymbol](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/LiteralPolicy.kt#L73-L95) + [调用点](file:///Users/zhyr/work/Durn/mobile/android/app/src/main/java/com/durn/mobile/ime/DurnImeService.kt#L1329-L1333) | 已证实（静态表提取） |

---

## 4. 手机端与桌面端口径差异（逐项）

| 维度 | 桌面（macOS） | Android | 判定 |
| --- | --- | --- | --- |
| 全角开关默认 | 半角（`punctuationWidth = .halfWidth`） | 半角（`chinese_punctuation` 默认 false） | 一致 |
| 数字 | 始终 ASCII | 始终 ASCII | 一致 |
| 数字后小数点 | ASCII `.`（修复后） | 符号页 `.` 位置是 `。` → `3。14` | **不一致（W-18）** |
| `,` `;` `:` `?` `!` | 无 Shift 时全角；真实 Shift 时 ASCII | 中文符号页固定 ，。？！：；可达（；需长按） | **不一致（W-01/W-19）** |
| `(` `)` | 真实 Shift → ASCII `()` | 全角 `（）` | **不一致（W-19）** |
| `"` `'` | 单引号弯引号；双引号真实 Shift → ASCII | 两者始终 ASCII | **不一致（W-16/W-19）** |
| `$` | Shift → `$`；无 Shift → `＄` | `¥` | **不一致（W-20）** |
| `%` `&` `+` `-` `*` `/` `=` | 取决于修饰键；`-`/`=`/`/` 无 Shift → 全角 | ROW1_FULL 全部 ASCII | **不一致（W-01/W-05/W-06）** |
| `\` `_` `~` `[` `]` `<` `>` | 无 Shift 时 `、` `——` `～` `【】` `《》`；Shift 时 ASCII | `\` 常驻 ASCII；其余长按 ASCII | **不一致（W-17）** |
| 字面串中的 `。` `、` 弯引号 | 不还原，原样进入组合串 | `asciiSymbol` 还原为 ASCII | **不一致（W-13）** |
| 字面锁 | 归一 `１`→`1`、`　`→`" "`，违反“直通”契约 | 无字面锁 | 桌面内部不一致（W-14） |
| 语音 / 候选 / 字面插入 | 无宽度转换 | 无宽度转换 | 一致 |

---

## 5. 关键代码路径说明（便于修复时定位）

1. **符号宽度的决策顺序**（[handle()](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L962-L1211)）：
   `归一全角→半角` → `字面锁` → `Shift+符号直通` → `Shift+字母` → `lastDirectASCII` → `字面串保持` → `标点 handlePunctuation`。
   问题在于第 3 步先于“全角表”，导致全角模式无法覆盖 Shift 符号。

2. **数字后标点的判定**（[numericDotLiteral](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1758-L1764)）：
   只判断 `symbol == "."`，且 `afterDigit` 取自“上一次上屏”，不是“当前组合串末字符”。这同时产生 W-04/W-05/W-06/W-07/W-08/W-09/W-10。

3. **上屏单一出口**（[finishCommit](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L2095-L2111)）：
   `committed = normalized`，不做宽度映射——这是 0.1.39 删除 `fullWidthWord` 后的正确结果。但 `lastCommitWasDigit` 只在这里写，其他直通出口（W-08/W-09/W-12/W-14）没有同步。

4. **全角映射表**（[L1781-L1788](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1781-L1788)）：
   与 `shiftSymbols`（[L1590-L1595](file:///Users/zhyr/work/Durn/Sources/DurnSession/InputSession.swift#L1590-L1595)）存在交集；交集部分实际永远不会执行。

5. **字面串归一**（[KeyInput.halfWidthCharacter](file:///Users/zhyr/work/Durn/Sources/DurnProtocol/KeyInput.swift#L31-L42)）：
   只处理 `U+FF01...U+FF5E` 和 `U+3000`。中文标点 `。`(U+3002)、`、`(U+3001)、弯引号(U+2018/2019/201C/201D)、`…`(U+2026) 不在范围内。

---

## 6. 修复优先级建议（本次未实施）

1. **P0**：统一“Shift 符号”与“全角表”的优先级。建议在 `handleShiftSymbol` 前增加 `usesFullWidthPunctuation` 且非字面串的判断，或把全角判定前置；同时给 `shiftSymbols` 中的标点补充全角映射。
2. **P0**：`@` 的 Shift 路径不能取中文候选；`@`/`.`/`:` 等邮箱符号应优先进入字面串（W-21）。
3. **P1**：把 `lastCommitWasDigit` 改成“当前组合串/最后上屏字符”的纯函数，或在所有直通出口统一更新；`reset()` 清零（W-08~W-12）。
4. **P1**：数字上下文的标点规则扩展到 `, - / = % $ :`；全角 `.`（U+FF0E）在数字后主动提交 ASCII `.`，不要交还宿主（W-04~W-07）。
5. **P1**：桌面字面串归一补齐 `。、‘’“”…`，与 Android `asciiSymbol` 对齐（W-13）。
6. **P2**：手机数字页增加独立 ASCII `.` 键，或对“数字后符号”走 `asciiSymbol`（W-18）。
7. **P2**：更新切换提示 / 设置说明 / 注释（W-22/W-23），并把全角标点单测改为带真实 Shift 的事件（W-24）。

---

## 7. 复现附录

### 7.1 关键回放结果（节选）

```text
seq_decimal       3 -> "3" | . -> ∅/h=0 | 1 -> "1" | 4 -> "4"
seq_thousands     1 -> "1" | , -> "，" | 0/0/0 -> "0"
seq_date_dash     2026 -> "2026" | - -> "－" | 12 -> "12"
seq_negative      - -> "－" | 5 -> "5"
seq_range         3 -> "3" | - -> "－" | 5 -> "5"
seq_equals       1 -> "1" | = -> "＝" | 1 -> "1"
seq_fullwidth_dot_after_digit   3 -> "3" | ． -> ∅/h=0
stale_shift_letter   H -> "H" | 3 -> "3" | . -> "。"
stale_shift_symbol   3 -> "3" | ! -> "!" | . -> ∅/h=0
stale_candidate      3 -> "3" | n/i -> 组合 | . -> "你."
stale_comma          3 -> "3" | , -> "，" | . -> ∅/h=0
cand_exclam_shift    zhang -> 张 | !(shift) -> "张!"
quote_double_shift   "(shift) -> "\"" ; "(shift) -> "\""
quote_single         ' -> "‘" ; ' -> "’"
sym_question_shift   ?(shift) -> "?"
sym_question_noshift ? -> "？"
sym_fw_question_shift ？(shift) -> "?"
literal_pollution_cjk_period  phase + 。 -> composition "phase。" -> return "phase。"
lock_fullwidth_digit  １ -> "1"
lock_ideographic_space 　 -> " "
email_after_at_shift  wang + @(shift) -> "网@" ; ni + space -> "你"
email_after_at_noshift wang@ni -> "wang@ni"
```

### 7.2 探针文件命名

- `sym_*`：空组合单符号，覆盖 Shift / 无 Shift / 全角输入。
- `seq_*`：数字、小数点、千分位、日期、负号、范围、百分号、货币、公式。
- `stale_*`：`lastCommitWasDigit` 陈旧状态。
- `cand_*`：候选上屏、数字选词、空格选词后接标点。
- `literal_*` / `email_*` / `at_*`：URL、邮箱、路径、代码、字面串污染。
- `lock_*`：字面锁与 U+3000 / 全角数字。
- `quote_*`：单 / 双引号交替。
- `hw_*`：半角模式对照。

### 7.3 未覆盖说明

- 面板鼠标点击候选、真实宿主失焦、IMK `insertText` 的实际插入字符无法在 `durn-replay` 中直接观察；相关结论已标为“已证实（代码）”或“推断”。
- 未运行 `swift build` / 单元测试（避免与 0.1.39 出包会话争用 `.build`）；回放使用已有二进制，未写工作树。
- iOS 端未在本次范围内（任务指定 Android Kotlin）。

---

## 8. 审计结论

- 0.1.39 已修的两个点本身成立：**字母/数字不再整体转全角**（`fullWidthWord` 删除）、**ASCII 数字后的 ASCII `.` 保持半角**。
- 但“宽度”仍不是一个统一概念，而是**三套规则并存**：全角表、Shift 符号直通、数字特例。三者的优先级和状态更新没有收敛，导致全角模式在真实键盘上大面积输出半角，且数字/日期/邮箱场景出现可复现的错误。
- 手机端的“全角”是另一套固定字符集，与桌面在引号、分号、括号、货币、数字小数点上均不一致。
- 所有问题均可由本报告第 7 节的回放命令复现；修复时应优先收敛“符号宽度决策顺序”和“数字上下文规则”，而不是继续在单个符号上加特例。
