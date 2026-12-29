---
name: durn-release
description: >
  Durn（启椟）macOS 输入法的标准发布流程与唯一入口。覆盖：版本号尾号 +1、全量门禁 test-all.sh、
  Developer ID 签名、Apple 公证与 staple、pkg/zip/appcast/SHA256SUMS 产物、飞书版本表、
  公开仓 haxitag/durn 源码同步（sync-to-public.sh）与 GitHub Release 上传（publish.sh）、发布后清理。
  触发：用户说「发版」「打包生产包」「发布 Release」「更新版本号」「公证」「上传安装包」「补发 release」
  「durn release」「public repo release」「版本号 +1」，或问 Durn 的 appcast/更新源/Release 资产。
  不触发：只改代码不发布、只跑测试、只改版本文案、讨论 UI 缺陷修复。
allowed-tools: Bash(./scripts/release/release.sh:*), Bash(./scripts/release/publish.sh:*), Bash(./scripts/sync-to-public.sh:*), Bash(./scripts/release/check-config.sh:*), Bash(./scripts/test-all.sh:*), Bash(gh release:*), Bash(git status), Bash(git rev-parse:*), Bash(ls:*), Bash(du:*), Bash(plutil:*), Bash(codesign:*)
---

# Durn 标准发布

发布只有一条路径。任何一次「换个方式发」都是事故来源，本 skill 的目的就是让每次发布动作完全一致。

## 硬规则

1. **Release 只发公开仓 `haxitag/durn`**。私有主仓 `zhyr/Durn` 只承载源码、证书与公证凭据，永不创建 Release——私有 Release 对外不可见，等于没发。`publish.sh` 已内置拒绝。
2. **唯一入口** `scripts/release/release.sh`；正式发布固定 `--notarize --publish`。禁止手工 `gh release create`、禁止手写打包/上传脚本、禁止绕过门禁。
3. **版本真源** 只有 `scripts/VERSION`，正式打包由脚本自动尾号 +1；仅同版本热修用 `--keep-version`。禁止手工改版本号。
4. **更新说明必须落盘** `scripts/release/notes/<version>.md`；`publish.sh` 用它作 Release 正文（公开仓历史按文件创建时间重建，自动生成说明全是 chore 噪音）。
5. **凭据只在** `scripts/release/.env`、`.notarize.env`、`.feishu.env`，均被 gitignore；`DURN_GITHUB_REPO` 必须是 `haxitag/durn`。

## 发布前检查

```bash
cd /Users/zhyr/work/Durn
git status --short                                  # 工作树要有本次要发的改动，且无意外文件
cat scripts/VERSION                                 # 当前版本，脚本会把它 +1
./scripts/release/check-config.sh --strict          # 只报告「已配置/缺失」，不打印密钥
ls scripts/release/notes/                           # 确认要有 notes/<下一版本>.md
```

## 一条命令发版

```bash
./scripts/release/release.sh --notarize --publish
```

阶段顺序（脚本内置，不要拆开手跑）：

```
sync → test → build → sign_app → notarize_app → pkg → sign_pkg → notarize_pkg
     → zip → appcast → verify → public_sync → publish
```

| 阶段 | 做什么 |
| --- | --- |
| `sync` | `scripts/sync-version.sh`：版本真源写进 Info.plist 模板与 Swift 常量 |
| `test` | `scripts/test-all.sh` 全量门禁，正式发布不允许跳过 |
| `build` | `scripts/build-app.sh`，注入 build/commit/发布 URL，ad-hoc 签名 |
| `sign_app` / `notarize_app` | Developer ID 签名 → Apple 公证 → staple 到 app |
| `pkg` / `sign_pkg` / `notarize_pkg` | 复用已 staple 的 app 打 pkg，再签名、公证 |
| `zip` / `appcast` | universal zip 归档、SHA-256、`appcast.json` |
| `verify` | codesign 校验、plist lint、`--print-version`、候选窗自检 |
| `public_sync` | `scripts/sync-to-public.sh`：过滤后覆盖推送 `haxitag/durn` main |
| `publish` | `scripts/release/publish.sh`：创建/更新 `v<version>` Release 并上传资产 |

飞书版本表默认自动写入，跳过用 `--no-feishu`。

## 补发已构建好的产物

产物已在 `dist/`、只差公开仓同步与上传时，仍走同一套脚本，按顺序执行：

```bash
./scripts/sync-to-public.sh
./scripts/release/publish.sh
```

## 发布后校验（必须真查）

```bash
gh release list --repo haxitag/durn | head -3
gh release view v<version> --repo haxitag/durn --json assets,body -q '.body' | head -20
gh release view v<version> --repo haxitag/durn --json assets \
  | python3 -c "import json,sys;[print(a['name'],a['size'],a['state']) for a in json.load(sys.stdin)['assets']]"
gh release list --repo zhyr/Durn                     # 必须为空
```

- 新版本在最上且为 **Latest**。
- 四个资产都在且 `uploaded`：`Durn-<v>-notarized.pkg`、`Durn-<v>-macos-universal.zip`、`appcast.json`、`SHA256SUMS-<v>.txt`；pkg/zip 大小与 `dist/` 一致。
- 正文来自 `notes/<v>.md`。
- 私有仓若出现 Release：`gh release delete v<v> --repo zhyr/Durn --yes --cleanup-tag`。

## 失败与续跑

- 失败打印 `FAIL: 发布在阶段「X」失败`，阶段标记在 `dist/.release-state-<version>/`。
- 续跑：`./scripts/release/release.sh --notarize --publish --resume`（已成功阶段跳过，build/commit 沿用）。
- 只跑后半段：`--from pkg` / `--from notarize_pkg` / `--from appcast` / `--from publish`。
- 续跑要求 HEAD 与产物 commit 一致；不一致就全新跑，禁止强改 commit 凑数。

## 发布后清理

```bash
ls -lt dist | head -20                  # 确认本次产物已上传
rm -rf dist/.release-state-<旧版本>      # 过期续跑状态
rm -f  dist/Durn-<旧版本>-*              # 历史包、旧日志、旧 appcast
rm -rf .build tests/.tmp                # 构建缓存与测试临时目录
```

保留本版本 pkg/zip/appcast/SHA256SUMS、门禁报告、`dist/durn-base.ddb`；不要删 `scripts/Certificates`。

## 禁止清单

- 禁止 `gh release create --repo zhyr/Durn`（私有 Release 无意义）。
- 禁止临时更换发布方案：新写上传脚本、改资产集合、改包名、改下载目录。
- 禁止跳过 `test` 门禁，或用 `--keep-version` 掩盖未通过的测试。
- 禁止把 `.env`、`.p8`、`.p12`、keychain profile 提交或同步到公开仓。
