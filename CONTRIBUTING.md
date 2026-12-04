# 贡献指南（CONTRIBUTING）

感谢你愿意为启椟 Durn 贡献。本项目以社区共享为立意，欢迎各种形式的贡献：修 Bug、加功能、改文档、移植平台、补词库、写插件、做测试。

## 维护者精力有限：PR 优先

维护者时间有限，**能附带修复 PR 的问题会被优先处理**。如果你只描述问题，也欢迎提交 issue，但请尽量提供复现步骤、环境信息和日志，以便社区（或维护者）协助定位。

## 许可与署名

提交代码即表示你同意将你的贡献以 **GPL-3.0** 授权并入本仓库（与项目整体许可证一致）。请不要提交你无权以 GPL-3.0 授权的代码或数据。新增第三方代码或数据时，必须在 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) 中登记来源与许可证。

## 名称与品牌

「启椟」「Durn」名称、Logo、图标为哈希泰格的品牌资产，不随代码授权。衍生或移植版本请使用自有名称与标识，并注明「基于启椟 Durn 源代码修改」。详见 [LICENSE](LICENSE) 的「商标与品牌例外」。

## 本地构建与验证

环境：macOS 12+，Xcode / Command Line Tools（Swift 5.7+）。产物为 universal binary（arm64 + x86_64）。

```bash
./scripts/build-dev.sh     # 开发构建：库模块 + 可执行文件
./scripts/test-all.sh      # 全量验证（22 项门禁，含单测/集成/重放/性能/资源）
./scripts/build-app.sh     # 组装 Durn.app（ad-hoc 签名）
./scripts/install-dev.sh   # 安装到当前用户的输入法目录（装后需注销重登）
```

单项：

```bash
./scripts/test-unit.sh           # 单元测试（可加 --filter）
./scripts/test-integration.sh    # 部署/回滚 + IPC + core service
./scripts/test-replay.sh         # 仿真输入重放（20 个用例）
./scripts/bench.sh 200           # 性能基准 → dist/bench-report.json
./scripts/test-resources.sh 40   # 资源占用与每键延迟 → dist/resource-report.json
```

> 构建与测试走 `scripts/` 下由 `swiftc` 驱动的路径；`swift build` / `swift test` 未在本项目验证。

## 提交 PR 的要求

1. 本地跑通 `./scripts/test-all.sh`（至少不新增失败项）。
2. 若改动候选窗、引擎、会话、存储等核心路径，补充或更新对应测试（`tests/Unit`、`tests/Integration`、`tests/replay/cases`）。
3. 若引入性能敏感改动，附 `./scripts/bench.sh` / `./scripts/test-resources.sh` 的前后对比数据。
4. PR 描述说明：改了什么、为什么、如何验证、是否有破坏性变更。
5. 保持 commit 粒度清晰；无需强制单一 commit 或 rebase。

## 代码与工程约定

- 平台无关核心（`DurnEngineC`、`DurnSession`、`DurnCore`、`DurnProtocol`、`DurnStorage`）应保持可移植，避免引入 macOS 专属 API；macOS 专属逻辑放 `DurnInputService` / `DurnIMK`。
- 本地优先：基础输入不得依赖网络；任何联网能力（AI、同步）必须由用户显式配置或触发。
- 不记录用户输入内容到日志；诊断只记数量与状态。
- 工程规范见 [docs/Agent.md](docs/Agent.md)，产品与技术设计见 [docs/启椟 durn 产品技术设计.md](docs/启椟%20durn%20产品技术设计.md)。

## 跨平台移植

鼓励把 Durn 移植到 Linux（IBus/Fcitx）、Windows（TSF）、移动端。移植请：
- 使用自有名称与标识，遵守商标例外。
- 优先复用平台无关核心模块，并把对核心的通用改进回传主仓。
- 达到可用后可申请并入主仓的对应平台目录。

## 行为准则

请保持专业、友善、尊重不同观点。完整规则见 [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)，维护者保留关闭违反善意的 issue / PR 的权利。
