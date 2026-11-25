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
