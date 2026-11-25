# Release Readiness — 第二轮

- 日期：2026-11-24
- 本轮更新（2026-11-25，第九轮后）：交付 plist 降级为传统单模式（`com.durn.ime`）；正式 pkg 安装仍 FAIL（`NOT_FOUND com.durn.ime`）；已按单一变量把 postinstall 中的 TIS 注册/启用/选中全部移除，重出 pkg，等待用户复验。
- 版本：0.1.0（工程骨架，非正式发布）
- 结论：**逻辑链路与 Rime 会话已具备可复现证据；K-001 正在检验最后一个未拆分差异（postinstall 的 TIS 抢跑）**：现代形态与形态降级后的正式 pkg 均 FAIL；历史数据中「被接受的格全部来自无 scripts 的变体 pkg、正式 pkg 的格全部被拒」，故已把 postinstall 中全部 TIS 注册/启用/选中及 cfprefsd/imklaunchagent 重启移除，只保留清理与日志（退出码恒 0）。PASS 才把 postinstall 记为根因；真实安装结果待用户执行 `sudo ./scripts/install-dev.sh` → 注销重登 → `--verify`；Phase 0 未通过。

## A. 实际完成情况

### 已完成模块

- `DurnProtocol`：Candidate V1.0、IPC 信封、按键/重放模型、Schema 校验。
- `DurnRimeC`：官方 1.8.5 `rime_api.h` + dlopen 稳定 C 边界。
- `DurnEngines`：内置全拼、英文补全、**真实 librime 会话**（版本校验 + 增量喂键 + 兜底）。
- `DurnCore`：候选合并/排序、Intent 匹配、Action 分发、候选详情。
- `DurnSession`：组合文本、候选选择、上屏、Tab 详情、Option+Space 中英切换、重复提交防护、过期结果过滤。
- `DurnStorage`：SQLite/FTS5、导入、快照、部署/回滚。
- `DurnIPC`：UDS 服务端/客户端、超时、协议校验、同 uid。
- `DurnInputService` / `DurnIMK`：输入法控制器、竖向候选 + 横向详情面板、可映射按键层。
- `DurnCoreService` / `DurnDataCLI` / `DurnReplayCLI`。
- 构建、测试、重放、bench、app/zip/pkg/install 脚本。

### 部分完成

- 个人词库、Prompt、Settings（数据层完成，UI 缺失）。
- 真实 GUI：面板与详情代码完成，系统启用与显示验证待人工。
- 多应用兼容（代码就绪，未回归）。

### 未完成

- 词库/Prompt/Settings 管理界面。
- 语音/AI/Agent/同步（后续阶段，按 PRD 不提前实现）。
- 卸载/升级自动化、正式签名与公证。
- 真实应用焦点/多应用回归（K-001）。

## B. 工程质量

| 项 | 结果 |
|---|---|
| 构建 | 8 Swift 库模块 + 1 C 模块 + 4 可执行文件成功 |
| 单元测试 | **47 / 47 通过**（0.607s） |
| 集成测试 | 4 / 4 通过（1.261s） |
| 仿真重放 | 8 / 8 用例、49 事件通过（P50 0.331ms，P95 0.606ms） |
| Rime 会话 | `nihao→你好`、`zhongguo→中国`，空格上屏 `你好` |
| 性能 | 兜底会话 11 字符 P95 6.011ms；Rime 会话 P95 17.650ms；候选查询 P95 0.694ms |
| 多应用兼容 | 未执行（BLOCKED，需用户启用） |
| 系统识别检查（2026-11-25） | 正式 pkg + 传统单模式（`com.durn.ime`）仍 `NOT_FOUND`（登录晚于安装 55 秒）；历史汇总显示正式 pkg 的格全部被拒、无 scripts 变体的格可被接受 → 已移除 postinstall 的全部 TIS 操作，待复验判定 |
| IMK 启动 | 可执行文件存活 3s，`controller=DurnInputController`，IMKServer 创建成功 |
| 稳定性 | 重复提交/过期结果防护；导入/部署失败不触碰 active |
| 安全 | 无网络/剪贴板/密钥；IPC 0600 + 同 uid；ad-hoc 签名 |

## C. 修改收益

| 问题 | 修改 | 证据 | 决定 |
|---|---|---|---|
| IMK 控制器被链接器丢弃（54,640B 二进制） | 入口显式引用控制器 | 二进制 1,156,480B；`nm` 控制器符号 6、Rime 符号 1 | 保留 |
| Rime 会话无法创建 | C 边界补 `RimeInitialize` | `create_session` 由 0 → 有效；`nihao→你好` | 保留 |
| Rime 重入成本高 | `InputSession.reset()` 调用引擎 reset | bench P50 76.853ms → 15.854ms | 保留 |
| 候选详情无法输出 | `SessionOutput.detail` + 面板详情条 | `tab_toggles_horizontal_candidate_detail` | 保留 |
| 无中英切换 | Option+Space + `KeyEventMapper` | 2 项单元测试；映射覆盖 11 个特殊键 | 保留 |
| 提交后状态不一致（上轮） | `finishCommit` 先置 idle | 单元回归通过 | 保留 |
| 回滚可能选中安全备份（上轮） | 过滤 `-pre-rollback/-pre-restore` | 集成回滚通过 | 保留 |
| 系统输入法列表看不到 Durn | 删除与 mode ID 重复的顶层 `TISInputSourceID`（保留，非根因） | 删键后用户复验仍失败；对照组证明 TIS 探针会误报 | 保留（无害） |
| 安装脚本误报 + 不识别登录时机 | 去掉 TIS 探针判定；加安装时间戳 vs `kern.boottime`；新增 `--verify`；清理重复 LS 记录 | 对照组（Squirrel 改 ID）同样 `NOT_FOUND`；当前安装晚于登录 3 分钟 | 保留 |

## D. 剩余风险

- 修复后的传统单模式 bundle 尚未经过任何一次登录扫描，可见性没有确定结论（K-001）；真实应用中的核心交互仍未被人工验证（K-001/K-006）。
- 未在多个应用验证 marked text/焦点/面板定位（K-006）。
- Rime 仅支持本机 1.8.5 与 `rime_ice`；版本或方案变化会回退全拼（K-016）。
- 沙箱内 Rime 用户库不可写，用户词频不持久化（K-015）；真实 app 待确认。
- 词库/Prompt/Settings 管理 UI 缺失。
- 分发无正式签名/公证，Gatekeeper 会拦截。
- FTS5 中文子串检索限制；导入无资源上限。

## E. 发布验收清单（PRD 第 24 节）

| 验收项 | 状态 | 证据 / 缺口 |
|---|---|---|
| macOS 输入法正常安装、启用和切换 | ⚠️ | 正式 pkg（传统单模式）仍 FAIL；已移除 postinstall 的全部 TIS 操作并重出 pkg，待用户「`sudo install-dev.sh` → 注销重登 → `--verify`」判定（K-001/§21） |
| 中文全拼输入正常 | ✅（引擎层） | Rime 真实会话 `nihao→你好`；兜底 replay 通过；真实 IMK 待人工 |
| 英文输入正常 | ✅ | replay `english_completion`、`mode_switch` |
| 个人词库可管理 | ⚠️ | 数据层/召回通过；无 UI |
| 自定义缩写可使用 | ✅ | replay `chinese_abbreviation` |
| 常用短语可召回 | ⚠️ | 数据层通过；无 UI 与独立用例 |
| 竖向候选列表正常 | ⚠️ | 代码完成；真实显示待人工 |
| 横向候选详情正常 | ⚠️ | 已实现 + 单元测试；真实显示待人工 |
| 键盘操作完整 | ⚠️ | 组合/选择/取消/上屏/Tab/中英切换有测试；真实应用待人工 |
| 鼠标操作完整 | ⚠️ | 行点击代码存在；未真实验证 |
| Candidate Object 通过 Schema 校验 | ✅ | 单元测试 + 全链路校验 |
| 词库导入和部署正常 | ✅ | 单元 + 集成 |
| 部署失败可回滚 | ✅ | 集成回滚与失败保护 |
| Core Service 异常不影响基础输入 | ✅（架构） | IMK 主链路不依赖 IPC；缺故障注入 |
| 输入焦点切换和组合文本正常 | ❌ | 未验证（K-001/K-006） |
| 多应用回归测试通过 | ❌ | 未执行（K-001/K-006） |
| 无未解决 P0/P1 输入稳定性缺陷 | ⚠️ | 自动化范围内无；真实环境未知 |
| 隐私和权限策略通过审查 | ⚠️ | 初步审查；无正式审查与同 uid 负向测试 |
| 安装、卸载、升级和恢复测试 | ❌ | 仅安装脚本；无卸载/升级验证 |

图例：✅ 有可复现证据；⚠️ 部分完成；❌ 未完成/未验证。

## 发布产物（本机，本轮重建）

| 产物 | 路径 | 事实 |
|---|---|---|
| App | `dist/Durn.app` | 2.0M（含 `Resources/Durn.png` 850KB），主二进制 1,188,064B，ad-hoc 签名，`codesign --verify --strict` 通过；plist 为传统单模式，`CFBundleIdentifier=com.durn.ime` |
| PKG | `dist/Durn-0.1.0-unsigned.pkg` | 1,205,008B，SHA256 `8773a6b6c752c824f95c37803883de01d871287ca967e15104208974150d0b79`；未签名；安装到 `/Library/Input Methods`，`postinstall` 仅清理与日志（无 TIS 调用、退出码恒 0），`RequireLogout`；组件标识 `com.durn.ime.pkg` |

## 下一项最有价值的任务

1. 用户执行 `sudo ./scripts/install-dev.sh` → 注销重登 → `./scripts/install-dev.sh --verify`，验证传统单模式是否被接受（K-001/K-018）。
2. PASS 后按 E 节清单做 TextEdit/Safari 双应用回归，重点看焦点、marked text、面板定位、Option+Space、连续上屏去重。
3. 用真实 app 检查 `~/Library/Rime/rime_ice.userdb` 可写性与用户词频持久化（K-015）。
4. 补词库/Prompt/Settings 管理 UI 与卸载脚本。
