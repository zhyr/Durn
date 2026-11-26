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
        ├─ package.sh（DURN_REUSE_APP=1）→ Durn-<V>-macos-<arch>.zip (+.sha256)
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
      {"kind":"zip","url":"https://…/Durn-0.1.0-macos-x86_64.zip","sha256":"…","size":…}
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

- 已验证（2026-11-26）：`release.sh` ad-hoc 全链路通过；单测 `98/0`、
  集成 `4/0`、重放 `8/8`、候选窗 `windowMapped=true`、`--print-version` 注入正确、
  appcast 回读校验通过、清理缓存后 app 可独立自检。
- **待维护者填写**：`DURN_SIGN_IDENTITY`、`DURN_PKG_SIGN_IDENTITY`、
  `DURN_UPDATE_FEED_URL`、`DURN_DOWNLOAD_BASE_URL`，以及帮助/反馈 URL。
- **未验证**：真实 Developer ID 签名与 Apple 公证（本机没有签名证书），
  以及真实更新源的网络回包；填好参数后跑 `release.sh --notarize` 即可产出证据。
- 正式分发仍需：Developer ID + 公证 + 用户对 GPL-3.0 词库数据的许可证结论
  （见 `LEXICON_SOURCES.md` / K-023）。当前 pkg 是 ad-hoc 未签名评估产物。
