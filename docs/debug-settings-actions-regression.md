# Debug Session: settings-actions-regression
- **Status**: [OPEN]
- **progress_status**: collecting
- **Issue**: 重装 Durn 0.1.0 build 202611261239 后，偏好设置、繁体输出、候选数、外观、学习习惯、模糊音、AI 配置和插件页面仍未生效；需判断修复是否进入并运行于生产包，并定位残余运行时错误。
- **Evidence Source**: 生产日志 `/Users/yr.z/Library/Application Support/Durn/logs/durn.log`、统一日志、运行进程/安装包/构建产物哈希；HTTP Debug Server 待探测
- **Evidence Directory**: /tmp/durn-settings-actions-regression
- **Log File**: /tmp/durn-settings-actions-regression/trae-debug-log-settings-actions-regression.ndjson
- **Env File**: /tmp/durn-settings-actions-regression/settings-actions-regression.env

## Reproduction Steps
1. 核对当前 durn-imk 进程路径、启动时间、安装包与 dist 二进制哈希和构建标识。
2. 读取生产日志及统一日志中的菜单 action、设置写入、窗口展示和异常记录。
3. 从输入法菜单依次点击偏好设置、繁体中文、每页 7 个、三种外观、学习习惯、模糊音、AI 配置和插件页面。
4. 对比动作前后偏好值、候选数、输出脚本、菜单勾选、窗口与引擎状态。

## Hypotheses & Verification
| ID | Hypothesis | Likelihood | Effort | Evidence |
|----|------------|------------|--------|----------|
| A | 修复源码未进入正式包，或发布链路复用了旧 App | High | Low | Pending：比较源码参与编译情况、二进制符号与哈希 |
| B | 新包已安装，但旧 durn-imk 进程仍驻留 | High | Low | Pending：比较进程路径/启动时间/加载二进制与磁盘哈希 |
| C | IMK 菜单路由仍未到达 DurnMenuActions，或窗口展示失败 | High | Medium | Pending：点击时无对应 action/open settings 日志，或有错误 |
| D | 设置写入成功但引擎、会话或菜单状态未同步 | Medium | Medium | Pending：偏好值变化但 Rime/候选/UI 状态不变 |
| E | 权限、签名、架构或其他运行时异常导致动作失败 | Medium | Low | Pending：生产日志和统一日志中的错误/拒绝/崩溃 |

## Log Evidence
- 当前进程 PID 5726，可执行文件 `/Library/Input Methods/Durn.app/Contents/MacOS/Durn`，启动于 2026-11-28 07:59:45，晚于二进制构建时间 07:39:35。
- 安装版与 dist 的 SHA-256 均为 `8bcd28f09e536ed723f2c82286ad6eec369737e251f0ab0e288f81e59617abdd`，build `202611261239`，commit `e389470`。
- 安装二进制包含 `DurnIMKMenuCommandRouter`、`doCommand` 和 `imk menu action failed` 符号/字符串。
- `durn.log` 9980 行起对应当前进程；截至 10055 行只有 `settings reloaded in session`，没有任何菜单 action 或 `imk menu action failed`。
- 生产 `settings.json` 修改时间停在 2026-11-27 21:23:19，仍为 `pageSize=5`、`outputScript=simplified`、`appearanceMode=system`。
- 安装包 `--diagnose-settings` 返回 healthy=true，但只是独立进程直接调用 Router，未覆盖系统 IMK 回调；同时输出 `Using your own bundle identifier as an NSUserDefaults suite name...`。
- HTTP collector probe 成功：`http://127.0.0.1:7777/event`。
- 已加入纯观测点：menu created、controller command、router entry、router result，runId=pre-fix；未改变业务行为。
- 插桩 universal App 构建成功；用 `DURN_REUSE_APP=1 ./scripts/build-pkg.sh` 生成 `dist/Durn-0.1.0-unsigned.pkg`。不要在宿主注销重登；用户要求改用隔离 VM。
- 已校验并安装 terminal-mac 0.2.0-6 到 `~/.local/bin/terminal-mac`。首次 `up --detach` 被 Trae 文件沙箱拦截，关闭该命令沙箱后正在下载 Apple 23.8 GiB 恢复镜像；command id `kyrmepaqqv`，输出 `/Users/yr.z/Library/Application Support/Trae CN/ModularData/ai-agent/command-execution/9c01340a2dfa11d290abd8b0b5279782/output.log`。
- Apple SDK `IMKInputController.h:282-296` 明确 sender 是 infoDictionary，菜单项在 `kIMKCommandMenuItemName`；成熟实现 Fcitx/macSKK 都在控制器自身暴露 @objc 动作。Durn 当前所有 item target 却是 `DurnMenuActions.shared`，这是需在 VM 中验证的路由差异。
- Fcitx 源码注释 `Cannot use submenus directly because IMK submenus do not work as expected`，macSKK 也记录子菜单可能被 OS 忽略；因此根菜单动作和候选数/模糊音子菜单必须分别验收。
- K042 与 `--diagnose-settings` 都直接调用 Router，不覆盖系统到控制器的回调，不能作为修复证据。
- 生产 `settings.json` 与目录均属当前用户且目录可写；当前值仍为 pageSize=5/outputScript=simplified/appearanceMode=system。最近 2 小时统一日志没有 Durn error/fault/selector/settings 记录，用户与系统 DiagnosticReports 均无 Durn 崩溃报告。
- 完整单元基线 334 passed / 0 failed；K042 的三条 PASS 和 NDJSON 里的 setCandidateCount 成功均来自测试直接调用 Router，仍不是系统菜单点击证据。
- 为隔离 VM 补充本机事件日志 + HTTP 双通道观测，并在窗口 orderFront/activate 前后记录可见性；collector 改用 --remote，临时观测包使用显式新 build。不得把这些观测点留在最终生产代码。
- 发布实证：`DURN_BUILD_NUMBER` 被 release/.env 的空占位覆盖，且 common.sh 无条件继承 dist，因此首次观测构建仍显示 202611261239。已修复优先级并验证 explicit=20990102030405、fresh=新时间戳、reuse=旧号；观测包重打包为 build 20261128090300，App SHA256=6faacc1b…d99d，pkg SHA256=cbe67c65…a5ac6。
- 存储修正：生产 bundle id 同名 suite 改用 standard；save 返回 Bool、失败写统一日志且不广播，菜单和设置窗口不再假报成功。已新增写入失败回归测试，完整测试结果待收集。
- 文案：菜单/设置页标题和控件标签的括号注释已去除，同步测试期望；功能说明保留在 note/tooltip。

## Verification Conclusion
A（旧包/未编译）与 B（旧进程）被上述证据否定。C 是主方向，但需插桩后真实菜单点击区分“系统未进 doCommand”与“Router 分支失败”。D/E 尚无支持证据。独立诊断全绿不能作为实机修复证明。

## Final Evidence Gate
- **Evidence Sources**: `durn.log:9980-10055`；进程/哈希/符号命令；HTTP NDJSON 待实机回调采集
- **progress_status**: collecting
- **Hypothesis Conclusions**: A=REJECTED；B=REJECTED；C/D/E=INCONCLUSIVE
