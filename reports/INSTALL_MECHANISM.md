# 安装机制对照：Squirrel / HallelujahIM / Durn

- 日期：2026-11-25
- 目的：回答「为什么 Durn 把 .app 放进 `~/Library/Input Methods` 不被系统接纳，而 Squirrel 的 pkg 安装能正常工作」。
- 方法：读两个上游仓库的打包/安装源码（不使用成品 app 做探针），并在本机做只读或可回滚的验证。
- 结论先行：**Durn 应改为 pkg 安装到 `/Library/Input Methods`，并在 postinstall 里以登录用户身份完成 TIS 注册/启用/选中，安装后要求注销重登。**
  用户级 `ditto` 安装不再作为交付或验收路径。签名/公证是分发门槛，不是本机注册的必要条件。

## 1. 证据来源

| 来源 | 路径 | 用途 |
|---|---|---|
| Squirrel | `package/make_package` | pkgbuild 参数：`--install-location '/Library/Input Methods'`、`--scripts scripts` |
| Squirrel | `package/Squirrel-component.plist` | `BundleIsRelocatable=false`、`BundleIsVersionChecked=true`、`BundleOverwriteAction=upgrade` |
| Squirrel | `package/Distribution` | `<pkg-ref ... onConclusion="RequireLogout">`、`rootVolumeOnly="true"` |
| Squirrel | `scripts/postinstall` | killall → `--register-input-source` → `--build` → `--enable-input-source` / `--select-input-source` |
| Squirrel | `sources/InputSource.swift` | `TISRegisterInputSource` / `TISEnableInputSource` / `TISSelectInputSource` 的实现与短路条件 |
| Squirrel | `sources/Main.swift` | `--install` 与 `--register-input-source` 等价；`appDir = /Library/Input Methods/Squirrel.app` |
| Squirrel | `resources/Info.plist` | 多模式键集、mode 托盘图标键、`InputMethodServerDelegateClass` |
| Squirrel | `resources/Squirrel.entitlements` | `disable-library-validation`、`app-sandbox=false` |
| HallelujahIM | `package/build-package.bash` | `pkgbuild --install-location "/Library/Input Methods" --scripts package/scripts` |
| HallelujahIM | `package/scripts/postinstall` | 删除用户级旧副本、`launchctl asuser`、cfprefsd/imklaunchagent 刷新 |
| HallelujahIM | `src/main.mm` | `kInstallLocation` 硬编码系统路径；`--install` = register + sleep + enable + select |
| HallelujahIM | `Info.plist` | 传统单模式键集（无 `ComponentInputModeDict`） |
| HallelujahIM | `README.md` / `README-En.md` / `dev-guide.md` | pkg 自动安装/注册/激活；开发时也是复制到 `/Library/Input Methods` 测试 |
| Apple | QA1810、Developer Forums | `/Library/Input Methods` 新增输入源后需要注销重登；IME 必须装在该目录 |

## 2. Squirrel 的实际做法

- **安装位置**：`/Library/Input Methods/Squirrel.app`（`Main.swift` 里硬编码，`make_package` 的 `--install-location` 也是它）。
- **pkg 结构**：`pkgbuild` 产出 component pkg（带 `--scripts`），`productbuild` 用 `Distribution` 包成产品包；
  `Distribution` 声明 `onConclusion="RequireLogout"`，安装结束即要求注销。
- **postinstall（root 执行）**：
  1. `sudo -u <login_user> killall Squirrel`；
  2. `<app>/Contents/MacOS/Squirrel --register-input-source`（**以 root 运行**，内部调用 `TISRegisterInputSource(appDir)`）；
  3. 在 `SharedSupport` 里 `--build` 部署 Rime；
  4. `sudo -u <login_user> --enable-input-source`、`--select-input-source`。
- **TIS 语义**：`register()` 先枚举；只要已有一个 mode 处于 enabled 就直接返回（避免覆盖用户已有选择）。
  `enable`/`select` 都按 mode ID 查找输入源，且 `select` 前检查 `IsEnabled` 与 `IsSelectCapable`。
- **Info.plist**：bundle 级 `TISInputSourceID` 在 master 中存在，但**本机安装的 0.16.2 没有该键**，仍正常工作；
  每个 mode 带 `TISInputSourceID`、`TISIntendedLanguage`、`tsInputMode*IconFileKey`、`tsInputModeIsVisibleKey`、
  `tsInputModePrimaryInScriptKey`、`tsInputModeScriptKey`；并有 `tsVisibleInputModeOrderedArrayKey`。
- **签名**：本机 `Squirrel.app` 是 **ad-hoc 签名，且 `spctl` 报 “a sealed resource is missing or invalid”**，但它照常注册、
  照常出现在输入法列表。→ 签名/公证**不是**本机注册的前置条件。
- **对用户级安装的态度**：仓库不提供用户级安装路径，也不在 `~/Library/Input Methods` 落盘。

## 3. HallelujahIM 的实际做法

- **安装位置**：同样 `pkgbuild --install-location "/Library/Input Methods"`，`main.mm` 里 `kInstallLocation` 也硬编码该路径。
- **pkg 结构**：只有 `pkgbuild`（`PackageInfo` 的 `postinstall-action` 默认 `none`，可用环境变量改成 `logout`），没有 productbuild/Distribution。
- **postinstall（root 执行）**，比 Squirrel 更激进：
  1. `pkill -9 hallelujah`；
  2. **`rm -rf "$USER_HOME/Library/Input Methods/hallelujah.app/"`** —— 主动删除用户级旧副本，注释称其为 “stale per-user copy”；
  3. 复制词库到 `~/Library/Application Support/hallelujah`；
  4. `launchctl asuser <uid> sudo -u <user> killall -HUP cfprefsd`；
  5. `--deactivate`：对同 ID 输入源 `TISDeselectInputSource` + `TISDisableInputSource`，清掉手工删 app 留下的重复项；
  6. 再 HUP cfprefsd，`--install`：`TISRegisterInputSource` → `sleep 0.5` → `TISEnableInputSource` → `TISSelectInputSource`；
  7. 再 HUP cfprefsd，并 `killall imklaunchagent TextInputSwitcher TextInputMenuAgent`。
- **关键注释**（源码事实，非本报告推断）：
  “plain `sudo -u` runs outside the user's GUI session and TIS changes don't persist correctly there, which leaves the IME in a half-registered state”。
  因此它统一用 `launchctl asuser` 进入用户的 Aqua 会话。
- **Info.plist**：没有 `ComponentInputModeDict`，采用传统单模式：顶层 `TISIntendedLanguage`、
  `tsInputMethodCharacterRepertoireKey`、`tsInputMethodIconFileKey`、`CFBundleSignature=????`、`InputMethodServerDelegateClass`、
  `NSMainNibFile`、`TICapsLockLanguageSwitchCapable`。
- **签名**：未签名、未公证；README 要求用户自行绕过 Gatekeeper（右键 Open 或删 quarantine）。
- **对用户级安装的态度**：README 只在 macOS 10.9–10.11 的废弃版本里提供手动装 app；当前版本、开发指南都要求 `/Library/Input Methods`。

## 4. Durn 现状（改动前）

- `scripts/install-dev.sh` 用 `ditto` 把 `dist/Durn.app` 复制到 `~/Library/Input Methods/Durn.app`，无安装回执、无 postinstall。
- 安装后调用一次 `TISRegisterInputSource`，但返回值与随后枚举都不代表注册成功。
- `scripts/register-input-source.swift` 只是查询/注册工具，不是安装流程的一部分。
- 已观测 FAIL：安装 `06:05:41` → 登录 `06:06:39`（扫描晚于安装）→ `--verify` 仍 `NOT_FOUND com.durn.inputmethod.zh`。

## 5. 逐项差异与「能否解释已观测 FAIL」

| 差异项 | Squirrel | HallelujahIM | Durn（改动前） | 能否解释 FAIL | 依据 |
|---|---|---|---|---|---|
| 安装位置 | `/Library/Input Methods` | 同 | `~/Library/Input Methods` | **很可能，主因候选** | 两个参考实现都只走系统级；Apple 论坛也以该目录为前提 |
| pkg 安装回执 | 有（`im.rime.inputmethod.Squirrel`） | 有（`github.dongyuwei...`） | 无 | 间接（Installer 会 bless/trust bundle） | 本机 `pkgutil --pkgs` 可查；推断见 I2 |
| postinstall 注册 | 有（root + 用户身份 enable/select） | 有（全程 `launchctl asuser`） | 无 | **是**（即便目录正确，也缺少“以登录用户身份注册/启用”） | 源码；Hallelujah 注释 |
| TIS 注册身份 | root 注册，用户 enable/select | 用户会话内注册+启用+选中 | 当前用户，best-effort | 部分 | 本机 `status=0` 后仍枚举不到 |
| LaunchServices 信任标志 | 0x04（无 launch-disabled） | pkg 安装（本机已无 app，回执存在） | **0x86（launch-disabled）** | **很可能，直接候选** | 本机 `lsregister -dump` 实测 |
| Info.plist 键集 | 多模式 + mode 图标 | 传统单模式 + bundle 图标 | 多模式，无图标键 | 不太可能 | 两种合法形态本机都在用；Durn 结构合法 |
| 控制器/delegate 类 | 都有 | 都有 | 无 delegate | 不太可能（运行时问题） | 注册阶段不实例化控制器 |
| 架构 | universal | universal | x86_64（本机 Intel） | 否 | 本机为 x86_64，且 `lipo`/`file` 正常 |
| 签名 | ad-hoc（甚至坏签名） | 未签名 | ad-hoc，`codesign --verify` 通过 | 否 | Squirrel 反例；`spctl` rejected 仍可用 |
| 公证 | 无（本机 0.16.2） | 无 | 无 | 否（分发门槛，不是注册条件） | 同上 |
| 图标资源 | 有 | 有 | 无（`Resources/` 为空） | 不太可能 | 无证据表明注册依赖图标 |

## 6. 本机验证记录（2026-11-25）

1. **安装回执**：`pkgutil --pkgs` 中有 `im.rime.inputmethod.Squirrel` 与
   `github.dongyuwei.inputmethod.hallelujahInputMethod`；`pkgutil --pkg-info im.rime.inputmethod.Squirrel` 显示
   `location: Library/Input Methods`、`install-time: 1789275721`。→ 两者都是 pkg 系统级安装。
2. **LaunchServices 标志**（`lsregister -dump`）：
   - Squirrel：`ui-element (0x4)`；WeType：`has-display-name ui-element (0x6)`；
   - Durn（`~/Library/Input Methods/Durn.app`，改动前）：`has-display-name ui-element launch-disabled (0x86)`；
   - `lsregister -f` 不能清除该标志；**首次成功 `open` 启动一次后，标志变为 `0x6`**（与 WeType 相同）。
3. **信任注册日志（2026-11-25 08:05 复查，上一轮记录有误）**：`-67062` 那条日志的进程是
   `XProtectRemediatorMRTv3`，**不是 `lsd`**：
   `/usr/bin/log show --last 24h --predicate 'eventMessage CONTAINS "67062"'` 只返回 XProtect 条目；
   按 `process == "lsd"` 过滤时，Durn 只有 `com.durn.inputmethod: _LSServerRegisterItemInfo result = 0`（成功）。
   → 上一轮“lsd 信任注册失败 -67062”的归因**撤回**，它与 Durn 无关。详见第 12 节。
4. **签名不是门槛**：本机 Squirrel 为 ad-hoc，`spctl` 报 sealed resource 缺失，仍正常工作；
   说明“未公证/ad-hoc”本身不阻止注册，pkg 安装后的 trust/bless 才是差异点（推断 I2）。
5. **TIS 快照**：在 launch-disabled 已清除后再次执行 `TISRegisterInputSource`（`status=0`），
   当前会话枚举仍 `NOT_FOUND`；`killall imklaunchagent` 也不刷新。→ 必须注销重登才能得到可信结论。
6. **plist 对照**：本机 Squirrel 0.16.2 没有 bundle 级 `TISInputSourceID`、也没有 bundle 级
   `tsInputMethodIconFileKey`，仍可用；Durn 具备 `tsVisibleInputModeOrderedArrayKey` 与 mode 级必需键。
   → “缺 bundle 级 TISInputSourceID / 图标键”不构成解释。

## 7. 推断（未证实，逐条给出验证方式）

- **I1（主推断）**：HIToolbox 的登录扫描不会接受 LaunchServices 标记为 `launch-disabled` 的 bundle。
  Durn 在用户级目录 + 未经 pkg bless，因而被跳过。
  验证：用新的 pkg 安装到 `/Library/Input Methods`，注销重登后跑 `--verify`；若 PASS，则 I1 成立（至少“系统级 + pkg”成立）。
- **I2（推断）**：pkg 安装过程会让 Installer 把 bundle 注册为 trusted，从而不产生 `launch-disabled`；
  单纯 `ditto` 不会。验证：安装 pkg 后立刻 `lsregister -dump` 看标志位。
- **I3（推断）**：`~/Library/Input Methods` 可能仍会被扫描（Hallelujah 曾清理过用户级副本），
  但 macOS 12 上没有可复现的成功样例；不作为交付路径。验证：系统级 PASS 后再单独回归用户级目录（可选）。
- **I4（推断）**：`TISRegisterInputSource` 在 postinstall 中不能替代注销重登；它的作用是让系统记下 bundle，
  真正进入列表仍发生在登录扫描。验证：pkg 安装后、不重登直接 `--verify`（预期 FAIL/INCONCLUSIVE），重登后 PASS。
- **I5（推断）**：`--enable-input-source` / `--select-input-source` 在安装会话内多数会因快照而找不到源，
  但保留它们与两个参考实现一致，且对“已存在旧源”的升级场景有用。

## 8. 结论与已实现的最小改动

**交付形态**：系统级 pkg 安装（`/Library/Input Methods/Durn.app`）+ postinstall 注册 + `RequireLogout`；
不再使用用户级 `ditto`。正式分发前再补 Developer ID 签名与公证（K-010），但本机验证不依赖它。

已实现（本轮）：

| 文件 | 改动 |
|---|---|
| `packaging/scripts/postinstall` | 新增：以登录用户身份（`launchctl asuser`）killall → register → enable → select，并刷新 cfprefsd/imklaunchagent |
| `packaging/Distribution` | 新增：`onConclusion="RequireLogout"`、`rootVolumeOnly` |
| `packaging/Durn-component.plist` | 新增：`BundleIsRelocatable=false`（禁止 PackageKit 按 bundle ID 重定位） |
| `scripts/build-pkg.sh` | 改为 component（`--scripts`、`--install-location "/Library/Input Methods"`）+ productbuild 产品包 |
| `Sources/DurnIMK/main.swift` | 新增 `--register-input-source` / `--enable-input-source` / `--select-input-source`；未知参数打印用法并退出 2 |
| `scripts/build-dev.sh`、`Package.swift` | DurnIMK 链接 Carbon |
| `scripts/install-dev.sh` | 改为系统级 pkg 安装；非 root 时构建 pkg 并打印 sudo 命令；安装后清理用户级旧副本；`--verify` 校验 `/Library` 与安装回执 |
| `scripts/experiment-user-level.sh` | 删除（用户已否决该探针路线） |

本地校验：

- `./scripts/build-dev.sh` 通过；`durn-imk` 链接 Carbon。
- `./scripts/build-app.sh`：`plutil -lint` OK、`codesign --verify --strict` 通过。
- `./scripts/build-pkg.sh` 产出 `dist/Durn-0.1.0-unsigned.pkg`；`pkgutil --expand` 确认：
  `Distribution` 含 `RequireLogout`、component `PackageInfo` 含 `install-location="/Library/Input Methods"` 与
  `<postinstall file="./postinstall"/>`、payload 为 `./Durn.app`。
- `Durn --bogus` 打印用法并退出 2；`Durn --enable-input-source` 在未登录扫描时输出 `source not found yet` 并退出 1（符合预期）。

## 9. 需要用户在沙箱外执行（代理未执行、未验证）

```bash
cd /Users/rye/work/durn
./scripts/install-dev.sh          # 构建 pkg，并打印下一步 sudo 命令
sudo ./scripts/install-dev.sh     # 安装到 /Library/Input Methods
# 注销并重新登录（或重启）
./scripts/install-dev.sh --verify
```

- `PASS`：到「系统设置 → 键盘 → 输入法 → 编辑」添加「简体中文 → 启椟 Durn」。
- `FAIL`：把整段输出反馈；按 I1–I5 继续定位（此时变量已收敛到系统级 + pkg）。

**关于虚拟机**：`terminal-mac` 要求 Apple silicon + macOS 14 及以上；本机是 MacBookPro12,1（Intel i7-5557U，macOS 12.7.6），
不满足要求，无法在本机搭建该虚拟机验证环境（`README.md` 的 Requirements 明确写明 Apple silicon / macOS 14+）。
可选路径：换一台 Apple silicon Mac（macOS 14+）跑同一组命令；或在本机执行上面 3 步（只需一次注销）。
UTM/QEMU 跑 macOS guest 不属于受支持路径，未尝试。

## 10. 仍未证实 / 风险

- 没有拿到系统级 pkg 安装后的 PASS 证据；I1/I2 仍是推断。
- postinstall 里的 enable/select 在“首次安装且未重登”时大概率找不到源，属于预期；真正生效依赖注销。
- 未处理：卸载脚本、升级时保留用户数据、Developer ID 签名与公证（K-010/K-012）。

## 11. 首次 pkg 安装失败复盘（2026-11-25 06:57，已定位并修复）

**现象**：

```text
installer: The install failed. (... 运行软件包"Durn-0.1.0-unsigned.pkg"的脚本时出错。)
```

**`/var/log/install.log` 关键行（原文）**：

```text
PackageKit: Library/Input Methods/Durn.app relocated to Users/rye/work/durn/dist/Durn-0.1.0/Durn.app
PackageKit (package_script_service): Preparing to execute script "./postinstall" ...
./postinstall: postinstall: missing /Library/Input Methods/Durn.app/Contents/MacOS/Durn
PackageKit: Install Failed: Error Domain=PKInstallErrorDomain Code=112 ...
```

**根因（已由日志确认，非推断）**：

1. `pkgbuild` 未指定 component plist 时，PackageInfo 生成
   `<relocate><bundle id="com.durn.inputmethod"/></relocate>`，即**允许按 bundle ID 重定位**；
2. PackageKit 通过 LaunchServices 找到同 ID 的已有副本
   （`/Users/rye/work/durn/dist/Durn-0.1.0/Durn.app`，06:43 的失败安装遗留，root 所有），
   于是把 payload 装到了那里，**没有创建 `/Library/Input Methods/Durn.app`**；
3. `postinstall` 的第一步检查 `[ -x /Library/.../Durn ]` 失败，`exit 1`；
4. PackageKit 把脚本非零退出放大为 `PKInstallErrorDomain Code=112`，整个安装失败。

复现（无需 root）：把 postinstall 的 `APP` 指向一个不存在的临时路径后直接执行，得到与日志相同的输出与退出码：

```text
+ '[' '!' -x '/tmp/repro/Library/Input Methods/Durn.app/Contents/MacOS/Durn' ']'
+ echo 'postinstall: missing ...'
+ exit 1
```

**修复（最小）**：新增 `packaging/Durn-component.plist`（与 Squirrel 的 component plist 对齐）：
`BundleIsRelocatable=false`、`BundleIsVersionChecked=false`、`BundleOverwriteAction=upgrade`、
`RootRelativeBundlePath=Durn.app`，并在 `pkgbuild` 中通过 `--component-plist` 传入。

**本地验证（包元数据层面，已执行）**：

```text
无 component-plist:  <relocate><bundle id="com.durn.inputmethod"/></relocate>
有 component-plist:  <relocate/>
```

重定位条目被清空。真正的安装仍需要 sudo，未在代理内执行。

**用户重跑（可直接粘贴）**：

```bash
cd /Users/rye/work/durn
sudo rm -rf dist/Durn-0.1.0          # 清理上次被重定位到工作区的 root 副本
./scripts/install-dev.sh             # 重新构建 pkg
sudo ./scripts/install-dev.sh        # 安装到 /Library/Input Methods
# 注销并重新登录
./scripts/install-dev.sh --verify
```

说明：`dist/Durn-0.1.0` 是上次失败安装留下的 root 副本，**必须 sudo 才能删除**；它同时是 LaunchServices 里的同 ID 记录，
删掉可避免再次被当作重定位目标（即使已禁用重定位，也应清理）。

## 12. 第三轮：签名/信任取证 + 多变体对照实验（2026-11-25 08:00-08:30）

前提：用户已在「系统设置 → 键盘 → 输入法」里直接确认列表中没有「启椟 Durn」，所以 `NOT_FOUND` 是真实结果。

### 12.1 时间线：排除「TIS 快照过期」这一解释（已证实）

```text
安装戳 /Library/Input Methods/.durn-install-stamp = 1795564114 → 2026-11-25 07:48:34
kern.boottime                                     = 1795564145 → 2026-11-25 07:49:05
who                                               = rye console Nov 25 07:49
```

安装发生在**关机之后、本次登录之前** 31 秒。也就是说本次登录扫描**晚于**安装，
「安装晚于登录所以还没被扫到」这一可能性已被排除：扫描时 bundle 已在 `/Library/Input Methods` 下。

### 12.2 签名取证：签名不是判别条件（已证实）

对**已安装副本**（`/Library/Input Methods`）逐项对比：

| 项 | Durn | Squirrel（本机可用） | WeType（本机可用） |
|---|---|---|---|
| `codesign -dv --verbose=4` | `flags=0x2(adhoc)`，`TeamIdentifier=not set`，`ident=com.durn.inputmethod` | `flags=0x2(adhoc)`，TeamIdentifier 未设置 | `flags=0x10000(runtime)`，`TeamIdentifier=88L2Q4487U` |
| `codesign --verify --deep --strict` | **通过**（rc=0，`valid on disk` + `satisfies its Designated Requirement`） | **失败**：`a sealed resource is missing or invalid` | 通过 |
| `spctl -a -vv` | rejected | rejected（sealed resource 缺失） | accepted（Notarized Developer ID） |
| `Sealed Resources` | version=2 rules=13 files=0 | version=2 rules=13 files=78 | version=2 rules=13 files=209 |
| 扩展属性 / quarantine | 无 | 无 | 无 |

结论：Durn 的签名**不比 Squirrel 差**（Squirrel 的封装资源甚至是坏的，仍能作为输入法工作）。
→ **ad-hoc / 未公证 / 未 stapler 不是本机“不出现”的原因**；WeType 的 Developer ID 只影响 Gatekeeper 首次启动体验。

### 12.3 `-67062` 归因撤回（已证实）

```text
$ /usr/bin/log show --last 24h --predicate 'eventMessage CONTAINS "67062"' --style compact
2026-11-24 22:13:24.579 Df XProtectRemediatorMRTv3[95881:b7c6e5] [com.apple.securityd:security_exception] MacOS error: -67062
...
$ /usr/bin/log show --last 24h --predicate 'process == "lsd"' | grep -iE "durn|67062"
2026-11-24 18:47:24.401 Df lsd[242:b596a8] [com.apple.appinstallation:TransactionLog] com.durn.inputmethod:5:5:1:1:Building bundle record for app
2026-11-24 18:47:24.440 Df lsd[242:b596a8] [com.apple.appinstallation:TransactionLog] com.durn.inputmethod:5:4:2:1:_LSServerRegisterItemInfo result = 0
```

`-67062` 的发出进程是 XProtect 的 MRTv3，与 Durn 无关；`lsd` 对 Durn 的记录是 `result = 0`（成功）。
上一轮把这条日志当作“信任注册失败”的证据属于**错误归因**，已在本节更正，`KNOWN_ISSUES` 同步修正。

### 12.4 安装期的 LaunchServices 事实（已证实）

```text
07:48:31.446 lsd: com.durn.inputmethod Building/Built bundle record for app
07:48:31.447 lsd: _LSServerRegisterItemInfo result = 0
08:01        lsregister -dump（用户域）：path=/Library/Input Methods/Durn.app
             reg date = 08:01（即我们手动 -f 的时刻），bundle flags = 0x86
             (has-display-name ui-element launch-disabled)
```

两点：
- Installer 在 07:48:31 确实注册了 bundle（`result = 0`），但那条记录**不在用户域的 LS 数据库**里，
  否则 `reg date` 会是 07:48 而不是我们强制注册的 08:01；
- 用户域里这条记录带 `launch-disabled`（0x86），Squirrel 是 0x04、WeType 是 0x06。
- 已知行为（上一轮已实测）：`lsregister -f` 清不掉该标志，**成功 `open` 一次后变 0x06**。

### 12.5 HallelujahIM 源码在本机不可构建（已证实，非推断）

```text
$ xcodebuild -version
xcode-select: error: tool 'xcodebuild' requires Xcode, but active developer directory
                 '/Library/Developer/CommandLineTools' is a command line tools instance
$ ibtool --compile /tmp/t.nib /tmp/t.xib
xcode-select: error: tool 'ibtool' requires Xcode ...
```

HallelujahIM 的构建链要求：`xcodebuild -workspace hallelujah.xcworkspace`（CocoaPods：FMDB、MDCDamerauLevenshtein）、
`PreferencesMenu.xib` 需 `ibtool`、`scripts/get-librime.sh` 下载 librime 1.17.0 预编译包。
三者在本机（仅 CLT）都不可用；GitHub Release 资产下载也反复中断（`curl: (56)`）。
→ 因此**没有**在本机构建出上游 HallelujahIM。

替代基线（已构建、已验证）：`packaging/variants/him-baseline.mm`，用 `clang++` 直接编译的最小 IMK
（照抄 Hallelujah `main.mm` 的 `IMKServer initWithName:bundleIdentifier:` + `NSApplication run` 形态，
去掉候选面板/词库/nib 依赖），plist 采用 Hallelujah 式的**传统单模式**键集。这是本轮唯一可信的“最小 IMK 基线”。

### 12.6 一次重登验四组：变体矩阵

> **本节已被 §13 取代**：这一轮的四格矩阵存在变量混淆（每格同时差两个变量），
> 结果见 §13，第四轮设计见 §13.5。

`scripts/experiment-variants.sh --prepare` 用**同一个 pkg** 装四个唯一 ID 的 app，
每个都声明 `BundleIsRelocatable=false`，避免上一轮的重定位问题：

| 变体 | bundle id | 二进制 | Info.plist 形态 | 安装后 open | 用来验证 |
|---|---|---|---|---|---|
| Durn | `com.durn.inputmethod` | Durn | 与线上**逐键一致**的现代多模式 | 否 | 对照组 |
| DurnTrusted | `com.durn.inputmethod.trusted` | Durn | 同上 | **是** | `launch-disabled` 是否为原因 |
| DurnHim | `com.durn.inputmethod.him` | Durn | Hallelujah 式传统单模式 + 签名/平台/图标键 | 否 | plist 形态是否为原因 |
| HimBaseline | `com.durn.baseline.him` | 最小 IMK（clang 编译） | Hallelujah 式传统单模式 | 否 | 安装链路 / ad-hoc 是否可行 |

`--verify`（普通用户）输出：两种 `includeAllInstalled` 的枚举计数、Squirrel/WeType 对照自检、
每个变体的 `FOUND/ABSENT`（同时接受现代 `bundle.zh` 与传统 `bundle` 两种 source id）、
以及每个变体在 LaunchServices 里的 `bundle flags`。

判定表：

- 仅 DurnTrusted FOUND → **launch-disabled 是原因**（最小修复：安装后让 bundle 被成功启动一次，或正式签名/公证后由 Gatekeeper 信任）；
- DurnHim / HimBaseline FOUND、Durn ABSENT → **plist 形态是原因**（现代 `ComponentInputModeDict` 被系统跳过，切换到传统单模式形态）；
- 全部 FOUND（含 Durn）→ 问题在上一轮的安装/注册时序，本次 pkg 已修复；
- 全部 ABSENT → **环境层**问题（本机不会接受任何新装第三方输入法），需转向比较 Squirrel 的安装历史与 pkg 差异。

### 12.7 用户操作（一次 prepare + 一次重登 + 一次 verify）

```bash
cd /Users/rye/work/durn
./scripts/experiment-variants.sh --prepare      # 会提示 sudo 密码；结尾提示注销
# Apple 菜单 → 注销，然后重新登录
./scripts/experiment-variants.sh --verify
```

清理（实验结束后，保留正式 Durn.app）：

```bash
sudo ./scripts/experiment-variants.sh --cleanup
```

### 12.8 推断（标注为推断，未证实）

- **I6**：HIToolbox 登录扫描依据 LaunchServices 记录，跳过 `launch-disabled` 的 bundle；
  Installer 的注册落在 root 域、且未把 bundle 标为 trusted，所以用户域记录仍是 launch-disabled
  （若 DurnTrusted FOUND 则成立）。
- **I7**：传统单模式 plist 与现代 `ComponentInputModeDict` 在本机（macOS 12.7.6）的接受度不同
  （若 DurnHim/HimBaseline FOUND 而 Durn ABSENT 则成立）。
- **I8**：Squirrel 之所以 0x04 不带 launch-disabled，是因为它被真实启动过多次（标志被清除），
  而不是它的签名更完整（12.2 已证明其签名更差）。

---

## 13. 第三轮实测结果（用户执行，2026-11-25 08:55）与第四轮实验设计

### 13.1 原始输出（事实，用户回传，未改写）

```
boot=2026-11-25 08:55:36  install=2026-11-25 08:55:02
probe      includeAllInstalled=false count=10 | true count=262
selfcheck  Squirrel=present WeType=present ok=true
durn-family com.durn.inputmethod.trusted bundle=com.durn.inputmethod.trusted
durn-family com.durn.inputmethod.him bundle=com.durn.inputmethod.him
durn-family com.durn.inputmethod.trusted.zh bundle=com.durn.inputmethod.trusted
variant    com.durn.inputmethod FOUND id=com.durn.inputmethod.trusted enabled=false selectable=false
variant    com.durn.inputmethod FOUND id=com.durn.inputmethod.him enabled=false selectable=true
variant    com.durn.inputmethod FOUND id=com.durn.inputmethod.trusted.zh enabled=true selectable=true
variant    com.durn.inputmethod.trusted FOUND id=com.durn.inputmethod.trusted enabled=false selectable=false
variant    com.durn.inputmethod.trusted FOUND id=com.durn.inputmethod.trusted.zh enabled=true selectable=true
variant    com.durn.inputmethod.him FOUND id=com.durn.inputmethod.him enabled=false selectable=true
variant    com.durn.baseline.him ABSENT

launchservices flags:
  Durn           has-display-name  ui-element  launch-disabled (0000000000000086)
  DurnTrusted    has-display-name  ui-element (0000000000000006)
  DurnHim        <no record>
  HimBaseline    <no record>
```

登录时刻（08:55:36）晚于安装（08:55:02）34 秒，**排除**了「扫描时 bundle 尚未装好」。

### 13.2 探针的前缀误匹配（我们的 bug，已修复）

上一版 `variant-probe.swift` 用 `sid.hasPrefix(target + ".")` 作为命中条件，
于是 `com.durn.inputmethod` 命中了 `com.durn.inputmethod.trusted`。13.1 里三行
`variant com.durn.inputmethod FOUND` 全部是**假阳性**，不能作为结论。

修复后探针逐条输出：

```
variant <target> exact-id=<yes|no> bundle-hits=<n> ids=<a,b|-> enabled-any=<yes|no>
```

- `exact-id` 只在 **source id 与 target 完全相等** 时为 yes（这是唯一的接受判据）；
- `bundle-hits` 是 bundle id 或 source id 精确等于 target 的源数量（不再前缀匹配）；
- `ids` 列出这些源的真实 source id，用来暴露「挂在这个 ID 上」的到底是谁。

### 13.3 去掉假阳性后的真实事实

| 变体 | plist 形态 | 用户域 LS | 是否被接受 | 实际 source |
|---|---|---|---|---|
| Durn (`com.durn.inputmethod`) | 现代 `ComponentInputModeDict` | `0x86`（launch-disabled） | **否** | 无 |
| DurnTrusted (`.trusted`) | 现代 | `0x06` | **是** | `...trusted`（selectable=false）+ `...trusted.zh`（enabled=true, selectable=true） |
| DurnHim (`.him`) | 传统单模式 | **无记录** | **是** | `...him`（ID == bundle id，selectable=true, enabled=false） |
| HimBaseline (`com.durn.baseline.him`) | 传统单模式 | **无记录** | **否** | 无 |

直接可读出的两点（事实，不是推断）：

1. **LaunchServices 无记录不等于被拒**：DurnHim 完全没有 LS 记录，仍以单个 source 出现且 selectable。
   所以「必须先有 LS 记录」不成立。
2. **`0x86` 与拒绝共现**，但这只是共现：Durn 与 DurnTrusted 同 plist、同二进制，
   差的却是 **标志 + ID 历史** 两项，不能据此判定因果。

### 13.4 HimBaseline 与 DurnHim 的逐项对照（已核对 pkg payload，事实）

| 项目 | DurnHim | HimBaseline | 是否相同 |
|---|---|---|---|
| bundle 布局 | `Contents/_CodeSignature/CodeResources`、`Contents/MacOS/<exe>`、`Contents/Resources/him.png`、`Contents/Info.plist` | 完全相同 | **相同** |
| Info.plist 键集 | 20 键 | 20 键 | **相同** |
| 键值差异 | — | `CFBundleExecutable`、`CFBundleIdentifier`、`CFBundleName`、`InputMethodConnectionName`、`InputMethodServerControllerClass` | 仅身份字符串 |
| 签名 | ad-hoc，`flags=0x2(adhoc)`，无 TeamID | 同 | **相同** |
| 链接 IMK | `InputMethodKit 506` | `InputMethodKit 506` | **相同** |
| `LC_BUILD_VERSION` | platform 1, minos 12.0, sdk 13.1 | 同 | **相同** |
| 导出控制器类 | `_OBJC_CLASS_$_DurnInputController` | `_OBJC_CLASS_$_HimBaselineController` | 都有，仅类名不同 |
| 实现 | Swift，1,188,000 B | ObjC，70,048 B | **不同** |
| 链接库 | 含 `Carbon`、AppKit、Swift 运行时 | 仅 Cocoa / IMK / Foundation / AppKit | **不同**（Carbon 有无） |

**结论（事实）**：plist 键集、bundle 结构、签名方式、IMK 版本、最低系统版本都一致，
所以 HimBaseline 被拒的原因**只能**落在下面两组之一：

- **(a) 二进制实现与链接方式**（ObjC 最小实现 / 是否链接 Carbon / 是否 Swift 运行时）；
- **(b) 三个身份字符串**（bundle id、连接名、控制器类名）。

**这两组尚未区分**——这是本轮不做结论的原因，也是第四轮 `DurnProbeBinary` 存在的原因。

### 13.5 第四轮矩阵：让每一格只差一个变量

关键设计：

1. **所有 ID 互不为前缀**（`com.durn.probe.modern|legacy|binary|flagged`），
   消除与 13.2 同源的误匹配风险，也不让任何一个 ID 成为另一个的前缀。
2. **正式 Durn 由正式 pkg 安装**，postinstall 以登录用户（`launchctl asuser`）`open` 一次，
   这一格同时回答任务 4（`0x86` 能否被消除）。
3. **`DurnProbeBinary` 用 `-DHIM_CONTROLLER_CLASS=DurnInputController` 编译**，
   于是它与 `DurnProbeLegacy` 的 plist 键集、控制器类名、IMK 版本完全一致，
   只剩「实现/链接」差异 → 直接回答任务 3。
4. **安装前彻底清场**：删 4 个旧变体 + 正式 Durn.app、`pkgutil --forget`、
   以登录用户 `lsregister -u` 掉所有路径含 `Durn|HimBaseline` 的记录、
   再从 `~/Library/Preferences/com.apple.HIToolbox.plist` 的各输入源数组里删掉所有含 `com.durn` 的条目
   （删前备份到 `/tmp/durn-hitoolbox-<user>-<epoch>.plist`，并打印删除条数与 LS 剩余数；
   改写以登录用户身份执行，避免偏好文件变成 root 属主）。

| 格 | bundle id | 二进制 | plist | 安装后动作 | 与谁只差一个变量 |
|---|---|---|---|---|---|
| Durn（正式 pkg） | `com.durn.inputmethod` | Durn（Swift） | 现代 | postinstall `open` 一次 | 与 Modern 差「ID 历史 + open」 |
| DurnProbeModern | `com.durn.probe.modern` | Durn | 现代 | 无 | 与 Legacy 差 plist 形态 |
| DurnProbeLegacy | `com.durn.probe.legacy` | Durn | 传统 | 无 | 与 Binary 差二进制实现 |
| DurnProbeBinary | `com.durn.probe.binary` | 最小 IMK（ObjC，类名同 Durn） | 传统 | 无 | 与 Legacy 差实现/链接 |
| DurnProbeFlagged | `com.durn.probe.flagged` | Durn | 现代 | `lsregister -f`（人为造 0x86） | 与 Modern 差 launch-disabled |

### 13.6 判定标准（`--verify` 会原样打印）

判据只有一个：`exact-id=yes` 才算被系统接受；`bundle-hits>0` 不算。

- `Durn` exact-id=yes → 清空历史 + postinstall open 足够，**K-001 可关闭**；
- `Modern` yes / `Flagged` no → **launch-disabled 是判别条件**（0x86 致命）；
- `Modern` yes / `Flagged` yes → 0x86 被接受，标志与现象无关；
- `Modern` no / `Legacy` yes → **现代 `ComponentInputModeDict` 在本机不被接受**；
- `Legacy` yes / `Binary` no → 与 plist 无关，差异在**二进制实现/链接**（任务 3 的答案）；
- `Durn` no 而 `Modern` yes → `com.durn.inputmethod` 这个 **ID 本身**的残留没清干净（下一步查 TIS/HIToolbox 缓存，不再动 plist）；
- 全部 no → 环境层，本机不接受任何新 ID，转去比较 Squirrel 的安装历史。

### 13.7 局限（明说，不掩盖）

- **bundle ID 无法在两个并存变体间保持不变**。若出现 `Legacy` yes / `Binary` no，
  剩余差异就是「ID 字符串 + 连接名」与「二进制」两类；要彻底定死需第二轮把**同一个 ID**
  换成基线二进制（代价是再一次重登）。本轮先用单变量近似把它压到最小。
- HIToolbox 清场按「值里包含 `com.durn`」过滤，若有用户手工添加的同类条目会被一并删除；
  已有备份，且这是实验机。
- 探针只能证明「本次登录快照里没有」，不能证明「以后永远不会有」。

### 13.8 推断（标注为推断，未证实）

- **I9**：`0x86`（launch-disabled）会让 HIToolbox 跳过该 bundle —— 只有共现证据，
  第四轮 `DurnProbeFlagged` vs `DurnProbeModern` 才是直接检验。
- **I10**（事实，非推断）：LaunchServices 记录不是被接受的必要条件（DurnHim 无记录仍被接受）。
- **I11**：`com.durn.inputmethod` 上的 `0x86` 很可能是我们 08:01 手工 `lsregister -f` 造成的
  （记录的 reg date 晚于安装 07:48 十三分钟），即**调试步骤本身污染了被测对象**。
  第四轮先清空再装，这个混杂不再存在。
- **I12**：HimBaseline 的失败最可能来自二进制实现/链接（Carbon/Swift 运行时/IMK 对最小 ObjC
  实现的额外要求），其次是连接名；`DurnProbeBinary` 用来分离前者。

### 13.9 用户操作（一次重登内完成）

```bash
cd /Users/rye/work/durn
./scripts/experiment-variants.sh --dry-run   # 已由代理跑通，可跳过
./scripts/experiment-variants.sh --prepare   # 提示 sudo；会先清空历史再装 4 个变体 + 正式 Durn
# Apple 菜单 → 注销，然后重新登录
./scripts/experiment-variants.sh --verify
```

`--prepare` 会打印两段关键证据：`purge LaunchServices 里 Durn* 记录剩余：N（期望 0）`、
`purge HIToolbox 里 com.durn.* 条目删除 N 条`，以及正式 pkg 的
`postinstall: ls flags before open = ...` / `after open = ...`。

## 14. 第四轮实测结果（用户执行，2026-11-25 09:19）：全 ABSENT，与第三轮矛盾

### 14.1 原始输出（事实，用户回传，未改写）

```
boot=2026-11-25 09:19:03  install=2026-11-25 09:18:13
probe includeAllInstalled=false count=10 | true count=259
selfcheck Squirrel=present WeType=present ok=true
variant com.durn.inputmethod        exact-id=no bundle-hits=0
variant com.durn.probe.modern       exact-id=no bundle-hits=0
variant com.durn.probe.legacy       exact-id=no bundle-hits=0
variant com.durn.probe.binary       exact-id=no bundle-hits=0
variant com.durn.probe.flagged      exact-id=no bundle-hits=0
launchservices flags:
  Durn                 0x86 (launch-disabled)
  DurnProbeModern      <no record>
  DurnProbeLegacy      <no record>
  DurnProbeBinary      <no record>
  DurnProbeFlagged     0x86 (launch-disabled)
```

矛盾点：`DurnTrusted`（第三轮被接受）与 `DurnProbeModern` 同为现代 plist，
`DurnHim`（第三轮被接受）与 `DurnProbeLegacy` 同为传统 plist、同一生成器、同一二进制，
但第三轮 FOUND、第四轮全 ABSENT。按用户要求，先核查「这轮到底装没装上」。

### 14.2 安装落地核查（事实，逐项）

`ls -la "/Library/Input Methods"`（2026-11-25 09:41 采集）：

| bundle | 目录 mtime | 属主 | CFBundleIdentifier | plist 形态 | 大小 | `codesign --verify --strict` | 回执 `pkgutil --files` |
|---|---|---|---|---|---|---|---|
| Durn.app | 09:18 | root:wheel | `com.durn.inputmethod` | 现代 | 1.1M | 通过 | 8 项 |
| DurnProbeModern.app | 09:17 | root:wheel | `com.durn.probe.modern` | 现代 | 1.1M | 通过 | 8 项 |
| DurnProbeLegacy.app | 09:17 | root:wheel | `com.durn.probe.legacy` | 传统 | 2.0M | 通过 | 9 项 |
| DurnProbeBinary.app | 09:17 | root:wheel | `com.durn.probe.binary` | 传统 | 912K | 通过 | 9 项 |
| DurnProbeFlagged.app | 09:17 | root:wheel | `com.durn.probe.flagged` | 现代 | 1.1M | 通过 | 8 项 |

每项的 `CFBundleExecutable` 都存在且 `-rwxr-xr-x root:wheel`；`pkgutil --pkgs` 能查到
`com.durn.{inputmethod,probe.modern,probe.legacy,probe.binary,probe.flagged}.pkg` 五份回执；
`pkgutil --pkg-info` 的 `install-time` 分别是 09:18:12（Durn）与 09:17:52（四个变体）。
`/Library/Input Methods` 下同时存在 `.durn-install-stamp`(07:48) 与 `.durn-variants-stamp`(09:18)。

`/var/log/install.log` 09:17:51–09:18:12 的完整链路（节选，均为原文）：

```
09:17:51 installer[4212]: External component packages (4) trustLevel=100 (…未签名。)
09:17:51 installd[4213]: PackageKit: Extracting …#DurnProbe{Modern,Legacy,Binary,Flagged}.pkg
09:17:52 installd[4213]: PackageKit: Touched bundle /Library/Input Methods/DurnProbe{...}.app   ×4
09:17:52 installd[4213]: Installed "Durn 变体实验" ()
09:17:52 installer[4212]: PackageKit: Registered bundle …/DurnProbe{...}.app/ for uid 0        ×4
09:17:55 package_script_service[4257]: PackageKit: Executing script "postinstall" …
09:17:56 ./postinstall: TISRegisterInputSource status=0
09:18:04 ./postinstall: postinstall: ls flags before open = <no record>
09:18:12 ./postinstall: postinstall: ls flags after open = has-display-name  ui-element  launch-disabled (0000000000000086)
09:18:12 ./postinstall: source not found yet: com.durn.inputmethod.zh        ×2
09:18:12 installd[4213]: PackageKit: Touched bundle /Library/Input Methods/Durn.app
09:18:12 installd[4213]: Installed "启椟 Durn 0.1.0" ()
09:18:12 installer[4254]: PackageKit: Registered bundle …/Durn.app/ for uid 0
```

**结论（事实）**：五套 bundle 真实存在、内容与 ID 匹配、签名严格校验通过、pkg 回执齐全，
两批 `installer` 都记录了 `Installed`，postinstall 确实被执行（有脚本执行与 stdout 记录），
且登录时刻（`who` 显示 `rye console 09:19`）晚于安装（09:18:13）。
**这轮安装落地了**；「没装上」与「登录扫描早于安装」两种解释都被排除。
另外，`install_root` 里两次 `installer … || fail` 都未触发（否则不会写出 09:18:13 的 stamp），
故两次安装的退出码为 0（由产物与脚本控制流推出，不是直接观测到的退出码）。

### 14.3 postinstall 的 `open` 没有消除 launch-disabled（事实）

- `open` 之前该 bundle 在用户域**没有** LS 记录（`<no record>`）；
- `open` 之后记录是 `has-display-name + ui-element + launch-disabled (0x86)`。
- 09:18 那次 pkg 的 postinstall **没有**记录 `open` 的退出码（`grep -c 'postinstall: open exit=' /var/log/install.log` = 0），
  所以「那次 open 是否返回 0」**未知**，只能确认它没有产生一次被 LS 认可的启动。
- 同一脚本里 `--enable-input-source` / `--select-input-source` 打印 `source not found yet` ×2：
  在 postinstall 时刻 TIS 枚举里看不到该 source（TIS 是登录时快照，此项不作为判据）。

由此得到本轮唯一新增的硬结论：**「干净重装 + postinstall 以登录用户 open 一次」并不能消除 `0x86`，
正式安装形态本身没有解决 K-001**。第三轮里 DurnTrusted 的 `0x06` 不是这条路径复现出来的。

> 2026-11-25 09:56 复核（§15.3）：当时的 `ls_flags` 用子串匹配路径，会同时命中沙箱/临时目录里的
> 同名记录；第五轮 postinstall 读到的 `0x06` 就属于这类记录。改为精确路径匹配后，正式
> `Durn.app` 的真实记录仍是 `0x86`。本节「open 之后是 0x86」的读法成立，但任何来自该匹配器的
> `0x06` 观测都必须按 §15.3 重新核对。

### 14.4 现在能排除什么、不能排除什么

**已排除（有证据）**：

1. 安装未落地（14.2）；
2. 登录扫描早于安装（14.2）；
3. bundle 内容/plist 形态/签名/ad-hoc 差异 —— `DurnProbeLegacy` 与第三轮被接受的 `DurnHim`
   是同一生成器、同一二进制、同一 20 键 plist；`DurnProbeModern` 与 `DurnTrusted` 同为现代形态；
4. 探针前缀误匹配（第四轮起只认 `exact-id`，且 selfcheck 通过）；
5. 「必须有 LS 记录才会被接受」——第三轮 DurnHim 无记录仍出现且 selectable。

**不能排除（第四轮独有、第三轮不存在的差异）**：

- **P1**：第四轮 `purge_previous` 对**仍在磁盘上**的 `/Library/Input Methods/*.app` 也执行了 `lsregister -u`；
- **P2**：第四轮额外改写了 `~/Library/Preferences/com.apple.HIToolbox.plist`（第三轮没有）；
- **P3**：第四轮把正式 pkg 放在变体 pkg **之后**、同一会话内安装（第三轮顺序不同）。

这三项都无法用已有日志证伪，因为它们恰好都发生在安装之前、且没有留下逐 bundle 的状态记录。
因此**不能**声称「系统对 plist/ID 的行为变了」，也**不能**声称「第四轮是环境噪声」——两者都还没有证据。

### 14.5 第三轮与第四轮矛盾的候选解释与可证伪判据

三种互斥解释，第五轮用「把第三轮被接受的 `DurnHim` 原样装回来」作为阳性对照来区分：

- **H1（流程副作用）**：P1/P2/P3 之一让本机在同一会话内不再接受任何新装输入法。
  判据：去掉 P1（收窄 `lsregister -u` 到已不存在的路径）后，`DurnHim` 与 `DurnProbeLegacy` **都** FOUND。
  若成立，则第四轮全 ABSENT 归因于我们自己的清场步骤，而不是系统拒绝。
- **H2（ID 字符串）**：plist/二进制都不是判别条件，判别条件是 bundle id 字符串本身。
  判据：`DurnHim` FOUND 且 `DurnProbeLegacy` ABSENT。此时必须再给可证伪的第二步：
  在**同一 ID** 上只换二进制作对照（一次重登），若仍 FOUND，则 ID 之外全部无关。
- **H3（环境漂移）**：与 bundle、ID、流程都无关，本机的接受状态随时间/会话变化。
  判据：`DurnHim` 用与第三轮逐字节相同的构建、在同一流程下仍 ABSENT。
  此时唯一可做的是重复同一流程并记录 LS/TIS 状态，而不是继续改 bundle。

这三条都以 `DurnHim` 的实测为开关，**没有一条依赖相关性叙述**。

### 14.6 第五轮矩阵：阳性对照 + 单变量

| 格 | bundle id | 二进制 | plist | 与阳性对照的差异 |
|---|---|---|---|---|
| **DurnHim（阳性对照）** | `com.durn.inputmethod.him` | Durn | 传统 | —（第三轮实测被接受，原样复现） |
| DurnProbeLegacy | `com.durn.probe.legacy` | Durn | 传统 | 只差 ID 字符串 |
| DurnProbeModern | `com.durn.probe.modern` | Durn | 现代 | 差 plist 形态 + ID |
| DurnProbeBinary | `com.durn.probe.binary` | 最小 IMK（类名 `DurnInputController`） | 传统 | 差二进制实现/链接 + ID |
| Durn（正式 pkg） | `com.durn.inputmethod` | Durn | 现代 | postinstall `open` 一次 |

相对第四轮，本轮只改了两处流程：**收窄 `lsregister -u`（只清磁盘上已不存在的路径）**，
以及给 postinstall 补 `open exit=` / `running pid after open` 取证（14.3 缺的就是它）。
HIToolbox 改写与安装顺序保持不变，以便 P2/P3 仍可被观测；若 H1 成立，阳性对照会立刻暴露它。

### 14.7 `--verify` 新增前置断言（安装未落地即停止）

原 `--verify` 直接给变体判定，安装失败会被读成系统拒绝。本轮加入 `preflight()`，
在**任何变体判定之前**逐项断言，任一失败即打印「安装未落地，或装的是旧构建」并 `exit 2`：

- bundle 目录存在；
- 已安装 `CFBundleIdentifier` 与期望 ID 一致；
- `CFBundleExecutable` 存在且可执行；
- `codesign --verify --strict` 通过；
- `pkgutil --pkg-info` 有 `version` 与 `install-time`，且 `install-time` 不早于本次安装开始时刻；
- `Info.plist` mtime 不早于本次安装开始时刻；
- `/Library/Input Methods/.durn-postinstall.log` 存在，且含本轮 postinstall 必打印的 `open exit=` 行。

判据时间基准用**安装开始时刻**（`.durn-variants-start`，在清场前写入），而不是安装结束时的
`.durn-variants-stamp`：变体 pkg 比正式 pkg 早落盘约 20 秒，用结束时刻会把正常安装误判成未落地。
登录时刻由 `who` 的 console 行取得（`LC_ALL=C date -j -f`，避免 zh_CN 下 `%b` 解析失败），
若本次登录早于安装则打印 `INCONCLUSIVE` 并 `exit 3`。

沙箱内自测（2026-11-25 09:44，`--verify` 面对第四轮旧安装，预期失败）：

```
本次登录=2026-11-25 09:19:20  install=2026-11-25 09:18:13
安装落地断言：
  Durn               ok  id=com.durn.inputmethod  pkg=0.1.0  install-time=2026-11-25 09:18:12  签名严格校验通过
  DurnHim            缺失 /Library/Input Methods/DurnHim.app
  DurnProbeLegacy    ok  id=com.durn.probe.legacy  pkg=0.1.0  install-time=2026-11-25 09:17:52  签名严格校验通过
  …
postinstall        缺失 /Library/Input Methods/.durn-postinstall.log
结论：安装未落地，或装的是旧构建（上面的断言有失败项）。变体是否被系统接受，本轮不下判断。
exit=2
```

即前置断言能正确拦住「没装/装旧了」，且在拦住时**不输出任何变体判定**。

### 14.8 用户操作（一次重登内完成）

```bash
cd /Users/rye/work/durn
./scripts/experiment-variants.sh --prepare   # 提示 sudo；清场后装 4 个变体 + 正式 pkg
# 注销 → 重新登录
./scripts/experiment-variants.sh --verify
```

`--prepare` 收尾会打印 `purge LaunchServices 里 Durn* 记录剩余：N（期望 0）`、
`purge HIToolbox 里 com.durn.* 条目删除 N 条`、`postinstall 取证（.durn-postinstall.log）`，
以及安装后各 bundle 的用户域 LS 标志。`--verify` 会先打前置断言，再打探针结果。

### 14.9 推断（标注为推断，未证实）

- **I13**：09:18 那次 `open` 没有完成一次被 LaunchServices 认可的启动，
  最可能的原因是 `open` 返回非 0 或进程立即退出。本轮已把退出码、stderr、`pgrep`
  写入 install.log 与 `.durn-postinstall.log`——第五轮已证实（见 §15.4）。
  （原句里「否则按第三轮经验标志应变为 `0x06`」这一前提在 §15.3 被推翻：那次 `0x06` 是
  测量误读，不能作为「成功 open」的判据。）
- **I14**：P1（对活路径 `lsregister -u`）是第四轮全 ABSENT 的最可疑来源：它让三个新 ID
  在登录扫描前处于「已注销」状态，而第三轮从未对活路径做过这件事。
  H1 的判据（14.5）成立时，这条推断才升级为结论。
- **I15**：`0x86` 仍与拒绝共现，但本轮正式 pkg 的 `0x86` 是 `open` 之后留下的，
  与第三轮「手工 `lsregister -f` 造成 0x86」不是同一条路径；在 I13 被证实前，
  不能把 `0x86` 当作拒绝的原因。

## 15. 第五轮：断言误中止、`0x06` 读数纠错与首条可复现的 TIS 结果

### 15.1 用户回传的原始输出（事实）

```
本次登录=2026-11-25 09:55:27  install=2026-11-25 09:53:52
安装落地断言：
  Durn               Info.plist 早于本次安装（mtime=1795567761 start=1795571590）
  DurnHim            ok  id=com.durn.inputmethod.him  pkg=0.1.0  install-time=09:53:36  签名严格校验通过
  DurnProbeLegacy    ok
  DurnProbeModern    ok
  DurnProbeBinary    ok
postinstall 证据：
  ls flags before open = has-display-name ui-element in-temp-dir (0000800000000006)
  open exit=1 err=... -600 "procNotFound"
  running pid after open = 4400
  ls flags after open = has-display-name ui-element (0000000000000006)
  source not found yet: com.durn.inputmethod.zh
结论：安装未落地，或装的是旧构建（断言有失败项）。本轮不下判断。
```

四个探针的安装与回执全部正常、登录也晚于安装，却因为 `Durn` 单格的 `Info.plist` mtime
被整体中止——这是断言粒度的问题，不是安装失败。

### 15.2 断言粒度修复（事实）

- **根因**：`--prepare` 只在 `dist/Durn.app` 不存在时才构建，正式 pkg 因此带上 08:49:21 的
  `Info.plist`；它的 mtime 早于本次安装开始（09:53:10）。断言判断没错，错在它一票否决了本轮。
- **修法 1**：`build_variants()` 现在每次调用 `build-app.sh` 重建 `Durn.app`。
- **修法 2**：`--verify` 分两层。
  - 全局前置条件：五份 pkg 回执全缺 → `exit 2`；本次登录不晚于安装 → `exit 3`（`INCONCLUSIVE`）。
  - 逐项断言：bundle 存在、已装 bundle id 匹配、可执行文件、严格签名、回执的
    `version`/`install-time`、`Info.plist` mtime、postinstall 取证。**单项失败只标注该格，
    不中止、不改变退出码**，并在判定区列出「不参与本轮判定的变体」。
- 沙箱内实测（面对第五轮旧安装，`Durn` 一格故意失败）：

```
本次登录=2026-11-25 09:55:59  install=2026-11-25 09:53:52
全局前置条件：
  安装开始   2026-11-25 09:53:10
  安装完成   2026-11-25 09:53:52
  pkg 回执     5/5
逐项落地断言（单行失败只影响这一格，不中止本轮）：
  Durn               不 ok  Info.plist 早于本次安装（mtime=2026-11-25 08:49:21，本次开始=2026-11-25 09:53:10）
  DurnHim            ok     id=com.durn.inputmethod.him  pkg=0.1.0  install-time=2026-11-25 09:53:36  签名严格校验通过
  DurnProbeLegacy    ok     …
  DurnProbeModern    ok     …
  DurnProbeBinary    ok     …
…
注意：以下变体落地断言未通过，其 TIS 结果不参与本轮判定：Durn
      （单格失败不会中止本轮；其余变体的判定仍然有效）
exit=0
```

### 15.3 `after open = 0x06` 是测量错误（事实，纠正 §14.3 之后的读法）

`ls_flags` 原实现用 `index($0, app " (")` 做**子串**匹配。一条路径为
`/private/tmp/.../.sandbox_exec/Library/Input Methods/Durn.app` 的记录同样包含
`/Library/Input Methods/Durn.app (`，于是被当成正式 bundle。

- postinstall 的 `ls flags before open = … in-temp-dir (0x800000000006)` 正是这条**临时路径记录**，
  不是 `/Library/Input Methods/Durn.app` 自己的记录；
- 改成**精确路径相等**后，`--verify` 在 09:56 读到的正式记录仍是
  `has-display-name  ui-element  launch-disabled (0x86)`。

因此「`open` 把 `in-temp-dir` 的 `0x800000000006` 变成了 `0x06`」这一读法不成立：
**真实记录从未离开 `0x86`**。脚本与 postinstall 的 `ls_flags` 都已改为精确匹配，
并在脚本里额外打印 `[另有 N 条路径不同的记录]`，把这类污染显式暴露出来。

连带修正：K-001 早期「首次成功 `open` 后变为 `0x06`」的说法**降级为未证实**——
它可能同样来自这个匹配器（沙箱 `open` 产生的临时记录）。在精确匹配下尚未观测到任何
`open` 把 `0x86` 变成 `0x06` 的例子。

> 关于任务 4 的问题：这次证据**不能**用来论证「清掉 launch-disabled 与被 HIToolbox 接受是两件事」，
> 因为「清掉」本身没有发生。它证明的是另一件事：我们此前用来判断「清掉」的测量是错的。

### 15.4 `open` 失败的直证（事实）与 I 系列对齐

- `open exit=1`，错误 `-600 procNotFound`；2 秒后 `pgrep` 有 `pid 4400`，随后 `killall Durn`。
- **I13 由推断升级为事实**：postinstall 的 `open` 没有完成一次被 LaunchServices 确认的启动。
- **新增推断 I16**：IMK 输入法本应由 `imklaunchagent` 拉起，独立 `open` 时进程起来后立刻退出/无法
  完成 AppleEvent 握手，`-600` 是这种启动方式的常态。→ **用 `open` 清 `0x86` 这条路在当前实现下不可用**，
  下一轮不应再依赖它，改为在登录扫描后只读地测量 TIS。
- **I9 仍未被检验**：09:55 的登录扫描里 `Durn` 仍是 `0x86`，它的 ABSENT 只是重复了「0x86 与拒绝共现」。

### 15.5 代理侧 `--verify` 试跑（事实，同一登录会话；正式记录仍以用户终端回传为准）

```
probe      includeAllInstalled=false count=10 | true count=260
selfcheck  Squirrel=present WeType=present ok=true
source     id=com.durn.inputmethod.him bundle=com.durn.inputmethod.him enabled=false selectable=true
variant    com.durn.inputmethod        exact-id=no  bundle-hits=0
variant    com.durn.inputmethod.him    exact-id=yes bundle-hits=1 ids=com.durn.inputmethod.him
variant    com.durn.probe.legacy       exact-id=no  bundle-hits=0
variant    com.durn.probe.modern       exact-id=no  bundle-hits=0
variant    com.durn.probe.binary       exact-id=no  bundle-hits=0

launchservices flags（只认路径完全相等的记录）：
  Durn               0x86 (launch-disabled)
  DurnHim            <no record>  [另有 1 条路径不同的记录]
  DurnProbeLegacy    0x84 (ui-element + launch-disabled)
  DurnProbeModern    0x86
  DurnProbeBinary    0x84
```

读法（事实 + 标注）：

1. **`DurnHim` 再次出现**，且**没有任何精确路径的 LS 记录**，`selectable=true`。
   这是第三轮结果的可复现，也再次否证「必须有 LS 记录」（I10）。
2. `DurnProbeLegacy` 与 `DurnHim` 使用**同一二进制、同一 20 键传统 plist、同一控制器类**，
   唯一差别是 `CFBundleIdentifier`、`CFBundleName/DisplayName`、`CFBundleExecutable`、
   `InputMethodConnectionName` 这组身份字符串；前者 ABSENT、后者 FOUND。
   → **H2（身份字符串）得到支持，plist 形态与二进制实现都不是判别条件。**
3. `DurnProbeModern` ABSENT，说明第三轮 `DurnTrusted`（现代 plist）的接受**没有复现**；
   同时 `DurnTrusted` 当时是 `0x06`、本轮 `ProbeModern` 是 `0x86`，两个变量仍未分开。
4. `Durn` 仍是 `0x86` 且 ABSENT，无法区分「ID 是 `com.durn.inputmethod` 所以被拒」与
   「`0x86` 导致被拒」——这两条要等 I9 被单独检验。
5. **H1 被削弱**：本轮流程仍保留 HIToolbox 改写与「正式 pkg 后装」，`DurnHim` 依然出现；
   第四轮与本轮唯一的流程差异是「是否对活路径 `lsregister -u`」。若 H1 成立，来源更可能是 P1。

### 15.6 下一步：两格分离身份字符串（设计，未执行）

以 `DurnHim` 为模板，只改 bundle id，其余身份字段保持不变（可执行文件名、连接名、
bundle name 都沿用 `DurnHim`）：

| 格 | bundle id | 其余 | 判读 |
|---|---|---|---|
| DurnHimFoo | `com.durn.inputmethod.foo` | 与 DurnHim 完全一致 | FOUND → 关键是 `com.durn.inputmethod.*` 命名空间，而非 `.him` 本身 |
| DurnProbeHim | `com.durn.probe.him` | 与 DurnHim 完全一致 | FOUND → 命名空间无关，`.him` 也不是关键 |

- 两格都 FOUND → 第三/四轮 `.probe.*` 的失败另有原因（例如当时的 P1 清场），需回到流程；
- 只有 HimFoo FOUND → 命名空间（ID 前缀）是关键；
- 两格都 ABSENT → `.him` 这个具体 ID（或与之绑定的历史状态）才是关键，
  必须去查 TIS/HIToolbox 的持久缓存，而不是继续改 bundle。

### 15.7 用户现在要做的：直接重跑 `--verify`（不需要重登）

登录 09:55 晚于安装 09:53:52，四个探针与正式 `Durn` 都在本次登录扫描范围内，无需再注销。

```bash
cd /Users/rye/work/durn
./scripts/experiment-variants.sh --verify
```

预期：`Durn` 仍会显示「不 ok（Info.plist 早于本次安装）」，这是已记录的旧构建，不会再中止；
其余四格正常判定。`--prepare` 已改为每次重建 `Durn.app`，下一轮不会再出现这一行。

### 15.8 推断状态更新

| 编号 | 内容 | 状态变化 |
|---|---|---|
| I9 | `0x86` 会让 HIToolbox 跳过该 bundle | **仍未检验**（Durn 始终是 0x86，无法分离） |
| I10 | LS 记录不是被接受的必要条件 | **事实，第二次复现**（DurnHim 无精确记录仍 FOUND） |
| I11 | `com.durn.inputmethod` 的 `0x86` 是我们调试污染的 | 保留（本轮 Durn 的 0x86 仍来自失败的 open） |
| I13 | postinstall 的 open 没完成启动 | **由推断升级为事实**（exit=1, -600） |
| I15 | 不能把 `0x86` 当作拒绝原因 | 保留 |
| — | 「成功 open 会把 `0x86` 清成 `0x06`」 | **撤回为未证实**（至少一次是测量误读，见 §15.3） |
| I16 | 独立 `open` 启动 IMK app 会以 `-600` 失败，不能用来清标志 | **新增推断**，下一轮不再依赖该路径 |

## 16. 第五轮（正式回传）：副本记录溯源、重建逻辑修正与第六轮位置对照

### 16.1 用户回传（事实）

```
本次登录=2026-11-25 09:55:32  install=2026-11-25 09:53:52
Durn               不 ok  Info.plist 早于本次安装（mtime 08:49:21，本次开始 09:53:10）
DurnHim            ok
DurnProbeLegacy    ok
DurnProbeModern    ok
DurnProbeBinary    ok

DurnHim            exact-id=yes bundle-hits=1
Durn / Legacy / Modern / Binary  exact-id=no

Durn               has-display-name ui-element launch-disabled (0x86)
DurnHim            <no record>  [另有 1 条路径不同的记录]
DurnProbeLegacy    ui-element launch-disabled (0x84)  [另有 1 条路径不同的记录]
DurnProbeModern    has-display-name ui-element launch-disabled (0x86)  [另有 1 条路径不同的记录]
DurnProbeBinary    ui-element launch-disabled (0x84)  [另有 1 条路径不同的记录]
```

与代理侧 §15.5 试跑一致。观察成立：**唯一被接受的 `DurnHim` 也是唯一在精确路径上没有 LS 记录的**。

### 16.2 任务 2：「另有 1 条路径不同的记录」到底是什么（事实）

`lsregister -dump` 按路径解析后（2026-11-25 10:20 采集），与这些 bundle 相关的记录如下：

| 记录路径 | bundle flags | 来源 |
|---|---|---|
| `dist/variants/root/DurnHim.app` | `ui-element launch-disabled (0x84)` | 仓库构建目录 |
| `dist/variants/stage-DurnHim/DurnHim.app` | `0x84` | 同一份的 pkg 暂存 |
| `dist/variants/dryrun/Library/Input Methods/DurnHim.app` | `0x84` | 干跑展开副本 |
| `dist/variants/root/DurnProbeLegacy.app` / `stage-DurnProbeLegacy/…` | `0x84` | 同上 |
| `dist/variants/root/DurnProbeModern.app` / `stage-DurnProbeModern/…` | `0x86` | 同上 |
| `dist/variants/root/DurnProbeBinary.app` / `stage-DurnProbeBinary/…` | `0x84` | 同上 |
| `dist/Durn.app` | `0x86` | 正式 app 构建目录 |
| `dist/pkgroot/Durn.app` | `0x86` | `build-pkg.sh` 的 payload 暂存 |

结论：

1. 「另有 1 条」是**干跑展开的副本**——`dist/variants/dryrun/Library/Input Methods/<Name>.app`，
   它包含 `/Library/Input Methods/<Name>.app` 这个子串，所以被旧匹配器算成「另一条」。
   `root/` 与 `stage-*/` 两条不在子串里，旧表看不见，但它们同样存在。
2. 这些记录**产生于构建阶段**：`--dry-run` 结束（未调用 `installer`/`launchctl`/`open`）时就已经存在。
   可见不是安装或 `open` 造成的，而是构建/签名/索引过程登记了仓库副本。
3. **重要反证**：`DurnHim` 同样有 `root/`、`stage-`、`dryrun/` 三份 `0x84` 记录，却仍然 FOUND。
   所以「只要有仓库副本记录就会被拒」不成立；唯一仍成立的差异是「精确路径上有没有记录」。
   而这条记录完全可能是**登录扫描拒绝后登记的结果**（见 I17），不能直接当原因。

因此第六轮检验的是更窄、可证伪的问题：**一个从不被 LaunchServices 看到副本的 bundle（/tmp 构建），
与一个在仓库构建、留下副本记录的 bundle，在本机是否被区别对待。**

### 16.3 任务 3：`--prepare` 为什么没有重建 `Durn.app`（事实）

- `build_variants()` 原逻辑是 `[ -d "$APP_SRC" ] || build-app.sh`：`dist/Durn.app` 已存在就跳过。
  第五轮 09:53 的安装沿用了 08:49:21 的 `Info.plist`，就是这么来的。
- `build-app.sh` 用的是普通 `cp`（不是 `cp -p`/`ditto`），所以**只要重建，mtime 就会刷新**：
  本轮重建后 `dist/Durn.app/Contents/Info.plist` 为 10:27:50；`packaging/Info.plist` 为 05:15:58，
  不存在「源文件时间被保留」的问题。
- 修法：`build_variants()` 无条件调用 `build-app.sh`，并在输出里打印构建后的 `Info.plist` mtime。
- 断言同时改为**内容指纹**（`dist/variants/expected.tsv`，记录每个 bundle 的 `Info.plist` 与
  可执行文件 sha256）。mtime 本来就不能证明「装的是这次构建」，这次是被它误伤。

### 16.4 第六轮矩阵（三格同内容，只差 ID 与构建位置）

| 格 | bundle id | 二进制 | plist | 构建位置 | 安装后是否留副本 |
|---|---|---|---|---|---|
| DurnHim（阳性对照） | `com.durn.inputmethod.him` | Durn | 传统 | 仓库 `dist/variants` | 留 `root/`、`stage-` |
| DurnTmpLoc | `com.durn.inputmethod.tmploc` | Durn | 传统 | `/tmp/durn-loc.*` | 打包后立即整目录删除 |
| DurnRepoLoc | `com.durn.inputmethod.repoloc` | Durn | 传统 | 仓库 `dist/variants` | 留 `root/`、`stage-` |
| （正式）Durn | `com.durn.inputmethod` | Durn | 现代 | 仓库 `dist` | 正式 pkg + postinstall open 一次 |

三格共用同一二进制、同一 20 键传统 plist、同一控制器类 `DurnInputController`、同一图标。
安装前后都不执行 `lsregister`；`DurnHim` 与 `DurnRepoLoc` 的条件完全相同，用于交叉判断。

判读：

- `DurnTmpLoc` FOUND / `DurnRepoLoc` ABSENT → 位置/副本记录是判别条件；
- 两格都 ABSENT → 位置不是判别条件，回到 ID/身份字符串；
- 两格都 FOUND → 位置与 `.repoloc`/`.tmploc` 都无关，问题在 `.probe.*` 之外的历史状态；
- `DurnHim` ABSENT → 环境漂移，本轮其它格不解读。

**局限（必须写清）**：两个并存 bundle 不能共用 ID，所以「位置」这一格无法与「ID 字符串」完全解耦。
若出现 `TmpLoc FOUND / RepoLoc ABSENT`，还需要交换 ID 与位置再跑一次才能排除 ID 本身；
本轮只能把两种解释的权重拉开，不能一次定死。

### 16.5 干跑取证（事实，2026-11-25 10:27）

- `dist/variants/expected.tsv` 记录 4 行指纹（Durn、DurnHim、DurnTmpLoc、DurnRepoLoc）；
- `dist/variants/root/` 只剩 `DurnHim.app`、`DurnRepoLoc.app`；`stage-*` 同样只保留这两格；
- `/tmp/durn-loc.*` 已删除，`/tmp/durn-dryrun.*` 已删除；
- 仓库内与 `TmpLoc` 相关的只有 `dist/variants/pkgs/DurnTmpLoc.pkg` 与 `comp-DurnTmpLoc.plist`（不是 app）；
- `lsregister -dump` 中 `com.durn.inputmethod.tmploc` 记录数 = **0**；
  `DurnHim`、`DurnRepoLoc` 各有 2 条仓库副本记录（`0x84`），符合「位置」这一自变量。
- 干跑展开已改到 `/tmp` 并在结束时删除，避免干跑自己制造仓库副本记录。

### 16.6 推断

- **I17（新增）**：精确路径上的 `launch-disabled` 记录更可能是**登录扫描拒绝后的登记结果**，
  而不是原因；理由：它恰好只出现在被拒 bundle 上，且构建期副本记录并不阻止 `DurnHim` 被接受。
  第六轮可证伪：若 `DurnTmpLoc` 也被拒，它同样会出现该记录；若被接受，则它是结果。
- **I9**：仍未分离（`Durn` 始终 `0x86`）。
- **I10**：继续成立（`DurnHim` 无精确记录仍 FOUND）。
- **I13/I16**：成立（`open` 实测 `-600`，不能用来清标志）。

### 16.7 用户步骤（一次 prepare + 一次重登 + 一次 verify）

```bash
cd /Users/rye/work/durn
./scripts/experiment-variants.sh --prepare   # 提示 sudo；重建 Durn.app、装 3 个变体 + 正式 pkg
# 注销 → 重新登录
./scripts/experiment-variants.sh --verify
```

`--prepare` 结尾会打印：每个变体的 `TISRegisterInputSource status=`、安装后（用户域）
LaunchServices 状态（含 `[另有 N 条路径不同的记录]`，可据此确认 `TmpLoc` 没有副本记录）、
以及 postinstall 取证。`--verify` 会先打全局条件与逐项指纹断言，再打 TIS 与 LS 结果。

## 17. 第六轮（正式回传）：位置假设被否证，收敛到「该 ID 的历史状态」与「0x86 / open」

### 17.1 用户回传（事实，10:41:31 安装 / 10:43:44 登录）

```
本次登录=10:43:44  install=10:41:31，pkg 回执 4/4
Durn / DurnHim / DurnTmpLoc / DurnRepoLoc 四格落地断言全部 ok（签名严格校验通过）
postinstall: open exit=0, ls flags after open = 0x06

source  id=com.durn.inputmethod.repoloc  enabled=false selectable=true
source  id=com.durn.inputmethod.tmploc   enabled=false selectable=true
source  id=com.durn.inputmethod.him      enabled=false selectable=true
variant com.durn.inputmethod            exact-id=no
variant com.durn.inputmethod.him        exact-id=yes
variant com.durn.inputmethod.tmploc     exact-id=yes
variant com.durn.inputmethod.repoloc    exact-id=yes

launchservices flags（精确路径）：
  Durn        0x86 launch-disabled
  DurnHim     <no record>
  DurnTmpLoc  <no record>
  DurnRepoLoc <no record>
```

### 17.2 否证与收缩（结论）

1. **位置假设否证**：仓库构建（`DurnHim`、`DurnRepoLoc`）与 `/tmp` 构建（`DurnTmpLoc`）都被接受，
   且三格精确路径上都没有 LS 记录。→ §16.2 的「仓库副本记录 ⇒ 拒绝」彻底不成立；
   I17（精确路径记录是被拒的结果）得到支持。
2. **plist 形态、二进制实现、构建位置**已被前几轮排除，本轮再次独立确认。
3. 第五轮「探针集体失败」与 `lsregister -u` 碰活路径的时间相关性，仍只作为**待排除的可疑差异**，
   不作为结论；本轮不再对任何活路径执行 `-u`。
4. 唯一仍 ABSENT 的是正式 ID `com.durn.inputmethod`，且它是唯一在精确路径上带 `0x86` 的一个。
   剩余候选只有两个：
   - **(a) 该 ID 的持久残留**：pkg 回执、HIToolbox 条目、其它指向同 ID 的 LS 记录（含构建副本）；
   - **(b) postinstall 造成的记录**：`open`（或 `TISRegisterInputSource`）让 LS 记录变 0x86，
     登录扫描据此跳过。
5. **新观测**：同一轮 postinstall 里 `open` 后读数为 `0x06`，重登后 verify 又读到 `0x86`
   （记录 `reg date` 也随之更新）。→ `open` 至多临时改变标志，不能当作修复手段；
   0x86 很可能是在登录扫描阶段被重新写上的。

### 17.3 第七轮设计：单一干净格，拆开 (a) 与 (b)

| 格 | bundle id | 内容 | 安装方式 | open |
|---|---|---|---|---|
| DurnHim（阳性对照） | `com.durn.inputmethod.him` | Durn 二进制 + 传统 plist + `DurnInputController` | 变体 pkg（无 scripts） | 无 |
| DurnCleanId（待测） | `com.durn.inputmethod` | **与 DurnHim 逐项一致**，只换 ID | 变体 pkg（无 scripts） | 无 |

刻意不做的事：

- **不安装正式 pkg**：它的 bundle id 与干净格相同，会在同目录再放一份同 ID 的 `Durn.app`，
  并带上 postinstall 的 `open`，正好污染本轮两个自变量。本轮 `PROD_INSTALL=0`。
- **变体 pkg 不带 scripts**，因此没有任何 postinstall、没有 `open`。
- **不执行 `lsregister -u` 碰任何活路径**；只注销「磁盘上已不存在」的路径。

### 17.4 安装前清场（事实范围，全部留证在 `/Library/Input Methods/.durn-purge.log`）

1. 前几轮变体：删 app、`pkgutil --forget` 两种回执命名（`<bid>.pkg`、`<bid>.variant.pkg`）。
2. 正式 Durn 的全部落地物：`/Library/Input Methods/Durn.app`、`~/Library/Input Methods/Durn.app`、
   `dist/Durn.app`、`dist/pkgroot`、`dist/Durn-component.pkg`；并 forget `com.durn.inputmethod.pkg`。
3. 变体构建副本 `dist/variants/root`、`dist/variants/stage-*`：已写进 pkg，安装不需要，
   但它们带同 ID 且是 `launch-disabled` 记录，留着「该 ID 干净」就不成立。
4. `com.apple.HIToolbox.plist`：以登录用户身份 `defaults export` 备份到 `/tmp`，
   过滤掉所有含 `com.durn` 的条目（逐条记录 key 与值），再用 `defaults import` 写回（经 cfprefsd），
   写回后复核剩余条数。
5. LaunchServices：dump 后列出 `identifier: com.durn.inputmethod` 的全部路径（清理前写进日志），
   只对已不存在的路径执行 `-u`，清理后再 dump 一次并打印剩余条数（期望 0）。

> 说明：变体回执改用 `<bundle-id>.variant.pkg`，与正式回执 `com.durn.inputmethod.pkg` 区分开；
> 否则「干净格装过」与「正式 pkg 装过」在回执层面无法区分。

### 17.5 判读

- `DurnCleanId` FOUND 且 `DurnHim` FOUND → (b) 成立：干净 ID 可用，0x86 由 postinstall 的
  `open`/TIS 注册造成。修复方向：postinstall 去掉 `open`（保留 register/enable/select），
  再用正式 pkg 复测现代 plist 形态。
- `DurnCleanId` ABSENT 且 `DurnHim` FOUND → (a) 成立：仍有本轮未覆盖的持久残留。
  下一轮按下列具体文件取证（不猜）：
  `~/Library/Preferences/com.apple.HIToolbox.plist`、
  `~/Library/Preferences/com.apple.inputmethod.*.plist`、
  `/Library/Preferences/com.apple.HIToolbox.plist`（若存在）、
  `TISCreateInputSourceList` 的 `includeAllInstalled=true` 全量枚举中是否有残留 ID、
  `imklaunchagent`/`TextInputMenuAgent` 的缓存与 `lsregister -dump` 中该 ID 的剩余记录。
- 两格都 ABSENT → 环境漂移，本轮不解读。

**局限（必须写清）**：本轮只测「传统 plist 单模式」形态。若 FOUND，仍需用正式 pkg（现代
`ComponentInputModeDict`、`.zh` 模式）在同样干净的条件下复测，才能证明正式形态可交付。

### 17.6 干跑取证（事实，2026-11-25 11:57）

- 矩阵已收敛为 2 格；`expected.tsv` 记录 2 行（DurnHim、DurnCleanId）——
  本轮无正式行，因为不安装正式 pkg；
- 输出包含 `skip 正式 pkg（PROD_INSTALL=0…）` 与 `（本轮不装正式 Durn.app…）`；
- 变体 pkg 可展开，payload 落位、签名、可执行文件均通过；
- 干跑展开在 `/tmp/durn-dryrun.*`，结束即删。

### 17.7 用户步骤（一次 prepare + 一次重登 + 一次 verify）

```bash
cd /Users/rye/work/durn
./scripts/experiment-variants.sh --prepare   # 提示 sudo；清场 + 装 2 个变体（无 open）
# 注销 → 重新登录
./scripts/experiment-variants.sh --verify
```

`--verify` 会依次打印：全局条件、逐项落地断言、清场日志全文、TIS 枚举、精确路径 LS 标志、判读。

## 18. 第七轮回传：同一内容仅 ID 不同 → 结果不同（根因未定位，决定换 ID）

### 18.1 用户回传（事实，12:35:03 安装 / 12:45:06 登录）

```
pkg 回执 2/2，PROD_INSTALL=0（无 postinstall、无 open）
DurnHim     ok  id=com.durn.inputmethod.him
DurnCleanId ok  id=com.durn.inputmethod

安装前清场：HIToolbox 删除 0 条 com.durn* 条目，写回后剩余 0；
LS 中 com.durn.inputmethod 记录清理后 0 条；stage/root/dist/pkgroot 副本已删，活路径未碰。

source  id=com.durn.inputmethod.him bundle=com.durn.inputmethod.him enabled=false selectable=true
variant com.durn.inputmethod.him exact-id=yes
variant com.durn.inputmethod     exact-id=no
LS: 两格均 <no record>
```

### 18.2 结论（事实与决定，不写成「已修复根因」）

- **事实**：`DurnHim` 与 `DurnCleanId` 的内容逐项一致（同二进制、同传统 plist、同控制器类、同图标），
  安装前对 `com.durn.inputmethod` 的清场已到位（HIToolbox 0 条、LS 0 条、构建副本删除、活路径未碰），
  两格都没有 `open`，唯一差别是 ID 字符串；结果 `…him` 被接受、`com.durn.inputmethod` 不被接受。
- **否证范围**：位置/构建副本（第六轮）、`plist` 形态与二进制实现（第五轮及更早）、
  安装是否落地（pkg 回执 + sha256 指纹）、`open`/postinstall（第七轮无 open）均已被排除。
  仅「该 ID 字符串在本机的某种持久状态」与结果相关，但**具体残留介质未定位**。
- **决定（用户）**：不再反复注销追这个字符串，改用新 ID 收尾。
  这是**绕过**，不是修复根因；K-001 按此记录。
- 第七轮使用的探针/脚本已收敛为第八轮的换 ID 矩阵，不再对 `com.durn.inputmethod` 做新的猜测性清场。

### 18.3 第八轮设计：3 个候选 ID，一次装完、一次登录判定

生产形态（现代 `ComponentInputModeDict`，其余键与 `packaging/Info.plist` 逐项一致），每格 mode id = `<id>.zh`：

| 格 | bundle id | mode id | plist | open |
|---|---|---|---|---|
| DurnHim（漂移对照） | `com.durn.inputmethod.him` | 无（传统单模式） | 传统 | 无 |
| DurnIdIme | `com.durn.ime` | `com.durn.ime.zh` | 现代 | 无 |
| DurnIdQidu | `com.qidu.durn` | `com.qidu.durn.zh` | 现代 | 无 |
| DurnIdImeIm | `com.durn.ime.inputmethod` | `com.durn.ime.inputmethod.zh` | 现代 | 无 |

- 同一 pkg 一次安装；`PROD_INSTALL=0`，因此没有 postinstall、没有 `open`；变体 pkg 不带 scripts。
- 安装前仍清场：前几轮变体与回执、`dist/variants/{root,stage-*}`、HIToolbox 的 `com.durn*` 条目、
  LS 中已不存在路径的记录（活路径不碰）。
- 判据只有 `exact-id=yes`；现代形态下 bundle id 或 `<id>.zh` 精确出现即算被接受（`cell_found`）。
- 干跑取证（2026-11-25 12:58）：4 格 pkg 全部可展开、签名与可执行文件匹配；
  逐格核对 `ComponentInputModeDict` 的键、`TISInputSourceID`、`tsVisibleInputModeOrderedArrayKey`
  均已随 ID 改写（如 `com.qidu.durn.zh`），`plutil -lint` OK。

### 18.4 选定后的改动范围（待 --verify 结果）

一次性改到选定的 `<id>`：

| 文件 | 位置 |
|---|---|
| `packaging/Info.plist` | `CFBundleIdentifier`；`ComponentInputModeDict:tsInputModeListKey:<id>.zh` 键名；该模式的 `TISInputSourceID`；`tsVisibleInputModeOrderedArrayKey` 第 0 项 |
| `packaging/Distribution` | 3 处 `com.durn.inputmethod.pkg`（`line choice`、`choice id`、`pkg-ref id`）中的包标识随构建脚本改 |
| `scripts/build-pkg.sh` | `--identifier`（包回执标识） |
| `scripts/install-dev.sh` | `PKG_ID`；验证逻辑从 plist 读取 mode id，无需硬编码 |
| `packaging/scripts/postinstall` | 无硬编码：source id 从安装后的 plist 推导 |

改完后用**正式 pkg**安装（`PROD_INSTALL=1` 或直接 `install-dev.sh`），注销重登，`install-dev.sh --verify` 确认 PASS；
PASS 后再做 TextEdit/Safari 的中文全拼、Tab 详情、Option+Space、连续上屏去重回归。

### 18.5 若 3 个候选全部 ABSENT

按约定停止猜文件。两条可选路径（由用户决定）：
1. 换一台机器 / 换系统版本做对照，确认是否为本机特有的持久状态；
2. 接受「安装后由用户在系统设置 → 键盘 → 输入法里手动添加」这一交付方式，并把该步骤写进安装说明。

漂移对照 `DurnHim` 若仍 FOUND 而三个现代形态候选全 ABSENT，需在回传里注明：
此时「现代 plist 形态」重新成为未排除变量，不能直接归因为 ID。

## 19. 第八轮回传与两轮假设核对：连接名冲突不成立，现代形态成为主嫌疑

### 19.1 用户回传（事实，13:13:24 安装 / 13:16:00 登录）

```
pkg 回执 4/4，PROD_INSTALL=0
DurnHim(com.durn.inputmethod.him, 传统单模式)   exact-id=yes
DurnIdIme(com.durn.ime, 现代 .zh)               exact-id=no（bundle 与 .zh 都没有）
DurnIdQidu(com.qidu.durn, 现代 .zh)             exact-id=no
DurnIdImeIm(com.durn.ime.inputmethod, 现代 .zh) exact-id=no
四格 LS 精确路径记录均 <no record>；HIToolbox 剩余 0 条；LS 中 com.durn.inputmethod 记录 0 条
```

### 19.2 连接名核对（直接读实际装入的 plist，不是干跑文件名）

| 轮次 / 格 | 实际 `InputMethodConnectionName` | 来源 |
|---|---|---|
| 第 5/6/7 轮各传统格（`DurnProbe*`、`DurnTmpLoc`、`DurnRepoLoc`、`DurnCleanId`、`DurnHim`） | `<Name>_Connection`，逐格不同 | 生成器 `write_legacy_plist` |
| 第 8 轮 `DurnHim` | `DurnHim_Connection` | 实际装入 plist |
| 第 8 轮 `DurnIdIme` | `DurnIdIme_Connection` | 实际装入 plist |
| 第 8 轮 `DurnIdQidu` | `DurnIdQidu_Connection` | 实际装入 plist |
| 第 8 轮 `DurnIdImeIm` | `DurnIdImeIm_Connection` | 实际装入 plist |
| 正式 `Durn`（现代） | `Durn_1_Connection` | `packaging/Info.plist` |

- 本轮四个 bundle **没有**复用同一个连接名。
- `Sources/DurnIMK/main.swift:55` 从 bundle 的 `Info.plist` 读 `InputMethodConnectionName`
  （缺省 `Durn_1_Connection`），`main.swift:83` 把它传给 `IMKServer(name:bundleIdentifier:)`
  → **plist 与 IMKServer 按构造一致**。
- 结论：**「连接名冲突」不成立**。它既不能解释第 8 轮三格全 ABSENT，
  也不能解释第 7 轮同内容不同 ID。

### 19.3 现代三格的标识键核对（实际装入的 plist）

| 格 | `CFBundleIdentifier` | `ComponentInputModeDict` 模式键 | 模式 `TISInputSourceID` | `tsVisibleInputModeOrderedArrayKey` |
|---|---|---|---|---|
| DurnIdIme | `com.durn.ime` | `com.durn.ime.zh` | `com.durn.ime.zh` | `[com.durn.ime.zh]` |
| DurnIdQidu | `com.qidu.durn` | `com.qidu.durn.zh` | `com.qidu.durn.zh` | `[com.qidu.durn.zh]` |
| DurnIdImeIm | `com.durn.ime.inputmethod` | `com.durn.ime.inputmethod.zh` | `com.durn.ime.inputmethod.zh` | `[com.durn.ime.inputmethod.zh]` |

- 三格的模式键、`TISInputSourceID`、visible 数组**互不相同**，也与 DurnHim 的传统形态不同。
- 三格共享的只有 `tsInputMethodCharacterRepertoireKey = [Hans, Latn]` 与 `TISIntendedLanguage = zh-Hans`；
  正式产品同样如此，它们是语言集合而非标识，不构成冲突。
- 结论：**「三格标识重复」不成立**。现代三格是三个互不相同的合法 bundle。

### 19.4 目前的矛盾（事实层面）

| 轮次 | 形态 | ID | 结果 |
|---|---|---|---|
| 5 / 6 | 传统 | `…inputmethod.him` | FOUND |
| 6 | 传统 | `…inputmethod.tmploc` / `.repoloc` | FOUND |
| 7 | 传统 | `com.durn.inputmethod` | ABSENT（清场彻底、无 open） |
| 8 | 现代 | `com.durn.ime` / `com.qidu.durn` / `com.durn.ime.inputmethod` | 三格全 ABSENT |

- 「ID 被污染」只能解释第 7 轮，解释不了第 8 轮三个全新 ID；
- 「现代 plist 形态不被接受」能解释第 8 轮，也能解释正式 `Durn`，但不能解释第 7 轮；
- 第 8 轮同时改了形态与 ID，**归因不成立**——这是本轮设计缺陷，已记录。

### 19.5 第九轮设计：只装一格，排除串扰

| 项 | 值 |
|---|---|
| 格 | `DurnImeSolo`（唯一在场的 Durn） |
| 形态 | 现代 `ComponentInputModeDict` + 模式 `com.durn.ime.zh` |
| bundle id | `com.durn.ime` |
| `InputMethodConnectionName` | `DurnImeSolo_Connection`（历史未出现过） |
| 安装方式 | 变体 pkg，无 scripts；`PROD_INSTALL=0`，无 postinstall、无 `open` |

安装前：

1. 按 bundle id 扫描 `/Library/Input Methods` 与 `~/Library/Input Methods`，
   删除所有 `com.durn.*` / `com.qidu.*` 的 app（Squirrel/WeType 的 id 不匹配，不受影响）；
2. `pkgutil --pkgs` 中所有 `com.durn.*` / `com.qidu.*` 回执全部 forget；
3. 删除仓库构建副本 `dist/variants/{root,stage-*}`、`dist/Durn.app`、`dist/pkgroot`；
4. HIToolbox 删除所有含 `com.durn` 的条目（备份 `/tmp`，经 cfprefsd 写回）；
5. LS 中该路径族的死记录 `-u`，活路径不碰；全部写入 `/Library/Input Methods/.durn-purge.log`。

判据仍只有 `exact-id=yes`（bundle id 或 `.zh` 精确出现）。

### 19.6 结果分支（按用户决定直接执行）

- **分支 A（FOUND）**：把 `packaging/Info.plist`（bundle id、模式键、`TISInputSourceID`、
  visible 数组、`InputMethodConnectionName`）、`packaging/Distribution`、`scripts/build-pkg.sh`、
  `scripts/install-dev.sh`、`packaging/scripts/postinstall` 一次性改到 `com.durn.ime`；
  装正式 pkg；三步：注销重登 → `./scripts/install-dev.sh --verify` → 系统设置添加。
- **分支 B（ABSENT）**：交付形态**降级为传统单模式**（与 `DurnHim` 同构：顶层
  `TISIntendedLanguage` / `tsInputMethodCharacterRepertoireKey` / `tsInputMethodIconFileKey`、
  `InputMethodServerControllerClass = DurnInputController`、无 `ComponentInputModeDict`），
  bundle id 仍为 `com.durn.ime`，控制器的候选查询与 Rime 适配不变；
  同样改到正式 pkg 并给三步。报告写明「形态降级、原因未定位」，不写成已修复。

### 19.7 干跑取证（2026-11-25 13:38）

- 矩阵只有 1 格；干跑输出 `built DurnImeSolo.app id=com.durn.ime`，`PROD_INSTALL=0` 无正式 pkg；
- 实际生成的 plist：`CFBundleIdentifier = com.durn.ime`、
  `InputMethodConnectionName = DurnImeSolo_Connection`、
  `ComponentInputModeDict:tsInputModeListKey:com.durn.ime.zh:TISInputSourceID = com.durn.ime.zh`；
- `--dry-run` 结束语正常，未写入 `/Library/Input Methods`。

## 20. 第九轮回传与形态降级（分支 B）

### 20.1 用户回传（事实，沙箱外执行）

```
本次登录=13:48:03  install=13:44:30，pkg 回执 1/1，PROD_INSTALL=0
DurnImeSolo ok  id=com.durn.ime  现代 .zh 形态
variant com.durn.ime     exact-id=no
variant com.durn.ime.zh  exact-id=no
LS 精确路径记录：<no record>
清场彻底：HIToolbox 剩余 0 条，/Library/Input Methods 里所有 com.durn.*/com.qidu.* 已清除
```

- 登录（13:48:03）晚于安装（13:44:30），排除「扫描早于安装」；
- 场上只有唯一一个 Durn（`DurnImeSolo`），连接名、模式键都是历史未出现过的新串；
- 结果仍是 `exact-id=no`（bundle id 与 `.zh` 都没有）。

### 20.2 归因（区分事实与推断）

- **事实**：现代 `ComponentInputModeDict` 形态在「单一变量、单一在场格、全新 ID、全新连接名、清场彻底」条件下仍不被接受。
- **推断（未证实）**：HIToolbox 在登录扫描时对本机新出现的现代多模式 bundle 有额外过滤条件（具体条件仍未定位）。
- **已排除项（均有前几轮实测证据）**：
  | 因素 | 排除依据 |
  |---|---|
  | 签名 / 公证 | Squirrel 深校验失败仍可用；Durn 严格签名通过却不可见 |
  | 架构 | 均为 x86_64，且同机参考输入法正常 |
  | 安装位置 | 第六轮 `/tmp`、仓库、系统目录三处对照，传统格均被接受 |
  | 权限 | 安装后属主 `root:wheel`、可执行位正常 |
  | 安装方式 | pkg 回执正常、payload 落地、`install.log` 有 `Installed` |
  | 连接名冲突 | 第八轮逐格实际 plist 连接名互不相同，且 IMKServer 按 plist 取值 |
  | 标识重复 | 三格现代 plist 的模式键 / `TISInputSourceID` / visible 数组互不相同 |
  | ID 污染（单因素） | 第九轮使用全新 ID + 彻底清场，仍不被接受 |
  | `open` / postinstall | 第五至七轮无 `open` 的传统格被接受，有 `open` 的正式格不被接受；第九轮无 `open` 仍不被接受 |
- **结论**：按用户决定执行**分支 B：交付形态降级为传统单模式**（与 `DurnHim` 同构）。
  这是**绕过**，不是修复根因；K-001 以「形态降级绕过、根因未定位」收尾。

### 20.3 分支 B 实际改动

| 文件 | 改动 |
|---|---|
| `packaging/Info.plist` | 删除 `ComponentInputModeDict`；`CFBundleIdentifier=com.durn.ime`；新增 `CFBundleSignature`、`CFBundleSupportedPlatforms`、`LSApplicationCategoryType`、`TICapsLockLanguageSwitchCapable`、`TISIntendedLanguage=zh-Hans`、`tsInputMethodIconFileKey=Durn.png`；`InputMethodConnectionName=DurnIme_Connection`；`InputMethodServerControllerClass=DurnInputController` 不变 |
| `scripts/build-app.sh` | 复制 `docs/启椟Durn.png` → `Contents/Resources/Durn.png`（`tsInputMethodIconFileKey` 指向的文件必须存在） |
| `packaging/Distribution` | `com.durn.inputmethod.pkg` → `com.durn.ime.pkg`（3 处） |
| `scripts/build-pkg.sh` | `--identifier com.durn.ime.pkg` |
| `scripts/install-dev.sh` | `PKG_ID=com.durn.ime.pkg`；`source_id()` 先读 `ComponentInputModeDict`，缺失时回退 `CFBundleIdentifier`（传统形态 ID == bundle id） |
| `Sources/DurnIMK/main.swift` | `inputModeIDs()` 在无 `ComponentInputModeDict` 时回退 `[bundle.bundleIdentifier]`；连接名缺省值改为 `DurnIme_Connection` |
| `packaging/scripts/postinstall` | 删除 `open` + LS flags 探测段（该段已证伪为无用且会引入 `0x86` 噪声）；保留注册 / 启用 / 选中 / cfprefsd 刷新 |

`DurnInputController`、候选查询、Rime 适配、候选面板逻辑未改动。

### 20.4 正式 pkg 构建与包内取证（2026-11-25 13:55，本机）

- `./scripts/build-app.sh` 成功：`plutil -lint OK`、`codesign --verify --strict` 通过；
- 构建产物 plist：`CFBundleIdentifier = com.durn.ime`、`InputMethodConnectionName = DurnIme_Connection`、
  `ComponentInputModeDict` 不存在；`Contents/Resources/Durn.png` 存在；
- `./scripts/build-pkg.sh` 成功：`dist/Durn-0.1.0-unsigned.pkg`；
- 展开包核对：
  - payload `Info.plist` 同上，`codesign --verify --strict` 通过（`SIG_OK`）；
  - `PackageInfo` 标识 `com.durn.ime.pkg`，`Distribution` 中只出现 `com.durn.ime` / `com.durn.ime.pkg`；
  - `Scripts/postinstall` 中 `open -g` 出现次数 = 0；
  - payload 文件：`Durn.app/Contents/{MacOS/Durn,Resources/Durn.png,Info.plist,_CodeSignature/CodeResources}`。

### 20.5 交付给用户的三步（代理无法 sudo，安装由用户执行）

```bash
cd /Users/rye/work/durn
sudo ./scripts/install-dev.sh          # 正式 pkg 安装到 /Library/Input Methods
# 1) 注销并重新登录（或重启）
./scripts/install-dev.sh --verify      # 2) 应输出 PASS: 系统输入源列表已包含 com.durn.ime
# 3) 系统设置 → 键盘 → 输入法 → 编辑 → 添加「简体中文 → 启椟 Durn」
```

- `--verify` 只有在本次登录晚于安装时才有确定结论；若早于安装会返回 `INCONCLUSIVE`（exit 2）。
- PASS 之前不做回归；PASS 之后再执行 TextEdit / Safari 回归并按实际结果记录。

### 20.6 状态

- 交付形态：传统单模式，bundle id `com.durn.ime`，连接名 `DurnIme_Connection`。
- 根因：**未定位**；本轮的形态选择是对已观测现象的经验规避。
- 待观测：用户执行 `sudo install-dev.sh` → 注销重登 → `--verify` 的 PASS/FAIL。

## 21. 第二轮形态降级后仍 FAIL：postinstall 成为唯一未拆分的差异

### 21.1 用户回传（事实，沙箱外执行，2026-11-25）

```
已安装: /Library/Input Methods/Durn.app
安装回执: pkg 0.1.0
输入源 ID: com.durn.ime
安装时间戳 14:28:51，本次开机 14:29:46（扫描晚于安装）
enumeration includeAllInstalled=true count=259
bundle=com.durn sources=0
NOT_FOUND com.durn.ime
FAIL
```

- 传统单模式（ID == 模式标识）仍不被接受，排除「现代 plist 形态」作为唯一原因；
- 登录晚于安装 55 秒，排除「扫描早于安装」；
- 输入源 ID 推导正确（`com.durn.ime`），说明 `source_id()` 回退逻辑生效。

### 21.2 历史汇总中暴露的干净分界（事实）

| 轮次 | 格 | plist 形态 | 安装载体 | 是否有 scripts / postinstall | 结果 |
|---|---|---|---|---|---|
| 3 | DurnHim | 传统 | 变体 pkg | 无 | FOUND |
| 4 | Durn + 4 变体 | 现代/传统混合 | 正式 pkg + 变体 pkg | 正式 pkg 有 | 全 ABSENT |
| 5 | DurnHim | 传统 | 变体 pkg | 无 | FOUND |
| 5 | DurnProbeLegacy/Modern/Binary | 混合 | 变体 pkg | 无 | ABSENT |
| 6 | DurnHim / DurnTmpLoc / DurnRepoLoc | 传统 | 变体 pkg | 无 | 全 FOUND |
| 6 | Durn（正式） | 现代 | 正式 pkg | 有 | ABSENT |
| 7 | DurnHim | 传统 | 变体 pkg | 无 | FOUND |
| 7 | DurnCleanId | 传统 | 变体 pkg | 无 | ABSENT |
| 8 | DurnHim | 传统 | 变体 pkg | 无 | FOUND |
| 8 | 三个现代候选 | 现代 | 变体 pkg | 无 | 全 ABSENT |
| 9 | DurnImeSolo | 现代 | 变体 pkg | 无 | ABSENT |
| 9 后 | Durn（正式，传统） | 传统 | 正式 pkg | 有 | ABSENT |

- **观察**：凡被接受的格，全部来自**不带 scripts 的变体 pkg**；凡来自**带 postinstall 的正式 pkg** 的格，
  全部不被接受（含本轮传统形态）。
- 第 4 轮是个交叉点：4 个变体 pkg 也不被接受，但同一开机内装过正式 pkg（postinstall 已执行）。
  这与「postinstall 造成某种持久状态」相容，但也可能是该轮环境问题；本轮不据此下结论。
- 第 6 轮是强对照：同一次登录里，正式 `Durn`（现代 + postinstall）ABSENT，
  而 `DurnHim`/`TmpLoc`/`RepoLoc`（传统 + 无 scripts）全部 FOUND。
- **第九轮的 postinstall 日志**（正式 pkg 安装时）：
  `source not found yet: com.durn.inputmethod.zh` 连续出现两次 →
  它在输入源**尚不存在**时就调用了 `--enable-input-source` / `--select-input-source`。

### 21.3 待检验假设

**H-postinstall**：postinstall 在登录扫描前抢先调用 TIS 注册/启用/选中，
使 HIToolbox 对这份 bundle 形成「已处理/失败」的持久状态，导致随后的登录扫描跳过它。

- 这与已排除项都不冲突：签名、位置、权限、连接名、标识、ID 均不是变量；
- 可以解释第 6、9 轮「同一次登录、形态不同、结果相反」；
- 不能解释第 5 轮 `DurnProbe*`（无 scripts）为何 ABSENT（另有 plist/二进制差异），
  但本轮只检验 H-postinstall，不混入其他变量。

### 21.4 本轮改动（单一变量）

`packaging/scripts/postinstall` 改为**不做任何 TIS 操作**：

- 删除 `--register-input-source`、`--enable-input-source`、`--select-input-source`；
- 删除 `killall -HUP cfprefsd`、`killall imklaunchagent`（变体 pkg 没有 scripts，这两步也是额外变量）；
- 保留：登录用户名探测、`killall Durn` 清理、日志；
- **所有路径退出码恒为 0**（包括二进制缺失时也只记录，不让安装失败）。

其余打包结构保持不变：`packaging/Durn-component.plist`（`BundleIsRelocatable=false`）、
`packaging/Distribution`（`RequireLogout`）、安装位置 `/Library/Input Methods`、pkg 标识 `com.durn.ime.pkg`。

### 21.5 包内取证（2026-11-25 14:34，本机）

- `dist/Durn-0.1.0-unsigned.pkg`，1,205,008B，
  SHA256 `8773a6b6c752c824f95c37803883de01d871287ca967e15104208974150d0b79`；
- 展开包内 `Scripts/postinstall` 全文核对：无 `--register-input-source` /
  `--enable-input-source` / `--select-input-source`（`grep` 退出码 1），
  同样无 `cfprefsd` / `imklaunchagent` 调用（仅注释提及）；
- payload `Info.plist`：`CFBundleIdentifier = com.durn.ime`；
- `Distribution` 只出现 `com.durn.ime` / `com.durn.ime.pkg`；`PackageInfo` 标识 `com.durn.ime.pkg`。

### 21.6 判定规则（待用户观测）

- **PASS**：根因确认为 postinstall 的 TIS 抢跑；把「注册/启用放到登录后的用户会话」写进
  `install-dev.sh` 与安装文档，并作为已证实结论更新 K-001。
- **FAIL**：H-postinstall 否证；随后逐项列出「变体 pkg 与正式 pkg 的其余差异」
  （component plist 参数、Distribution、RequireLogout、pkg 标识、安装顺序），每项给出可测量判据。

### 21.7 状态

- 改动已本地提交；正式安装 PASS/FAIL 待用户在沙箱外执行
  `sudo ./scripts/install-dev.sh` → 注销重登 → `./scripts/install-dev.sh --verify`。
- 在观测到 PASS 之前，不把 H-postinstall 写成已证实结论，也不改写 K-001 的根因结论。

## 22. 根因定位：CFBundleIdentifier 缺少非末段的 `.inputmethod.` 子域（2026-11-25 14:50）

**本节推翻 §20/§21 的两个阶段性结论**：「现代 `ComponentInputModeDict` 形态不被接受」与
「postinstall 抢跑 TIS 注册」都不是根因。两者都是**自变量与 bundle ID 混淆**造成的误归因。

### 22.1 苹果开发者文档依据（主判据）

| 出处 | 原文要点 | 对本案的意义 |
|---|---|---|
| `Carbon/HIToolbox/TextInputSources.h` §1348–1360 | 输入法必须是 `<domain>/Library/Input Methods/` 下的 app bundle；`TISInputSourceID` 未指定时**用 BundleID 作为 InputSourceID** | 输入源 ID 直接由 `CFBundleIdentifier` 决定，ID 不是一个可随意取名的字符串 |
| 同文件 §1362–1382 | 「若未指定 `TISInputSourceID`，将由 **BundleID 与 InputModeID 后缀**组合构造，后缀由**删除匹配 BundleID 或以 `.inputmethod.` 结尾的前缀**形成」 | 苹果把 `.inputmethod.` 当作输入法 ID 的**结构性分隔符**，不是普通子串；这是官方头文件里唯一直接出现该规则的地方 |
| 同文件 §1313–1317 | 键盘布局 bundle 的 `CFBundleIdentifier` **必须**包含 `.keyboardlayout.` | 苹果对「按 ID 结构识别 bundle 类别」有明文先例；输入法侧同一规则未写进在线文档 |
| 同文件 §1199–1254 `TISRegisterInputSource` | 只接受 `/Library/Input Methods/` 或 `~/Library/Input Methods/` 下的 bundle；会触发 cache rebuild；无法注册时返回 `paramErr` | 注册发生在 HIToolbox 层，**不需要** postinstall 调用它；登录扫描也可完成 |
| 同文件 §1207–1214 / §730–752 | `TISCreateInputSourceList(..., true)` = 所有**已安装**源；`false` = 仅已启用源 | `--verify` 用 `true` 的 259 个作判据是正确的 |
| `IMKServer init(name:bundleIdentifier:)` 在线文档 | 只检查 5 个 plist 键（`LSBackgroundOnly`、`InputMethodConnectionName`、`InputMethodServerControllerClass`、`tsInputMethodIconFileKey`、`tsInputMethodCharacterRepertoireKey`），「加载类名但不实例化」 | IMK 层与「是否出现在 TIS 列表」无关，签名/公证/控制器实现都不是注册门槛 |
| QA1810 | `~/Library/Input Methods` 与 `/Library/Input Methods` 都是合法安装目录；Mavericks 起 input modes 作为独立输入源 | **纠正 §2 的推断**：「必须系统级 pkg 安装」不是苹果要求，只是两个上游的选择 |

**结论**：苹果在线文档没有明文写「输入法 bundle ID 必须含 `.inputmethod.`」，但
`TextInputSources.h` 的 ID 构造规则明确把 `.inputmethod.` 定义为结构分隔符，且对同类
bundle（键盘布局）有明文命名要求。这是**唯一与全部实测数据相容**的规则。

### 22.2 上游与本机对照（旁证）

| 输入法 | CFBundleIdentifier | `.inputmethod.` 非末段 | 本机 TIS 是否可见 |
|---|---|---|---|
| Squirrel 0.16.2 | `im.rime.inputmethod.Squirrel` | 是 | 是（3 个源） |
| WeType 3.0.2 | `com.tencent.inputmethod.wetype` | 是 | 是（2 个源） |
| HallelujahIM | `github.dongyuwei.inputmethod.hallelujahInputMethod`（pkg 回执） | 是 | 历史安装过 |
| KEYI（开源，README 明文） | `com.keyi.inputmethod.keyi` | 是 | README 明确记载「`.inputmethod.` 段不能是末段，是 macOS 注册第三方输入法的硬性要求；旧写法 `com.keyi.input-method` 从不出现在任何 TIS 枚举」 |
| **Durn（§21 交付形态）** | `com.durn.ime` | **否** | **否** |

本机 `TISCreateInputSourceList(nil, true)` 的 259 个源中，非 Apple 且带 bundleID 的只有 5 个，
全部来自 Squirrel/WeType；`durn`/`qidu` 命中 **0** 个。
`~/Library/Preferences/com.apple.HIToolbox.plist` 中 `com.durn` 残留 **0** 条
→ 进一步否证 §18 「该 ID 存在某种持久污染」。

### 22.3 用一条规则重算全部 21 轮实验（无例外）

判据：`CFBundleIdentifier` 中 `inputmethod` 是否为**非末段**的子域段。

| 轮次 | 格 | bundle ID | 合规 | 实测 |
|---|---|---|---|---|
| 3 | DurnHim | `com.durn.inputmethod.him` | ✅ | FOUND |
| 3 | DurnTrusted（**现代形态**） | `com.durn.inputmethod.trusted` | ✅ | FOUND |
| 4/5 | DurnProbe{Morn,Legacy,Binary,Flagged} | `com.durn.probe.*` | ❌ | 全 ABSENT |
| 4/7 | 正式 Durn / DurnCleanId | `com.durn.inputmethod`（末段） | ❌ | ABSENT |
| 6 | DurnTmpLoc / DurnRepoLoc | `com.durn.inputmethod.tmploc` / `.repoloc` | ✅ | FOUND |
| 8 | DurnIdIme / DurnIdQidu | `com.durn.ime` / `com.qidu.durn` | ❌ | ABSENT |
| 8 | DurnIdImeIm | `com.durn.ime.inputmethod`（末段） | ❌ | ABSENT |
| 9 | DurnImeSolo | `com.durn.ime` | ❌ | ABSENT |
| 21 | 正式 Durn（传统形态） | `com.durn.ime` | ❌ | ABSENT |

- **第 3 轮 `DurnTrusted` 是现代 `ComponentInputModeDict` 且 FOUND** → §20「现代形态不被接受」被直接否证。
- **第 7 轮无 postinstall、无 open、清场彻底仍 ABSENT**，而合规 ID 的格从未需要 postinstall → §21 的 H-postinstall 不成立；去 TIS 化既不是原因也不是必要条件。
- 位置、签名、架构、连接名、标识重复、LS `0x86` 等此前候选，均与本表无相关性（§20.2 已逐项排除）。

### 22.4 当前现场的两个具体故障

1. **ID 不合规**：已安装的 `/Library/Input Methods/Durn.app` 为 `com.durn.ime`，HIToolbox 不登记。
2. **同 ID 双份残留**：第九轮实验留下的 `/Library/Input Methods/DurnImeSolo.app` 也是 `com.durn.ime`
   （现代 `.zh` 形态），`sudo install-dev.sh` 从未清理它。两个 app 共用一个 bundle ID，
   使扫描结果更加不确定。这是 21 轮实验一直没被记录的现场事实。

### 22.5 已落地改动（单变量：只换 ID + 增强诊断）

| 文件 | 改动 |
|---|---|
| `packaging/Info.plist` | `CFBundleIdentifier` → `com.durn.inputmethod.durn`（与 Squirrel 同结构，且与 4 个已验证 FOUND 的 `com.durn.inputmethod.<suffix>` 同族）；补注释说明依据。形态仍为传统单模式，连接名不变 |
| `packaging/Distribution`、`scripts/build-pkg.sh`、`scripts/install-dev.sh` | pkg 标识 → `com.durn.inputmethod.durn.pkg`（4 处 + identifier + PKG_ID） |
| `scripts/install-dev.sh` | 新增 `bundle_id_compliant()` 与 `duplicate_bundle_paths()`；`--verify` 在枚举**之前**打印 ID 合规性诊断与同 ID 残留清单，FAIL 时指出首要原因 |
| `scripts/register-input-source.swift` | `find` 改为在 `includeAllInstalled=true` 全量列表中精确匹配 source ID，不再依赖 family 过滤；接收安装后的真实 bundle ID 作为第 4 参数 |

本地已验证：所有脚本 `bash -n` 通过、`plutil -lint`/`xmllint` 通过、探针 Swift 编译通过；
`build-app.sh` + `build-pkg.sh` 成功，展开 pkg 核对
`PackageInfo identifier="com.durn.inputmethod.durn.pkg"`、`install-location="/Library/Input Methods"`、
payload `CFBundleIdentifier=com.durn.inputmethod.durn`、签名严格校验通过。
对**旧安装**执行 `--verify` 已能复现用户现象并直接打印两条根因诊断。

### 22.6 待用户执行（代理无 sudo，未代跑）

```bash
cd /Users/rye/work/durn
sudo rm -rf "/Library/Input Methods/DurnImeSolo.app"     # 清理同 ID 残留
sudo ./scripts/install-dev.sh                            # 安装新 ID 的正式 pkg
# 注销并重新登录（或重启）
./scripts/install-dev.sh --verify                         # 期望 PASS: com.durn.inputmethod.durn
```

PASS 后到「系统设置 → 键盘 → 输入法 → 编辑」添加「简体中文 → 启椟 Durn」，再做 K-006 的真实应用回归。

**状态**：根因已定位（苹果头文件 + 上游 ID + 21 轮实验全量吻合），**修复效果待一次重登的 PASS 验证**；
在观测到 PASS 前不写成「已修复」。§21 的 postinstall 单一变量实验已无判读价值，K-020 实验脚本保持停用。
