# Durn / 启椟

本地优先的 macOS 个性化输入法。本仓库是第一阶段的工程骨架与可验证实现，包含：

- InputMethodKit 输入法目标（`Durn.app`）
- 输入会话状态机（组合文本、候选、选择、上屏、横向详情、中英切换、重复提交防护）
- 内置中文全拼引擎、英文补全引擎与真实 librime 1.8.5 会话（不可用时回退全拼）
- 统一 Candidate Object 协议与 JSON Schema 校验
- SQLite + FTS5 数据层、导入、事务式部署与回滚
- Unix Domain Socket IPC、Core Service、Data CLI
- 仿真输入日志重放框架（Input Replay）
- 开发构建、单元测试、集成测试、打包与安装脚本

产品与技术设计见 `docs/启椟 durn 产品技术设计.md`，工程规范见 `docs/Agent.md`。
本轮实际构建/测试结果与阻塞点见 `reports/`。

## 开源与许可

启椟 Durn 以 **GPL-3.0** 开源，欢迎社区按自己的需求扩展、移植（Linux / Windows / 移动端）与贡献。
「启椟」「Durn」名称与 Logo 为品牌资产，不随代码授权，详见 [LICENSE](LICENSE) 的「商标与品牌例外」。

- 开源方案：[`docs/开源方案.md`](docs/开源方案.md)
- 贡献指南：[`CONTRIBUTING.md`](CONTRIBUTING.md)（维护者精力有限，**PR 优先**）
- 第三方代码与数据许可证：[`THIRD_PARTY_LICENSES`](THIRD_PARTY_LICENSES)、[`reports/LEXICON_SOURCES.md`](reports/LEXICON_SOURCES.md)

## 环境要求（当前已验证环境）

- macOS 26.7.3 (arm64 / Apple Silicon)，Xcode 自带 Swift 6.4.2 工具链（当前主验证机）
- macOS 12.7.6 (x86_64 / Intel) + Command Line Tools（历史验证环境）
- **产物默认 universal binary（arm64 + x86_64）**，两类机器都原生运行；
  缺 arm64 slice 会在 Apple Silicon 上触发 Rosetta「需要更新 App」告警，见 K-025。
  本地调试可用 `DURN_ARCHS="$(uname -m)"` 只编单架构加速，`test-all.sh` 第 6 步
  会用 `scripts/verify-universal.sh` 拦下任何单架构产物。

> 构建与测试统一走 `scripts/` 下由 `swiftc` 驱动的路径（含 C/C++ 静态库、按架构
> 分别编译再 `lipo -create` 合并），`swift build` / `swift test` 在本项目未做验证；
> `Package.swift` 仅保留给具备完整 SwiftPM 环境的场景。

## 快速开始

```bash
# 1. 开发构建（库模块 + 4 个可执行文件）
./scripts/build-dev.sh

# 2. 全量验证（构建 + 单元 + 集成 + 重放）
./scripts/test-all.sh

# 3. 组装 Durn.app（ad-hoc 签名）
./scripts/build-app.sh

# 4. 安装到当前用户的输入法目录
./scripts/install-dev.sh
```

系统输入源列表在**登录时**构建，因此安装后必须注销重登（或重启），再用验证子命令获得确定结论：

```bash
./scripts/install-dev.sh --verify
```

- `--verify` 输出 `PASS`：到「系统设置 → 键盘 → 输入法 → 编辑」添加「简体中文 → 启椟 Durn」。
- 输出 `INCONCLUSIVE`：说明本次登录早于安装，先注销重登再验证。
- 输出 `FAIL`：把整段输出反馈给开发者。

注意：`TISRegisterInputSource` 返回 0 并不代表成功，安装脚本不再用它判定成败。

添加后在文本框中输入 `nihao`，确认候选面板与上屏。首次加载时系统可能要求确认，按提示操作即可。

## 验证命令

```bash
./scripts/test-unit.sh           # 单元测试（可加 --filter）
./scripts/test-integration.sh    # 部署/回滚 + UDS + 真实 core service 子进程
./scripts/test-replay.sh         # 8 个仿真输入用例
./scripts/bench.sh 200           # 性能基准，写入 dist/bench-report.json
```

## 打包

```bash
./scripts/package.sh    # dist/Durn-<version>-macos-universal.zip + .sha256（未签名）
./scripts/build-pkg.sh  # dist/Durn-<version>-unsigned.pkg（未签名）
```

上述脚本产出未签名包；**官方签名并公证的发布包请从官方社区页获取**，见下方「官方版本与安全保障」。

## 官方版本与安全保障

输入法运行在系统高权限位置（可截获按键），请仅安装**官方签名版本**：

- **官方下载**：<https://haxitag.com/community/post/durn-mx88jxyx>
- 官方版本由哈希泰格 Developer ID 签名并经 Apple 公证；macOS Gatekeeper 会拦截未签名 / 未公证的包。
- 官方版本仅通过官方更新通道（appcast）接收更新。**没有走官方统一更新通道的构建，即不是官方认可版本，不受安全与可靠性保障。**
- 任何其它来源、未签名的版本，即使名称为「启椟 Durn」，也不是官方版本，请勿安装。
- 可复现构建：构建脚本见 `scripts/build-pkg.sh`，产物校验见 `dist/*.sha256` 与 `dist/SHA256SUMS-<version>.txt`。
- 隐私：基础输入不联网、不记录输入内容；AI 仅调用你自行配置的模型。详见 `docs/AI候选语料优化隐私说明.md`。

## 目录结构

```text
Sources/
  DurnProtocol/        候选协议、IPC 信封、按键/重放模型、Schema 校验
  DurnRimeC/           官方 rime_api.h 的稳定 C 边界（dlopen + 版本校验）
  DurnEngines/         引擎协议、全拼引擎、英文引擎、Rime 会话
  DurnCore/            候选提供者、合并排序、Intent 匹配、Action 分发
  DurnSession/         输入会话状态机（IMK 与 Replay 共用）
  DurnStorage/         SQLite/FTS5、仓储、导入、部署/回滚
  DurnIPC/             UDS 帧协议、客户端、服务端
  DurnRuntime/         组合根（存储 → Core 适配）
  DurnInputService/    InputMethodKit 控制器、候选面板、按键映射
  DurnIMK/             输入法可执行入口
  DurnCoreService/     Core Service 进程
  DurnDataCLI/         数据导入/部署命令行
  DurnReplayCLI/       重放与性能基准
vendor/rime/           librime 1.8.5 官方 rime_api.h
packaging/             Info.plist
scripts/               构建、测试、打包、安装
tests/Unit|Integration 测试与最小测试运行器
tests/replay/cases/    仿真输入用例
reports/               评估、追踪矩阵、测试与发布报告
```

## 第三方组件与许可

完整清单见 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) 与 [reports/LEXICON_SOURCES.md](reports/LEXICON_SOURCES.md)。要点：

- **Socorin**（https://github.com/NguyenDuyKy/socorin，Apache-2.0）：截图选区 overlay、标注工具与历史栈、录屏启动 / 停止语义参考了其 `src/windows/Overlay.tsx`、`src-tauri/src/capture.rs`、`src/editor/Shapes.tsx`、`src/editor/useHistory.ts`、`src-tauri/src/record.rs`。
- Durn 用 Swift / AppKit / CoreGraphics 重写为**单进程**实现：不内置 WebView、Tauri、Rust 运行时或独立 helper 进程；保留区域 / 全屏截图、九种标注（矩形、椭圆、直线、箭头、文字、高亮、画笔、编号、打码）与撤销 / 重做、区域 / 全屏录屏（含麦克风开关、停止、取消）。
- 与参考实现的差异：移除了上传 / 分享、自动更新、在线域名与账户体系；截图翻译只保留系统翻译与 LLM 两条后端；录屏使用 macOS 自带 `screencapture`，麦克风设备切换仍由系统输入设备决定。
- 安装包随附完整 Apache-2.0 许可证与 NOTICE（`Durn.app/Contents/Resources/SOCORIN-LICENSE.txt`、`SOCORIN-NOTICE.txt`），源码见 `vendor/socorin`。上述标注不表示 Socorin 作者对 Durn 的官方背书。

## 当前明确未完成 / 阻塞

- **输入法人工启用**：系统输入源列表在登录时构建，必须在安装后注销重登，再用 `./scripts/install-dev.sh --verify` 判定；在系统设置中添加输入源仍需人工。
- **真实多应用兼容性**：需要在 TextEdit、Safari、Xcode 等应用中人工回归。
- **Rime 版本绑定**：仅支持本机 Squirrel 自带的 librime 1.8.5；其他版本会拒绝会话并回退全拼。
- **个人词库/Prompt/Settings UI**：数据层与命令行已具备，管理界面未实现。
- **FTS5 中文分词**：`unicode61` 把连续中文片段当作单个 token，中文子串检索受限。
- **分发签名**：公开构建脚本只产出 ad-hoc / 未签名包；官方签名并公证的发布包由哈希泰格单独签名后从官方社区页分发（见「官方版本与安全保障」），签名私钥不进仓库。

详细证据与影响见 `reports/KNOWN_ISSUES.md` 与 `reports/RELEASE_READINESS.md`。
