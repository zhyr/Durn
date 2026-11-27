# Durn 版本 / 更新 / Apple 签名公证 — 发布配置与数据流

> 参考 `/Users/rye/work/DAGit` 的 `scripts/VERSION` + `scripts/release/env.example` +
> `package.sh` + `notarize.sh` 模式，按输入法的 **app 与 pkg 双产物**形态扩展。
> 工程只提供**文件与流程**，所有证书、账号、URL 参数由维护者填在
> `scripts/release/.env`；该文件已被 `.gitignore` 忽略，权限设为 `600`。

## 1. 你只需要填一个文件

```bash
cp scripts/release/env.example scripts/release/.env   # 已自动创建，勿覆盖已填写的内容
$EDITOR scripts/release/.env
./scripts/release/check-config.sh                     # 只显示「已配置/缺失」，不打印密钥
```

| 分组 | 变量 | 何时必填 | 从哪获取 |
|---|---|---|---|
| 签名 | `DURN_SIGN_IDENTITY` | `--sign` / `--notarize` | `security find-identity -v -p codesigning` 里的 `Developer ID Application: …` |
| 签名 | `DURN_PKG_SIGN_IDENTITY` | 同上 | 同命令里的 `Developer ID Installer: …`（与 app 证书不同） |
| 签名 | `DURN_TEAM_ID` | 可选 | developer.apple.com → Membership |
| 公证 A | `APPLE_ID` / `APPLE_TEAM_ID` / `APPLE_APP_SPECIFIC_PASSWORD` | 三选一 | appleid.apple.com → App 专用密码 |
| 公证 B | `APPLE_API_KEY` / `APPLE_API_ISSUER` / `APPLE_API_KEY_PATH` | 三选一，CI 推荐 | App Store Connect → 用户和访问 → 集成 → 团队密钥；`.p8` 不进 git |
| 公证 C | `DURN_NOTARY_PROFILE` | 三选一 | `xcrun notarytool store-credentials` 保存的 keychain profile |
| 更新 | `DURN_UPDATE_FEED_URL` | 客户端「检查更新」 | 一个可公开访问的 `https://…/appcast.json` |
| 更新 | `DURN_DOWNLOAD_BASE_URL` | appcast 里下载链接 | 安装包所在目录的 https 根地址 |
| 更新 | `DURN_RELEASE_NOTES_URL` | 可选 | 发布说明页；留空回退社区 |
| 关于页 | `DURN_COMMUNITY_URL` | 已给默认值 | 默认 `https://haxitag.com/community/durn` |
| 关于页 | `DURN_SUPPORT_URL` / `DURN_FEEDBACK_URL` | 建议填 | 帮助中心 / 反馈表单 / `mailto:`；留空自动回退社区页 |
| 发布 | `DURN_GITHUB_REPO` / `DURN_PUBLISH_COMMAND` | `--publish` 时二选一 | `owner/repo` 或自定义上传命令 |
| 元信息 | `DURN_CHANNEL` / `DURN_BUILD_NUMBER` | 可选 | 默认 `stable` / `YYYYMMDDHHMM` |

**凭据安全**：`check-config.sh` 只输出 `[已配置]/[未配置]`，不打印值；
`notarize.sh` 的认证参数只进 `xcrun` 命令行，不写日志；`.env`、`*.p8`、`*.p12` 均不进 git。
`APPLE_*` 与 `DURN_*` 都不会被写进 app 的 Info.plist 或 Swift 常量——只有 URL / 渠道 / 版本号会。

## 2. 版本真源

唯一真源是 `scripts/VERSION`（当前 `0.1.0`）。改版本只走一个入口：

```bash
./scripts/bump-version.sh 0.2.0
```

它会调用 `scripts/sync-version.sh`，把版本同步到：

1. `packaging/Info.plist` 的 `CFBundleShortVersionString`（模板只存稳定字段）；
2. `Sources/DurnProtocol/DurnReleaseConfig.swift`（编译期常量：版本、渠道、社区/支持/反馈/更新 URL）。

每次 `build-app.sh` 再往 **app 副本**的 Info.plist 注入动态值：
`CFBundleVersion`(build number)、`DurnGitCommit`、`DurnReleaseChannel`、
`DurnCommunityURL` / `DurnSupportURL` / `DurnFeedbackURL` / `DurnUpdateFeedURL` / `DurnReleaseNotesURL`。
运行时 `DurnBuildInfo.current` 优先读 plist，命令行二进制无 plist 时回退到编译期常量。

`build-pkg.sh`、`package.sh`、`install-dev.sh` 一律从 `scripts/VERSION` 取版本，不再各读 plist。
`install-dev.sh` 按 `notarized → signed → unsigned` 优先级选择安装包。

## 3. 数据流（一条命令串起来）

```
scripts/VERSION ──sync-version.sh──> Info.plist 模板 + DurnReleaseConfig.swift
scripts/release/.env ──durn_init────> build-app.sh 注入动态 plist 字段
        │
        ├─ test-all.sh（正式发布绝不跳过门禁）
        ├─ build-app.sh             → dist/Durn.app（ad-hoc 签名）
        ├─ release/sign.sh --app    → Developer ID + Hardened Runtime
        ├─ release/notarize.sh --app→ submit → staple（ticket 落到 app）
        ├─ build-pkg.sh（DURN_REUSE_APP=1）→ Durn-<V>-unsigned.pkg
        ├─ release/sign.sh --pkg   → Durn-<V>-signed.pkg
        ├─ release/notarize.sh --pkg → Durn-<V>-notarized.pkg
        ├─ package.sh（DURN_REUSE_APP=1）→ Durn-<V>-macos-universal.zip (+.sha256)
        ├─ make-appcast.sh          → dist/appcast.json + SHA256SUMS-<V>.txt
        └─ publish.sh（可选）       → GitHub Release 或自定义上传命令
                                        │
   客户端「检查更新」 <── HTTPS GET ────┘
```

**顺序不能改**：app 公证后若被 `build-pkg.sh` / `package.sh` 重新构建，
新的 ad-hoc 二进制会覆盖签名与 staple ticket。因此发布流程用 `DURN_REUSE_APP=1`
让两个脚本复用同一个 app；`build-app.sh` 在该变量下直接返回。

`notarize.sh` 还有两道防呆：
- 提交前检查 app 必须由 `Developer ID Application` 签名，pkg 必须由 `Developer ID Installer` 签名；
  ad-hoc 包直接拒绝，**不会浪费一次 Apple 提交**；
- `notarytool submit --wait` 即使返回 `status: Invalid` 也可能退出 0，脚本解析日志确认
  `status: Accepted` 才继续 staple，否则打印 submission id 与日志路径。

## 4. 命令速查

```bash
./scripts/release/check-config.sh                    # 配置体检
./scripts/release/release.sh                         # ad-hoc：本机评估包
./scripts/release/release.sh --sign                  # 仅 Developer ID 签名
./scripts/release/release.sh --notarize              # 签名 + Apple 公证 + staple
./scripts/release/release.sh --notarize --publish    # 再发布
./scripts/release/publish.sh                        # 单独发布 appcast + 安装包
./scripts/release/make-appcast.sh                   # 仅重建 appcast

"dist/Durn.app/Contents/MacOS/Durn" --print-version   # 校验注入结果
"dist/Durn.app/Contents/MacOS/Durn" --check-update    # 退出码 0 最新 / 3 有新版 / 2 未配置 / 1 失败
sudo ./scripts/install-dev.sh → 注销重登 → ./scripts/install-dev.sh --verify
```

`packaging/entitlements.plist` 里只有 `com.apple.security.cs.disable-library-validation`：
默认中文引擎是自研 C++17 内核，不加载第三方库；但可选 Rime 兼容路径会 `dlopen`
系统 Squirrel 的 `librime.1.dylib`，Hardened Runtime 默认会拒绝不同 Team ID 的库。

## 5. appcast 与客户端更新

`dist/appcast.json` 由产物哈希自动生成并回读校验：

```json
{
  "schemaVersion": 1,
  "channel": "stable",
  "generatedAt": "...",
  "releases": [{
    "version": "0.1.0", "buildNumber": "20261126…", "channel": "stable",
    "minimumSystemVersion": "12.0", "publishedAt": "...",
    "releaseNotesURL": "https://…",
    "downloads": [
      {"kind":"pkg","url":"https://…/Durn-0.1.0-notarized.pkg","sha256":"…","size":…},
      {"kind":"zip","url":"https://…/Durn-0.1.0-macos-universal.zip","sha256":"…","size":…}
    ]
  }]
}
```

客户端行为（`DurnUpdateChecker`，`Sources/DurnProtocol/DurnBuildInfo.swift`）：

- 只向 `DURN_UPDATE_FEED_URL` 发**一个 HTTPS GET**，请求头只有 `Accept: application/json`；
  不上传版本、设备、串码、词库或任何输入内容；`http`/`file`/无 host 一律拒绝。
- 按语义化版本比较，过滤渠道与 `minimumSystemVersion`，取最高可用版本。
- **只提示，不自动下载、不自动安装**（装到 `/Library/Input Methods` 需要管理员权限）。
- 默认完全不联网：「检查更新」按钮手动触发；「打开偏好设置时检查更新」偏好默认关闭
  （`DurnSettings.checkUpdatesOnLaunch`，旧偏好 JSON 缺键时兼容解码仍为 `false`）。

## 6. 关于页

- 版本号：`启椟 Durn 0.1.0 · build … · commit … · stable`，数据来自 `DurnBuildInfo.current`；
- 社区：`https://haxitag.com/community/durn`（默认，可在 `.env` 覆盖）；
- 帮助与支持 / 提交反馈：读 `DURN_SUPPORT_URL` / `DURN_FEEDBACK_URL`，未填回退社区页；
- 复制诊断信息：版本、macOS、架构、Bundle ID、引擎与词库条数，**不含输入内容与个人词库**；
- 软件更新：检查更新 / 打开更新页面，状态显示在页面与窗口底部。

## 7. 当前状态与验收清单

- 已验证（2026-11-27 K-033 收尾）：`test-all.sh` **10 步全绿**（单测 `230/0`、集成 `4/0`、
  重放通过、候选窗 `5→5 / 7→7`、语音 composer `healthy=true`、
  隔空传送两页 `healthy=true`、剪贴板历史两页 `healthy=true`、
  提示词 / 常用语两页 `healthy=true`、universal `4/4`）；
  `package.sh` / `build-pkg.sh` exit 0；app 与 4 个 CLI 实测 `x86_64 arm64`。
- **本轮最终产物（含 K-026 ~ K-033）**：
  - `dist/Durn-0.1.0-macos-universal.zip`
    sha256 `9b7ddc3dd8c03bfbf0b3152b158eb551edd101a7bf7baa7d95d52e1ae5f917b5`
  - `dist/Durn-0.1.0-unsigned.pkg`（ad-hoc 未签名，系统级安装用）
    sha256 `7ba2f28bff6a9a542ea34b9e7751841b1e09b675ccb5c54aec245b5fece93cea`
  - 证据图：`dist/voice-composer.png`、`dist/recorder-prepare.png`、
    `dist/recorder-workspace.png`、`dist/candidate-panel-tuozhuai.png`、
    `dist/candidate-panel-xiufu.png`、`dist/air-transfer-devices.png`、
    `dist/air-transfer-code.png`、`dist/clipboard-history.png`、
    `dist/clipboard-history-search.png`、`dist/snippet-library.png`、
    `dist/snippet-library-editor.png`。
  - 打包 app 内 `--diagnose-clipboard-history` / `--diagnose-air-transfer` /
    `--diagnose-snippets` 均 `healthy=true`（两页截图可用、菜单入口唯一、
    统计与分页均来自隔离真库）；`--print-menu` 全树 91 行无重复，
    「剪贴板历史…」「隔空传送…」「提示词 / 常用语…」各只出现一次。
  - K-033：提示词 / 常用语管理窗口真 CRUD（内置 13 条来自 `assets/durn-base.tsv`，
    生成文件有 `--check` 一致性门禁）、标题与编码走生产 `CandidateManager` 召回、
    右侧详情显示正文全文、选中把**正文**而不是名称插入输入框
    （`Candidate.commitText` 单一真源，覆盖 `InputSession` / `ActionDispatcher` / 复制动作）。
  - ⚠️ `dist/Durn-0.1.0-macos-x86_64.zip`（17:28 旧包，x86_64-only）**不要使用**；
    未删除是因为删除属不可逆操作，需你确认。
- 随包新增 `Durn.app/Contents/Resources/install-local-asr.sh`（本地 ASR 兜底安装脚本，
  模型不随包；详见 K-030）。
- **待维护者填写**：`DURN_SIGN_IDENTITY`、`DURN_PKG_SIGN_IDENTITY`、
  `DURN_UPDATE_FEED_URL`、`DURN_DOWNLOAD_BASE_URL`，以及帮助/反馈 URL。
- **未验证**：真实 Developer ID 签名与 Apple 公证（本机没有签名证书），
  以及真实更新源的网络回包；填好参数后跑 `release.sh --notarize` 即可产出证据。
- 正式分发仍需：Developer ID + 公证 + 用户对 GPL-3.0 词库数据的许可证结论
  （见 `LEXICON_SOURCES.md` / K-023）。当前 pkg 是 ad-hoc 未签名评估产物。
- 实机验收待办：`sudo ./scripts/install-dev.sh` → 注销重登 → `--verify`；
  菜单「语音输入」→ composer 两栏 → 申请语音识别权限 → 真实录音 →
  编辑 / 复制 / 发送 / 清空；拖拽候选窗后重启输入法验证复位；
  菜单「剪贴板历史…」→ 点「开始记录」→ 在其它应用复制几段文本与一张图片 →
  回窗口看列表 / 统计 / 按天分页 / 输入即搜 / 复制 / 上屏 / 清空；
  菜单「提示词 / 常用语…」→ 新增一条指令 → 在宿主输入框输入编码或标题 →
  看候选窗右侧正文全文 → 空格 / 数字 / 双击把正文插入输入框；
  **两台 Mac 同时打开「隔空传送」并启用发现 → A 生成 6 位码 → B 输入码 → A 端确认 →
  再从剪贴板历史点「发送」验证双机剪贴板同步**（当前只有单测与打包 app 诊断，无双机握手证据）。

## K-034 最终产物（2026-11-27，截图 / 截图翻译 / 录屏 + socorin 本地集成）

**以下 SHA256 覆盖前面 K-033 的旧产物，请以这两行为准：**

```text
dist/Durn-0.1.0-macos-universal.zip
2c4108ed9bf8846d4cdb41250001c98ec17fa3ce2e1b03221ffca2406e0cd470

dist/Durn-0.1.0-unsigned.pkg
81a0e75e5bc5724cb401986808ab4568777ede44e2f9ebe88ace47da10b902c5
```

- `test-all.sh` 现为 **11 步**，本次 `TESTALL_EXIT=0`：

  ```text
  == 2/11 unit tests ==      summary: 242 passed, 0 failed（新增 12 条 Capture）
  == 3/11 integration ==     summary:   4 passed, 0 failed
  == 10/11 capture ==        PASS（截图页 475083B / 翻译页 491164B，window-server）
  == 11/11 universal ==      PASS: 4 个可执行文件均为 universal binary
  == all checks passed ==
  ```

- 打包 app 内 `--diagnose-capture`：`healthy=true`、`windowMapped=true`、
  两页截图均 `window-server` 可用；OCR `"Hello World 你好世界"`；
  标注像素指纹改变；三通道 `languagePackMissing / ok（译文「你好 世界」）/ deviceNotEligible`；
  真录屏 `mov-written` 398617B、`recordingFinalSaved=true`；
  LLM 配置 `0600` 且密钥未出现在报告；菜单入口唯一且 action 真实。
- 证据图：`dist/capture.png`（474758B）、`dist/capture-translation.png`（490853B）。
- 随包新增 `Durn.app/Contents/Resources/SOCORIN-LICENSE.txt`（Apache-2.0 全文）与
  `SOCORIN-NOTICE.txt`。socorin 真源是 `NguyenDuyKy/socorin`（原 `huystr/socorin` 已 404）；
  `vendor/socorin` 只作本地算法语义与许可证依据，**未随包分发 Tauri / Rust / WebView helper**，
  上传 / 更新 / 域名白名单一律未移植。详见 `reports/KNOWN_ISSUES.md` K-034。
- `--print-menu` 全树 92 行无重复标题，「截图 / 翻译 / 录屏…」恰好 1 次；
  `screenshot` / `screenRecording` 插件改为 `requiresSetup` + `.screenCapture`，
  不在插件清单里放无效开关。
- 仍是 ad-hoc 未签名 / 未公证开发评估包；GPL-3.0 词库许可证结论待法务确认；
  本轮改动未提交 git。

**实机验收待办（K-034）**：装机后菜单「截图 / 翻译 / 录屏…」→ 全屏截图 →
区域选区拖拽 → 七种标注逐个手绘并导出 PNG → OCR → 三通道翻译 →
开始 / 停止录屏并检查 `~/Library/Application Support/Durn/capture/` 下的 MOV；
在系统设置里下载翻译语言包后复验 Apple 通道；在具备 Apple Intelligence 的机器上复验端侧模型。

## K-035 最终产物（2026-11-27，`Ctrl+S` / `Ctrl+1` 快速翻译）

**以下 SHA256 覆盖前面 K-034 的旧产物，请以这两行为准：**

```text
dist/Durn-0.1.0-macos-universal.zip
ffc7015168f94515d28c9f7bf10d346956b157d16d0f3e3be55cb3d42a7976c1

dist/Durn-0.1.0-unsigned.pkg
5cbb9dbd20460926b6d1719eed66672278a1e4c4230d0aa438447a9b86869cdd
```

- `test-all.sh` 现为 **12 步**，本次 `TESTALL_EXIT=0`：

  ```text
  == 2/12 unit tests ==             summary: 257 passed, 0 failed（新增 15 条 QuickTranslate）
  == 3/12 integration tests ==      summary:   4 passed, 0 failed
  == 11/12 quick translate ==       PASS（窗口截图 627793B）
  == 12/12 universal binary gate == PASS: 4 个可执行文件均为 universal binary
  == all checks passed ==
  ```

- 新增唯一一级菜单入口「快速翻译…」，`--print-menu` 全树无重复标题，菜单计数 `menuCount=1`。
  窗口内 6 个设置开关真写 `~/Library/Application Support/Durn/quick-translate.json`
  并真重新注册 Carbon 热键；9 个按钮全部走真实动作。
- 打包 app 内 `--diagnose-quick-translate`：`healthy=true`；
  `Ctrl+S` 严格系统翻译（`languagePackMissing` 且不使用 LLM）；
  `Ctrl+1` 真 OCR `"Good morning, have a nice day"` → Apple 失败 →
  LLM API 兜底得到「早上好，祝您今天愉快。」且译文不同于原文；
  截屏 12448B 落隔离目录；编辑后的译文复制 / 上屏通知均验证。
- 证据图 `dist/quick-translate.png`（613KB）。`dist/capture.png` 已用最终包重拍（464KB）；
  **`dist/capture-translation.png` 仍是 K-034 最终包证据图**——本轮用打包 app 复验
  `--diagnose-capture` 时，进程在写出第一张图后卡在系统录屏收尾（17 分钟无输出，已终止），
  第二张未重拍。K-034 功能本身在 `test-all.sh` 第 10 步（开发二进制）门禁 PASS，
  不受影响；打包 app 内的 K-034 完整复验仍待重跑。
- **Ollama 协议适配**：默认本机端点改走原生 `/api/chat` + `think:false`（0.85s），
  修复 `/v1/chat/completions` 思考型模型 100s 超时、content 为空的问题；
  其它 OpenAI 兼容端点仍走标准格式。K-034 三通道门禁同步复验通过。
- 诚实边界：Carbon 全局回调 `callbackVerified=false`（自动化无法合成真实 HID 按键，
  需装机后物理按键验收）；辅助功能未授权时读不到选中文字，剪贴板通道兜底；
  系统翻译语言包未安装时 `Ctrl+S` 只有安装引导、没有译文。
- 仍是 ad-hoc 未签名 / 未公证开发评估包；GPL-3.0 词库许可证结论待法务确认；
  本轮改动未提交 git。

**实机验收待办（K-035）**：装机后在任意应用选中文字按 `Ctrl+S`（系统语言包需先下载）、
复制一段文字按 `Ctrl+S`、按 `Ctrl+1` 做全屏截屏翻译；在窗口里编辑译文后点
「复制译文」「上屏译文」，并逐个切换 6 个开关观察热键是否真的生效；
显式打开「全局注册 Ctrl+S」后验证跨应用触发（注意会占用宿主保存）。

## K-036 最终产物（2026-11-27，AI API 配置与服务联通）

**以下 SHA256 覆盖前面 K-035 的旧产物，请以这两行为准：**

```text
dist/Durn-0.1.0-macos-universal.zip
1eb6787ae63cbf36ddd246532401e73fcbb87bf341180b1c5dbefffe5bd084a2

dist/Durn-0.1.0-unsigned.pkg
e1a7aff202c6cef3edb343062c5773b9d9fb04875741b714b0cc2aa2c50ece6c
```

本轮同时重跑 `scripts/release/make-appcast.sh`，把
`dist/SHA256SUMS-0.1.0.txt` 与 `dist/appcast.json` 里陈旧的 2026-11-26 哈希
同步为上面两组值（回读自校验 OK）。二者仍是**未发布**状态：
`DURN_DOWNLOAD_BASE_URL` / `DURN_UPDATE_FEED_URL` 未配置，下载 URL 为空。

- `test-all.sh` 现为 **13 步**，本次 `TESTALL_EXIT=0`：

  ```text
  == 2/13 unit tests ==          summary: 274 passed, 0 failed（新增 17 条 AIConfig）
  == 3/13 integration tests ==   summary:   4 passed, 0 failed
  == 12/13 AI config gate ==     PASS（窗口截图 512464B）
  == 13/13 universal gate ==     PASS: 4 个可执行文件均为 universal binary
  == all checks passed ==
  ```

- 统一配置真源 `~/Library/Application Support/Durn/ai-config.json`（`0600`），
  字段 `vendor / apiBase / model / apiKey / embedModel / temperature / maxTokens /
  timeoutSeconds`；与 DocCraft 对齐 32 个厂商预设（5 本地 / 27 远程）、
  中文别名、本地/远程关键词搜索、`base → chatURL / modelsURL` 自动拼接。
- K-034 三通道与 K-035 快速翻译现在都读同一份配置：
  `DurnLLMConfigStore` 是投影代理，`DurnCaptureCenter` 监听变更通知实时刷新。
  本机 Ollama 走原生 `/api/chat` + `think:false` 与 `/api/tags`。
- 新增唯一一级菜单入口「AI API 配置…」与 `--diagnose-ai`；窗口 8 个按钮全部真实动作。
  「测试连接 / 拉取模型 / 发送测试对话」发真 HTTP 请求，响应只取可见答案，
  `reasoning / thinking` 绝不当译文。诊断只连 `127.0.0.1:11434`，不发远程请求。
- 最终打包 app 内 `--diagnose-ai`：`APP_DIAG_EXIT=0`、`healthy=true`；
  `connectionHTTP=200`、模型列表 `["embeddinggemma:300m","qwen3.5:latest"]`；
  `chatHTTP=200`、`chatAnswer="正常"`；`configFileMode=600`、`keyNotInReport=true`；
  `menuCount=1`、`screenshotSource=window-server`。
- 证据图 `dist/ai-config.png`（512450B，最终打包 app 重拍），
  已人工复核：密钥栏为空、8 个按钮齐全、状态栏为真实 HTTP 200。
- 新增 `scripts/test-ai.sh` 门禁；`tests/Unit/AIConfigTests.swift` 17 条；
  `tests/Unit/MenuLayoutTests.swift` 增加 AI 配置唯一入口与 action 断言。
- 诚实边界：只有本机 Ollama 做过真联通验收，其余 31 个厂商是规则级验证，
  未发任何远程请求；`embedModel` 是预留字段、不参与对话；
  Anthropic 原生 `/v1/messages` 明确提示不兼容，不假装可用。
- 仍是 ad-hoc 未签名 / 未公证开发评估包；GPL-3.0 词库许可证结论待法务确认；
  本轮改动未提交 git。

**实机验收待办（K-036）**：装机后打开菜单「AI API 配置…」→ 搜索「本地」/「智谱」/
「kimi」验证预设切换 → 填自定义 `http(s)` 地址与密钥 → 依次点「测试连接」
「拉取模型」「发送测试对话」「保存配置」→ 在「截图翻译里试跑」确认统一配置生效；
远程厂商需用真实密钥自行验收，本包未对任何远程端点发起过请求。
