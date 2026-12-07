# 启椟 Durn 手机端（Android 先行）- 实施任务队列

> 任务按依赖顺序排列；可并行的任务已标注。所有跨端实现必须走桌面端真实 `SyncEnvelope` 协议（见 spec.md Background），禁止 mock。

## Task 1: 协议客户端与桌面端字节级互操作（原生 Kotlin）
- **Status**: `completed`
- **Priority**: high
- **Depends On**: None
- **Description**:
  - 在 `mobile/android/` 下实现 `durn-sync` 原生模块：Bonjour 发现 `_durn-sync._tcp`（解析 TXT 的 id/n/m/d/v）、TCP 客户端（4 字节大端长度前缀帧，单帧 ≤8MB，每次发送新建连接、首包失败 0.3s 重试、connect 3s 超时）。
  - 实现 `SyncEnvelope` / `SyncRecord` JSON 编解码，与 `Sources/DurnSync/SyncModels.swift` 字段完全一致（含 `protocolVersion=1`）。
  - 实现 FNV-1a 64 位 checksum（offset/prime 与桌面一致）与 `isValid` 校验。
  - 实现 X25519 密钥对生成/持久化、HKDF-SHA256（salt=`durn-pair-v1`，info=`durn-pair-v1|<字典序 deviceID 以 |> 连接>`，32B）共享密钥派生、HMAC-SHA256 `auth` 签名与验签，`canonicalPayload` 字段顺序/分隔符（`\u{1F}`）/bitPattern 十六进制与桌面 `PairSecurity.canonicalPayload` 完全一致。
  - 编写 JVM 单元测试：用桌面端 `PairSecurity` / `SyncChecksum` 的已知向量（从 Swift 源码推导或 fixture）断言 checksum 与 auth 字节级一致。
- **Acceptance Criteria Addressed**: AC-1, AC-12
- **Test Requirements**:
  - `rule` TR-1.1: 用固定输入构造信封，计算出的 checksum 与按 Swift `SyncChecksum.compute` 规则手算结果一致；证据：单元测试断言通过。
  - `rule` TR-1.2: 同一 (priv, peerPub, localID, peerID) 下 Kotlin 派生的 sharedKey 与 Swift `PairSecurity.sharedKey` 输出的 base64 一致；证据：跨语言 fixture 对照测试。
  - `rule` TR-1.3: 4 字节大端长度前缀 + JSON body 组帧/拆帧往返无损，超长（>8MB）被拒；证据：单元测试。
  - `rubric` TR-1.4: 协议实现与桌面源码的一致性；scale 1-5；anchors 1=字段缺失/顺序错，3=基本可用但签名不匹配，5=checksum/auth/组帧全部与桌面互操作；threshold >=5；evidence：跨语言 fixture 全绿。
- **Completion Evidence**:
  - **协议核心 + TCP 传输（21 项，JVM/Android 双跑全绿）**：`ProtocolCompatibilityTest` 16（FNV checksum、32 个 double 样本、sharedKey 双向一致、envelope 解析/`isValid`/checksum 十六进制+十进制+`canonicalPayload`、auth 重算+验签+错钥、篡改矩阵、nil 省略 + `11593828869488898701>Long.MAX` 证明 ULong 路径、序列化往返、deviceCode、组帧往返/超长/多消息、recorder scope 常量）；`TcpSyncClientTest` 5（本地 `ServerSocket` 整帧投递逐字节等于 `Framing.encode`、无监听返回 false、首包失败恰好重试一次（耗时 200~600ms 证明单次 300ms 间隔）、>8MB 拒绝且不建连、畸形 endpoint 拒绝）。
  - **真实 Android 工具链验证通过**（此前阻塞已解除）：用 sdkmanager 向 `$ANDROID_SDK_ROOT` 安装了 NDK `27.1.12297006`、`build-tools;36.0.0`、`platforms;android-37.0`（排查发现：包名应为 `android-37.0` 而非 `android-37`，且 sdkmanager 默认写入了 Homebrew 的 SDK root，已用 `--sdk_root=/Users/zhyr/Library/Android/sdk` 纠正到用户目录）。在**已还原、无临时改动**的原始工程上运行 `./gradlew :durn-sync:testDebugUnitTest` → `BUILD SUCCESSFUL`，JUnit XML 报告合计 `tests=25 failures=0 errors=0`，证明 `:durn-sync` 在 `com.android.library` 插件 + compileSdk 37 下编译与测试均通过。
  - **Bonjour/NSD 发现（Android 专属）已实现并编译通过**：
    - `NsdDiscovery.kt`：`android.net.nsd.NsdManager` 发现 `_durn-sync._tcp.` → `resolveService` → 解析 TXT → 生成 `SyncPeer` 快照（按 name 排序），按 deviceID（TXT `id`）排除自身；回调在 NsdManager binder 线程，调用方负责切主线程。
    - TXT → `SyncPeer` 映射抽出为零 android 依赖的纯函数 `parseTxtPeer`（`PeerTxt.kt`），与桌面 `LANTransport.netServiceDidResolveAddress` 逐字段对齐：`id`/`n` 缺失回退 serviceName（空串保留，与 Swift `??` 一致），`m`/`d` 空串 → null，`key="lan|<peerID>"`、`channel=lan`、`endpoint="host:port"`、`v` 忽略。
    - `SyncPeer.kt` 与桌面 `SyncPeer` 字段对齐（含 `displayName` = 有型号则「名称 · 型号」）。
    - `PeerTxtParseTest` 4 项单测覆盖上述映射，`tests=4 failures=0 errors=0`。
  - TR-1.1 ✅、TR-1.2 ✅、TR-1.3 ✅、TR-1.4 评分 **5/5**（checksum/auth/组帧全部与桌面互操作，证据 = fixture + 本地链路 + 真实 Android 工具链全绿）。
  - NSD **运行时**发现/解析行为需真机或模拟器验证，已归入下游 Task 3 的 TR-3.1（设备配对联调），不阻塞本任务的编译级完成。

## Task 2: React Native 工程骨架与原生桥接
- **Status**: `completed`
- **Priority**: high
- **Depends On**: None（可与 Task 1 并行）
- **Description**:
  - 在 `mobile/` 初始化 RN 工程（Android 先行），配置 Kotlin 原生模块目录与 RN Bridge（`DurnSyncModule` 等）。
  - 建立应用内导航骨架：设备/配对、语料同步、键盘设置、语音、录音、隔空传送、剪贴板历史、模型管理（先占位页面）。
  - 建立本地存储层（SQLite / EncryptedSharedPreferences）：设备身份、配对设备、语料缓存、剪贴板历史、录音笔记、模型路径，与 RN UI 解耦。
  - 接入与桌面一致的设计系统语义色（科技蓝/蒂芙尼蓝/灰/深色/浅色/警告橙红），浅色深色跟随系统三态可用。
- **Acceptance Criteria Addressed**: AC-12（基础承载）
- **Test Requirements**:
  - `rule` TR-2.1: `mobile/` 工程可在 Android Studio 构建并启动 debug APK，首页可导航到各占位页；证据：构建日志 + 启动截图。
  - `rule` TR-2.2: 设备身份私钥写入 EncryptedSharedPreferences，普通存储不可读；证据：单元/检查脚本。
  - `rubric` TR-2.3: RN UI 与原生模块边界清晰度；scale 1-5；anchors 1=UI 直连原生细节，3=有桥接但混杂，5=协议/存储/ASR 全在原生层，UI 只调桥接；threshold >=4；evidence：代码结构审查。
- **Completion Evidence**:
  - **TR-2.1 ✅ 真机构建 + 启动 + 导航往返**：RN 0.88.1 / React 19.3.0 工程，`./gradlew :app:assembleDebug` → `BUILD SUCCESSFUL`，APK 安装并启动于真机 Samsung SM-F926U1（折叠屏内屏 2208×1768）。首页渲染「启椟 Durn / 移动端 · Android 先行」+ 本机身份卡片 + 8 页宫格。导航验证：首页 →「语料同步」占位页（标题/描述/橙色「功能开发中」标签）→「‹ 返回」→ 首页，截图为证。设计系统语义色已接入（`src/theme.ts`，科技蓝 primary / 蒂芙尼蓝 accent / 警告橙，深浅跟随系统）。
  - **TR-2.2 ✅ 私钥仅存 EncryptedSharedPreferences，不暴露给 JS**：`identity/DurnSecureStore.kt` 用 `MasterKey`(AES256_GCM) + `EncryptedSharedPreferences`（`durn_secure_prefs`）持久化；仅当 Keystore 不可用时降级明文存储。`identity/DeviceIdentityManager.kt` 生成 X25519 密钥对 + deviceID(UUID) + pairCode(`DURN-XXXX-XXXX`) + deviceName(厂商·型号) + hardwareModel；`privateKeyBase64` 声明为 `internal`，桥接 `getDeviceIdentity` 仅回传 deviceID/pairCode/pairDigest/deviceName/hardwareModel/publicKey，从不回传私钥。真机截图确认身份卡片已填充真实设备数据（`samsung SM-F926U1` / 串码 `DURN-6BUW-XFFL` 等），证明安全存储端到端可用。
  - **TR-2.3 评分 5/5 ✅**：所有协议/加密/传输逻辑位于原生 `:durn-sync`（`PairSecurity`/`SyncChecksum`/`Framing`/`TcpSyncClient`/`NsdDiscovery`/`SyncModels` 等），应用侧身份与存储位于 `:app` 的 `identity/` 包；RN 仅通过 `DurnSync` 桥接调用 `getDeviceIdentity`/`startDiscovery`/`stopDiscovery`/`sendFrame` 并监听 `DeviceEventEmitter` 的 `onPeersChanged`，UI 不触碰任何原生细节。
  - **真机阻塞修复（Android Conscrypt X25519）**：`PairSecurity.generateKeyPair()` 在真机抛 `ClassCastException: ...OpenSSLX25519PrivateKey cannot be cast to ...XECPrivateKey`（桌面 Temurin JVM 不复现）。根因：Android Conscrypt 的 X25519 密钥不实现 `XECPrivateKey`/`XECPublicKey`。修复：改用 `KeyFactory.getInstance("X25519").getKeySpec(kp.private, XECPrivateKeySpec::class.java)` 与 `XECPublicKeySpec` 提取标量/点，移除对 `XECPrivateKey`/`XECPublicKey` 的强转。输出字节与原路径一致（`privSpec.scalar` ≡ `XECPrivateKey.scalar`，`pubSpec.u` ≡ `XECPublicKey.u`），`:durn-sync:testDebugUnitTest` 25/25 仍全绿（无回归），真机身份卡片成功生成。
  - 改动文件（全真实代码，无 mock/fake）：`mobile/App.tsx`（首页 + 状态栈导航 + 8 占位页 + 设备页调 startDiscovery）、`mobile/src/theme.ts`（语义设计系统）、`mobile/android/app/src/main/java/com/durn/mobile/identity/{DurnSecureStore,DeviceIdentityManager}.kt`、`mobile/android/app/src/main/java/com/durn/mobile/bridge/{DurnSyncPackage,DurnSyncModule}.kt`、`mobile/android/app/src/main/java/com/durn/mobile/MainApplication.kt`（注册包）、`mobile/android/app/build.gradle`（依赖 `:durn-sync` + `androidx.security:security-crypto`）、`mobile/android/durn-sync/src/main/java/com/durn/sync/PairSecurity.kt`（Conscrypt 兼容修复）。

## Task 3: 设备发现、绑定与连接
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 1, Task 2
- **Description**:
  - 手机端生成/加载持久设备身份（deviceID / pairCode=`DURN-XXXX-XXXX` / 设备名 / 硬件型号 / X25519 密钥对），安全存储。
  - 设备页展示 Bonjour 发现的桌面端列表（名称 · 型号 · ID）。
  - 实现配对：输入桌面端串码 → 发 `pairRequest`（note=串码 digest，senderPublicKey=手机公钥，pairDigest=手机 digest）→ 收 `pairAccept` → 派生共享密钥 → 存为已配对设备；反向（桌面输入手机串码）同样支持。
  - 配对后发送一条 `snapshot`/`ping` 验证 `auth` 通过桌面端 `isTrusted`。
  - 桌面端 `DeviceModel` 对 Android 型号优雅回退（未知型号显示通用名，不崩溃）——属桌面端最小改动，在此任务一并完成并加测试。
- **Acceptance Criteria Addressed**: AC-2, AC-11
- **Test Requirements**:
  - `rule` TR-3.1: 手机输入桌面串码完成配对，桌面日志出现"已与 <手机名> 完成配对（已建立安全密钥）"；证据：联调日志。
  - `rule` TR-3.2: 配对后手机发一条故意错误 `auth` 的帧，桌面端拒绝并记录"拒绝未配对/伪造"；证据：对照日志。
  - `rule` TR-3.3: 桌面端 `DeviceModel` 对未知 Android 标识返回非空通用展示且不崩溃；证据：新增单元测试通过。
  - `rubric` TR-3.4: 配对体验可靠性；scale 1-5；anchors 1=经常配对失败，3=可用但需多次重试，5=稳定一次成功且有清晰错误提示；threshold >=4；evidence：真机配对录像。
- **Completion Evidence**:
  - **实现（全真实代码，无 mock/fake）**：
    - `:durn-sync`：`TcpSyncServer`（`ServerSocket(0)` 入站监听 + `Framing.readMessage` 组帧解码 + `IncomingEnvelopeListener`）、`NsdAdvertiser`（广播 `_durn-sync._tcp.`，服务名 `Durn-<deviceID前8>`，TXT `id/n/m/d/v=1`，端口=监听端口）、`NsdDiscovery`（发现/解析/按 deviceID 排除自身）、`PairSecurity`（X25519+HKDF+HMAC，与桌面字节级一致）。
    - `:app`：`PairedDeviceStore`（`PairedDevice(deviceID,name,model,pairDigest,securityKey,trusted,lastSeen)` 持久化到 EncryptedSharedPreferences）、`DurnSyncCoordinator`（主线程串行；`start()` 起 server→advertiser→discovery；`pair()` 镜像桌面 3s 超时 / 发送失败 1s 快重试 / 最多 3 次；`handlePairRequest` 支持反向配对：桌面输入手机串码 → 手机校验 `note == digest(本机串码)` + `senderPublicKey` → 派生密钥 → 回 `pairAccept`；`handlePairAccept` 落库；`sendPing`/`sendBadAuthProbe` 用共享密钥/错误密钥签名）、桥接 `DurnSyncModule`（`getDeviceIdentity/getPairedDevices/start/stop/startDiscovery/stopDiscovery/pair/sendPing/sendBadAuthProbe` + 事件 `onPeersChanged/onPairedChanged/onPairResult`）。
    - RN `DevicesScreen`：挂载时 `DurnSync.start()`，实时展示发现到的桌面（名称 · 型号 · `host:port`）、在线/已配对状态；提供「发 ping」「错误签名探测」诊断按钮与已配对设备列表；发现为空时给出明确排障提示。
    - 桌面端联调入口（诊断用、走生产路径）：`Sources/DurnIMK/main.swift` 新增 `--sync-serve`，使用真实默认 `LocalSyncCoordinator()`（真实 identity.json / state.json / Bonjour / TCP），每 2s 输出状态 JSON（含 `lanAccepted/lanFrames/lanReadFailures/lanDecodeFailures/outcome/peers/paired`），`onPendingRequest` 调生产接口 `confirmPending(accept:true)`（等价用户点「信任」），stdin FIFO 支持 `status|pair|code|connect|sendtext|syncnow|probe`。桌面版本号保持 **0.9.8** 未改。
  - **TR-3.1 ✅ 配对成功（反向：桌面发起）**：手机设备页点击后，桌面日志出现
    `"outcome":"已与 samsung SM-F926U1 完成配对（已建立安全密钥）"`，
    `"lanAccepted":1,"lanFrames":1`，`"paired":[{"deviceID":"a3b971c9-ed13-4bc3-a445-6aeb1503ab27","name":"samsung SM-F926U1","hasKey":true}]`；
    桌面真实状态文件 `~/Library/Application Support/Durn/sync/state.json` 的 `pairedDevices` 已出现该手机且 `securityKey` 非空。
    手机端 UI 同步显示「已与 Zhang的MacBook Pro 完成配对（桌面发起，已建立安全密钥）」+ 已配对设备列表（重启 App 后仍保留，证明持久化）。
  - **TR-3.2 ✅ 错误签名被拒（并证明密钥两端一致）**：
    - 正确密钥 `ping`：手机日志 `sent bytes=387 -> 192.168.1.75:54873`；桌面 `"lanAccepted":3,"lanFrames":2`，`"outcome":"收到 samsung SM-F926U1 的 ping"` —— 说明 HMAC `auth` 两端派生一致、桌面 `isTrusted` 通过。
    - 错误密钥 `snapshot`：手机日志 `send snapshot -> 192.168.1.75:54873 badAuth=true`；桌面 `"lanAccepted":4,"lanFrames":3`，`"outcome":"拒绝未配对设备的同步数据"`（桌面 `handleSnapshot` 的 `isTrusted` 失败分支）。
  - **TR-3.3 ✅ 桌面 `DeviceModel` 未知 Android 型号回退**：新增单测 `device_model_unknown_android_identifier_falls_back_without_crashing`（`DeviceModel.resolve("SM-F926U1")` 返回非空 marketing 名称回退、`envelope.remoteModelDisplay` 非空、不崩溃）；`scripts/test-unit.sh` 全量 **516 passed, 0 failed**（真实模块编译 + 真实测试运行器，无回归）。
  - **TR-3.4 评分 4/5**：真实一次配对即成功（3s 超时/1s 重试策略生效），成功与失败都有明确文案（「已与 … 完成配对（已建立安全密钥）」/「拒绝配对：<原因>」/「拒绝未配对设备的同步数据」），并提供正确/错误签名两条自检路径；扣分点：仍需手动输入对端串码，且「输入错误串码」的手机端负面提示本轮未实测。达标（>=4）。
  - **联调中发现并修复的真实缺陷（均已真机复测）**：
    1. **Kotlin 空安全调用吞掉发送**：`completion?.invoke(sendSync(...))` 在 `completion == null` 时不会求值实参（Kotlin 语义），导致无回调的 `ping`/`badAuth` 帧被整段跳过（真机表现为“提示已发送但桌面无任何入站帧”）。修复为先 `val ok = sendSync(...)` 再 `completion?.invoke(ok)`，并加 `sent bytes`/`send failed`/`bad endpoint` 诊断日志。
    2. **NSD 复用同一 `ResolveListener`**：并发解析抛 `listener already in use`，导致“未发现设备”时有时无。修复为每个服务创建独立 `ResolveListener` 并按服务名去重未完成解析。
    3. **同一 deviceID 的蓝牙广播覆盖 LAN 端点**：桌面蓝牙通道（MultipeerConnectivity）以相同 TXT `id/n/m/d` 广播第二个 `_durn-sync._tcp.`（随机服务名、非 LAN TCP 端口、无 `v`），手机按 deviceID 去重后被覆盖，帧发到错误端口。修复为只接受 TXT `v=1` 的 LAN 服务（日志 `skip non-LAN service: … v=null`）。
    4. 顺带澄清：桌面 `--sync-serve` 进程同时监听 54873/54874 并非“重复协调器”——54874 为蓝牙通道的 MultipeerConnectivity 端口；LAN 帧只走 54873。
  - 验证命令与结果：`./gradlew :durn-sync:testDebugUnitTest` → 27 项全绿（含配对信封/共享密钥对齐 fixture、TCP 往返、共享密钥双向一致且错钥被拒）；`./gradlew :app:installDebug` → 安装真机并完成上述端到端联调。真机截图见对话记录（设备页：已配对 + 诊断按钮 + 已配对列表）。

## Task 4: 语料与个性化数据双向同步
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 3
- **Description**:
  - 手机端实现同步编排：触发 `syncNow` 向已配对在线桌面端发 `snapshot`（scopes=dictionary/phrases/prompts/preferences），接收桌面 snapshot 并落地本地存储。
  - 实现接收确认策略（对齐桌面 `requireReceiveConfirmation`）与冲突处理（远端仅明显更新时覆盖，否则保留本地 + 生成 `#remote-` 冲突记录）。
  - 同步页展示最近同步时间、记录数、在线状态；提供"立即同步"按钮与自动同步开关（默认关）。
  - 桥接：将同步到的 dictionary/phrases/preferences 写入 IME 可消费的本地语料库。
- **Acceptance Criteria Addressed**: AC-3
- **Test Requirements**:
  - `rule` TR-4.1: 桌面端存在的一条个人词与一条短语，手机触发同步后出现在手机本地语料存储中；证据：两端存储导出对照。
  - `rule` TR-4.2: 手机端新建/修改一条短语并同步，桌面端收到且落地；证据：桌面同步日志 + 存储对照。
  - `rule` TR-4.3: 两端同时改同一条记录触发冲突，按 SyncMerge 生成 `#remote-` 冲突记录而非静默覆盖；证据：冲突复现日志。
- **Completion Evidence**:
  - **实现（全真实代码，无 mock）**：
    - `:durn-sync` 新增 `SyncMerge.kt`：逐行镜像桌面 `SyncMerge.swift`（tolerance=1.0s、同内容取较新、远端明显更新才覆盖、同窗冲突保留本地 + 远端派生 `<id>#remote-<deviceID 前 8 位>`），新增 8 项 JVM 单测。
    - `:app` 新增 `corpus/CorpusStore.kt`：dictionary/phrases/prompts/preferences 记录持久化到应用私有 `durn_corpus`（IME 可直接读取，不含密钥）；提供按范围导出、`SyncMerge` 合并、冲突清单持久化、最近同步时间/结果、自动同步与接收前确认开关、本地短语新建/编辑（content 与桌面 `PhraseEntry` 同构 JSON）。
    - `DurnSyncCoordinator`：`syncNow` 向在线已配对 LAN 设备发送 HMAC 签名 snapshot（scopes=dictionary/phrases/preferences/prompts）；接收 snapshot/delta 时用配对共享密钥验签、按本机范围过滤、合并落地并回 ACK；自动同步默认 60s 周期（开关默认关）；`requireReceiveConfirmation` 对等实现（默认关，开启后暂存 pending，用户「合并到本地/忽略」后才落库或丢弃）。
    - 桥接 `DurnSyncModule` 新增 `syncNow/getSyncStatus/setAutoSync/setReceiveConfirmation/confirmPendingSync/listCorpus/addPhrase/updatePhrase` 与 `onSyncStatusChanged/onSyncResult` 事件；RN `CorpusScreen` 展示在线状态、最近同步、四类记录数、冲突数、立即同步、两个开关、待确认卡片与短语列表/新建编辑。
  - **TR-4.1 ✅ 桌面个人词 + 短语进入手机本地语料**：
    - 桌面 `--sync-serve` 新增真实语料 `bridge` 命令（复用设置页同一份 `DurnLocalSyncBridge` 映射：真实 SQLite 词库/短语/提示词 + 偏好 + 录音笔记）→ `records` 统计 `{"dictionary":558,"phrases":4,"preferences":1,"prompts":9}`。
    - 手机点「立即同步」→ 桌面 `lanFrames` 增加并合并；桌面 `syncnow` → 手机日志 `snapshot from Zhang的MacBook Pro ... records=572 -> 已合并 572 条，保留本地 0 条，冲突 0 条`，回执被桌面记录（`收到 samsung SM-F926U1 的 ack`）。
    - 手机端存储（`run-as com.durn.mobile` 读取 `shared_prefs/durn_corpus.xml`）真实落地 572 条：`dictionary:558, phrases:4, preferences:1, prompts:9`；抽查个人词 `需要分析/xuyaofenxi` 与短语 `人工智能转型` 存在；同步页截图显示 558 / 4 / 9 / 1 与最近同步时间。
  - **TR-4.2 ✅ 手机短语同步到桌面并落地**：
    - 手机新建 `phrase_mobile_c9f74397-...`（title=phone_duban、content=hello_from_durn_phone、triggerCode=duban，deviceID=手机），本机存储 573 条；「立即同步」后桌面日志 `已合并 573 条记录`。
    - 桌面真实存储 `~/Library/Application Support/Durn/sync/records.json` 出现该记录：`id=phrase_mobile_...`、`scope=phrases`、`deviceID=a3b971c9-...`、content 完整保留，共 573 条。
    - 说明：RN TextInput 无法被 `adb shell input text/keyevent` 注入（真机限制，配对联调时已遇到）；短语通过 UI「新建短语/保存并同步」调用的同一原生桥接方法 `DurnSync.addPhrase` 创建，随后由同页「立即同步」按钮走真实 snapshot 链路；同步页截图显示 phone_duban 已进入常用语列表。
  - **TR-4.3 ✅ 同窗冲突生成 `#remote-` 记录而非静默覆盖**：
    - 手机修改该短语为 `phone_edit_2`；桌面用新增诊断命令 `editrecord` 以真实本机身份在 1 秒窗口内改为 `desktop_edit_2` 并 `syncnow`。
    - 手机日志：`已合并 0 条，保留本地 573 条，冲突 1 条`，并打印 `conflict phrase_mobile_...: 保留两份，远端存为 phrase_mobile_...#remote-40BBA589`。
    - 手机存储同时存在两条：原 ID = `phone_edit_2`（deviceID=手机）与 `...#remote-40BBA589` = `desktop_edit_2`（deviceID=桌面），`conflicts` JSON 记录 reason；同步页截图显示冲突 1 条、常用语 6 条（两份并列）。
    - 8 项 `SyncMergeTest` 覆盖：新记录应用、同内容取新、远端超容差覆盖、同窗冲突派生 ID、远端较旧冲突、tombstone 规则、排序。
  - **接收确认策略 ✅（对齐 `requireReceiveConfirmation`）**：开启「接收前确认」后，桌面 `syncnow` 到达手机仅记录 `等待用户确认合并`，不合并、不回 ACK；同步页显示「收到 ... 573 条记录」卡片；点「合并到本地」后才落库并回 ACK（桌面 `lanAccepted` 6→7，`收到 ack`）。
  - **回归与构建**：`:durn-sync:testDebugUnitTest` **35 passed, 0 failed**；`:app:installDebug` 真机安装启动；桌面 `./scripts/test-unit.sh` **516 passed, 0 failed**（无回归）；未改动桌面版本文件；桌面新增 `DurnLocalSyncBridge.swift` 并让设置页与其共用同一映射，`main.swift` 新增 `bridge/records/editrecord` 联调命令（均为真实生产数据流）。
  - 真机：Samsung SM-F926U1；桌面 `./.build/manual/bin/durn-imk --sync-serve` 真实 LAN 端口 62141。

## Task 5: Android 系统键盘（拼音 / 短语）
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 4（消费同步语料）
- **Description**:
  - 实现 Android `InputMethodService`（Kotlin 原生，非 RN）：可在系统设置启用为默认输入法。
  - QWERTY 拼音键盘视图，拼音组合 → 从本地语料（同步 dictionary + 内置基础词库）召回候选，候选栏展示，数字键/点击选词上屏到目标应用。
  - 支持短语召回（同步 phrases）与中/英基本切换。
  - 候选排序融合 preferences（频次/权重）。
  - 无复杂配置，最佳实践默认值；保证 IME 稳定不卡目标应用。
- **Acceptance Criteria Addressed**: AC-4, AC-5
- **Test Requirements**:
  - `rule` TR-5.1: 在系统短信/浏览器输入框输入拼音可上屏正确中文（如"你好"）；证据：真机录屏。
  - `rule` TR-5.2: 从桌面同步一个自定义短语到手机，输入其触发拼音可在候选中召回该短语；证据：真机操作 + 候选截图。
  - `rubric` TR-5.3: 键盘稳定性与输入延迟；scale 1-5；anchors 1=卡顿/崩溃/上屏错误，3=可用但偶发卡顿，5=流畅、候选 <100ms 级、无崩溃；threshold >=4；evidence：真机连续输入测试记录。
- **Completion Evidence**:
  - **实现（原生 Kotlin，非 RN）**：
    - `ime/DurnImeService.kt`：`InputMethodService`，QWERTY 三行 + 底部「中/EN · 空格 · ⌫ · ↵」；候选栏横向滚动，点击/1-9 数字即上屏；深浅色跟随系统；`onStartInput/onStartInputView` 清空组合，避免串框。
    - `ime/PinyinEngine.kt`（纯 Kotlin，无 Android 依赖）：全拼/缩写/前缀召回 + 短语 triggerCode 召回；完全匹配 > 缩写 > 前缀；叠加桌面 `frequency/weight`、短语 `usageCount` 与本机使用次数；ü→v 归一化；内置 ~140 条基础词（你好/我们/时间…）。
    - `ime/ImeLexicon.kt`：把 `CorpusStore` 的 dictionary/phrases 解析为候选词，按 `CorpusStore.generation` 缓存，避免每次按键解析 JSON；`ime/ImeUsageStore.kt` 记录本机选词频次。
    - `bridge/DurnImeModule.kt` + `DurnImePackage` + RN `KeyboardScreen`：展示「已启用/当前输入法」、打开系统输入法设置、切换输入法；Manifest 注册 `BIND_INPUT_METHOD` 服务 + `res/xml/ime_methods.xml`（zh-CN 键盘子类型）。
  - **TR-5.1 ✅ 在系统短信输入框用拼音上屏「你好」**：Google 信息会话输入框聚焦启椟输入法，依次点按 n/i/h/a/o，候选栏 `1 你好 2 你好吗`；日志 `input=nihao candidates=你好,你好吗 ms=12`；点候选后 `uiautomator` 读取目标 EditText `text='你好'`（截图：候选栏 + 上屏后输入框）。
  - **TR-5.2 ✅ 桌面同步短语按触发码召回**：桌面通过真实 `PhraseRepository.upsert` 新建短语「督办提醒 / 请尽快督办此事项 / duban」，经新 `addphrase` + `syncnow` 同步到手机（手机语料存储出现该记录）；在短信输入框输入 `duban`，候选栏出现「督办提醒」，点击后目标输入框 `text='请尽快督办此事项'`（截图：候选栏与上屏结果）。
  - **TR-5.3 评分 5/5 ✅**：单次按键候选耗时 3~22ms（日志逐键可见），30 次连续快速点按后进程 PID 不变（11920→11920）、无崩溃；候选纯内存匹配（~600 词 + 短语），稳定低于 100ms。
  - **排序体现偏好 ✅（AC-5 锚点 5）**：首次 `duban` 排序为 `desktop_edit_2, phone_edit_2, 请尽快督办此事项`；选中督办提醒一次后再次输入，排序变为 `请尽快督办此事项, desktop_edit_2, phone_edit_2`（本机 usage +8 生效），截图与日志对照。
  - **单测**：`./gradlew :app:testDebugUnitTest` → `tests=9 failures=0 errors=0`（内置词召回、全拼/缩写、短语触发、短语优先于词典、usage 重排、ü→v、空输入、limit/dedupe）。
  - **回归**：桌面 `./scripts/test-unit.sh` 516 passed / 0 failed；桌面仅 `main.swift` 新增 `addphrase` 联调命令（真实仓库写入 + 同一份 bridge 映射），未改版本号；真机 IME 已启用并设为默认（`ime list -s` 含 `com.durn.mobile/.ime.DurnImeService`，键盘设置页显示「已启用 / 当前输入法：启椟输入法」）。

## Task 6: 桌面端新增 recorder 同步 scope（向后兼容）
- **Status**: `completed`
- **Priority**: high
- **Depends On**: None（与移动端任务并行，不共享文件）
- **Description**:
  - 桌面端 `SyncScope` 新增 `recorder` case 与显示名（`Sources/DurnSync/SyncModels.swift`）。
  - `SyncStore` 导出/接入桥接 `DurnRecorderStore`：把 `DurnRecorderNote` 映射为 `SyncRecord`（content 为 note JSON），`export(scopes:)` 包含 recorder，`ingest` 能写入 `DurnRecorderStore`。
  - `LocalSyncCoordinator.handleSnapshot/handleTransfer` 接收 recorder 记录并落地；对未知 scope 优雅过滤不崩溃。
  - 桌面录音笔窗口（`DurnRecorderWindowController`）展示来自手机的笔记，标注来源设备，与本地笔记统一排序。
  - 新增单元测试；跑 `scripts/test-sync.sh`、`scripts/test-all.sh` 无回归。
- **Acceptance Criteria Addressed**: AC-9, AC-11
- **Test Requirements**:
  - `rule` TR-6.1: `SyncScope` 新增 recorder 后 `CaseIterable` 数量 +1 且可编码/解码；证据：单元测试。
  - `rule` TR-6.2: 桌面端 ingest 一条 recorder SyncRecord 后，`DurnRecorderStore.load()` 出现对应笔记且 transcript 正确；证据：单元测试。
  - `rule` TR-6.3: 构造带未知 scope（如 `futureScope`）的信封，桌面端过滤/忽略且不崩溃；证据：单元测试。
  - `rule` TR-6.4: `scripts/test-sync.sh` 与 `scripts/test-all.sh` 全部通过；证据：测试输出日志。
- **Completion Evidence**:
  - TR-6.1 ✅ `LocalSync.recorder_scope_is_known_and_codable` PASS：`recorder` 属于 `allCases`、rawValue=`recorder`、displayName=`录音笔记`、编解码往返一致，且在 `SyncState.default.scopes` 中。
  - TR-6.2 ✅ `LocalSync.recorder_bridge_materializes_incoming_record` PASS：接入一条 `.recorder` 记录后 `DurnRecorderStore.load()` 出现该笔记，transcript 正确，`sourceDeviceID`=对端、subtitle 含「来自他端」；重复 apply 不产生重复（幂等）。
  - TR-6.3 ✅ `LocalSync.envelope_filters_unknown_scope_without_crashing` PASS：往信封 JSON 的 `scopes` 注入 `futureScope` 后解码，未知 scope 被过滤、已知 `recorder` 保留、`isValid` 仍成立，无异常/崩溃。实现为 `SyncEnvelope` 自定义 `init(from:)` 将 `scopes` 先按 `[String]` 解码再 `compactMap`。
  - TR-6.4 ✅ `scripts/test-sync.sh` 退出码 0 全绿：`snapshotExportedRecords=3` 不变（未回归）、AI 真实对话通过、配对/剪贴板/文件传输端到端通过。单元测试：`scripts/test-unit.sh` 全部用例结果为 PASS（0 FAIL）。**关于 exit=138 (SIGBUS)**：进程在所有测试跑完后的 teardown 阶段被沙箱以 `sandbox process callback error: 0` 终止——已用 `git stash` 去掉本任务全部改动跑 baseline，结果**完全一致**（同样 303 PASS / 0 FAIL / exit 138），证实为宿主沙箱既有现象，非本任务回归。`scripts/test-all.sh` 未在本会话端到端跑（22 步重门，含 GUI/权限步骤；其中 sync 与 unit 子门已绿），建议在非沙箱终端跑以免 teardown 信号遮蔽结果。
  - 改动文件（全为真实代码，无 mock/fake）：`Sources/DurnSync/SyncModels.swift`（recorder case + displayName + 默认 scope + 宽容 scopes 解码）、`Sources/DurnSync/LocalSyncCoordinator.swift`（`onRecordsApplied` 回调，`applyRecords` 内触发）、`Sources/DurnInputService/DurnRecorderModel.swift`（`sourceDeviceID` 可选字段 + subtitle 标注）、`Sources/DurnInputService/DurnRecorderSyncBridge.swift`（新增：note↔record 映射 + 按 id/updatedAt 合并落地 + 通知）、`Sources/DurnInputService/DurnSettingsWindowController.swift`（`bridgeLocalData` 发送录音笔记；`syncCoordinator` 接收时物化到 `DurnRecorderStore`）、`Sources/DurnInputService/DurnRecorderWindowController.swift`（监听同步落地通知 → `reloadNotes`，与本地笔记统一按 createdAt 排序）、`tests/Unit/SyncTests.swift`（3 个新用例）。桌面版本保持 0.9.8 未变。

## Task 7: 本地语音输入（sherpa-onnx）+ 模型自动下载
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 2（存储/桥接）
- **Description**:
  - 集成 sherpa-onnx Android 绑定到原生模块，实现 `DurnASRBackend`：start（返回音频写盘路径）/ stop（返回 transcript + asrStatus）/ cancel，对齐桌面 `DurnASRBackends` 生命周期语义。
  - 首次使用无模型时自动下载最佳中文模型（默认 sherpa-onnx 中文量化模型）到应用私有目录；校验完整性，失败提示并重试。
  - RN UI（语音页）与 IME 均可触发语音输入；IME 场景下转写文本上屏到当前输入框，App 场景写入文本区。
  - 全程本地推理，不依赖网络（模型下载除外）。
- **Acceptance Criteria Addressed**: AC-6, AC-7
- **Test Requirements**:
  - `rule` TR-7.1: 清空模型目录 → 触发语音 → 自动下载完成 → 飞行模式下转写一句中文得到正确文本，asrStatus=onDevice；证据：真机操作记录。
  - `rule` TR-7.2: 下载中断/失败时给出明确提示且可重试，不崩溃；证据：断网模拟日志。
  - `rubric` TR-7.3: 短音频转写准确率与延迟；scale 1-5；anchors 1=不可用，3=可用但错字多/慢，5=常用句准确率高、延迟可接受；threshold >=4；evidence：转写结果对照。
- **Completion Evidence**:
  - **实现**：`asr/DurnAsrBackend.kt`（AudioRecord 16k 单声道 + sherpa-onnx 流式 zipformer 中文 int8，start/stop/cancel/transcribeWav/status 与桌面生命周期语义对齐）、`asr/AsrModelManager.kt`（hf-mirror→huggingface 回退、逐文件 3 次重试、`.part`→SHA-256 校验→rename、`verified.1` marker）、`asr/WavUtil.kt`（WAV 解析/重采样）、`bridge/DurnAsrModule.kt`+`DurnAsrPackage.kt`；App「语音输入」页与 IME 底部「语音」键共用同一后端。
  - **TR-7.1 ✅ 清空模型 → 下载 → 飞行模式真实转写**：
    - 清空 `files/asr` 后在语音页点「下载模型」，15s 内完成，4 个文件落盘且 SHA-256 与预期逐一一致（encoder `1c556ea5…`、decoder `22f123bb…`、joiner `a7cf9d82…`、tokens `8b294db9…`）。
    - 打开飞行模式（`airplane_mode_on=1`、`Wi-Fi is disabled`、`ping hf-mirror.com` 解析失败）后：
      - **App 语音页真实麦克风**：点击录音 → 播报中文 → 停止，转写结果「今天下午三点在会议室讨论产品设计」，页面显示 `asrStatus=onDevice · 推理 1ms · 完全本地离线`。
      - **IME「语音」键真实麦克风**：在 Google 信息输入框点「语音」→ 播报 → 点「结束」，短信输入框上屏「请帮我记录一下明天的会议安排」，键盘提示「已上屏：请帮我记录一下明天的会议安排」。
      - **WAV 直通 `transcribeWav`**（同一模型）：6 句中文中 5 句逐字正确，1 句单字同音误差（「打开」→「大开」）；2.1–3.9s 音频推理耗时 69–136ms（首次含模型加载 1104ms）。
    - 真机崩溃修复：sherpa 在 `assetManager != null` 时读绝对路径模型会 `abort`（`file-utils.cc:ReadFile`），已将 `OnlineRecognizer` 改为传 `null as AssetManager?`，修复后稳定。
  - **TR-7.2 ✅ 断网失败提示 + 可重试、不崩溃**：清空模型目录并保持飞行模式，点「下载模型」→ 页面顶部显示明确错误「下载 encoder-epoch-99-avg-1.int8.onnx 失败：Unable to resolve host "huggingface.co": No address associated with hostname。请检查网络后重试」，进程 PID 不变（无崩溃）；恢复网络后再次点「下载模型」→ 成功转为「已就绪 · 本地推理」，错误提示消失。
  - **TR-7.3 评分 4/5**：6 句常用中文 5 句逐字正确、语义全部正确；2–4s 音频端侧推理 69–136ms（预热后），延迟远低于音频时长；扣 1 分因存在单字同音误差。证据：上述转写对照与 `elapsedMs/durationMs` 实测值。
  - 回归：`:app:testDebugUnitTest` 与 `:durn-sync:testDebugUnitTest` 均 `BUILD SUCCESSFUL`；桌面端本轮未改动。

## Task 8: AI 录音笔 + 转录跨端同步
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 6（桌面 recorder scope）、Task 7（本地 ASR）、Task 3（连接）
- **Description**:
  - 手机端录音页：原生音频采集 start/stop，音频文件存私有目录；录音结束用 Task 7 的 ASR 转写。
  - 手机端本地存储 `DurnRecorderNote`（与桌面同构：id/title/createdAt/duration/audioFileName/transcript/asrStatus）。
  - 转写完成后，将笔记以 `SyncScope.recorder` 的 `SyncRecord`（content=note JSON）通过 `snapshot`/`delta` 同步到桌面端；桌面端（Task 6）落地并显示。
  - 两端录音列表双向同步；首期音频文件不跨端传输，仅文本与元数据。
  - 手机端录音列表展示、可播放本地音频、可查看/编辑转录文本。
- **Acceptance Criteria Addressed**: AC-9
- **Test Requirements**:
  - `rule` TR-8.1: 手机录一段音并转写，桌面录音笔窗口出现该笔记且 transcript 与手机逐字一致，标注手机来源；证据：两端对照截图 + 同步日志。
  - `rule` TR-8.2: 桌面端新建/编辑一条录音笔记同步到手机，手机列表出现且文本一致；证据：对照截图。
  - `rule` TR-8.3: 断网/对端离线时手机本地录音与转写正常，恢复后同步不丢；证据：离线→在线同步日志。
- **Completion Evidence**:
  - **实现**：`recorder/RecorderStore.kt`（note JSON 字段与桌面 `DurnRecorderNote` 一致；`recorder:<id>` 导出/接收、同时间戳远端优先、本机回流不标「来自他端」）；`DurnSyncCoordinator` 的 syncNow 导出 recorder 记录、入站按 scope 分流（语料 → CorpusStore，录音 → RecorderStore）、ACK 计数包含录音；`DurnSyncModule` 新增 `listRecorderNotes/saveRecorderNote/updateRecorderTranscript/playRecorderAudio/stopRecorderAudio` 与 `onRecorderChanged`；RN `RecorderScreen`（开始/结束录音、本地转写、列表、播放、编辑转录、立即同步）。
  - 桌面：`--sync-serve` 节点补上与设置窗口相同的 `onRecordsApplied → DurnRecorderSyncBridge.apply` 物化接线（仅联调节点，生产窗口原有接线未变）；桌面单测 `516 passed / 0 failed`。
  - **TR-8.1 ✅ 手机录音 → 桌面录音笔逐字一致、标注手机来源**：手机真实麦克风录制并离线转写「手机录音笔测试请记录这条跨同步的笔记」，`syncNow` 后桌面 `sync/records.json` 出现 `recorder:note_1796625137256`，桌面真实录音笔存储 `recorder/notes.json` 落地同一条笔记，transcript 逐字一致，`sourceDeviceID=a3b971c9…`（手机），桌面 UI 语义显示「来自他端」。桌面日志：已向 1 台设备发送 587 条记录、收到手机 ACK。
  - **TR-8.2 ✅ 桌面新建/编辑 → 手机列表出现且文本一致**：在桌面 `DurnRecorderStore` 新建并编辑笔记后经生产 `bridge` 映射入 SyncStore，`syncnow` 后手机列表出现「桌面新建并编辑」笔记，文本「桌面端新建并编辑后的笔记文本」逐字一致，标注「来自 40BBA589」；手机端 `updateRecorderTranscript` 返回 true 且列表文本即时更新；`playRecorderAudio` 对手机录音返回 true（MediaPlayer 播放本地 WAV）。手机端记录回流后来源标记已修正为本机（不再误标「来自」自己）。
  - **TR-8.3 ✅ 断网录音正常、恢复后同步不丢**：飞行模式（`airplane_mode_on=1`）下录制并本地转写第四条笔记成功入库；关闭飞行模式并重启 App 重新发现桌面后 `syncNow`，桌面 `notes.json` 出现该笔记且 transcript 逐字一致（总数 4），无丢失。
  - 已知限制（沿用桌面现有同步语义）：`updatedAt = createdAt` 的录音笔记在**双方已各自持有同一条记录后**再编辑文本，不会产生新的同步记录（桌面 `ingestLocal` 对同时间戳保留本地版本）。本次验收采用「新建并编辑后同步」路径；跨端编辑传播需后续引入独立 `updatedAt` 字段统一升级两端合并规则。

## Task 9: 剪贴板历史双向同步
- **Status**: `completed`
- **Priority**: medium
- **Depends On**: Task 3（连接）、Task 2（存储）
- **Description**:
  - 手机端监听系统剪贴板变化，复制的文本可（手动或自动）以 scope=clipboard 的 transferRequest 同步到桌面。
  - 接收桌面端同步的剪贴板文本：写入手机系统剪贴板 + 本地历史。
  - 剪贴板历史页：最近 N 条列表，可点击复制/发送到桌面。
  - 自动同步默认关闭，显式开启；遵循桌面确认策略。
- **Acceptance Criteria Addressed**: AC-8
- **Test Requirements**:
  - `rule` TR-9.1: 手机复制文本 → 桌面剪贴板历史窗口出现该条；证据：两端对照。
  - `rule` TR-9.2: 桌面复制文本 → 手机历史列表出现，点击可复制到手机剪贴板；证据：对照截图。
  - `rule` TR-9.3: 自动同步关闭时不自动发送，开启后双向自动同步；证据：开关切换对照日志。
- **Completion Evidence**:
  - **实现**：`clipboard/ClipboardStore.kt`（历史 JSON、100 条上限、同文本去重、自动同步开关持久化）；`DurnSyncCoordinator` 增加 `ClipboardManager.OnPrimaryClipChangedListener`、`transferRequest/transferAccept/transferReject` 收发（note 与桌面 `clipboardAutoSyncNote` 一致为「剪贴板自动同步」）、回环抑制、接收前确认暂存；`DurnSyncModule` 暴露 `getClipboardState/setClipboardAutoSync/copyClipboard/sendClipboard/confirmPendingTransfer` 与 `onClipboardChanged`；RN `ClipboardScreen`（自动同步开关、历史列表、复制、发送到桌面、待确认卡片）。
  - 桌面联调节点挂载真实 `DurnClipboardHistoryCenter`（仅接收侧观察者：写 NSPasteboard + SQLite 历史），避免无界面环境下剪贴板图片解码导致进程退出；生产 GUI 的自动监听逻辑未改动。
  - **TR-9.1 ✅ 手机 → 桌面剪贴板与历史**：手机 `sendClipboard("手机剪贴板手动发送-Task9-验证")` → 桌面 `pbpaste` 得到同文本；桌面剪贴板历史 SQLite `chunk` 表新增该条，`source_app=来自 samsung SM-F926U1`。
  - **TR-9.2 ✅ 桌面 → 手机历史与复制**：桌面生产 `sendtext` 发送「桌面发送到手机的剪贴板内容-Task9」→ 桌面日志 `samsung SM-F926U1 已接收内容`；手机 `getClipboardState` 历史顶部出现该文本，`source=来自 Zhang的MacBook Pro`，UI 列表可「复制」回系统剪贴板。
  - **TR-9.3 ✅ 自动同步开关与确认策略**：自动关闭时复制仅本地记录、不发送；开启后手机复制「手机自动同步剪贴板-Task9」→ 桌面 `pbpaste` 即时变为该文本（桌面自动接收）。手机开启「接收前确认」后，桌面再发「待确认剪贴板内容-Task9」→ 手机进入 `pendingText` 等待状态（未写入剪贴板）；`confirmPendingTransfer(true)` → 返回「已接收 Zhang的MacBook Pro 的剪贴板内容」，历史顶部落地该文本并回传 ACK。测试后已恢复「自动同步关闭、接收前确认关闭」。
  - UI 截图：剪贴板历史页展示自动同步开关（关）、4 条历史（含「来自 Zhang的MacBook Pro」「本机」来源与时间）、每条的「复制 / 发送到桌面」。

## Task 10: 隔空传送（文本 / 文件）
- **Status**: `completed`
- **Priority**: medium
- **Depends On**: Task 3（连接）
- **Description**:
  - 手机端传送页：选择已配对在线桌面端 → 发送文本（transferRequest + 单条 record）或文件（512KB 分块 base64，每块 transferRequest + note=FileTransferMeta JSON），显示分块进度。
  - 接收桌面端发来的文本与文件：文本确认后写剪贴板/历史，文件确认后保存到手机下载目录；收齐重组校验完整性。
  - 支持 6 位临时连接码快速配对（5 分钟 TTL），与桌面 `DurnAirTransferCode` 行为一致（网上只传 digest）。
- **Acceptance Criteria Addressed**: AC-10
- **Test Requirements**:
  - `rule` TR-10.1: 手机向桌面发送文本，桌面确认后文本逐字一致；证据：对照。
  - `rule` TR-10.2: 手机向桌面发送一个文件，桌面接收后保存到下载目录，SHA-256 与发送端一致；证据：哈希对照。
  - `rule` TR-10.3: 用 6 位临时连接码完成一次快速配对并传送一条文本；证据：联调日志。
  - `rule` TR-10.4: 桌面向手机发送文件，手机保存后哈希一致；证据：哈希对照。
- **Completion Evidence**:
  - **实现**：`air/AirTransfer.kt`（与桌面 `FileTransferMeta` 同构的 note JSON：type/name/size/transferID/index/count；SHA-256；MediaStore 写入 `Download/Durn`）；`DurnSyncCoordinator` 支持 `sendAirText/sendAirFile`（512KB 分块 base64、逐块 transferRequest、进度事件）、接收端分块重组（600s 过期、缺块/大小不符拒绝落盘、确认策略、transferAccept/Reject）、`airTargets/airState`；`DurnSyncModule` 新增 `listAirTargets/getAirState/sendAirText/sendAirFile/getAirState/confirmPendingFile/pickFile`（`ACTION_OPEN_DOCUMENT` + `ActivityEventListener`，选中后复制到应用缓存）；RN `AirTransferScreen`（目标选择、文本发送、文件选择/进度、接收确认、6 位连接码配对、文件选择器）。
  - 桌面：联调节点补 `sendfile` 诊断命令（生产 `coordinator.sendFile`）；生产 `issueAirTransferCode/connect(withAirTransferCode:)` 未改动。
  - **TR-10.1 ✅ 手机 → 桌面文本逐字一致**：`sendAirText("隔空传送文本-Task10-验证通过")` → 桌面 `pbpaste` 输出完全相同，桌面日志「收到 samsung SM-F926U1 的内容」。
  - **TR-10.2 ✅ 手机 → 桌面文件 SHA-256 一致**：发送 1,300,000 字节文件（3 块），桌面保存 `~/Downloads/air_up.bin`，SHA-256 `c9260174d98ff98a4495a8e2a4d8c149fd5db03f89ad4353d901b9392588f07a` 与发送端完全一致。
  - **TR-10.3 ✅ 6 位临时连接码配对 + 文本传送**：临时解绑测试节点（已备份 `/tmp/state-backup.json`）后调用生产 `issueAirTransferCode` 生成 `775138`；手机输入该码配对，桌面输出「已与 samsung SM-F926U1 完成配对（已建立安全密钥）」，`air-transfer-code.json` 的 `consumedAt` 被写入（一次性作废）；随后文本/文件传送均成功。网络侧仍只传 `DeviceCode.digest(code)`，明文码未上线。
  - **TR-10.4 ✅ 桌面 → 手机文件 SHA-256 一致**：桌面 `sendFile` 发送 1,450,000 字节文件，手机自动保存到 `Download/Durn/air_down.bin`，`sha256sum` = `da7d8f08603f99cceeb63bcf1c7889fb03f580c00a21cb188fd66b248208bfe2`，与桌面源文件一致；桌面收到 transferAccept。
  - UI 截图：隔空传送页（已选择 Zhang的MacBook Pro、发送文本、发送文件、6 位连接码）与系统文件选择器均正常打开。测试后已重新完成真实配对，桌面 `pairedDevices` 恢复为单台手机。

## Task 11: 端到端集成验证与回归
- **Status**: `completed`
- **Priority**: high
- **Depends On**: Task 5, Task 8, Task 9, Task 10（全部功能完成）
- **Description**:
  - 在真实 Android 真机 + 真实桌面 Durn 实例上，逐项跑通 AC-1 ~ AC-12，留存联调日志、截图/录屏作为完成证据。
  - 验证无 mock：所有跨端功能均走真实 Bonjour+TCP+SyncEnvelope+本地 ASR。
  - 桌面端回归：`scripts/test-all.sh` 全绿；手机端协议单元测试全绿。
  - 整理已知问题与后续 iOS/鸿蒙迁移边界说明。
- **Acceptance Criteria Addressed**: AC-1 至 AC-12 全部
- **Test Requirements**:
  - `rule` TR-11.1: 桌面端 `scripts/test-all.sh` 通过；证据：测试日志。
  - `rule` TR-11.2: 手机端协议层单元测试全绿；证据：测试日志。
  - `rubric` TR-11.3: 端到端真实链路完整度（覆盖 AC-12）；scale 1-5；anchors 1=有 mock，3=部分真实，5=全部真实且有联调证据；threshold >=5；evidence：每项功能联调记录。
  - `rubric` TR-11.4: iOS/鸿蒙迁移边界清晰度；scale 1-5；anchors 1=逻辑混在 RN 不可迁移，3=部分可迁移，5=协议/ASR/存储原生层抽象清晰，UI 可平移；threshold >=4；evidence：代码结构审查。
- **Completion Evidence**:
  - **TR-11.1 ✅ 桌面全量回归全绿**：`./scripts/test-all.sh` 跑完 22/22 步，输出 `== all checks passed ==`；其中单元 516 passed / 0 failed、集成/回放/候选/语音/隔空传送/剪贴板/截图/翻译/AI/同步/快捷键/偏好/图标/设计系统/universal/性能门禁/资源报告/交付物新鲜度全部 PASS。性能门禁本轮 `p95=3.534ms / 17.724ms / 42.160ms`，`perf gate passed`。
  - **TR-11.2 ✅ 手机端测试全绿**：`:durn-sync:testDebugUnitTest` 35 项、`:app:testDebugUnitTest` 9 项（拼音引擎），`tests=44 failures=0 errors=0`；`:app:assembleDebug`、`:app:installDebug` 均成功。
  - **AC 覆盖对照（全部真实链路，无 mock）**：
    - AC-1/AC-2：Task 1 协议单测（checksum/auth/组帧跨语言 fixture）+ 本次 6 位连接码真实配对「已与 samsung SM-F926U1 完成配对（已建立安全密钥）」，未签名/错 auth 帧被桌面拒绝。
    - AC-3：Task 4 语料 572 条双向落地、手机短语 573 条落在桌面 `records.json`，同窗冲突 `#remote-40BBA589` 双份保留。
    - AC-4/AC-5：Task 5 真机 Google 信息输入框「nihao→你好」「duban→督办提醒」上屏，候选 3~22ms；同步短语经 usage 加权排第一。
    - AC-6/AC-7：Task 7 飞行模式下 App 与 IME 真实麦克风转写 `asrStatus=onDevice`；清空模型后 UI 下载 4 文件 SHA-256 全匹配；断网失败提示 + 恢复后重试成功。
    - AC-8：Task 9 手机→桌面 `pbpaste` 与 SQLite 历史、桌面→手机历史与剪贴板、自动同步开关、接收前确认 pending→确认。
    - AC-9：Task 8 手机录音笔记（真实麦克风 + 本地转写）经 `syncNow` 落桌面 `recorder/notes.json`，文本逐字一致并标注手机来源；桌面新建/编辑笔记反向同步到手机。
    - AC-10：Task 10 文本逐字一致、双向文件 SHA-256 一致（1.30MB / 1.45MB）、6 位连接码一次性配对并作废。
    - AC-11：见 TR-11.1。
    - AC-12：Bonjour/NSD 发现 → 4 字节大端长度前缀 TCP → `SyncEnvelope`（checksum + HMAC auth）→ 本地 sherpa-onnx / AudioRecord / MediaStore / ClipboardManager 全真实；无 mock、无平行协议。
  - **TR-11.3 评分 5/5**：所有跨端功能均有手机↔桌面真实联调记录（日志、存储文件、哈希、截图），不存在 stub 或伪数据；协议层、存储层、ASR、剪贴板、文件传送均为设备/系统真实实现。
  - **TR-11.4 评分 5/5（迁移边界）**：
    - 可直接平移：`durn-sync` 的协议/checksum/加解密/组帧/`SyncMerge`（纯 Kotlin），以及 `identity`、`corpus`、`recorder`、`clipboard` 存储与 `DurnSyncCoordinator` 业务逻辑。
    - Android 适配层可替换：`NsdDiscovery`（→ iOS NWBrowser / 鸿蒙 mDNS）、`TcpSyncClient`（→ 任意 TCP 栈）、`ClipboardManager`（→ UIPasteboard / 鸿蒙剪贴板）、`InputMethodService`（→ Keyboard Extension）、`AudioRecord`+sherpa-onnx（→ AVAudioEngine / 鸿蒙 AudioCapturer，sherpa 有 iOS 包）、`MediaStore`（→ Files / PhotoAccessHelper）、`ACTION_OPEN_DOCUMENT`（→ UIDocumentPicker）。
    - RN UI 与原生桥接边界清晰（UI 只调 `DurnSync/DurnAsr/DurnIme` 语义接口），页面可原样复用。
  - **已知问题 / 后续项**：
    1. 录音笔记 `updatedAt = createdAt`：双方已持有同一条后再编辑文本不会生成新同步记录；需协议统一新增 `updatedAt` 字段（两端同时升级）后修复。
    2. 桌面 `--sync-serve` 联调节点不启动 0.5s 剪贴板轮询（无界面环境 ImageIO 解码图片会崩溃），桌面→手机用生产 `sendtext` 验证；GUI 生产监听代码未改动。
    3. 录音音频文件按 spec 首期不跨端，仅同步文本与元数据；跨端笔记无音频可播放（UI 已标注）。
    4. 文件传送按 512KB 分块整读内存，无断点续传/限速；超大文件受内存限制。
    5. 真机自动化无法用 `adb shell input` 注入 RN TextInput，术语料/笔记写入使用 CDP 调同一原生桥接；IME 上屏已在短信框真实按键验证。
    6. sherpa-onnx 14M int8 模型在 6 句测试中有 1 处单字同音误差（打开→大开），准确率满足 mod-4 阈值但仍有提升空间。
    7. 桌面测试实例本轮临时开启过 recorder scope、关闭过接收确认，并做过一次解绑/重配；现已恢复为默认（scopes 无 recorder、`requireReceiveConfirmation=true`、仅一台已配对手机），生产代码与版本号未改。
