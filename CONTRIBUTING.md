# 贡献指南（CONTRIBUTING）

感谢你愿意为启椟 Durn 贡献。欢迎修 Bug、加功能、改文档、移植平台、补词库、写插件、做测试，也欢迎先试用再留下一手反馈。

## 如何构建

环境：macOS 12+，Xcode / Command Line Tools（Swift 5.7+）。产物为 universal binary（arm64 + x86_64）。

```bash
./scripts/build-dev.sh     # 开发构建：库模块 + 可执行文件
./scripts/test-all.sh      # 全量验证（构建 + 单元 + 集成 + 重放）
./scripts/build-app.sh     # 组装 Durn.app（ad-hoc 签名）
./scripts/install-dev.sh   # 安装到当前用户的输入法目录（装后需注销重登）
```

单项：

```bash
./scripts/test-unit.sh           # 单元测试（可加 --filter）
./scripts/test-integration.sh    # 部署/回滚 + IPC + core service
./scripts/test-replay.sh         # 仿真输入重放
./scripts/bench.sh 200           # 性能基准 → dist/bench-report.json
./scripts/test-resources.sh 40   # 资源占用与每键延迟 → dist/resource-report.json
```

> 构建与测试走 `scripts/` 下由 `swiftc` 驱动的路径；`swift build` / `swift test` 未在本项目验证。

官方试用请安装 [v0.1.45 签名公证包](https://github.com/haxitag/durn/releases/download/v0.1.45/Durn-0.1.45-notarized.pkg)。公开脚本产出的是本机验证用的 ad-hoc / 未签名包。

## 如何提 issue / PR

维护者时间有限，**能附带修复 PR 的问题会被优先处理**。只描述问题也欢迎提交。

1. 试用后的候选或上屏差异：用 [试用反馈](https://github.com/haxitag/durn/issues/new?template=trial-feedback.yml)，填输入串、实际候选、期望候选、版本、系统即可。
2. 可复现缺陷：用 [Bug 报告](https://github.com/haxitag/durn/issues/new?template=bug-report.yml)，写版本、系统、复现步骤、期望与实际。
3. 使用问题和想法：发到 [Discussions](https://github.com/haxitag/durn/discussions)，或到 [社区页](https://haxitag.com/community/durn)。
4. 空白 issue 已关闭，请走上述模板。
5. 不要在 issue 或日志里粘贴完整的私人输入内容；诊断只保留操作、版本与状态。

提交 PR 时：

1. 本地跑通 `./scripts/test-all.sh`（至少不新增失败项）。
2. 若改动候选窗、引擎、会话、存储等核心路径，补充或更新对应测试（`tests/Unit`、`tests/Integration`、`tests/replay/cases`）。
3. 若引入性能敏感改动，附 `./scripts/bench.sh` / `./scripts/test-resources.sh` 的前后数据。
4. PR 描述说明：改了什么、为什么、如何验证、是否有破坏性变更。
5. 保持 commit 粒度清晰；无需强制单一 commit 或 rebase。

## 代码风格

- 平台无关核心（`DurnEngineC`、`DurnSession`、`DurnCore`、`DurnProtocol`、`DurnStorage`）应保持可移植，避免引入 macOS 专属 API；macOS 专属逻辑放 `DurnInputService` / `DurnIMK`。
- 本地优先：基础输入不得依赖网络；任何联网能力（AI、同步）必须由用户显式配置或触发。
- 不记录用户输入内容到日志；诊断只记数量与状态。
- 公开使用说明见 `docs/`，词库来源见 [reports/LEXICON_SOURCES.md](reports/LEXICON_SOURCES.md)。

## 许可与署名

提交代码即表示你同意将你的贡献以 **GPL-3.0** 授权并入本仓库（与项目整体许可证一致）。请不要提交你无权以 GPL-3.0 授权的代码或数据。新增第三方代码或数据时，必须在 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) 中登记来源与许可证。

## 名称、Logo 与商标例外

「启椟」「Durn」名称、Logo、图标为哈希泰格的品牌资产，**不随 GPL-3.0 授权**。GPL-3.0 覆盖源码、二进制和衍生代码，不覆盖名称与 Logo。衍生或移植版本请使用自有名称与标识，并注明「基于启椟 Durn 源代码修改」。详见 [LICENSE](LICENSE) 的「商标与品牌例外」。

## 跨平台移植

鼓励把 Durn 移植到 Linux（IBus/Fcitx）、Windows（TSF）、移动端。移植请：

- 使用自有名称与标识，遵守商标例外。
- 优先复用平台无关核心模块，并把对核心的通用改进回传主仓。
- 达到可用后可申请并入主仓的对应平台目录。

## 行为准则

请保持专业、友善、尊重不同观点。完整规则见 [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)，维护者保留关闭违反善意的 issue / PR 的权利。
