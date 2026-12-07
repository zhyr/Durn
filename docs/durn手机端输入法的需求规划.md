# durn 手机端输入法的需求规划

> 更新：2026-12-07 ｜ 状态：Android v1 已完成并通过端到端验收（iOS / 鸿蒙待启动）
>
> 交付与验收明细见 `.trae/specs/mobile-android-rn-v1/tasks.md`（Task 1–11 全部 `completed`）。

## 1. 背景与目标

桌面版 Durn 已稳定运行。手机端的目标是复用同一套同步协议与数据模型，提供与桌面一致的输入、语料、语音、录音与传送体验，Android 先行，架构上为 iOS / 鸿蒙预留迁移空间。

原始需求（保持不变）：

1. 基础键盘输入：支持拼音、短语，与桌面定期同步语料和个性化数据；无复杂配置，采用最佳实践默认值初始化。
2. 语音输入：使用手机侧本地模型；无模型时自动下载最佳本地化模型。
3. 设备连接与绑定：传文件、同步剪贴板历史。
4. AI 录音笔：手机侧录音并转文本，以「录音转换事务」视角同步到桌面，两端同步显示。
5. 隔空传送：手机与电脑之间传送文件、文本。
6. 优先 Android，验证通过后再扩展其他终端；架构基于 RN（或 Taro），支持 Android / iOS / 鸿蒙三端。

## 2. 当前进展（Android v1 已完成）

### 2.1 架构落地

- 跨端框架：React Native 0.88.1 + React 19.3.0（`mobile/`）。
- 原生层：Kotlin 模块 `mobile/android/durn-sync`（协议 / 加密 / 传输）与 `:app`（身份、存储、桥接、IME、ASR、传送）。
- 协议：与桌面 `Sources/DurnSync` 字节级一致的真实 `SyncEnvelope`，无 mock、无平行协议。
- 发现与传输：Bonjour / Android NSD `_durn-sync._tcp` → 4 字节大端长度前缀帧 → TCP。
- 安全：X25519 + HKDF-SHA256 派生共享密钥，HMAC-SHA256 `auth`；私钥仅存 EncryptedSharedPreferences，不暴露给 JS。
- 设计系统：语义色（科技蓝 / 蒂芙尼蓝 / 灰 / 警告橙），浅色、深色、跟随系统三态可用。

### 2.2 任务完成情况

| 任务 | 交付 | 关键证据 |
| --- | --- | --- |
| Task 1 协议客户端 | checksum / auth / 组帧 / 发现解析 | 35 项 JVM 单测，跨语言 fixture 全绿 |
| Task 2 RN 骨架 | 导航、桥接、加密存储、主题 | 真机启动 + 页面往返截图 |
| Task 3 配对连接 | pairRequest/Accept、信任设备、在线状态 | 真机配对日志、错误 auth 被拒 |
| Task 4 语料同步 | dictionary / phrases / prompts / preferences | 两端各 570+ 条落地，冲突双份保留 |
| Task 5 系统键盘 | 拼音引擎、候选、短语、中英、深浅色 | 短信框真实上屏，候选 3–22ms |
| Task 6 桌面 recorder scope | 新增 scope + 录音桥接 + 未知 scope 过滤 | 单测 + 桌面回归 |
| Task 7 本地语音 | sherpa-onnx 流式中文模型 + 自动下载 | 飞行模式真实麦克风转写，`onDevice` |
| Task 8 AI 录音笔 | 录音、本地转写、跨端同步、播放、编辑 | 两端笔记文本逐字一致 |
| Task 9 剪贴板 | 双向历史、自动同步开关、接收确认 | 桌面 `pbpaste` + SQLite、手机历史 |
| Task 10 隔空传送 | 文本、512KB 分块文件、6 位连接码 | 双向文件 SHA-256 一致 |
| Task 11 E2E 回归 | 全链路验证与收尾 | 桌面 `test-all` 22/22 全绿 |

### 2.3 质量基线

- 桌面：`./scripts/test-all.sh` → `== all checks passed ==`（22 步，单元 516 passed / 0 failed）。
- 手机：`:durn-sync:testDebugUnitTest` 35 项 + `:app:testDebugUnitTest` 9 项，0 失败；`app:assembleDebug` / `installDebug` 成功。
- 真机：Samsung SM-F926U1（Android，折叠屏内屏）。
- 联调事实：语料 580+ 条两端落地；录音笔记、剪贴板、文本、文件均以真实存储/系统剪贴板/哈希校验作为证据。

## 3. 功能需求与实现对应

### 3.1 基础键盘（需求 1）

- 纯 Kotlin 拼音引擎（轻量 Trie + 内置词库），候选栏、中英切换、退格、空格、回车、语音键。
- 交互与视觉对齐 Gboard：候选栏左侧展示 Durn 官方图标；退格键固定在键盘右上角；底部 `123 / ABC` 切换数字与符号键盘（1–0 首行 + 两行常用符号）。
- 折叠屏 / 平板适配：可用宽度 ≥ 600dp（展开内屏）时左右分栏、中间留空便于双手输入；折叠外屏与普通手机为整幅键盘；旋转 / 折叠后自动重建布局。
- 按键反馈默认开启：系统按键音（`FX_KEYPRESS_STANDARD`）+ 键盘触感（`KEYBOARD_TAP`），偏好键 `key_sound` / `key_haptic`（默认 true）可按需关闭。
- 同步语料驱动候选：桌面短语按触发码召回（如 `duban → 督办提醒 → 请尽快督办此事项`），并结合使用频次加权排序。
- 键盘配置保持默认最佳实践：启用即用，不要求用户配置；浅/深色跟随系统。
- 语料同步范围：dictionary / phrases / prompts / preferences；冲突按 `SyncMerge` 保留双份（`<id>#remote-<deviceID8>`），不静默覆盖。

### 3.2 语音输入（需求 2）

- 模型：sherpa-onnx 1.12.18 + 流式 zipformer 中文 14M int8（4 个文件，约 25MB）。
- 自动下载：优先 `hf-mirror.com`，回退 `huggingface.co`；逐文件重试、`.part` → SHA-256 校验 → 原子 rename；下载进度与失败原因在 UI 明确展示，可重试。
- 识别：AudioRecord 16kHz 单声道，流式解码；App「语音输入」页与系统键盘「语音」键共用 `DurnAsrBackend`。
- 离线：飞行模式下真实麦克风转写成功，`asrStatus=onDevice`；2–4 秒音频端侧推理约 70–140ms（预热后）。
- 上屏：键盘语音结束后直接写入当前输入框；App 页展示转写文本与延迟。

### 3.3 连接、绑定、文件与剪贴板（需求 3）

- 发现与配对：NSD 发现桌面 `_durn-sync._tcp`，支持桌面串码与 6 位临时连接码（5 分钟有效、成功即作废、网络只传 digest）。
- 已配对设备持久化信任状态与共享密钥；同步/传送均需通过 `isTrusted` 与 HMAC 校验。
- 剪贴板历史：双向同步，最多保留 100 条；自动同步默认关闭，开启后复制即发送；接收遵循「接收前确认」策略；桌面端写入系统剪贴板与历史库。
- 文件：文本与文件均支持双向传送；文件按 512KB 分块 base64，接收端校验大小并写入下载目录。

### 3.4 AI 录音笔（需求 4）

- 手机侧录音 + 本地转写，笔记包含标题、时长、音频文件名、转录文本、`asrStatus`、来源设备。
- 使用桌面同构的 `recorder` scope 同步（`recorder:<noteID>`，JSON 字段与桌面 `DurnRecorderNote` 一致）。
- 桌面录音笔统一展示本地与手机笔记，标注「来自他端」；文本逐字一致。
- 手机端支持播放本地音频、查看与编辑转录文本；断网录音可用，恢复网络后补齐同步。
- 首期音频文件不跨端，仅同步文本与元数据（跨端笔记显示「仅文本」）。

### 3.5 隔空传送（需求 5）

- 文本：手机 → 桌面 `transferRequest`，桌面经确认（或测试节点自动确认）写入剪贴板/历史；反之亦然。
- 文件：512KB 分块传输，`note` 为与桌面同构的 `FileTransferMeta`（type/name/size/transferID/index/count）；接收端重组后校验大小与 SHA-256。
- 手机接收文件保存到 `Download/Durn/`（MediaStore，无需存储权限）；桌面接收保存到下载目录。
- UI：在线目标选择、文本发送、系统文件选择器、分块进度、接收/拒绝待确认文件、6 位连接码配对。

### 3.6 多端架构（需求 6）

- 已选 RN（非 Taro）：共享 UI 与交互，跨端能力由原生桥接提供。
- 协议、加密、合并、存储、ASR 均在原生层，RN 只调语义接口（`DurnSync` / `DurnAsr` / `DurnIme`）。
- iOS / 鸿蒙迁移边界见第 6 节。

## 4. 技术要点

- 协议帧：4 字节大端长度 + JSON body，单帧 ≤ 8MB；每次发送新建连接，首包失败 0.3s 重试，connect 3s 超时。
- 信封：`SyncEnvelope` 含 kind、deviceID/deviceName、deviceModel、pairDigest、channel、scopes、records、note、timestamp、checksum、auth；checksum 为 FNV-1a 64。
- 记录：`SyncRecord` 含 id、scope、content、updatedAt、deviceID、deleted；语料与录音共用一套合并算法（tolerance 1.0s）。
- 存储：EncryptedSharedPreferences（身份）、SharedPreferences JSON（语料 / 录音 / 剪贴板）、MediaStore（接收文件）、应用私有目录（录音 WAV）。
- 时间戳：录音笔记沿用桌面 `updatedAt = createdAt` 语义；已在已知问题中记录其编辑传播限制。

## 5. 后续规划

### P0（下一阶段）

1. 协议升级：录音笔记新增独立 `updatedAt`，支持「已同步笔记」的跨端编辑传播（双端同时升级，保持向后兼容）。
2. 桌面设置页显式暴露 recorder scope 开关（默认关闭，需用户主动开启；当前验收时临时开启已恢复默认）。
3. 语音模型管理页：模型选择（14M / 更大模型）、存储占用、删除与重新下载。
4. 文件传送健壮性：分块进度持久化、失败重传、断点续传、限速与大文件流式读取。
5. 传送历史与失败重试入口；多在线设备时的目标选择与广播策略。

### P1（多端）

6. iOS：`NWBrowser`/`NetService` 发现、`UIPasteboard`、`AVAudioEngine` + sherpa-onnx iOS 包、Keyboard Extension、Files 导出。
7. 鸿蒙：mDNS、剪贴板、输入法扩展、AudioCapturer、文件保存适配；复用同一协议与测试向量。
8. 隐私与安全：配对设备管理（解绑/重命名）、传送审计、敏感内容提示。

## 6. 已知限制与风险

1. **录音笔记编辑传播**：双方已持有同一笔记后再编辑转录，因 `updatedAt = createdAt` 不会产生新的同步记录；需 P0-1 协议升级。
2. **音频不跨端**：首期仅文本与元数据；跨端笔记无音频可播放（UI 已提示）。
3. **文件传输内存占用**：整文件读入内存后分块，超大文件受限；无断点续传。
4. **语音准确率**：14M int8 模型在 6 句测试中 5 句逐字正确，1 处单字同音误差（打开→大开）。
5. **联调节点差异**：`--sync-serve` 测试节点不运行剪贴板轮询（无界面环境解码图片会异常），桌面→手机剪贴板用生产 `sendtext` 验证；GUI 生产监听逻辑未改动。
6. **真机自动化**：`adb shell input` 无法注入 RN TextInput，术语料/笔记写入通过 CDP 调用同一原生桥接；IME 上屏已在短信框用真实按键验证。
7. **桌面回归基线**：本轮桌面测试实例曾临时开启 recorder scope、关闭接收确认并解绑重配一次，现已恢复默认；桌面版本号未改动。

## 7. 验收基线（可复现）

```bash
# 手机端构建与测试
cd mobile/android
JAVA_HOME=/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home \
ANDROID_HOME=~/Library/Android/sdk \
./gradlew :durn-sync:testDebugUnitTest :app:testDebugUnitTest :app:installDebug

# 桌面端全量回归（含同步/剪贴板/文件传送/性能/交付物新鲜度）
./scripts/test-all.sh
```

验收证据（截图、日志、哈希、两端存储对照）逐项记录在 `.trae/specs/mobile-android-rn-v1/tasks.md`。

## 8. 演进原则

- 只走真实数据流：Bonjour/NSD + TCP + `SyncEnvelope` + 系统 API，禁止 mock / fake / 平行协议。
- 协议字段、id 规则、时间戳语义与桌面保持一致；新增能力通过 scope / kind 扩展，旧对端过滤未知 scope 不崩溃。
- 桌面端不回归、不改版本号；桌面改动需通过 `test-all`。
- 默认配置即最佳实践：用户无需配置即可输入、语音、同步；高级能力（自动同步、接收确认）显式开关。
- UI 语义化设计系统，浅色 / 深色 / 跟随系统三态可用，交互文案与状态基于真实数据。
