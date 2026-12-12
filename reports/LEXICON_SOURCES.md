# Durn 默认语料来源、许可证与合规说明

> 本文件记录 `dist/durn-base.ddb` 里除 Durn 自建词库以外的数据从哪来、
> 以什么许可证被合并、以及分发时必须履行的义务。
> 清单本体见 `assets/lexicon-sources.tsv`，定位脚本见 `scripts/fetch-lexicons.sh`。

## 1. 为什么要合并这些源

PRD 要求 Durn 是「Local-first、可编程、可扩展」的输入基础设施。此前默认词库只有
`assets/durn-base.tsv` 的 574 条自建词条，覆盖不了日常全拼输入，用户必须自己导入词库
才能正常使用。按「Durn 一定有一个基础数据兜底」的要求，本轮把三个上游项目的
**默认基础词库**合并转换成 Durn 自带的默认语料：

| 上游 | 提供的数据 | 在 Durn 中的角色 |
|---|---|---|
| `iDvel/rime-ice` | `cn_dicts/{8105,base,ext,others,tencent,41448}.dict.yaml`、`en_dicts/{en,en_ext}.dict.yaml`、`cn_en.txt` | **主词库**：简体字表 + 基础/扩展词库 + 英文词库 + 中英混输 |
| `rime/squirrel`（含 rime-luna-pinyin / rime-essay / rime-prelude） | `luna_pinyin.dict.yaml`、`essay.txt`、`terra_pinyin.dict.yaml`、`custom_phrase.txt` | 读音补全 + 八股文词频 + 自定义编码；繁体/混排词条降为扩展层，保留简繁/异体对照召回 |
| `OpenCC`（TSCharacters / STCharacters） | 单字简繁属性表 `assets/han-script-map.tsv` | 编译期标注词条简/繁/混排；运行期按输出模式降权 |
| `dongyuwei/hallelujahIM` | 拼音模式的数据组成（librime + luna_pinyin + essay），以及 `dictionary/cedict.json` 中英释义 | 拼音数据同源；cedict 作为「学单词模式」横向英文扩展的可选来源 |
| `pwxcoo/chinese-xinhua` | `data/xiehouyu.json` | 歇后语完整句；自动注音，仅整串全拼精确召回 |
| `askl2025/quote-finder` | `data/hitokoto/{d,h}.json` | 文学 / 哲理名言；自动注音，仅整串全拼精确召回 |

注意 hallelujahIM 的中文候选**并不自带独立词库**：它的拼音模式直接使用 librime +
rime-luna-pinyin + rime-essay，与 Squirrel SharedSupport 里的 `luna_pinyin.dict.yaml`
和 `essay.txt` 是同一套数据。因此「合并 squirrel 与 hallelujahIM」在数据层是同源去重，
不会重复计数。它的英文词频来自 Google 1/3 million English words，中英释义来自
CC-CEDICT（`dictionary/cedict.json`）。

## 2. 转换链路

```
上游源（YAML / TXT，纯文本，约 45 MB）
   │  scripts/fetch-lexicons.sh   → vendor/lexicons/（git 忽略）
   │  assets/lexicon-sources.tsv  → 声明格式 / tier / 许可证
   ▼
tools/durn-dictc（Rust，纯 std，无第三方 crate）
   │  解析 → 去声调 → 空格拼音连写 → 自动简拼
   │  → 简繁属性标注（assets/han-script-map.tsv）→ tier 词频归一化
   │  → 按 (reading, word) 去重，高 tier / 真实词频优先 → 按 reading 排序
   ▼
dist/durn-base.ddb（DDB v1 二进制，mmap 零拷贝）
   │  + dist/durn-base.sources.json（逐源贡献与许可证，可追溯）
   ▼
Durn.app/Contents/Resources/durn-base.ddb（默认基础数据兜底）
```

上游词库文件由 `scripts/fetch-lexicons.sh` 从**本机已安装**的 rime-ice 配置目录
（默认 `~/Library/Rime`）与 Squirrel SharedSupport 复制而来；换机器重建时若两者都不存在，
需设置 `DURN_LEXICON_DIR` / `DURN_SQUIRREL_DIR` 指向有效目录，或手工备齐 `vendor/lexicons/`。
编译器会在源缺失时打印「N 个源未读取」警告并在 `durn-base.sources.json` 里把该源
记为 `rows=0`，**不会静默产出看似正常的残缺词库**。

Durn **没有**复制 librime / hallelujahIM 的引擎代码，只把公开词库数据转换为自有
DDB 格式；查询仍由 `Sources/DurnEngineC/` 的 C++17 内核完成。

## 3. 分层（tier）与词频归一化

上游词频量纲差异极大：`8105` 里「这」是 17,648,808，`ext` 里几乎全是 100，
Durn 自建词库是 0~1000。直接合并会让单字权重碾压所有短语与 Prompt。
因此按源分层，用 `ln(1+raw)/ln(1+p99)` 压缩后映射到互不重叠的频段：

| tier | 频段 | 内容 |
|---|---|---|
| 0 | 1,000,000+ | Durn 自建（Prompt / 自定义缩写 / 句子），始终优先 |
| 1 | 100,000 ~ 800,000 | 8105 字表、rime-ice base（主词库）、luna_pinyin 的简体/中性读音补全 |
| 2 | 10,000 ~ 80,000 | ext / others / en / en_ext / cn_en / 自定义编码 / essay 词频加权；luna 的繁体/混排词条 |
| 3 | 1,000 ~ 8,000 | tencent / 41448 / terra（超大词库，默认不进包） |

默认 `DURN_LEXICON_TIER=2`；`=3` 并入超大词库；`=0` 只保留 Durn 自有的 574 条。

去重时**同 tier 优先保留有真实数值词频的源**。朙月拼音大量多字词没有第三列（默认
100）、单字还混有 `90.38%` 这类百分比，不能让它把 rime-ice 的真实低频词顶掉。
luna 的繁体/混排词条在编译期降为 tier2；无真实词频的多字词写入 DDB flags `0x40`
低置信位，保留召回但不占完全匹配层。

DDB flags bit4-5 记录词条简繁属性：`0=中性`、`1=简体`、`2=繁体`、`3=混排`。
运行期引擎按当前输出模式给相反属性的词典词条降 0.05 分：简体模式压繁体/混排，
繁体模式压简体/混排；tier0 自定义词、缩写快捷码、用户注入词与个人学习记录不受影响。

`rime-freq`（essay.txt）只给**已存在的** `(word, reading)` 提升词频，不新增词条，
因为八股文文件只有「词 + 权重」、没有注音。

`rime-auto-literary` 给歇后语 / 名言自动注音，并在 DDB flags 写入 `0x80`：
C++ 引擎只接受 `reading == input` 的整串全拼精确命中，不参与短前缀、简拼、模糊音或组词。
生成脚本固定使用最低原始权重 1，且只保留 8～22 个汉字的完整条目。

## 3.1 去重审计与字符串池去重（可复核）

`durn-dictc` 在编译期把重复量与体积写进 `dist/durn-base.sources.json` 的
`dedup` / `pool` 两段，换机器重建后可直接对比，不依赖人工抽查：

| 指标 | 含义 |
|---|---|
| `dedup.entriesParsed` | 各源解析出的词条总数（去重前） |
| `dedup.duplicatesRemoved` | 按 `(reading, word)` 合并掉的跨源 / 源内重复 |
| `dedup.distinctWords` | 去重后不同词形数；与 `totalEntries` 的差额即「同词多读音」 |
| `pool.stringBytes` | 不做字符串池去重时需要写入的 word + reading + abbrev 字节数 |
| `pool.writtenBytes` | 实际写入池的字节数（同一字符串只存一份） |
| `pool.savedBytes` | 池去重节省的字节数（DDB 文件同步缩小） |

字符串池去重只共享 `(offset, length)` 指向的同一段字节，**不改变任何词条、
权重、tier 或排序**，因此不需要重跑排序质量门禁就能确认行为不变（门禁仍会跑，
用于防回归）。当前默认 tier≤2 语料的实测结果见 `dist/durn-base.sources.json`。

英文补充词库 `assets/english-extra.tsv`（人工整理，343 条）只补 Google
前 10 万纯小写词表与 CC-CEDICT 反向词条天然缺失的撇号缩写、缩写词与大小写
专有名词；加载时只填缺失键，不覆盖真实语料词频，也不写进 DDB。

## 4. 许可证与分发义务（重要）

| 源 | 许可证 | 证据 |
|---|---|---|
| iDvel/rime-ice（含 cn_dicts / en_dicts） | **GPL-3.0** | `~/Library/Rime/LICENSE` 为 GPLv3 全文；仓库 README 声明 |
| rime/squirrel、rime-luna-pinyin、rime-essay、rime-prelude | **GPL-3.0** | Squirrel.app `LICENSE.txt`；Rime 项目统一授权 |
| OpenCC TSCharacters / STCharacters（`assets/han-script-map.tsv`） | **Apache-2.0** | OpenCC 项目 LICENSE；该文件仅含单字简繁属性 |
| dongyuwei/hallelujahIM | **GPL-3.0** | README「开源协议」章节 |
| hallelujahIM `dictionary/cedict.json` | CC-CEDICT **CC BY-SA 4.0** | upstream 声明，需署名相同方式共享 |
| pwxcoo/chinese-xinhua | **MIT** | 上游 LICENSE；随包 `CHINESE-LITERARY-ATTRIBUTION.txt` |
| askl2025/quote-finder | **MIT** | 上游 LICENSE；随包 `CHINESE-LITERARY-ATTRIBUTION.txt` |
| `assets/durn-base.tsv` | Durn 自建事实数据 | 本项目 |

**把 GPL-3.0 覆盖的词库数据编译进默认包并分发，会触发 GPL 的义务**，至少包括：

1. 随包提供完整对应源码或获取方式（本项目已提供：清单 + 转换脚本 + 上游地址 + SHA256 清单）；
2. 保留上游版权与许可证声明，随包分发 GPL-3.0 全文（见 app Resources 里的
   `LEXICON-SOURCES.txt` 与 `GPL-3.0.txt`）；
3. 若 Durn 与该数据在法律上构成单一作品，整体需按 GPL-3.0 授权；
4. 使用 CC-CEDICT 派生数据还需按 CC BY-SA 4.0 署名并以相同方式共享。

这是**产品/法务决策，不是工程能替你拍板的事**。若 Durn 计划闭源或商业分发，
请先做许可证评估，或使用下面两种规避方式之一：

- `DURN_LEXICON_TIER=0 ./scripts/build-dict.sh` → 默认包只含 574 条 Durn 自建词库；
- 默认包完全不含第三方数据，让用户通过「偏好设置 → 数据管理 → 导入词库」
  或 `DURN_EXTRA_LEXICON` 自行导入自己拥有的词库（数据由用户提供，Durn 不分发）。

当前交付包按用户要求采用 `DURN_LEXICON_TIER=2`，**属于未做许可证结论的开发/评估产物**，
pkg 也是 ad-hoc 未签名包，不应直接对外分发。

## 5. 开放语料生态（用户导入）

三条通道，优先级从高到低：

1. **运行期个人词库**：偏好设置 → 数据管理 → 导入词库（JSON / CSV / Rime `dict.yaml`），
   经 `DurnInputController.injectPersonalDictionary` 注入 C++ 引擎，不改动默认 DDB；
2. **构建期追加源**：在 `assets/lexicon-sources.tsv` 末尾追加自己的条目，或设置
   `DURN_LEXICON_MANIFEST=/path/to/mine.tsv`，`build-dict.sh` 会一并编译；
3. **单文件快捷导入**：`DURN_EXTRA_LEXICON=/path/to/mydict.dict.yaml
   DURN_EXTRA_FORMAT=rime ./scripts/build-dict.sh`。

上游原始词库文件不进 git（`vendor/lexicons/` 已忽略），只提交清单、脚本与转换逻辑，
保证任何机器都能按固定来源重建同一个 `durn-base.ddb`。

偏好设置 → 数据管理 → 导入词库现已支持三种格式：JSON、CSV、**Rime `dict.yaml`**
（`Sources/DurnStorage/ImportParser.parseRime` 去声调、连写空格拼音、跳过 YAML 头与
注音符号反查行）。因此用户可以直接把 rime-ice 的 `cn_dicts/*.dict.yaml`、
Squirrel 的 `luna_pinyin.dict.yaml` 或自己维护的词库拖进设置窗口导入；导入会走
`DeploymentManager` 的版本化部署与回滚，不需要重新打包 app。

## 6. 中英释义（学单词模式）的现状与通道

PRD 要求「选中竖向 item 后横向展开该词的英文翻译释义」。这一层需要的是
**中文词 → 英文释义**数据，与拼音词库不是同一种语料：

- hallelujahIM 的 `dictionary/cedict.json`（CC-CEDICT，CC BY-SA 4.0）是合适来源，
  `scripts/fetch-lexicons.sh` 已提供 `DURN_FETCH_HALLELUJAH=1` 下载通道；
- **本轮构建环境访问 `raw.githubusercontent.com` 超时，该文件未纳入交付包**。
  引擎与候选链路不依赖它，缺失只影响横向释义覆盖度，不影响中文/英文输入。

已打通的接入口：`Sources/DurnCore/EnglishGlossary.swift` 默认构造会自动合并
`Durn.app/Contents/Resources/english-glossary.json`（字典结构
`{ "中文词": { "primary": "english", "meaning": "…", "extensions": [...] } }`）。
把自有或 CC-CEDICT 派生数据以该格式放进 Resources 即可生效；也可运行期通过
`EnglishGlossary.merge(_:)` / `loadCustom(from:)` 注入。当前内置约 20 条手工释义，
用于详情区与横向扩展的回归，不代表完整词典。

后续若要正式纳入 CC-CEDICT 派生数据，需同时满足 CC BY-SA 4.0 的署名与
相同方式共享义务，并把许可证文本一并放进 Resources。
