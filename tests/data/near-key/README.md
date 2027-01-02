# 近键误击确定性语料

本目录是近键纠错评测的可复现资产。语料只固定「输入与期望」，拼音合法性、
候选、Top1/Top3、空格上屏全部由真实 `DurnNativeEngine` + `InputSession`
在默认配置下计算，不使用 mock，也不按结果筛样本。

## 文件

| 文件 | 规模 | 来源 |
|---|---:|---|
| `typos.tsv` | 10,263 条 | `tests/data/ranking-quality.tsv` 的 809 条冻结排序用例 |
| `holdout.tsv` | 91 条 | `tests/replay/cases/*.json` 的 `composition_after` + `expected_candidates` |
| `generate.py` | - | 固定集 / 留出集的确定性生成脚本 |

`typos.tsv` 的列：

```
typo  source  expected  category  position  from_end  replaced  replacement  conflict  conflict_targets
```

- `typo`：误击串；`source`：原始完整拼音；`expected`：该拼音的冻结首选词。
- `position` / `from_end`：被替换字符的位置（从 0 开始 / 距串尾距离）。
- `conflict=1`：同一个 `typo` 在本语料中对应多个 `expected`，Top1 无法同时满足，
  评测时必须单独报告，不能算作排序缺陷。

## 生成口径

与 `Sources/DurnCore/PinyinHabitCorrector.swift` 的 `nearKeyVariants` 一致：

1. 对 809 条用例的每个拼音串逐字符替换为 QWERTY **同排左 / 右邻键**；
2. 源串长度 `< 3` 的 `aa` 不生成（与既有评测口径一致），因此固定集覆盖
   808 个拼音串、10,263 条样本；
3. 同一 `(typo, source, expected, position)` 只保留一行；
4. 同一 `typo` 对应多个 `expected` 时，所有相关行标 `conflict=1` 并写入
   `conflict_targets`（当前 22 个冲突串、44 行）。

拼音合法性不写死：测试里用 `PinyinSyllables.segmentation(typo) == nil` 判定
「非法串」，只有非法串才允许近键通道触发。当前固定集为：

- 合法拼音 2,962 条（28.86%）：必须零近键误伤；
- 非法拼音 7,301 条（71.14%）：近键召回 / Top1 / Top3 / 空格上屏的评测集；
- 其中 44 行为 `conflict=1`。

留出集与固定集按 **原词 / 拼音分组隔离**：只取回放用例中拼音串、期望词都不在
809 词表中的完整拼音源（剔除 `aif` / `make` / `data` 等缩写或英文源），再生成
同一套邻键误击，并剔除已存在于固定集的 `(typo, expected)`。它不参与 P0 调参，
只做独立 sanity check；当前 91 条中合法 24、非法 67。

## 复跑

```bash
# 1. 校验语料没有被手改（不依赖引擎）
python3 tests/data/near-key/generate.py --check

# 2. 真实引擎 + 默认配置跑固定集与留出集
DURN_ARCHS=arm64 ./scripts/build-dev.sh
DURN_PROJECT_ROOT="$PWD" \
  .build/manual/bin/durn-tests-unit --filter NearKeyCorpus
```

测试会打印：

```
near-key-fixed: total=10263 legal=2962 illegal=7301 fired=... top1=... top3=... commit=... legalPolluted=0 ... lastKeyP95=...ms
near-key-holdout: ...
```

并通过以下门禁：

- 非法误击近键触发率 ≥ 99.5%；
- 非法误击 Top1 / 空格上屏 ≥ 99%，Top3 ≥ 99.5%；
- 合法拼音近键误伤 = 0；
- 末键 P95 ≤ 6ms（同设备、同构建）；
- 英文完整词 `wendy / lieu / linkin / gauge / node / lending` 与显式快捷码
  `aif / rgzn` 不出现近键候选。

## 从公开仓同步

809 条冻结用例与 81 条回放用例的权威副本在公开仓：

```bash
git clone --depth 1 https://github.com/haxitag/durn.git /tmp/durn-public
cp /tmp/durn-public/tests/data/ranking-quality.tsv \
   tests/data/ranking-quality.tsv
rsync -a --delete /tmp/durn-public/tests/replay/cases/ \
   tests/replay/cases/
```

同步后先跑 `python3 tests/data/near-key/generate.py --check`；若公开仓尚未包含
本目录的新语料，用 `python3 tests/data/near-key/generate.py` 重新生成，再跑
上面的 `NearKeyCorpus` 门禁。任何对 `ranking-quality.tsv` 或回放用例的修改都
必须先说明是「修正 ground truth」还是「更新语料口径」，不能为了通过门禁改期望。
