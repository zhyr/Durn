# Security & Privacy Report — 第一轮

- 日期：2026-11-24
- 范围：本轮新增的全部源码、脚本、打包配置
- 方法：代码审查 + 全仓库检索 + 现有集成测试证据
- 限制：未做渗透测试、未做正式许可证法律审查

## 1. 数据与网络

| 检查项 | 证据 | 结论 |
|---|---|---|
| 是否上传用户输入 | 全仓库检索 `URLSession/NWConnection/CFNetwork/http:///https://` 无命中 | 未发现网络请求 |
| 是否读取剪贴板 | 检索 `NSPasteboard` 无命中 | 未读取 |
| 是否保存 API Key | 检索 `SecItem`/密钥字段无命中 | 未涉及 |
| 是否记录按键日志 | IMK 控制器不写日志；Replay 仅在测试进程输出 | 未持久化用户输入 |
| 遥测/崩溃上报 | 无 | 无 |

## 2. IPC 安全

| 控制 | 实现 | 证据 |
|---|---|---|
| socket 文件权限 | `chmod 0600` | `IPCServer.start()` |
| 对端身份 | `getpeereid` 校验 `peerUID == getuid()` | `IPCServer.acceptLoop()` |
| 协议版本 | 不匹配返回 `protocol_mismatch` | 集成测试通过 |
| 帧大小限制 | 4 MiB，先校验长度再分配 | `IPCFraming.readFrame()` |
| 写端崩溃 | `SO_NOSIGPIPE` | `SocketIO.setNoSigPipe()` |
| 超时 | poll 超时，读写均受控 | 集成测试超时用例通过 |

缺口：同 uid 拒绝路径（伪造不同 uid 连接）没有自动化测试；socket 路径由调用方传入，未做目录权限校验。

## 3. 数据与注入

| 风险 | 现状 |
|---|---|
| SQL 注入 | 所有查询使用 `sqlite3_bind_*` 参数绑定 |
| FTS5 查询语法注入 | 用户输入用双引号包裹并转义 `"`；仍可能触发 FTS 语法错误，但不会拼接 SQL |
| 导入文件解析 | JSON 使用 `Codable` 严格类型；CSV 按行解析并校验必填/范围；YAML 未实现 |
| 路径穿越 | 数据路径固定为 `~/Library/Application Support/Durn`；导入路径由命令行显式传入 |
| 资源耗尽 | IPC 帧有 4 MiB 上限；导入文件无大小/行数上限（**缺口**） |
| 数据库损坏 | 打开与 `integrity_check` 均有失败处理；损坏 staging 不会激活 |

## 4. Agent / 高级动作

- `CandidateValidator` 要求 `invokeAgent` 类动作必须 `requires_confirmation = true`。
- `ActionDispatcher` 对 `invokeAgent` 在未确认时抛 `requiresConfirmation`，不会执行。
- 当前没有真实 Agent/LLM Provider，未引入远程内容注入面。

## 5. 打包与分发

| 项 | 现状 | 风险 |
|---|---|---|
| App 签名 | ad-hoc | 不满足 Gatekeeper/分发信任 |
| 公证 | 未做 | 用户首次打开可能被拦截 |
| pkg 签名 | 未签名 | 安装器显示未验证开发者 |
| 依赖 | 未在仓库内分发第三方二进制；librime 仅运行时探测、未链接分发 | 许可证风险低，但正式分发前仍需核对 librime/Rime 资源许可证 |
| 权限 | Info.plist 未申请额外隐私权限 | 低 |

## 6. 剩余风险（按严重度）

| 级别 | 风险 | 最小必要操作 |
|---|---|---|
| P1 | ad-hoc 签名无法用于正式分发 | 使用 Developer ID 签名 app 与 pkg，并公证 |
| P2 | 同 uid IPC 拒绝未测试 | 增加以不同 uid 运行的负向集成测试 |
| P2 | 导入文件无大小限制 | 增加文件大小/行数上限与错误计数 |
| P2 | 数据本地明文 | 评估 FileVault 依赖或后续阶段加密方案 |
| P3 | 无审计日志 | 设计不含输入内容的操作审计（部署、回滚、Agent 动作） |

## 7. 结论

当前实现没有发现网络外传、剪贴板读取、密钥存储或绕过 Agent 确认的路径。
但“未发现”不等于“已通过安全验收”：同 uid 负向测试、导入资源限制、正式签名与许可证审查仍未完成。
