# 启椟 Durn 手机端（Android 先行）- 产品需求规格

## Overview
- **Summary**: 在现有 macOS 桌面端 Durn 稳定运行的基础上，开发与之匹配的手机端。首期 Android，架构上预留 iOS / 鸿蒙（RNOH）迁移能力。手机端与桌面端通过已有的局域网 `SyncEnvelope` 协议真实对接（不引入 mock、不新建平行协议），实现：系统键盘拼音/短语输入与语料同步、本地语音输入、设备绑定、剪贴板历史同步、AI 录音笔转录跨端同步显示、隔空传送文件/文本。
- **Purpose**: 让用户在手机上获得与桌面一致的个性化输入与跨端协作体验，数据本地优先、端到端直连，不依赖云端。
- **Target Users**: 已使用桌面端 Durn、希望在手机上复用个人词库/短语/偏好，并在手机与电脑间传递文本、文件、剪贴板和录音转录的用户。

## Goals
- G1 手机端可在 Android 上作为系统输入法使用，提供拼音 + 短语输入，候选与桌面端语料/个性化数据定期双向同步。
- G2 手机端提供本地离线语音输入（无网络可用），缺失模型时自动下载最佳本地中文模型。
- G3 手机端可与桌面端设备绑定（同一局域网），绑定后同步剪贴板历史，并在两端互传文件/文本（隔空传送）。
- G4 手机端可启动 AI 录音笔，在手机侧录音并本地转写为文本，转写结果以"录音转换事务"同步到桌面端，两端同步显示。
- G5 架构基于 React Native（UI/业务层）+ 原生 Android 模块（IME/音频/ASR/Bonjour-TCP 协议），代码位于本仓库 `mobile/`，为 iOS / 鸿蒙迁移预留清晰边界。
- G6 所有跨端交互走桌面端现有真实 `SyncEnvelope` 协议，端到端真实数据流，禁止 mock 或假装实现。

## Non-Goals
- 不在首期实现 iOS / 鸿蒙端的完整交付（仅架构预留）。
- 不做云端账号、云同步服务或服务器中转（保持 local-first、端到端直连）。
- 不实现手机端的完整 AI 聊天客户端、Agent 编排、语义向量召回。
- 不改变桌面端现有已稳定功能的行为；桌面端改动仅限**新增**对接点（新增同步 scope / 接收展示），并保持向后兼容。
- 不实现手机端对手机端的互传（首期仅手机↔桌面）。
- 不做复杂可配置项，全部采用最佳实践默认值初始化。

## Background & Context

### 已冻结的技术决策（2026-12-07 用户确认）
1. UI 框架：**React Native**（安卓先行，iOS/鸿蒙后续按同架构迁移，鸿蒙走 RNOH）。
2. 工程位置：本仓库 **`mobile/`** 子目录，与桌面端共享协议与集成测试。
3. 范围：**移动端 + 必要的桌面端扩展**（新增录音转录同步 scope，复用现有 TCP/Bonjour 服务）。
4. 本地 ASR：**sherpa-onnx 中文模型**（Paraformer / Whisper 量化 ONNX），无模型时自动下载。

### 桌面端真实接口（规格锚点，禁止偏离）
以下均来自仓库现有源码，手机端必须**严格按此实现互操作**：

- **发现与传输**（`Sources/DurnSync/LANTransport.swift`）：
  - Bonjour 服务类型 `_durn-sync._tcp`，域 `local.`；TXT 记录字段：`id`(设备ID)、`n`(名称)、`m`(硬件型号)、`d`(pairDigest)、`v`("1")。
  - TCP 帧：**4 字节大端长度前缀 + JSON body**，单帧最大 8MB；每次发送新建 TCP 连接（非常驻），首包失败 0.3s 后自动重试一次，connect 超时 3s。
- **统一信封**（`Sources/DurnSync/SyncModels.swift`）：`SyncEnvelope` JSON，字段 `protocolVersion`(=1)、`messageID`、`kind`、`deviceID`、`deviceName`、`deviceModel?`、`pairDigest`、`channel`(lan/bluetooth)、`scopes[]`、`records[]`、`note?`、`timestamp`、`checksum`、`senderPublicKey?`、`auth?`。
  - `SyncRecord`：`id` / `scope` / `content`(JSON 字符串或纯文本) / `updatedAt` / `deviceID` / `deleted`。
- **校验**：`checksum` = FNV-1a 64 位（offset `0xcbf29ce484222325`，prime `0x100000001b3`），seed 为 `kind|deviceID|timestamp|scopes(逗号连接)|note`，每条记录追加 `|id:updatedAt:fnv(content)`。`envelope.isValid` 必须通过，否则桌面端丢弃。
- **配对与鉴权**（`Sources/DurnSync/PairSecurity.swift`、`DeviceIdentity.swift`）：
  - 每台设备持久化一对 X25519 密钥；配对时交换公钥，共享密钥 = HKDF-SHA256(salt=`durn-pair-v1`, info=`durn-pair-v1|<两 deviceID 字典序以 |> 连接>`, 32 字节)，base64。
  - `auth` = HMAC-SHA256(canonicalPayload, sharedKey) base64；`canonicalPayload` 以 `\u{1F}` 连接固定字段（含 `timestamp.bitPattern` 十六进制、`scopes` 排序后逗号连接），每条记录以 `id:scope:updatedAt(bitPattern hex):deviceID:deleted:fnv(content)(hex)` 连接。配对后桌面端 `isTrusted` 强校验 `auth`，不匹配一律拒绝 snapshot/transfer。
  - 串码：持久码格式 `DURN-XXXX-XXXX`（字母表不含 0/1/I/O）；`digest` = FNV 十六进制 `%016llx`。另有 6 位临时连接码（5 分钟 TTL，仅传 digest）。
- **消息类型**：`pairRequest / pairAccept / pairReject / snapshot / delta / ack / transferRequest / transferAccept / transferReject / hello / ping`。
- **同步 scope**（现有）：`dictionary / phrases / prompts / preferences / clipboard / glossary`。`recorder` 目前**不存在**——需在桌面端新增。
- **文本传送**（`LocalSyncCoordinator.sendText`）：`transferRequest` + 单条 `SyncRecord`(content=文本, scope=clipboard) + `note`=标签。
- **文件传送**（`LocalSyncCoordinator.sendFile`）：按 512KB 分块 base64，每块一个 `transferRequest`，`note` = `FileTransferMeta` JSON `{type:"file", name, size, transferID, index, count}`；接收端收齐后重组、需接收端确认、保存到下载目录。
- **剪贴板自动同步**：`note == "剪贴板自动同步"` 且双方开启时免确认直写。
- **录音笔记**（`DurnRecorderModel.swift`）：`DurnRecorderNote` = `{id, title, createdAt, duration, audioFileName, transcript, asrStatus}`，存 `notes.json`（`Application Support/Durn/recorder`），目前仅本机、不随同步外发。

### 关键架构事实
- Android 系统键盘是原生 `InputMethodService`，**不能用 RN 实现**；RN 仅承载 App UI（设备/配对、设置、录音列表、隔空传送、剪贴板历史、模型管理）。IME、音频采集、ASR 推理、Bonjour-TCP 协议客户端均为原生 Android（Kotlin）模块，通过 RN Bridge 暴露给 JS。
- iOS / 鸿蒙迁移边界：协议客户端、ASR 推理、语料存储的核心逻辑用 Kotlin Multiplatform 或纯 Kotlin 模块抽象，UI 层 RN（鸿蒙走 RNOH）；IME 各端各自原生实现。

## Functional Requirements

### FR-1 工程骨架与共享协议层
- FR-1.1 在 `mobile/` 下初始化 React Native（Android 先行）工程，含原生 Android 模块目录。
- FR-1.2 实现与桌面端**字节级兼容**的协议客户端：Bonjour 发现 `_durn-sync._tcp`、TCP 长度前缀帧、`SyncEnvelope` 编码/解码、FNV-1a checksum、X25519 + HKDF-SHA256 配对、HMAC-SHA256 签名/验签。
- FR-1.3 协议客户端与 RN UI 解耦，可被 IME / 录音 / 传送模块复用，并有单元测试覆盖 checksum / 签名 / 组帧的与桌面端互操作一致性。

### FR-2 设备发现、绑定与连接
- FR-2.1 手机端生成持久设备身份（`deviceID` / `pairCode`=`DURN-XXXX-XXXX` / 设备名 / 硬件型号 / X25519 密钥对），安全存储（Android Keystore / EncryptedSharedPreferences）。
- FR-2.2 手机端发现局域网内桌面端（解析 TXT 的 id/n/m/d），展示在线设备列表。
- FR-2.3 支持两种配对：输入桌面端显示的持久串码，或桌面端输入手机显示的串码；完成 X25519 公钥交换与共享密钥派生，双方互存 `PairedDevice`。
- FR-2.4 桌面端需能正确识别 Android 设备型号（`DeviceModel` 对未知型号有优雅回退，不崩溃）。
- FR-2.5 配对后所有消息带 `auth` 并通过桌面端 `isTrusted` 校验；未配对设备的 snapshot/transfer 被桌面端拒绝。

### FR-3 语料与个性化数据同步
- FR-3.1 手机端与桌面端按 `dictionary / phrases / prompts / preferences` scope 双向同步（snapshot + delta），冲突遵循桌面端 `SyncMerge` 策略（远端仅在明显更新时覆盖，否则保留本地并生成 `#remote-` 冲突记录）。
- FR-3.2 手机端将同步到的语料落到本地存储，供键盘 IME 与语音后处理消费。
- FR-3.3 提供"立即同步"与（可选）自动同步开关；默认配置采用最佳实践（局域网发现已配对即自动同步可关闭，默认手动触发更可控）。

### FR-4 系统键盘（拼音 / 短语）
- FR-4.1 实现 Android `InputMethodService`，可在系统设置中启用为默认输入法。
- FR-4.2 提供 QWERTY 拼音键盘，输入拼音后从本地语料（同步的 dictionary + 内置基础词库）召回候选，候选栏横向/纵向展示，数字键/点击选词上屏。
- FR-4.3 支持短语输入（从同步的 phrases 召回）与中英文基本切换。
- FR-4.4 候选排序融合同步下来的 personalization/preferences（使用频次/权重）。
- FR-4.5 采用最佳实践默认配置，无复杂设置项；键盘稳定性不低于系统基础输入要求。

### FR-5 语音输入（本地离线）
- FR-5.1 在键盘 IME 与 App 内均可触发语音输入：原生采集音频 → 本地 sherpa-onnx 推理 → 文本。
- FR-5.2 首次使用无模型时，自动下载最佳中文本地模型（默认 sherpa-onnx Paraformer/Whisper 量化版）到应用私有目录；下载失败给出明确提示与重试。
- FR-5.3 转写文本可直接上屏到当前输入框（IME 场景）或写入 App 文本区；全程本地处理，不依赖网络（模型下载除外）。
- FR-5.4 对齐桌面端 `DurnASRBackends` 生命周期语义：start/stop/cancel，返回 `(transcript, asrStatus)`，状态含 onDevice/unavailable/partial/manual。

### FR-6 剪贴板历史同步
- FR-6.1 手机端复制的文本可同步到桌面端剪贴板历史（走 scope=clipboard 的 transferRequest 或自动同步）。
- FR-6.2 桌面端复制的文本可同步到手机端剪贴板（手机端写入系统剪贴板）。
- FR-6.3 支持剪贴板历史列表在手机端查看（最近 N 条），与桌面端历史同源。
- FR-6.4 自动同步默认关闭，需用户显式开启；接收遵循桌面端确认策略。

### FR-7 AI 录音笔 + 转录跨端同步
- FR-7.1 手机端可启动/停止录音（原生音频采集），录音文件保存在手机私有目录。
- FR-7.2 手机端用本地 sherpa-onnx 将录音转写为文本（可实时或录音结束后转写）。
- FR-7.3 转写文本以"录音转换事务"同步到桌面端：桌面端新增 `SyncScope.recorder`（或等价的 recorder meta 通道），收到后存入桌面 `DurnRecorderStore` 并在录音笔窗口显示，两端文本一致。
- FR-7.4 手机端录音列表与桌面端录音笔记通过该 scope 双向同步（标题/时长/转录文本/状态；音频文件首期不跨端传输，仅文本与元数据）。
- FR-7.5 桌面端扩展必须向后兼容：旧版桌面忽略未知 scope 不崩溃；新增 scope 不影响现有同步。

### FR-8 隔空传送（文件 / 文本）
- FR-8.1 手机端可向已绑定的在线桌面端发送文本（transferRequest）与文件（512KB 分块 base64 + FileTransferMeta）。
- FR-8.2 手机端可接收桌面端发来的文本与文件：文本写入剪贴板/历史，文件保存到手机下载目录，均遵循接收确认策略。
- FR-8.3 传送进度（文件分块计数）在两端可见；失败明确报错不静默丢弃。
- FR-8.4 支持 6 位临时连接码快速配对（5 分钟 TTL），与桌面端 `DurnAirTransferCode` 行为一致。

### FR-9 桌面端对接扩展（最小新增）
- FR-9.1 桌面端 `SyncScope` 新增 `recorder` case 及显示名，`SyncStore` 导出/接入桥接 `DurnRecorderStore`，`handleSnapshot/handleTransfer` 能接收并落地远端录音笔记。
- FR-9.2 桌面端录音笔窗口能展示来自手机的录音笔记（标注来源设备），并与本地笔记统一排序。
- FR-9.3 桌面端 `DeviceModel` 对 Android/iOS 型号有优雅展示回退（不编造、不崩溃）。
- FR-9.4 所有桌面端改动新增单元/集成测试，且现有 `test-sync` / `test-all` 不回归。

## Non-Functional Requirements
- **NFR-1 真实数据流**：所有跨端功能必须通过真实 Bonjour+TCP+SyncEnvelope 链路端到端跑通，禁止 mock、stub 或假装实现；提供手机↔桌面联调的可复现证据。
- **NFR-2 稳定性**：键盘 IME 不能导致目标应用卡顿或崩溃；协议客户端异常不能拖垮 App；弱网/断连有明确提示与重试。
- **NFR-3 本地优先与隐私**：语料/录音/剪贴板默认本地处理，端到端直连不经服务器；配对密钥安全存储；LAN 为明文 JSON（与桌面一致），需在可信网络使用并向用户说明。
- **NFR-4 性能**：拼音候选召回延迟符合输入法可用标准（<100ms 量级）；语音转写在中端 Android 机上对短音频可接受；文件分块传送不阻塞 UI。
- **NFR-5 默认配置**：无复杂设置项，首启即用最佳实践默认值。
- **NFR-6 可测试**：协议层有与桌面端一致的单元测试；端到端有手机↔桌面联调脚本/记录。
- **NFR-7 可迁移**：协议客户端、ASR、语料存储与 RN UI 边界清晰，便于后续 iOS / 鸿蒙迁移。

## Constraints
- **Technical**: 必须兼容桌面端现有 `SyncEnvelope` 协议（protocolVersion=1、FNV checksum、X25519/HKDF/HMAC 签名），不得修改桌面端既有消息语义；Android minSdk 以 RN 当前稳定要求为准；原生模块用 Kotlin；ASR 用 sherpa-onnx Android 绑定。
- **Business**: 保持 local-first，不引入云服务；不破坏桌面端现有稳定功能。
- **Dependencies**: sherpa-onnx Android 库与中文模型；React Native + 依赖；Android SDK / NDK；桌面端 Durn 同步服务（Bonjour + TCP 监听）必须运行。
- **Compatibility**: 桌面端旧版本收到新增的 `recorder` scope 必须优雅忽略（未知 scope 过滤），不崩溃。

## Assumptions
- 手机与桌面处于同一局域网（或可通过 Bonjour 发现 + TCP 直连）；首期不做跨网/中继。
- Android 设备可安装来自本仓库构建的 APK（测试期允许未知来源 / debug 签名）。
- 桌面端 Durn 已升级到包含 `recorder` scope 扩展的版本，才能完整体验录音转录同步；旧桌面端仅影响该 feature，其余功能不受影响。
- sherpa-onnx 中文模型可在 Android 上推理且体积/性能可接受。

## Acceptance Criteria

### AC-1: 协议客户端与桌面端字节级互操作
- **Type**: `rule`
- **Given**: 桌面端 Durn 同步服务运行，手机端协议客户端已实现
- **When**: 手机端构造一个 `pairRequest` 信封（正确 checksum 与 senderPublicKey）通过 TCP 长度前缀帧发送给桌面端监听端口
- **Then**: 桌面端成功解码且 `isValid == true`，进入配对流程
- **Pass Condition**: 抓包/日志确认桌面端收到并解码该帧，无 checksum 失败丢弃
- **Evidence**: 手机端协议单元测试 + 手机↔桌面联调日志

### AC-2: 配对与鉴权真实建立
- **Type**: `rule`
- **Given**: 手机端输入桌面端串码（或反之）
- **When**: 完成 pairRequest → pairAccept 握手
- **Then**: 双方派生相同共享密钥，互存为已配对设备；后续 snapshot/transfer 携带正确 `auth` 并通过桌面端 `isTrusted`
- **Pass Condition**: 桌面端日志显示"已与 <手机名> 完成配对（已建立安全密钥）"；一条未签名帧被桌面端拒绝
- **Evidence**: 联调日志 + 故意发送错误 auth 被拒的对照记录

### AC-3: 语料双向同步落地
- **Type**: `rule`
- **Given**: 手机与桌面已配对
- **When**: 任一端触发同步
- **Then**: dictionary/phrases/prompts/preferences 记录双向到达对端并落地本地存储，冲突按 SyncMerge 处理不静默覆盖
- **Pass Condition**: 桌面端一条个人词在手机端语料存储中出现，反之亦然
- **Evidence**: 两端存储内容对照 + 联调日志

### AC-4: Android 系统键盘可用
- **Type**: `rule`
- **Given**: 手机端 IME 已启用为默认输入法
- **When**: 在任意输入框输入拼音
- **Then**: 出现候选栏，选择后中文正确上屏到目标应用
- **Pass Condition**: 在系统短信/浏览器输入框中完成"你好"等常用词输入且上屏正确
- **Evidence**: 真机录屏或截图 + 操作记录

### AC-5: 语料驱动候选与短语
- **Type**: `rubric`
- **Dimension**: 键盘候选与同步语料的一致性
- **Scale**: 1-5
- **Anchors**: 1 = 候选与同步语料无关；3 = 基础词可用但个人词/短语未召回；5 = 同步的个人词与短语在对应拼音下正确召回且排序体现偏好
- **Pass Threshold**: >= 4
- **Evidence**: 同步一个桌面端自定义短语到手机，在键盘输入其触发拼音可召回该短语

### AC-6: 本地语音输入离线可用
- **Type**: `rule`
- **Given**: 手机端已下载本地 ASR 模型，断开网络
- **When**: 触发语音输入并说一句中文
- **Then**: 返回转写文本并可上屏；`asrStatus` 为 onDevice
- **Pass Condition**: 飞行模式下语音输入仍产出正确中文文本
- **Evidence**: 真机操作记录 + 转写结果截图

### AC-7: 模型缺失自动下载
- **Type**: `rule`
- **Given**: 手机端首次使用语音且无本地模型
- **When**: 触发语音输入
- **Then**: 自动下载最佳中文模型到私有目录，完成后可立即转写；下载失败有提示与重试
- **Pass Condition**: 清空模型目录后触发，观察到下载完成并成功转写一次
- **Evidence**: 下载日志 + 转写成功记录

### AC-8: 剪贴板历史双向同步
- **Type**: `rule`
- **Given**: 两端已配对且开启剪贴板同步
- **When**: 手机复制一段文本，或桌面复制一段文本
- **Then**: 文本出现在对端剪贴板历史中
- **Pass Condition**: 手机复制的文本在桌面剪贴板历史窗口出现，桌面复制的在手机历史列表出现
- **Evidence**: 两端历史列表对照截图

### AC-9: 录音转录跨端同步显示
- **Type**: `rule`
- **Given**: 两端已配对，桌面端已升级支持 recorder scope
- **When**: 手机端启动录音、停止、本地转写完成
- **Then**: 转写文本作为录音转换事务同步到桌面，桌面录音笔窗口显示该笔记（标注手机来源），两端文本一致
- **Pass Condition**: 手机端转录文本与桌面端显示文本逐字一致
- **Evidence**: 两端录音笔记对照截图 + 同步日志

### AC-10: 隔空传送文本与文件
- **Type**: `rule`
- **Given**: 两端已配对在线
- **When**: 手机向桌面发送一段文本和一个文件
- **Then**: 桌面经确认后收到文本（剪贴板/历史）与文件（下载目录），文件内容完整无损
- **Pass Condition**: 收到的文件 SHA-256 与发送端一致；文本逐字一致
- **Evidence**: 发送/接收文件哈希对照 + 文本对照

### AC-11: 桌面端扩展向后兼容
- **Type**: `rule`
- **Given**: 桌面端新增 recorder scope
- **When**: 运行现有 test-sync / test-all 回归
- **Then**: 全部现有测试通过，旧版协议对端（未知 scope）被过滤不崩溃
- **Pass Condition**: `scripts/test-sync.sh` 与 `scripts/test-all.sh` 通过
- **Evidence**: 测试输出日志

### AC-12: 无 mock 端到端真实链路
- **Type**: `rubric`
- **Dimension**: 跨端功能的真实数据流程度
- **Scale**: 1-5
- **Anchors**: 1 = 存在 mock/stub/假装实现；3 = 部分真实部分 mock；5 = 全部走真实 Bonjour+TCP+SyncEnvelope+本地 ASR，有端到端联调证据
- **Pass Threshold**: >= 5
- **Evidence**: 每项跨端功能的手机↔桌面联调记录（日志/截图/录屏）

## Open Questions
- [ ] sherpa-onnx 具体模型选型（Paraformer 中文 vs Whisper-small 量化）的体积/精度/速度权衡，首期默认值是否需要用户确认？（倾向默认 Paraformer-streaming-zh 或 whisper-small-int8，按下载验证结果定）
- [ ] Android IME 的拼音引擎：集成 librime(Android JNI) 还是基于同步语料实现轻量 Trie 引擎？（倾向轻量引擎 + 内置基础词库，避免 librime 移植成本，后续可升级）
- [ ] 是否首期就需要手机端发起配对时桌面端弹窗确认（复用现有 `requireReceiveConfirmation`），还是手机输入桌面串码即可自动配对？（遵循桌面现有策略：串码匹配 + 桌面确认）
